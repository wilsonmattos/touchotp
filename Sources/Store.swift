import Foundation
import CryptoKit
import LocalAuthentication
import Security
import Darwin

// Touch ID cannot be used right now: locked out, turned off or without fingers. The Access PIN may help then.
struct TouchIDUnavailable: LocalizedError {
    var errorDescription: String? { "Touch ID is unavailable. Check fingerprint enrollment or unlock the Mac and try again." }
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
    private let url: URL
    private let original: Data?
    private let envelope: DeviceFile
    private let key: SymmetricKey
    private let body: VaultBody
    var accounts: [Account] { body.accounts }
    var sync: SyncState? { body.sync }
    var trash: [TrashItem] { Sync.items(body,now:time.now) }
    private var time: TrashTime { DeviceVault.time(beside:url) }
    // What iCloud took out of the list here, until the app has said so. Names only.
    static var moved: [TrashItem] = []
    private let shares: Bool   // false for the disposable vault in otp doctor

    init(create: Bool = false, reason: String = "open your vault", testDirectory: URL? = nil) throws {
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
            throw TouchIDUnavailable()
        }
        let (bytes,env,derived) = try DeviceVault.open(file,create:create,context:ctx)
        // Touch ID opened it: the wrong tries of the Access PIN start again from nothing.
        if testDirectory == nil, bytes != nil { PinGuard.live?.opened() }
        // A vault made where none was never takes the sharing keys that a vault before it left in the Keychain: whoever
        // has this Mac next must not sign as its owner before (ShareDevice.forget).
        if testDirectory == nil, bytes == nil { try ShareDevice.live?.forget() }
        try self.init(file:file,bytes:bytes,env:env,derived:derived,shares:testDirectory == nil)
    }
    // The Access PIN in place of Touch ID, see AccessPin.swift. Throws PinProblem for a PIN that does not open.
    init(pin: String,with pins: PinGuard) throws {
        let file = Self.directory.appendingPathComponent("vault.v1")
        guard let header = Self.header else { throw PinProblem.off }
        let key = try pins.open(pin,header:header)
        let raw = try readLimited(file), env = try JSONDecoder().decode(DeviceFile.self,from:raw)
        // The file is read again. It has to be the vault the PIN belongs to.
        guard env.header == header else { throw Problem("Your vault did not open. Nothing was changed. Try again.") }
        try self.init(file:file,bytes:raw,env:env,derived:key,shares:true)
    }
    // The same vault read again from its file with the key this visit already holds, for Settings: no second Touch ID.
    // Changes another window saved in between are seen. A vault made again since then has another header and is refused.
    func reopened() throws -> Session {
        let raw = try readLimited(url), env = try JSONDecoder().decode(DeviceFile.self,from:raw)
        guard env.header == envelope.header else { throw Problem("Your vault was replaced. Open it again.") }
        return try Session(file:url,bytes:raw,env:env,derived:key,shares:shares)
    }
    // Of the vault file, read without a key. nil: there is none, or it cannot be read now.
    static var header: Data? {
        (try? readLimited(directory.appendingPathComponent("vault.v1"))).flatMap { try? JSONDecoder().decode(DeviceFile.self,from:$0).header }
    }
    // The vault is open. Both ways in go on from here.
    private init(file: URL,bytes: Data?,env: DeviceFile,derived: SymmetricKey,shares: Bool) throws {
        let testDirectory: URL? = shares ? nil : file.deletingLastPathComponent()
        // Go by what was read, not by the check above: a vault made in between must never look empty.
        var body = bytes == nil ? VaultBody(accounts:[],sync:nil) : try DeviceVault.read(file,envelope:env,key:derived)
        var current = bytes
        self.url = file
        self.envelope = env
        self.key = derived
        self.shares = testDirectory == nil
        let today = DeviceVault.time(beside:file)
        // Bring in changes from other Macs. Any problem leaves the accounts as they were. The 30 days end all the same.
        if testDirectory == nil, body.sync != nil, Cloud.copyGone() {
            // The iCloud copy was deleted elsewhere. Every account and the Trash stay, nothing is written there,
            // and iCloud is turned off here, so that the person decides whether a new iCloud copy begins.
            if let saved = try? DeviceVault.write(Sync.alone(body),over:body,to:file,envelope:env,key:derived,expecting:bytes) {
                (current,body) = saved
                Cloud.note(enabled:false)
                Cloud.note(gone:true)
            }
        } else if testDirectory == nil, let state = body.sync, let stop = Cloud.held(state) {
            // Started over elsewhere, or not ready to tell: nothing is read or sent until that is solved.
            Cloud.note(problem:stop)
            if stop == CloudText.startedOver { Cloud.note(asks:"over") }
            // The 30 days end all the same, in the files of this Mac only. Nothing is sent.
            let tidy = Sync.tidied(body,now:today.now)
            if tidy != body, let saved = try? DeviceVault.write(tidy,over:body,to:file,envelope:env,key:derived,expecting:current) { (current,body) = saved }
        } else if testDirectory == nil, var state = body.sync {
            // The Recovery Key was changed on another device. From iCloud Keychain it is taken at once, and this visit
            // seals this Mac's files again with it. Without it the person is asked, and this Mac goes on with the old one.
            // Also when this Mac changed it at the same time as another device, whose note came first (Cloud.lost).
            let lost = Cloud.next(state) == nil ? Cloud.lost(state) : nil
            if let next = Cloud.next(state) ?? lost {
                if let found = CloudKey.find(salt:next), let key = try? Backup.derive(found.password,salt:found.salt).withUnsafeBytes({ Data($0) }) {
                    var taken = body
                    taken.sync = state.taking(password:found.password,salt:found.salt,key:key,changedHere:false)
                    if let saved = try? DeviceVault.write(taken,over:body,to:file,envelope:env,key:derived,expecting:bytes) {
                        (current,body) = saved
                        state = body.sync!
                        Cloud.note(asks:lost == nil ? nil : "both")
                    }
                } else { Cloud.note(asks:"changed") }
            } else if ["changed","over"].contains(Cloud.asks) { Cloud.note(asks:nil) }       // "over": a Start Over that was put back
            let merged = (try? Sync.merge(body,with:Cloud.others(state),now:today.now,opened:today.opened)) ?? Sync.tidied(body,now:today.now)
            if merged != body, let saved = try? DeviceVault.write(merged,over:body,to:file,envelope:env,key:derived,expecting:current,keepPrevious:true) {
                Self.moved += Sync.moved(body,saved.body,now:today.now)
                (current,body) = saved
                Cloud.push(body)
            // The last change never arrived, or the app ended before it was sent. Comparing needs no
            // note that could get lost too.
            } else if Cloud.problem != nil || !Cloud.holds(body) { Cloud.push(body) }
            // The keys before this one go once no file in iCloud is locked with them.
            if let now = body.sync, now.earlier != nil, Cloud.settled(now),
               let saved = try? DeviceVault.write(VaultBody(accounts:body.accounts,sync:now.settled,trash:body.trash,sharing:body.sharing),over:body,to:file,envelope:env,key:derived,expecting:current) {
                (current,body) = saved
            }
        } else if bytes != nil {
            // Without iCloud only the 30 days can change something.
            let tidy = Sync.tidied(body,now:today.now)
            if tidy != body, let saved = try? DeviceVault.write(tidy,over:body,to:file,envelope:env,key:derived,expecting:bytes) { (current,body) = saved }
        }
        if testDirectory == nil, let state = body.sync { CloudKey.share(state) }
        if testDirectory == nil && Cloud.enabled != (body.sync != nil) { Cloud.note(enabled:body.sync != nil) }
        self.original = current
        self.body = body
    }
    // A new Access PIN for this vault, kept in this Mac's Keychain. Only from a visit Touch ID has just opened.
    func keepPin(_ pin: String,in pins: PinGuard) throws { try pins.set(pin,key:key,header:envelope.header) }
    // The same visit after a change. No second Touch ID.
    private init(_ last: Session,_ body: VaultBody,_ bytes: Data) {
        (url,original,envelope,key,self.body,shares) = (last.url,bytes,last.envelope,last.key,body,last.shares)
    }

    // What is missing from `entries` goes to the trash.
    func save(_ entries: [Account]) throws { _ = try saving(entries) }
    // For a visit that saves more than once, such as the vault window.
    func saving(_ entries: [Account]) throws -> Session { try saved(Sync.change(body,to:entries,now:time.now)) }
    // Both are saved at once. The next change goes through the returned session.
    func putBack(_ id: UUID) throws -> Session { try saved(Sync.putBack(id,in:body,now:time.now)) }
    func erase(_ ids: Set<UUID>) throws -> Session { try saved(Sync.erase(ids,in:body)) }
    private func saved(_ next: VaultBody) throws -> Session {
        let saved = try DeviceVault.write(next,over:body,to:url,envelope:envelope,key:key,expecting:original)
        if shares { Cloud.push(saved.body) }
        return Session(self,saved.body,saved.bytes)
    }
    // Sharing (Sharing.swift): People, this Mac's name on its card and its sharing keys, read and changed on this
    // visit's own unlock. `now` is the real clock, which decides about a share's deadline. Saved only when it changed.
    var sharing: SharingBook { body.sharing }
    func shared<T>(_ work: (_ body: VaultBody,_ now: Int,_ me: ShareDevice) throws -> (T,VaultBody)) throws -> (T,Session) {
        guard shares, let me = ShareDevice.live else { throw Problem(MacPeopleWords.unavailable) }
        let (answer,next) = try work(body,Int(Date().timeIntervalSince1970),me)
        return (answer,next == body ? self : try saved(next))
    }
    // The Devices page: this Mac's name, kept in the vault and sent in its own file in iCloud.
    func renamed(_ typed: String) throws -> Session {
        guard let name = DeviceName.tidy(typed) else { throw Problem(DeviceName.problem) }
        guard let state = body.sync else { throw Problem("iCloud is off on this Mac.") }
        guard state.name ?? DeviceName.standard != name else { return self }
        var next = body
        next.sync?.name = name
        return try saved(next)
    }
    func startSync(_ state: SyncState) throws {
        let mine = Sync.record(accounts,over:[],in:state), now = time.now
        let next = try Sync.merge(VaultBody(accounts:accounts,sync:mine,trash:body.trash,sharing:body.sharing),with:Cloud.others(mine),now:now,joining:true)
        let saved = try DeviceVault.write(next,over:body,to:url,envelope:envelope,key:key,expecting:original,keepPrevious:true).body
        Self.moved += Sync.moved(body,saved,now:now)
        Cloud.note(enabled:true)
        CloudKey.share(mine)
        Cloud.push(saved)
    }
    // This Mac's file says, as its last word, that iCloud is off here, so that another device may delete the
    // iCloud copy. Without that word, for example offline, this Mac still counts there.
    func stopSync() throws {
        if shares, let state = body.sync, Cloud.held(state) == nil { Cloud.push(body,leaving:true) }
        try DeviceVault.write(Sync.alone(body),over:body,to:url,envelope:envelope,key:key,expecting:original)
        Cloud.note(enabled:false)
    }

    // Change Recovery Key. The vault takes the new key first and keeps the old one, so every file in iCloud stays
    // readable here at any moment. Then the note for the other devices, this Mac's daily copies and its own
    // file, each sealed again. The old key goes once no file in iCloud is locked with it. Returns the new key.
    func changeKey() throws -> (session: Session,password: String) {
        guard let state = body.sync else { throw Problem("iCloud is off on this Mac.") }
        if shares, let stop = Cloud.held(state) { throw Problem(stop) }
        let password = Sync.newPassword(), salt = Sync.newSalt()
        let key = try Backup.derive(password,salt:salt).withUnsafeBytes { Data($0) }
        var next = body
        next.sync = state.taking(password:password,salt:salt,key:key,changedHere:true)
        var saved = try DeviceVault.write(next,over:body,to:url,envelope:envelope,key:self.key,expecting:original)
        if shares {
            CloudKey.shareChanged(saved.body.sync!)
            Cloud.note(asks:nil)
            Cloud.push(saved.body)
            saved = (try? settle(saved)) ?? saved      // the key has switched: it is shown whatever this says. The next opening settles
        }
        return (Session(self,saved.body,saved.bytes),password)
    }
    // The new Recovery Key, entered after Change Recovery Key or Start Over on another device. It must open a file
    // that this Mac's keys do not, and none that a Start Over set aside. The accounts here stay, and come together
    // with the others as at any connection.
    func takeKey(_ password: String) throws {
        guard let state = body.sync else { throw Problem("iCloud is off on this Mac.") }
        let typed = password.trimmed, over = Cloud.held(state) == CloudText.startedOver
        let match = try Cloud.unlock(typed)
        guard !state.knows(match.salt) else { throw Problem(CloudText.notNew) }
        var mine = body
        mine.sync = state.taking(password:typed,salt:match.salt,key:match.key,changedHere:false)
        let now = time.now
        let next = try Sync.merge(mine,with:Cloud.others(mine.sync!),now:now,joining:over)
        let saved = try DeviceVault.write(next,over:body,to:url,envelope:envelope,key:key,expecting:original,keepPrevious:true)
        Self.moved += Sync.moved(body,saved.body,now:now)
        Cloud.note(asks:nil)
        CloudKey.shareChanged(saved.body.sync!)
        Cloud.push(saved.body)
        _ = try? settle(saved)                      // the key has switched already. The next opening settles
    }
    private func settle(_ saved: (bytes: Data,body: VaultBody)) throws -> (bytes: Data,body: VaultBody) {
        guard let state = saved.body.sync, state.earlier != nil, Cloud.settled(state) else { return saved }
        return try DeviceVault.write(VaultBody(accounts:saved.body.accounts,sync:state.settled,trash:saved.body.trash,sharing:saved.body.sharing),over:saved.body,to:url,envelope:envelope,key:key,expecting:saved.bytes)
    }

    // Delete the iCloud Copy, see "Deleting the iCloud copy" in Design/SYNC.md. This visit read iCloud just now.
    func eraseCheck() -> EraseCheck {
        guard let state = body.sync else { return EraseCheck(problem:"iCloud is off on this Mac.") }
        guard Cloud.prepare() else { return EraseCheck(problem:CloudText.downloading) }
        return Cloud.eraseCheck(state)
    }
    // Checks once more, leaves iCloud as Turn Off does, and only then erases. A refusal changes nothing. From
    // then on this vault is never touched, and an end at any moment leaves iCloud partly erased with the
    // Recovery Key still in iCloud Keychain. Settings then offers Delete the Rest, also after a restart.
    func eraseCloud() throws -> Erased {
        let check = eraseCheck()
        guard check.mayErase else { throw Problem(check.problem ?? CloudText.stillUsed) }
        guard body.sync != nil else { throw Problem("iCloud is off on this Mac.") }
        try DeviceVault.write(Sync.alone(body),over:body,to:url,envelope:envelope,key:key,expecting:original)
        Cloud.note(enabled:false)
        Cloud.note(erasing:true)
        return Cloud.eraseAll(forget:CloudKey.forgetAll)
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
    _ = try terminalPicker(reopened.accounts) { code,_ in try Paste.put(code,.nearbyDevices) }
}
