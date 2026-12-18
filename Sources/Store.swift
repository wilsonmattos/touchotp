import Foundation
import CryptoKit
import LocalAuthentication
import Security
import Darwin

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
        let (bytes,env,derived) = try DeviceVault.open(file,create:create,context:ctx)
        // Go by what was read, not by the check above: a vault made in between must never look empty.
        var body = bytes == nil ? VaultBody(accounts:[],sync:nil) : try DeviceVault.read(file,envelope:env,key:derived)
        var current = bytes
        self.url = file
        self.envelope = env
        self.key = derived
        self.shares = testDirectory == nil
        let today = DeviceVault.time(beside:file)
        // Bring in changes from other Macs. Any problem leaves the accounts as they were. The 30 days end all the same.
        if testDirectory == nil, let state = body.sync {
            let merged = (try? Sync.merge(body,with:Cloud.others(state),now:today.now,opened:today.opened)) ?? Sync.tidied(body,now:today.now)
            if merged != body, let saved = try? DeviceVault.write(merged,over:body,to:file,envelope:env,key:derived,expecting:bytes,keepPrevious:true) {
                Self.moved += Sync.moved(body,saved.body,now:today.now)
                (current,body) = saved
                Cloud.push(body)
            // The last change never arrived, or the app ended before it was sent. Comparing needs no
            // note that could get lost too.
            } else if Cloud.problem != nil || !Cloud.holds(body) { Cloud.push(body) }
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
    func startSync(_ state: SyncState) throws {
        let mine = Sync.record(accounts,over:[],in:state), now = time.now
        let next = try Sync.merge(VaultBody(accounts:accounts,sync:mine,trash:body.trash),with:Cloud.others(mine),now:now,joining:true)
        let saved = try DeviceVault.write(next,over:body,to:url,envelope:envelope,key:key,expecting:original,keepPrevious:true).body
        Self.moved += Sync.moved(body,saved,now:now)
        Cloud.note(enabled:true)
        CloudKey.share(mine)
        Cloud.push(saved)
    }
    func stopSync() throws {
        try DeviceVault.write(Sync.alone(body),over:body,to:url,envelope:envelope,key:key,expecting:original)
        Cloud.note(enabled:false)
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
