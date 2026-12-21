import CryptoKit
import Darwin
import Foundation
import LocalAuthentication
import Security

// Shared by the Mac and the iPhone app: the vault file that only this device can open.
func readLimited(_ url: URL) throws -> Data {
    let values = try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
    guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= sizeLimit
        else { throw Problem("Select a regular nonempty file up to 48 MiB.") }
    let f = try FileHandle(forReadingFrom:url)
    defer { try? f.close() }
    var bytes = Data()
    while let part = try f.read(upToCount:1 << 20), !part.isEmpty {
        bytes.append(part)
        guard bytes.count <= sizeLimit else { throw Problem("File is too large.") }
    }
    return bytes
}

// The user pressed Cancel on Touch ID. LocalAuthentication reports it directly or
// wrapped inside a CryptoTokenKit or CryptoKit error.
func isCancellation(_ error: Error) -> Bool {
    let e = error as NSError
    if e.domain == LAError.errorDomain, [LAError.Code.userCancel.rawValue,LAError.Code.appCancel.rawValue,LAError.Code.systemCancel.rawValue].contains(e.code) { return true }
    if e.domain == "CryptoTokenKit" && e.code == -4 { return true }
    return (e.userInfo[NSUnderlyingErrorKey] as? Error).map(isCancellation) ?? false
}

struct DeviceFile: Codable {
    let version: Int
    let wrapped: Data
    let peer: Data
    var box: Data
    var header: Data { Data("TouchOTP/device/1".utf8) + wrapped + peer }
    var trashHeader: Data { Data("TouchOTP/trash/1".utf8) + wrapped + peer }
    var peopleHeader: Data { Data("TouchOTP/people/1".utf8) + wrapped + peer }
}

enum DeviceVault {
    // Every access rule of a key is in this file, and the build checks allow exactly these three (iOS/check.sh pin).
    // The device key: only a face or a finger. Without .devicePasscode or .userPresence the passcode opens nothing.
    static func access() throws -> SecAccessControl {
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil,kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            [.privateKeyUsage,.biometryAny],&error) else {
            _ = error?.takeRetainedValue()
            throw Problem("Unable to enforce biometric access.")
        }
        return access
    }
    // The key of the Access PIN: only with that PIN, and only while this device has a passcode. No face, no finger,
    // and never the device passcode itself, see AccessPin.swift.
    static func pinAccess() throws -> SecAccessControl {
        var error: Unmanaged<CFError>?
        guard let rule = SecAccessControlCreateWithFlags(nil,kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,[.privateKeyUsage,.applicationPassword],&error) else {
            _ = error?.takeRetainedValue()
            throw Problem("The Access PIN could not be set on this device. Nothing was changed.")
        }
        return rule
    }
    // The Access PIN key itself, made here beside its rule. The PIN reaches the chip through the context.
    static func pinKey(_ ctx: LAContext) throws -> SecureEnclave.P256.KeyAgreement.PrivateKey {
        try SecureEnclave.P256.KeyAgreement.PrivateKey(compactRepresentable:false,accessControl:pinAccess(),authenticationContext:ctx)
    }
    // The two sharing keys (Sharing.swift): this device only, while it is unlocked, and no face or finger each time. They
    // are used only inside a vault that Face ID, Touch ID or the Access PIN has opened already, so asking again would
    // add a prompt and no protection. Never .devicePasscode or .userPresence, and never in iCloud Keychain.
    static func shareAccess() throws -> SecAccessControl {
        var error: Unmanaged<CFError>?
        guard let rule = SecAccessControlCreateWithFlags(nil,kSecAttrAccessibleWhenUnlockedThisDeviceOnly,[.privateKeyUsage],&error) else {
            _ = error?.takeRetainedValue()
            throw Problem("Sharing could not be set up on this device. Nothing was changed.")
        }
        return rule
    }
    // The key that receives shares, and the one that signs cards and shares. Made here beside their rule.
    static func shareAgreeKey() throws -> SecureEnclave.P256.KeyAgreement.PrivateKey {
        try SecureEnclave.P256.KeyAgreement.PrivateKey(compactRepresentable:false,accessControl:shareAccess())
    }
    static func shareSignKey() throws -> SecureEnclave.P256.Signing.PrivateKey {
        try SecureEnclave.P256.Signing.PrivateKey(compactRepresentable:false,accessControl:shareAccess())
    }
    // Opens the file, or makes a new device key when there is none. Nothing is
    // written here. The context decides how the person is asked.
    static func open(_ file: URL,create: Bool,context ctx: LAContext) throws -> (bytes: Data?,envelope: DeviceFile,key: SymmetricKey) {
        let exists = FileManager.default.fileExists(atPath:file.path)
        if !exists && !create { throw Problem("Your vault is empty. Add an account first, or connect to iCloud in Settings.") }
        let device: SecureEnclave.P256.KeyAgreement.PrivateKey
        let env: DeviceFile
        let bytes: Data?
        if exists {
            let raw = try readLimited(file)
            env = try JSONDecoder().decode(DeviceFile.self,from:raw)
            guard env.version == 1, env.peer.count == 65, env.wrapped.count <= 32768 else {
                throw Problem("Unsupported device vault. No changes made.")
            }
            bytes = raw
            device = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation:env.wrapped,authenticationContext:ctx)
        } else {
            device = try SecureEnclave.P256.KeyAgreement.PrivateKey(compactRepresentable:false,accessControl:access(),authenticationContext:ctx)
            let peer = P256.KeyAgreement.PrivateKey().publicKey.x963Representation
            env = DeviceFile(version:1,wrapped:device.dataRepresentation,peer:peer,box:Data())
            bytes = nil
        }
        let publicKey = try P256.KeyAgreement.PublicKey(x963Representation:env.peer)
        let shared = try device.sharedSecretFromKeyAgreement(with:publicKey)
        return (bytes,env,vaultKey(shared,peer:env.peer))
    }
    // Everything this device keeps. The accounts never wait for the trash: one that
    // cannot be read counts as empty. An account can be in both for a moment, see
    // below. Then the vault is right, and `Sync` drops the other one.
    static func read(_ file: URL,envelope: DeviceFile,key: SymmetricKey) throws -> VaultBody {
        var body = try decodeBody(envelope.box,key:key,aad:envelope.header)
        body.trash = trash(beside:file,envelope,key) ?? [:]
        body.sharing = people(beside:file,envelope,key) ?? SharingBook()
        return body
    }
    // nil: there is a file, and nothing in it can be read.
    private static func trash(beside vault: URL,_ envelope: DeviceFile,_ key: SymmetricKey) -> [UUID:Trashed]? {
        let file = vault.deletingLastPathComponent().appendingPathComponent("trash.v1")
        guard FileManager.default.fileExists(atPath:file.path) else { return [:] }
        return try? openTrash(readLimited(file),key:key,aad:envelope.trashHeader)
    }
    // People and the rest of sharing, in people.v1 beside the vault: earlier versions never read or write it, so they keep
    // the vault file exactly as they know it. nil: there is a file, and it cannot be read.
    private static func people(beside vault: URL,_ envelope: DeviceFile,_ key: SymmetricKey) -> SharingBook? {
        let file = vault.deletingLastPathComponent().appendingPathComponent("people.v1")
        guard FileManager.default.fileExists(atPath:file.path) else { return SharingBook() }
        return try? openPeople(readLimited(file),key:key,aad:envelope.peopleHeader)
    }
    static func sealPeople(_ book: SharingBook,key: SymmetricKey,aad: Data) throws -> Data {
        var clear = try JSONEncoder().encode(book)
        defer { clear.resetBytes(in:0..<clear.count) }
        guard let box = try AES.GCM.seal(clear,using:key,authenticating:aad).combined else { throw Problem("People could not be saved. Nothing was changed.") }
        return box
    }
    static func openPeople(_ bytes: Data,key: SymmetricKey,aad: Data) throws -> SharingBook {
        var clear = try AES.GCM.open(AES.GCM.SealedBox(combined:bytes),using:key,authenticating:aad)
        defer { clear.resetBytes(in:0..<clear.count) }
        return try JSONDecoder().decode(SharingBook.self,from:clear)
    }
    // The time for the rules of the trash, judged by what this device remembers about its clock.
    // Nothing secret is in that file, and without it the clock is simply believed.
    static func time(beside vault: URL,_ clock: Int = Trash.now,options: Data.WritingOptions = .atomic) -> TrashTime {
        let file = vault.deletingLastPathComponent().appendingPathComponent("clock.v1")
        let note = (try? readLimited(file)).flatMap { try? JSONDecoder().decode(ClockNote.self,from:$0) }
        let today = TrashTime.judge(clock,note)
        if today.note != note, let data = try? JSONEncoder().encode(today.note) { try? data.write(to:file,options:options) }
        return today.time
    }
    private static func opened(_ bytes: Data,_ key: SymmetricKey) throws -> (file: DeviceFile,body: VaultBody) {
        let file = try JSONDecoder().decode(DeviceFile.self,from:bytes)
        return (file,try decodeBody(file.box,key:key,aad:file.header))
    }
    // The only place the vault and its trash are written. Returns the bytes now in the vault file, and the
    // body as it was written. That one counts from then on: it can have records that this visit never read.
    //
    // Two files cannot change in one step. So an account that is deleted reaches the trash before it
    // leaves the vault, and one that is put back leaves the trash after it reached the vault. Whenever
    // the app ends, every account is in at least one of them. The vault is written each time, also when
    // only the trash changed, so the check against a second window covers both files.
    //
    // `seen` is what this visit had before the change. Only a record that it had can be gone for good
    // now. If the trash could not be read when the visit began, what is in it stays.
    @discardableResult static func write(_ body: VaultBody,over seen: VaultBody,to url: URL,envelope: DeviceFile,key: SymmetricKey,expecting original: Data?,
                                         keepPrevious: Bool = false,options: Data.WritingOptions = .atomic) throws -> (bytes: Data,body: VaultBody) {
        let lock = url.deletingLastPathComponent().appendingPathComponent("writer.lock")
        let fd = Darwin.open(lock.path,O_CREAT | O_RDWR | O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw Problem("Could not open the vault lock.") }
        defer { Darwin.close(fd) }
        guard flock(fd,LOCK_EX | LOCK_NB) == 0 else { throw Problem("Another change is in progress. Try again.") }
        let files = FileManager.default
        let disk = files.fileExists(atPath:url.path) ? try readLimited(url) : nil
        guard disk == original else { throw Problem("Vault changed in another window. Reopen and retry.") }
        var env = envelope
        env.box = try encodeBody(body,key:key,aad:env.header)
        let data = try JSONEncoder().encode(env)
        // The vault file knows nothing of the trash, so each is checked for what it holds.
        guard data.count <= sizeLimit,
              try decodeBody(env.box,key:key,aad:env.header) == VaultBody(accounts:body.accounts,sync:body.sync) else {
            throw Problem("Vault too large or verification failed. Previous data preserved.")
        }
        func beside(_ name: String) -> URL { url.deletingLastPathComponent().appendingPathComponent(name) }
        let bin = beside("trash.v1"), previous = beside("vault.previous")
        let old = try original.map { try opened($0,key) }, had = trash(beside:url,envelope,key)
        let live = Set(body.accounts.map(\.id)), before = Set(old?.body.accounts.map(\.id) ?? [])
        let next = body.trash.merging((had ?? [:]).filter { seen.trash[$0.key] == nil && !live.contains($0.key) }) { known,kept in
            // With iCloud off the marks say nothing. What was deleted just now has the copy.
            if known.mark.count < 0 { var t = known; t.undone = known.undone ?? kept.undone; return t }
            return Sync.together(known,kept,now:0)
        }
        // What is being put back stays in the trash until the vault has it.
        let first = next.merging((had ?? [:]).filter { live.contains($0.key) && !before.contains($0.key) }) { _,kept in kept }
        func sealed(_ trash: [UUID:Trashed]) throws -> Data {
            let box = try sealTrash(trash,key:key,aad:env.trashHeader)
            guard try openTrash(box,key:key,aad:env.trashHeader) == trash else { throw Problem("The Trash could not be verified. Nothing was changed.") }
            return box
        }
        let box = first.isEmpty ? nil : try sealed(first)
        // Gone for good: no copy is left in the trash, and it is not live.
        let erased = Set(next.values.filter { $0.account == nil }.map(\.id))
            .union((had ?? [:]).values.filter { $0.account != nil && next[$0.id]?.account == nil }.map(\.id)).subtracting(live)

        // 1. A trash that cannot be read is set aside, never overwritten.
        if had == nil, box != nil {
            var time = Trash.now
            while files.fileExists(atPath:beside("trash.old-\(time)").path) { time += 1 }
            try files.moveItem(at:bin,to:beside("trash.old-\(time)"))
        }
        // 2. The copy of the vault before this change. Same device key, so it is as protected as the
        //    vault itself. It must not keep what is gone for good.
        if keepPrevious, let original = original, let old = old {
            let rest = old.body.accounts.filter { !erased.contains($0.id) }
            var copy = old.file
            if rest.count != old.body.accounts.count { copy.box = try encodeBody(VaultBody(accounts:rest,sync:old.body.sync),key:key,aad:copy.header) }
            try (rest.count == old.body.accounts.count ? original : JSONEncoder().encode(copy)).write(to:previous,options:options)
        } else if !erased.isEmpty, files.fileExists(atPath:previous.path) {
            // One that cannot be read may hold the key. It goes when this very change deletes something
            // for good, and stays in every other case.
            let now = erased.contains { before.contains($0) || seen.trash[$0]?.account != nil || had?[$0]?.account != nil }
            let holds = (try? opened(readLimited(previous),key).body)?.accounts.contains { erased.contains($0.id) }
            if holds ?? now { try files.removeItem(at:previous) }
        }
        // 2½. People, before the trash and the vault, so that a problem here changes nothing. One that cannot be read is set
        //     aside, never overwritten. Nothing in it depends on the order: it holds no account.
        let book = beside("people.v1"), hadBook = people(beside:url,envelope,key)
        if body.sharing != hadBook {
            if hadBook == nil {
                var time = Trash.now
                while files.fileExists(atPath:beside("people.old-\(time)").path) { time += 1 }
                try files.moveItem(at:book,to:beside("people.old-\(time)"))
            }
            if body.sharing.isEmpty { if files.fileExists(atPath:book.path) { try files.removeItem(at:book) } } else {
                let box = try sealPeople(body.sharing,key:key,aad:env.peopleHeader)
                guard try openPeople(box,key:key,aad:env.peopleHeader) == body.sharing else { throw Problem("People could not be verified. Nothing was changed.") }
                try box.write(to:book,options:options)
            }
        }
        // 3. The trash.
        if let box = box, first != had { try box.write(to:bin,options:options) }
        if box == nil, let had = had, !had.isEmpty { try files.removeItem(at:bin) }
        // 4. The vault.
        try data.write(to:url,options:options)
        // 5. Now it is live, so it leaves the trash. If this fails the next opening does it.
        if first != next {
            if next.isEmpty { try? files.removeItem(at:bin) } else { try? sealed(next).write(to:bin,options:options) }
        }
        return (data,VaultBody(accounts:body.accounts,sync:body.sync,trash:next,sharing:body.sharing))
    }
}
