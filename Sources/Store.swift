import Foundation
import CryptoKit
import LocalAuthentication
import Security
import Darwin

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
}

// Only a device-wrapped key reference leaves the Secure Enclave. A new
// context is created for each user operation. Never cache it in the menu bar.
struct Session {
    private static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/TouchOTP",isDirectory:true)
    }
    // Do not create an empty device key or require an unlock just to offer
    // the first enrollment. Existing vaults must still authenticate normally.
    static var exists: Bool { FileManager.default.fileExists(atPath:directory.appendingPathComponent("vault.v1").path) }
    static func browseAccounts() throws -> [Account] {
        guard FileManager.default.fileExists(atPath:directory.appendingPathComponent("vault.v1").path) else { return [] }
        return try Session(reason:"Find a code").accounts
    }
    private let url: URL
    private let original: Data?
    private let envelope: DeviceFile
    private let key: SymmetricKey
    let accounts: [Account]
    let sync: SyncState?
    private let shares: Bool   // false for the disposable vault in otp doctor

    init(create: Bool = false, reason: String = "View your TouchOTP accounts", testDirectory: URL? = nil) throws {
        let fm = FileManager.default
        let dir = testDirectory ?? Self.directory
        try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let file = dir.appendingPathComponent("vault.v1")
        let exists = fm.fileExists(atPath:file.path)
        if !exists && !create { throw Problem("Your vault is empty. Add an account first, or connect to iCloud in Settings.") }
        guard SecureEnclave.isAvailable else { throw Problem("A Mac with Secure Enclave and Touch ID is required.") }
        let ctx = LAContext()
        ctx.localizedReason = reason
        ctx.localizedFallbackTitle = ""
        ctx.touchIDAuthenticationAllowableReuseDuration = 0
        defer { ctx.invalidate() }
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:&err), ctx.biometryType == .touchID else {
            throw Problem("Touch ID is unavailable. Check fingerprint enrollment or unlock the Mac and try again.")
        }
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
            var error: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(nil,kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                [.privateKeyUsage,.biometryAny],&error) else {
                _ = error?.takeRetainedValue()
                throw Problem("Unable to enforce biometric access.")
            }
            device = try SecureEnclave.P256.KeyAgreement.PrivateKey(compactRepresentable:false,accessControl:access,authenticationContext:ctx)
            let peer = P256.KeyAgreement.PrivateKey().publicKey.x963Representation
            env = DeviceFile(version:1,wrapped:device.dataRepresentation,peer:peer,box:Data())
            bytes = nil
        }
        let publicKey = try P256.KeyAgreement.PublicKey(x963Representation:env.peer)
        let shared = try device.sharedSecretFromKeyAgreement(with:publicKey)
        let derived = vaultKey(shared,peer:env.peer)
        var body = exists ? try decodeBody(env.box,key:derived,aad:env.header) : VaultBody(accounts:[],sync:nil)
        var current = bytes
        self.url = file
        self.envelope = env
        self.key = derived
        self.shares = testDirectory == nil
        // Bring in changes from other Macs. Any problem leaves this vault as it was.
        if testDirectory == nil, let state = body.sync {
            if let (list,next) = try? Sync.merge(body.accounts,state,with:Cloud.others(state)) {
                let merged = VaultBody(accounts:list,sync:next)
                if merged != body, let saved = try? Self.write(merged,to:file,envelope:env,key:derived,expecting:bytes,keepPrevious:true) {
                    body = merged
                    current = saved
                    Cloud.push(list,next)
                } else if Cloud.problem != nil || !Cloud.hasOwnFile(state) { Cloud.push(body.accounts,state) }
            }
        }
        if testDirectory == nil, let state = body.sync { CloudKey.share(state) }
        if testDirectory == nil && Cloud.enabled != (body.sync != nil) { Cloud.note(enabled:body.sync != nil) }
        self.original = current
        self.accounts = body.accounts
        self.sync = body.sync
    }

    func save(_ entries: [Account]) throws {
        let next = sync.map { Sync.record(entries,over:accounts,in:$0) }
        try Self.write(VaultBody(accounts:entries,sync:next),to:url,envelope:envelope,key:key,expecting:original)
        if shares, let next = next { Cloud.push(entries,next) }
    }
    func startSync(_ state: SyncState) throws {
        let mine = Sync.record(accounts,over:[],in:state)
        let (list,next) = try Sync.merge(accounts,mine,with:Cloud.others(mine))
        try Self.write(VaultBody(accounts:list,sync:next),to:url,envelope:envelope,key:key,expecting:original,keepPrevious:true)
        Cloud.note(enabled:true)
        CloudKey.share(next)
        Cloud.push(list,next)
    }
    func stopSync() throws {
        try Self.write(VaultBody(accounts:accounts,sync:nil),to:url,envelope:envelope,key:key,expecting:original)
        Cloud.note(enabled:false)
    }

    // The only place the vault file is written. Returns the bytes now on disk.
    @discardableResult private static func write(_ body: VaultBody,to url: URL,envelope: DeviceFile,key: SymmetricKey,
                                                expecting original: Data?,keepPrevious: Bool = false) throws -> Data {
        let lock = url.deletingLastPathComponent().appendingPathComponent("writer.lock")
        let fd = Darwin.open(lock.path,O_CREAT | O_RDWR | O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw Problem("Could not open the vault lock.") }
        defer { Darwin.close(fd) }
        guard flock(fd,LOCK_EX | LOCK_NB) == 0 else { throw Problem("Another change is in progress. Try again.") }
        let disk = FileManager.default.fileExists(atPath:url.path) ? try readLimited(url) : nil
        guard disk == original else { throw Problem("Vault changed in another window. Reopen and retry.") }
        var env = envelope
        env.box = try encodeBody(body,key:key,aad:env.header)
        let data = try JSONEncoder().encode(env)
        guard data.count <= sizeLimit,
              try decodeBody(env.box,key:key,aad:env.header) == body else {
            throw Problem("Vault too large or verification failed. Previous data preserved.")
        }
        // Same device key, so this copy is as protected as the vault itself.
        if keepPrevious, let original = original {
            try original.write(to:url.deletingLastPathComponent().appendingPathComponent("vault.previous"),options:.atomic)
        }
        try data.write(to:url,options:.atomic)
        return data
    }
}

// Uses an isolated vault with a public RFC test vector, never the real one.
@MainActor func deviceCheck() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TouchOTP-test-"+UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:dir) }
    let example = Account(site:"Example • disposable",username:"public test vector",url:"example.org",
        tags:"demo",notes:"",token:Token(key:Data("12345678901234567890".utf8)))
    print("Expect two Touch ID requests. The second tests reopening an isolated vault.")
    let initial = try Session(create:true,reason:"Create a temporary TouchOTP test vault",testDirectory:dir)
    try initial.save([example])
    // A fresh, silent context must never be able to perform the ECDH operation.
    let envelope = try JSONDecoder().decode(DeviceFile.self,from:readLimited(dir.appendingPathComponent("vault.v1")))
    let silent = LAContext()
    silent.interactionNotAllowed = true
    defer { silent.invalidate() }
    let peer = try P256.KeyAgreement.PublicKey(x963Representation:envelope.peer)
    var unauthorized = false
    do {
        let probe = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation:envelope.wrapped,authenticationContext:silent)
        _ = try probe.sharedSecretFromKeyAgreement(with:peer)
        unauthorized = true
    } catch { /* Expected when UI is prohibited. Normal unlock is tested next. */ }
    if unauthorized { throw Problem("Unexpected silent unlock. Do not use this build with real accounts.") }
    let reopened = try Session(reason:"Reopen the temporary TouchOTP test vault",testDirectory:dir)
    guard reopened.accounts == [example], reopened.accounts[0].token.current(59).code == "287082" else {
        throw Problem("Local encryption test failed.")
    }
    print("Select the demo account. Return on the code tests copying. Esc skips copying.")
    _ = try terminalPicker(reopened.accounts) { code,_ in try Paste.put(code) }
}
