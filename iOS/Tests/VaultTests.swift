import CryptoKit
import Foundation
import LocalAuthentication

// A vault in a scratch folder with a random key in place of the Secure Enclave.
// Nothing here asks for Face ID: DeviceCheck gets its answers from the test.
private final class Phone: @unchecked Sendable {
    let folder: URL, cloud: FakeCloud, key = SymmetricKey(size:.bits256)
    private let lock = NSLock()
    private var questions = 0, onMain = false
    var refusal: Error?             // what the person or the phone answers
    var keyProblem: Error?          // what the key does after a yes
    init(_ cloud: FakeCloud = FakeCloud()) throws {
        folder = try scratchFolder().appendingPathComponent("TouchOTP",isDirectory:true)
        self.cloud = cloud
    }
    var file: URL { folder.appendingPathComponent("vault.v1") }
    var asked: Int { lock.withLock { questions } }
    var usedMain: Bool { lock.withLock { onMain } }
    private(set) lazy var service = DeviceVaultService(cloud:cloud,folder:folder,check:DeviceCheck(name:{ "Face ID" },face:{ [unowned self] _ in
        self.lock.withLock { self.questions += 1 }
        if let no = self.refusal { throw no }
        return { file in
            self.lock.withLock { self.onMain = self.onMain || Thread.isMainThread }
            if let problem = self.keyProblem { throw problem }
            guard FileManager.default.fileExists(atPath:file.path) else { return (nil,Phone.blank,self.key) }
            let raw = try readLimited(file)
            return (raw,try JSONDecoder().decode(DeviceFile.self,from:raw),self.key)
        }
    },passcode:{ [unowned self] _ in if let no = self.refusal { throw no } }))
    static let blank = DeviceFile(version:1,wrapped:Data("not a real key".utf8),peer:Data(repeating:4,count:65),box:Data())

    // A visit that takes its answers about our own iCloud file from the fake too.
    func visit(_ clock: @escaping @Sendable () -> Int = { Trash.now }) async throws -> PhoneVault {
        let (file,cloud,key) = (file,cloud,key)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        return try await Task.detached {
            let raw = FileManager.default.fileExists(atPath:file.path) ? try readLimited(file) : nil
            let envelope = try raw.map { try JSONDecoder().decode(DeviceFile.self,from:$0) } ?? Phone.blank
            return try PhoneVault(file:file,envelope:envelope,key:key,disk:raw,cloud:cloud,clock:clock,iCloudHas:{ cloud.hasFile && cloud.got?.shared == $0.shared })
        }.value
    }
    // The same vault with another iCloud, such as the real code on a scratch folder.
    func real(_ cloud: any CloudService,share: ShareDevice? = ShareDevice.live) -> DeviceVaultService {
        let key = key
        return DeviceVaultService(cloud:cloud,folder:folder,check:DeviceCheck(name:{ "Face ID" },face:{ _ in { file in
            guard FileManager.default.fileExists(atPath:file.path) else { return (nil,Phone.blank,key) }
            let raw = try readLimited(file)
            return (raw,try JSONDecoder().decode(DeviceFile.self,from:raw),key)
        } },passcode:{ _ in }),share:share)
    }
    // What is really in the file, read without PhoneVault.
    func saved() throws -> VaultBody {
        let envelope = try JSONDecoder().decode(DeviceFile.self,from:Data(contentsOf:file))
        return try DeviceVault.read(file,envelope:envelope,key:key)
    }
    func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath:folder.appendingPathComponent(name).path) }
    func names() throws -> [String] { try saved().accounts.map(\.site).sorted() }
}

// Remembers what it was told. A gate holds an answer back until the test opens it.
private final class FakeCloud: CloudService, @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [SharedBody] = [], now = CloudStatus(), log: [String] = [], latest: VaultBody?
    private var file = true, holding: Set<String> = [], held: [String:[CheckedContinuation<Void,Never>]] = [:]
    var onSend: (@Sendable ([Account]) -> Void)?
    private var dead = false        // the app ends before iCloud gets anything
    var loses: Bool { get { lock.withLock { dead } } set { lock.withLock { dead = newValue } } }
    var hasFile: Bool { get { lock.withLock { file } } set { lock.withLock { file = newValue } } }
    var others: [SharedBody] { get { lock.withLock { bodies } } set { lock.withLock { bodies = newValue } } }
    var state: CloudStatus { get { lock.withLock { now } } set { lock.withLock { now = newValue } } }
    var events: [String] { lock.withLock { log } }
    var got: VaultBody? { lock.withLock { latest } }
    var sent: [Account] { got?.accounts ?? [] }
    func hold(_ what: String) { lock.withLock { _ = holding.insert(what) } }
    func release(_ what: String) {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void,Never>] in holding.remove(what); return held.removeValue(forKey:what) ?? [] }
        waiting.forEach { $0.resume() }
    }
    private func pass(_ what: String) async {
        await withCheckedContinuation { next in
            let wait = lock.withLock { () -> Bool in
                log.append(what)
                if holding.contains(what) { held[what,default:[]].append(next); return true }
                return false
            }
            if !wait { next.resume() }
        }
    }
    // Until the vault has asked for this many times.
    func reached(_ what: String,times: Int = 1) async throws {
        for _ in 0..<500 {
            if events.filter({ $0 == what }).count >= times { return }
            try await Task.sleep(for:.milliseconds(10))
        }
        throw Failed(message:"never got to \(what)")
    }
    func status() async -> CloudStatus { state }
    func search() -> AsyncStream<CloudFinding> { AsyncStream { $0.finish() } }
    func join(password: String?) async throws -> SyncState { throw Problem("not used") }
    func startNew(noOtherDevice: Bool) async throws -> SyncState { throw Problem("not used") }
    func others(_ state: SyncState) async -> [SharedBody] { await pass("others"); return others }
    func send(_ body: VaultBody) async {
        onSend?(body.accounts)
        await pass("send")
        lock.withLock { if !dead { latest = body; file = true } }
    }
    func connected(_ state: SyncState) async { await pass("connected"); lock.withLock { now.on = true } }
    func disconnected() async { await pass("disconnected"); lock.withLock { now = CloudStatus() } }
}

// A Mac with the same Recovery Key, as far as the phone can see it.
private struct Mac {
    var body: VaultBody
    var accounts: [Account] { body.accounts }
    var state: SyncState { body.sync! }
    var shared: SharedBody { body.shared! }
    init(_ password: SyncState,_ accounts: [Account]) {
        body = VaultBody(accounts:[],sync:SyncState(password:password.password,salt:password.salt,key:password.key))
        change(accounts)
    }
    mutating func change(_ next: [Account],now: Int = Trash.now) { body = Sync.change(body,to:next,now:now) }
    mutating func take(_ others: [SharedBody],now: Int = Trash.now) throws { body = try Sync.merge(body,with:others,now:now) }
    mutating func take(_ phone: VaultBody) throws { try take([phone.shared!]) }
}
// The key is already here, so most tests do not spend a second deriving it.
private func newState() -> SyncState { SyncState(password:Sync.newPassword(),salt:Sync.newSalt(),key:Sync.newSalt()) }
private func sites(_ accounts: [Account]) -> [String] { accounts.map(\.site).sorted() }
private func message(_ body: () async throws -> Void) async -> String? {
    do { try await body(); return nil } catch { return error.localizedDescription }
}
private func problem(_ body: () async throws -> Void) async -> LockProblem? {
    do { try await body(); return nil } catch { return error as? LockProblem }
}
@MainActor private func openOnMain(_ phone: Phone) throws {
    guard Thread.isMainThread else { return }       // then the test fails, because nothing was refused
    _ = try PhoneVault(file:phone.file,envelope:Phone.blank,key:phone.key,disk:nil,cloud:phone.cloud)
}
private let changedElsewhere = "This account changed on another device. Nothing was saved. Open it again."

enum VaultTests { @MainActor static func run() async {
    let a = demoAccount("Alder"), b = demoAccount("Birch"), c = demoAccount("Cedar"), d = demoAccount("Dogwood")

    // Opening
    await test("T-19 vault work refuses the main thread") {
        let phone = try Phone()
        try FileManager.default.createDirectory(at:phone.folder,withIntermediateDirectories:true)
        try await refuses("a vault was opened on the main thread") { try openOnMain(phone) }
        let vault = try await phone.service.open("test")
        _ = try await vault.add(a)
        _ = try await phone.service.open("test")
        try expect(!phone.usedMain,"the file was opened on the main thread")
        try expect(try phone.names() == ["Alder"],"the same work failed away from the main thread")
    }
    await test("T-19 one question opens the vault, and one more confirms") {
        let phone = try Phone()
        _ = try await phone.service.open("test")
        try expect(phone.asked == 1,"asked \(phone.asked) times")
        try await phone.service.confirm("test")
        try expect(phone.asked == 2,"confirm asked \(phone.asked-1) times")
    }
    await test("T-35 each Face ID problem has its own message") {
        let all: [LockProblem] = [.failed,.lockedOut,.notEnrolled,.turnedOff,.noPasscode,.unopenable,.notNow,.faceUnread,.newFace,.newFaceWaits(58)]
        let words = all.compactMap { $0.words("Face ID") }
        try expect(words.count == all.count,"one has no words")
        try expect(Set(words.map(\.title)).count == all.count-2 && Set(words.map(\.text)).count == all.count,"two say the same")
        try expect(LockProblem.canceled.words("Face ID") == nil,"a cancel is not a problem")
        for problem in all {
            let touch = problem.words("Touch ID")!
            try expect(!(touch.title+touch.text).contains("Face ID"),"\(problem) says Face ID on a Touch ID phone")
        }
        try expect(LockProblem.turnedOff.step == .settings && LockProblem.lockedOut.step == .passcode && LockProblem.canceled.step == .unlock,"a button does the wrong thing")
        try expect(LockProblem.turnedOff.wayOut == .settings && LockProblem.lockedOut.wayOut == .passcode && LockProblem.failed.wayOut == nil,"a page offers the wrong way out")
        // The big button is where Unlock was a moment ago. It must never cost anybody the accounts.
        for problem in all+[.canceled] {
            try expect(problem.step != .startAgain,"\(problem) starts again with the big button")
            try expect(problem.mayStartAgain == [.unopenable,.newFace].contains(problem),"\(problem): Start Again is missing, or offered for nothing")
        }
    }
    await test("T-35 what iOS answers becomes the right problem") {
        func la(_ code: LAError.Code) -> Error { NSError(domain:LAError.errorDomain,code:code.rawValue) }
        let pairs: [(LAError.Code,LockProblem)] = [(.userCancel,.canceled),(.appCancel,.canceled),(.systemCancel,.canceled),(.authenticationFailed,.failed),
            (.biometryLockout,.lockedOut),(.biometryNotEnrolled,.notEnrolled),(.biometryNotAvailable,.turnedOff),(.passcodeNotSet,.noPasscode)]
        for (code,expected) in pairs {
            let phone = try Phone()
            phone.refusal = la(code)
            let got = [await problem { _ = try await phone.service.open("test") },await problem { try await phone.service.confirm("test") },
                       await problem { try await phone.service.clearLockout() }]
            try expect(got.allSatisfy { $0 == expected },"\(expected) became \(got)")
            try expect(!phone.service.exists,"a refusal left a vault")
        }
        let wrapped = NSError(domain:"CryptoKit",code:1,userInfo:[NSUnderlyingErrorKey:la(.biometryLockout)])
        try expect(LockProblem(wrapped) == .lockedOut,"a wrapped answer was lost")
        try expect(LockProblem(Problem("other")) == nil,"something else became a Face ID problem")
    }

    // A vault that does not open
    await test("T-39 starting again renames the old vault") {
        let phone = try Phone()
        let vault = try await phone.service.open("test")
        _ = try await vault.add(a)
        let before = try Data(contentsOf:phone.file)
        try before.write(to:phone.folder.appendingPathComponent("vault.previous"))
        phone.keyProblem = NSError(domain:"CryptoTokenKit",code:-3)
        try expect(await problem { _ = try await phone.service.open("test") } == .unopenable,"the vault was not called unopenable")
        try expect(try Data(contentsOf:phone.file) == before,"the failed try changed the file")
        try await phone.service.setAside()
        try expect(!phone.service.exists,"the old vault is still in place")
        // Twice within one second must not lose the first one.
        phone.keyProblem = nil
        _ = try await phone.service.open("test").add(b)
        let second = try Data(contentsOf:phone.file)
        try await phone.service.setAside()
        let kept = try FileManager.default.contentsOfDirectory(at:phone.folder,includingPropertiesForKeys:nil)
            .filter { $0.lastPathComponent.hasPrefix("vault.old-") }.map { try Data(contentsOf:$0) }
        try expect(kept.filter { $0 == before }.count == 2 && kept.filter { $0 == second }.count == 1,"an old vault is gone")
        try await phone.service.setAside()      // nothing there: nothing to do
    }
    await test("T-39 only a vault that cannot be opened offers to start again") {
        let phone = try Phone()
        _ = try await phone.service.open("test").add(a)
        phone.keyProblem = NSError(domain:LAError.errorDomain,code:LAError.Code.systemCancel.rawValue)
        try expect(await problem { _ = try await phone.service.open("test") } == .canceled,"a cancel became something else")
        phone.keyProblem = NSError(domain:NSOSStatusErrorDomain,code:Int(errSecInteractionNotAllowed))
        try expect(await problem { _ = try await phone.service.open("test") } == .canceled,"a locked phone became something else")
        phone.keyProblem = nil
        try FileManager.default.setAttributes([.posixPermissions:0],ofItemAtPath:phone.file.path)
        let said = await message { _ = try await phone.service.open("test") }
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:phone.file.path)
        try expect(said?.contains("could not be read just now") == true,"said \(said ?? "nothing")")
        try expect(sites(await (try phone.service.open("test")).accounts()) == ["Alder"],"the vault no longer opens")
    }
    await test("T-39 an odd answer from the key is not called a foreign vault") {
        let phone = try Phone()
        _ = try await phone.service.open("test").add(a)
        let before = try Data(contentsOf:phone.file)
        func error(_ domain: String,_ code: Int) -> Error { NSError(domain:domain,code:code) }
        let passing = [-1,-2,-5,-7,-9].map { error("CryptoTokenKit",$0) }+[errSecAuthFailed,errSecNotAvailable].map { error(NSOSStatusErrorDomain,Int($0)) }
        let lasting = [-3,-6,-8,-10].map { error("CryptoTokenKit",$0) }+[error(NSOSStatusErrorDomain,Int(errSecItemNotFound)),CryptoKitError.authenticationFailure,
            NSError(domain:"Other",code:1,userInfo:[NSUnderlyingErrorKey:error("CryptoTokenKit",-3)])]
        for (errors,expected) in [(passing,LockProblem.notNow),(lasting,.unopenable)] {
            for each in errors {
                phone.keyProblem = each
                let got = await problem { _ = try await phone.service.open("test") }
                try expect(got == expected,"\(each) became \(String(describing:got))")
            }
        }
        phone.keyProblem = nil
        try expect(try Data(contentsOf:phone.file) == before,"a failed try changed the file")
        try expect(sites(await (try phone.service.open("test")).accounts()) == ["Alder"],"the next try does not open it")
        // A damaged file opens with no key at all.
        var envelope = try JSONDecoder().decode(DeviceFile.self,from:before)
        envelope.box[envelope.box.count-1] ^= 1
        for damaged in [try JSONEncoder().encode(envelope),Data("not a vault".utf8)] {
            try damaged.write(to:phone.file)
            try expect(await problem { _ = try await phone.service.open("test") } == .unopenable,"a damaged vault offers no way on")
        }
    }
    await test("T-40 the key asks for Face ID and takes no passcode instead") {
        let code = try String(contentsOfFile:(ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? "")+"/Sources/DeviceVault.swift",encoding:.utf8)
        let parts = code.components(separatedBy:"SecAccessControlCreateWithFlags(")
        // Three rules since 2.7, as iOS/check.sh pin checks them: the vault key (a face or a finger), the Access PIN key (only
        // the PIN, only while a passcode is set) and the two sharing keys (this device, while unlocked, nothing else).
        try expect(parts.count == 4,"made in \(parts.count-1) places")
        let calls = Set(parts.dropFirst().map { String($0.prefix(while:{ $0 != "{" }).filter { !$0.isWhitespace }) })
        let wanted: Set<String> = ["nil,kSecAttrAccessibleWhenUnlockedThisDeviceOnly,[.privateKeyUsage,.biometryAny],&error)else",
                                   "nil,kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,[.privateKeyUsage,.applicationPassword],&error)else",
                                   "nil,kSecAttrAccessibleWhenUnlockedThisDeviceOnly,[.privateKeyUsage],&error)else"]
        try expect(calls == wanted,"the rules are \(calls.sorted())")
        let plain = code.split(separator:"\n").map { $0.components(separatedBy:"//")[0] }.joined(separator:"\n")      // comments do not count
        try expect(!plain.contains(".devicePasscode") && !plain.contains(".userPresence"),"a rule the device passcode could satisfy")
    }
    await test("T-499 Export covers the File Password while the screen is recorded or mirrored, at a lock and when the app leaves") {
        let view = try String(contentsOfFile:(ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? "")+"/iOS/App/Vault/ExportBackupView.swift",encoding:.utf8)
        try expect(view.contains(".secretScreen") && view.contains("isSceneCaptured"),"Export does not hide the File Password on capture, lock or leaving")
        try expect(view.contains("if revealed {") && !view.contains("if shown {"),"a File Password field shows in the clear without checking for capture")
    }
    await test("T-41 the vault folder is left out of backups") {
        // A fresh URL each time: an old one remembers its first answer.
        func excluded(_ phone: Phone) throws -> Bool? { try URL(fileURLWithPath:phone.folder.path).resourceValues(forKeys:[.isExcludedFromBackupKey]).isExcludedFromBackup }
        let new = try Phone(), existing = try Phone()
        _ = try await new.service.open("test").add(a)
        try expect(try excluded(new) == true,"a new folder is in the backup")
        try FileManager.default.createDirectory(at:existing.folder,withIntermediateDirectories:true)
        try expect(try excluded(existing) == false,"folders start out of the backup, so this proves nothing")
        _ = try await existing.service.open("test").add(a)
        try expect(try excluded(existing) == true,"an existing folder is in the backup")
    }

    // Saving
    await test("T-42 two changes in one visit are both kept") {
        let phone = try Phone()
        let vault = try await phone.service.open("test")
        _ = try await vault.add(a)
        let list = try await vault.add(b)
        try expect(sites(list) == ["Alder","Birch"],"the list shows \(sites(list))")
        let again = try await phone.service.open("test").accounts()
        try expect(again == list,"reopened with \(sites(again))")
    }
    await test("T-43 a vault that changed underneath is not overwritten") {
        let phone = try Phone()
        let first = try await phone.visit(), second = try await phone.visit()
        _ = try await first.add(a)
        try await refuses("the other change was overwritten") { _ = try await second.add(b) }
        try expect(try phone.names() == ["Alder"],"the file holds \(try phone.names())")
        try expect(await second.accounts().isEmpty,"the refused account is on the list")
        _ = try await first.add(c)
        try expect(try phone.names() == ["Alder","Cedar"],"the first visit can no longer save")
    }
    // A share or a card that opens the app is read while Face ID runs; the page comes the moment the unlock is done.
    await test("T-551 a share that opens the app appears the moment the unlock is done, never after iCloud answers, and not before") {
        let phone = try Phone(), state = newState()
        Cloud.scratch = try scratchFolder()
        let first = try await phone.service.open("test")
        _ = try await first.add(a)
        _ = try await first.connect(state)
        await first.finishSending()
        phone.cloud.others = [Mac(state,[b]).shared]
        // A share from Jamie for this phone, made now.
        let card = DemoSharing.card("Jamie Rivera",DemoSharing.jamie)
        let file = try ShareFile.seal(Demo.account("Maple Library","alex@example.com"),to:[DemoSharing.keys("demo-this-iphone")],from:card.name,card:card,
                                      made:Int(Date().timeIntervalSince1970),me:DemoSharing.device("demo-jamie-iphone"))
        let model = AppModel(Services(vault:phone.real(phone.cloud,share:DemoSharing.this),cloud:phone.cloud))
        phone.cloud.hold("others")                  // iCloud takes its time, as it does on a phone
        model.inbox = [file]                        // read while Face ID ran
        await model.start()
        try await Task.sleep(for:.milliseconds(300))
        try expect(!model.isOpen && model.sheet == nil && model.people.received == nil,"something of the share showed before the unlock")
        model.moved(to:.active)
        for _ in 0..<1000 where !model.isOpen { try await Task.sleep(for:.milliseconds(1)) }
        try expect(model.isOpen,"it never unlocked")
        let unlocked = Date()
        // From the unlock on, either the plain screen or the page is in front: the codes never sit there waiting.
        var sawReading = false
        for _ in 0..<2500 where model.sheet != .received {
            if model.sheet == nil && !model.opensFile { throw Failed(message:"the codes showed between the unlock and the share page") }
            sawReading = sawReading || model.opensFile
            try await Task.sleep(for:.milliseconds(1))
        }
        let took = Date().timeIntervalSince(unlocked)
        try expect(!model.opensFile,"the plain screen stayed in front of the page")
        print("NOTE T-551 unlock to share page: \(Int(took*1000)) ms")
        try expect(model.sheet == .received && model.people.received?.account.site == "Maple Library","no share page: \(String(describing:model.sheet))")
        // Still held, so asking late proves the same: the page was up without its answer.
        for _ in 0..<1000 where phone.cloud.events.filter({ $0 == "others" }).count < 2 { try await Task.sleep(for:.milliseconds(5)) }
        try expect(phone.cloud.events.filter { $0 == "others" }.count >= 2,"iCloud was not even asked, so the test proves nothing")
        try expect(took < 0.5,"the share page took \(Int(took*1000)) ms after the unlock")
        phone.cloud.release("others")
        // A file that is still being read when the unlock is done: the plain screen, then the page when the bytes are in.
        let late = AppModel(Services(vault:phone.real(phone.cloud,share:DemoSharing.this),cloud:phone.cloud))
        late.reading = 1
        await late.start(); try await Task.sleep(for:.milliseconds(100))
        try expect(!late.opensFile && !late.isOpen,"the plain screen showed before the unlock")
        late.moved(to:.active)
        for _ in 0..<1000 where !late.isOpen { try await Task.sleep(for:.milliseconds(2)) }
        try expect(late.isOpen && late.opensFile && late.sheet == nil,"no plain screen while the file is still being read")
        late.reading = 0; late.inbox = [file]
        await late.takeIncoming()
        try expect(late.sheet == .received && !late.opensFile,"the page did not follow the plain screen")
        _ = sawReading
        // The scene is still inactive after the yes (a Dynamic Island iPhone for a while): the cover hides everything, the page is
        // made behind it at once and is the first thing there when the cover clears, never the codes.
        let cov = AppModel(Services(vault:phone.real(phone.cloud,share:DemoSharing.this),cloud:phone.cloud))
        cov.inbox = [file]
        await cov.start()
        cov.moved(to:.active); cov.moved(to:.inactive)
        for _ in 0..<1000 where !cov.isOpen { try await Task.sleep(for:.milliseconds(2)) }
        try expect(cov.isOpen && cov.covered,"not unlocked under the cover")
        for _ in 0..<2500 where cov.sheet != .received {
            if cov.sheet == nil && !cov.opensFile { throw Failed(message:"the codes were in front under the cover") }
            try await Task.sleep(for:.milliseconds(1))
        }
        try expect(cov.sheet == .received && cov.covered,"the page waited for the cover: \(String(describing:cov.sheet))")
        cov.moved(to:.active)
        try await Task.sleep(for:.milliseconds(100))
        try expect(!cov.covered && cov.sheet == .received && !cov.opensFile,"the cover clearing changed the page")
        cov.takeWaitingFile()           // nothing waits and a page is up: no effect
        try await Task.sleep(for:.milliseconds(50))
        try expect(cov.sheet == .received && cov.notice == nil,"takeWaitingFile disturbed a page")
        // A file that waited under the cover (taken by nobody yet) is taken when the cover clears.
        let held = AppModel(Services(vault:phone.real(phone.cloud,share:DemoSharing.this),cloud:phone.cloud))
        await held.start()
        held.moved(to:.active)
        for _ in 0..<1000 where !held.isOpen { try await Task.sleep(for:.milliseconds(2)) }
        held.moved(to:.inactive)
        held.inbox = [file]
        held.settleOpening()
        try expect(held.opensFile && held.sheet == nil,"no reading screen for the file that waits under the cover")
        held.moved(to:.active)
        for _ in 0..<1000 where held.sheet != .received { try await Task.sleep(for:.milliseconds(2)) }
        try expect(held.sheet == .received && !held.opensFile,"the waiting file was not taken when the cover cleared")
        @MainActor func opened(_ share: ShareDevice?) async throws -> AppModel {
            let m = AppModel(Services(vault:phone.real(phone.cloud,share:share),cloud:phone.cloud))
            await m.start(); m.moved(to:.active)
            for _ in 0..<1000 where !m.isOpen { try await Task.sleep(for:.milliseconds(2)) }
            try expect(m.isOpen,"it never unlocked")
            return m
        }
        // No sharing keys (a build from source): the reading screen never shows, and the file ends in a plain notice.
        let bare = AppModel(Services(vault:phone.real(phone.cloud,share:nil),cloud:phone.cloud))
        bare.inbox = [file]
        await bare.start(); bare.moved(to:.active)
        var bareSaw = false
        for _ in 0..<1500 where bare.notice == nil { bareSaw = bareSaw || bare.opensFile; try await Task.sleep(for:.milliseconds(2)) }
        try expect(!bareSaw && bare.notice != nil && bare.inbox.isEmpty && !bare.opensFile && bare.sheet == nil,"without sharing keys: saw \(bareSaw), notice \(String(describing:bare.notice?.title)), \(bare.inbox.count) waiting")
        // A form with typed work stays in front while the file waits, and the file opens when the form is done.
        let form = try await opened(DemoSharing.this)
        form.sheet = .add(link:nil); form.holdsWork = true
        form.inbox = [file]
        await form.takeIncoming()
        try expect(form.sheet == .add(link:nil) && !form.opensFile && form.inbox.count == 1 && form.notice?.title == "Finish this page first","the form was hidden or lost: \(String(describing:form.sheet)), \(form.opensFile), \(form.inbox.count)")
        form.notice = nil; form.holdsWork = false; form.sheet = nil
        for _ in 0..<2000 where form.sheet != .received { try await Task.sleep(for:.milliseconds(2)) }
        try expect(form.sheet == .received && form.inbox.isEmpty,"the file did not open after the form: \(String(describing:form.sheet))")
        // A read that never ends gives up, so the reading screen does not stay for good.
        let slow = try await opened(DemoSharing.this)
        slow.readWait = 0.3
        slow.readFile = { _ in Thread.sleep(forTimeInterval:2); return Data() }
        slow.receive(URL(fileURLWithPath:"/usr/never.touchotp-share"))
        try expect(slow.reading == 1 && slow.opensFile,"no reading screen while it reads")
        try await Task.sleep(for:.milliseconds(700))
        try expect(slow.reading == 0 && !slow.opensFile && slow.notice?.title == "This file could not be opened","the read never gave up: \(slow.reading), \(String(describing:slow.notice?.title))")
    }
    // The phone locks while iCloud is answering, and is back a second later.
    await test("T-43 an earlier visit cannot spoil the next one") {
        let phone = try Phone(), state = newState()
        Cloud.scratch = try scratchFolder()         // the service asks the real Cloud about our own file
        let old = try await phone.service.open("test")
        _ = try await old.add(a)
        _ = try await old.connect(state)
        await old.finishSending()
        phone.cloud.others = [Mac(state,[b]).shared]
        let asked = phone.cloud.events.filter { $0 == "others" }.count
        phone.cloud.hold("others")
        let late = Task { await old.refresh() }
        try await phone.cloud.reached("others",times:asked+1)
        phone.cloud.hold("send")
        let sent = phone.cloud.events.filter { $0 == "send" }.count
        _ = try await old.add(c)                    // still on its way when the phone locks
        try await phone.cloud.reached("send",times:sent+1)
        let new = try await phone.service.open("test")
        try await refuses("the earlier visit still writes") { _ = try await old.add(b) }
        phone.cloud.release("others")
        _ = await late.value
        let list = try await new.add(d)
        try expect(sites(list) == ["Alder","Cedar","Dogwood"],"the new visit has \(sites(list))")
        try expect(phone.cloud.events.filter { $0 == "send" }.count == sent+1,"the new visit did not wait for the old update")
        phone.cloud.release("send")
        await new.finishSending()
        try expect(phone.cloud.sent == list,"iCloud ends with \(sites(phone.cloud.sent))")
        try expect(sites(await new.refresh()) == ["Alder","Birch","Cedar","Dogwood"],"the change from the Mac is lost")
    }
    await test("T-80 a setup key that is already here is refused") {
        let phone = try Phone(), vault = try await phone.visit()
        _ = try await vault.add(a)
        var twin = demoAccount("Other name")
        twin.token = a.token
        let said = await message { _ = try await vault.add(twin) }
        try expect(said == "This account is already in TouchOTP. Open it to make changes.","said \(said ?? "nothing")")
        try expect(try phone.names() == ["Alder"],"it was saved anyway")
    }
    await test("T-85 an edit of an account that changed meanwhile is refused") {
        let phone = try Phone(), vault = try await phone.visit()
        _ = try await vault.add(a)
        var mine = a, theirs = a
        theirs.notes = "from elsewhere"
        mine.notes = "from this form"
        _ = try await vault.replace(a,with:theirs)
        try expect(await message { _ = try await vault.replace(a,with:mine) } == changedElsewhere,"the edit was not refused")
        try expect(await message { _ = try await vault.remove(a) } == changedElsewhere,"the removal was not refused")
        try expect(try phone.saved().accounts == [theirs],"the other change is gone")
    }
    await test("T-85 a picture that arrives during an edit is no conflict") {
        let phone = try Phone(), vault = try await phone.visit(), picture = Data("picture".utf8)
        _ = try await vault.add(a)
        _ = try await vault.fillIcon(picture,for:a.id)
        _ = try await vault.fillIcon(Data("another".utf8),for:a.id)
        var mine = a
        mine.notes = "edited"
        mine.id = UUID()
        mine.token = b.token
        let list = try await vault.replace(a,with:mine)
        try expect(list.count == 1 && list[0].notes == "edited" && list[0].icon == picture,"the edit or the picture is lost")
        try expect(list[0].id == a.id && list[0].token == a.token,"an edit changed the ID or the key")
    }

    // iCloud
    await test("T-97 connecting combines both sides") {
        let phone = try Phone(), vault = try await phone.visit(), state = newState()
        _ = try await vault.add(a)
        phone.cloud.others = [Mac(state,[b,c]).shared]
        phone.cloud.hold("others")
        let joining = Task { try await vault.connect(state) }
        try await phone.cloud.reached("others")
        _ = try await vault.add(d)              // saved while iCloud is still answering
        phone.cloud.release("others")
        let list = try await joining.value
        try expect(sites(list) == ["Alder","Birch","Cedar","Dogwood"],"the phone has \(sites(list))")
        await vault.finishSending()
        try expect(try phone.saved().accounts == list && phone.cloud.sent == list,"the file or iCloud has something else")
        try expect(phone.cloud.events == ["others","connected","send"],"the order was \(phone.cloud.events)")
        try expect(await vault.backupPassword() == state.password,"the password is not in the vault")
    }
    // The phone opened a backup from before an edit on the Mac, then connects.
    // The device IDs are random, so a tie would show in about half of the turns.
    await test("T-138 an older copy on the phone never replaces what iCloud has") {
        var newer = a
        newer.notes = "edited on the Mac"
        for turn in 0..<60 {
            let late = turn % 2 == 1        // the file arrives after connecting
            let phone = try Phone(), vault = try await phone.visit(), state = newState()
            _ = try await vault.importAccounts([a,b])
            var mac = Mac(state,[newer,c])
            if !late { phone.cloud.others = [mac.shared] }
            _ = try await vault.connect(state)
            phone.cloud.others = [mac.shared]
            let list = await vault.refresh()
            try expect(list.first { $0.id == a.id } == newer && sites(list) == ["Alder","Birch","Cedar"],"turn \(turn): the phone has \(list.map(\.notes)) \(sites(list))")
            try mac.take(try phone.saved())
            try expect(mac.accounts.first { $0.id == a.id } == newer && sites(mac.accounts) == ["Alder","Birch","Cedar"],"turn \(turn): the Mac lost its edit")
        }
    }
    await test("T-138 a change made after connecting beats what iCloud had") {
        for _ in 0..<40 {
            let phone = try Phone(), vault = try await phone.visit(), state = newState()
            _ = try await vault.importAccounts([a,b])
            _ = try await vault.connect(state)
            var edited = a
            edited.notes = "edited on the phone"
            _ = try await vault.replace(a,with:edited)
            _ = try await vault.remove(b)
            var mac = Mac(state,[a,b])          // connects later, with the old accounts
            try mac.take(try phone.saved())
            try expect(mac.accounts == [edited],"the Mac has \(sites(mac.accounts)) \(mac.accounts.map(\.notes))")
        }
    }
    await test("T-101 a deletion on a Mac reaches the phone") {
        let phone = try Phone(), vault = try await phone.visit(), state = newState()
        var mac = Mac(state,[a,b])
        phone.cloud.others = [mac.shared]
        _ = try await vault.connect(state)
        _ = try await vault.add(c)
        mac.change([b])
        phone.cloud.others = [mac.shared]
        phone.cloud.hold("others")
        let asking = Task { await vault.refresh() }
        try await phone.cloud.reached("others",times:2)
        _ = try await vault.add(d)              // must not wait, and must not be lost
        phone.cloud.release("others")
        try expect(sites(await asking.value) == ["Birch","Cedar","Dogwood"],"the phone has \(sites(await vault.accounts()))")
        try expect(try phone.names() == ["Birch","Cedar","Dogwood"],"the file has \(try phone.names())")
        try mac.take(try phone.saved())
        try expect(sites(mac.accounts) == ["Birch","Cedar","Dogwood"],"the Mac ends with \(sites(mac.accounts))")
    }
    // The same with the real iCloud code, files and encryption, in a scratch folder.
    await test("T-101 phone and Mac swap changes through real files") {
        Cloud.scratch = try scratchFolder()
        Cloud.scratchIsMissing = false
        Cloud.note(enabled:false)
        let phone = try Phone(), cloud = PhoneCloud(keys:CloudKeys(load:{ nil },share:{ _ in true }))
        let service = phone.real(cloud)
        var mac = Mac(newState(),[a,b])
        Cloud.push(mac.body)
        let vault = try await service.open("test")
        _ = try await vault.add(c)
        let joined = try await vault.connect(SyncState(password:mac.state.password,salt:mac.state.salt,key:mac.state.key))
        await vault.finishSending()
        try expect(sites(joined) == ["Alder","Birch","Cedar"],"the phone has \(sites(joined))")
        try mac.take(Cloud.others(mac.state))
        try expect(sites(mac.accounts) == ["Alder","Birch","Cedar"],"the Mac has \(sites(mac.accounts))")
        mac.change(mac.accounts.filter { $0.id != b.id })
        Cloud.push(mac.body)
        try expect(sites(await vault.refresh()) == ["Alder","Cedar"],"the deletion did not arrive")
        await vault.finishSending()
        // With nothing new, a visit must leave the file in iCloud alone.
        let mine = Cloud.folder.file(try phone.saved().sync!.device), before = try Data(contentsOf:mine)
        _ = await (try service.open("test")).refresh()
        try expect(try Data(contentsOf:mine) == before,"a visit without changes wrote to iCloud")
        let status = await cloud.status()
        try expect(status.on && status.devices == 2 && status.problem == nil,"Settings would say \(status)")
        try await service.open("test").disconnect()
        try expect(await !cloud.status().on && FileManager.default.fileExists(atPath:mine.path),"turning it off went wrong")
    }
    await test("T-102 the phone saves before iCloud hears of it") {
        let phone = try Phone(), vault = try await phone.visit()
        _ = try await vault.connect(newState())
        await vault.finishSending()
        let early = Counter()
        phone.cloud.onSend = { [unowned phone] accounts in if (try? phone.saved().accounts) != accounts { early.add() } }
        phone.cloud.hold("send")
        let list = try await vault.add(a)       // returns although iCloud does not answer
        try expect(list == [a] && (try phone.saved().accounts) == [a],"the save waits for iCloud")
        _ = try await vault.add(b)
        _ = try await vault.add(c)
        phone.cloud.release("send")
        await vault.finishSending()
        try expect(early.value == 0,"iCloud got something that was not in the file")
        try expect(sites(phone.cloud.sent) == ["Alder","Birch","Cedar"],"iCloud ends with \(sites(phone.cloud.sent))")
        phone.cloud.onSend = nil
    }
    await test("T-104 a failed update is sent again") {
        let phone = try Phone(), vault = try await phone.visit()
        _ = try await vault.add(a)
        _ = try await vault.connect(newState())
        await vault.finishSending()
        func sends() -> Int { phone.cloud.events.filter { $0 == "send" }.count }
        let before = sends()
        _ = await vault.refresh()
        try expect(sends() == before,"sent again without a reason")
        phone.cloud.state.problem = "Your iCloud storage is full."
        _ = await vault.refresh()
        try expect(sends() == before+1,"a failed update stays unsent")
        phone.cloud.state.problem = nil
        phone.cloud.hasFile = false
        _ = await vault.refresh()
        try expect(sends() == before+2,"a missing file stays missing")
    }
    // Force-quit, a crash or an empty battery, between the file and iCloud.
    await test("T-137 a change is sent later when the app ended before iCloud had it") {
        let phone = try Phone(), first = try await phone.visit()
        _ = try await first.add(a)
        _ = try await first.connect(newState())
        await first.finishSending()
        var expected = [a]
        for change in ["added","removed"] {
            let vault = try await phone.visit()
            phone.cloud.loses = true
            expected = try await change == "added" ? vault.add(b) : vault.remove(a)
            await vault.finishSending()
            phone.cloud.loses = false
            try expect(phone.cloud.sent != expected && phone.cloud.state.problem == nil,"\(change): nothing was lost, so this proves nothing")
            let next = try await phone.visit()
            _ = await next.refresh()
            try expect(phone.cloud.sent == expected,"\(change): iCloud still has \(sites(phone.cloud.sent))")
        }
    }
    await test("T-137 the real iCloud file is compared with the vault") {
        Cloud.scratch = try scratchFolder()
        Cloud.scratchIsMissing = false
        Cloud.note(enabled:false)
        let phone = try Phone(), cloud = PhoneCloud(keys:CloudKeys(load:{ nil },share:{ _ in true })), state = newState(), key = phone.key
        let service = phone.real(cloud)
        let vault = try await service.open("test")
        _ = try await vault.add(a)
        _ = try await vault.connect(state)
        await vault.finishSending()
        // The file is written, and then the app is gone.
        func dies(_ accounts: [Account]) throws {
            let raw = try readLimited(phone.file), now = try phone.saved()
            try DeviceVault.write(Sync.change(now,to:accounts,now:Trash.now),over:now,to:phone.file,
                                  envelope:try JSONDecoder().decode(DeviceFile.self,from:raw),key:key,expecting:raw)
        }
        var mac = Mac(state,[c])
        for (accounts,wanted) in [([a,b],["Alder","Birch","Cedar"]),([b],["Birch","Cedar"])] {
            try dies(accounts)
            let status = await cloud.status()
            try expect(status.problem == nil && status.updated != nil,"iCloud knew of a problem, so this proves nothing")
            let next = try await service.open("test")
            _ = await next.refresh()
            await next.finishSending()
            try mac.take(Cloud.others(mac.state))
            try expect(sites(mac.accounts) == wanted,"the Mac has \(sites(mac.accounts)), not \(wanted)")
        }
    }
    await test("T-109 reconnecting keeps every phone account") {
        let phone = try Phone(), vault = try await phone.visit(), wrong = newState(), right = newState()
        _ = try await vault.add(a)
        _ = try await vault.connect(wrong)
        _ = try await vault.add(b)
        _ = try await vault.add(d)
        _ = try await vault.remove(d)
        let before = try phone.saved().sync!
        phone.cloud.others = [Mac(right,[c]).shared]
        let list = try await vault.connect(right)
        let after = try phone.saved().sync!
        try expect(sites(list) == ["Alder","Birch","Cedar"],"the phone has \(sites(list))")
        try expect(after.password == right.password && after.salt == right.salt && after.key == right.key,"the password was not changed")
        try expect(before.marks.allSatisfy { after.marks[$0.key] == $0.value } && after.gone[d.id] == before.gone[d.id],"it forgot its changes")
        try expect(after.gone[d.id] != nil,"the removal was never noted")
    }
    await test("T-110 reconnecting keeps the device ID") {
        let phone = try Phone(), vault = try await phone.visit()
        _ = try await vault.connect(newState())
        let device = try phone.saved().sync?.device
        _ = try await vault.connect(newState())
        try expect(device != nil && (try phone.saved().sync?.device) == device,"the phone has a new ID")
    }
    await test("T-112 turning iCloud off keeps every account") {
        let phone = try Phone(), vault = try await phone.visit(), state = newState()
        phone.cloud.others = [Mac(state,[b]).shared]
        _ = try await vault.add(a)
        _ = try await vault.connect(state)
        try await vault.disconnect()
        try expect(try phone.names() == ["Alder","Birch"],"the phone has \(try phone.names())")
        try expect(try phone.saved().sync == nil,"the vault still syncs")
        try expect(phone.cloud.events.last == "disconnected","the last word was \(phone.cloud.events.last ?? "nothing")")
        let before = phone.cloud.events.count
        _ = try await vault.add(c)
        _ = await vault.refresh()
        await vault.finishSending()
        try expect(phone.cloud.events.count == before,"iCloud still hears from the phone")
        // The app was closed between the file and the note: the next refresh corrects it.
        phone.cloud.state.on = true
        _ = await vault.refresh()
        try expect(!phone.cloud.state.on,"Settings would still say On")
    }

    // The trash. Days are counted from a moment well after the first possible deletion.
    let start = Trash.began+100*Trash.day
    @Sendable func day(_ n: Int) -> @Sendable () -> Int { { start+n*Trash.day } }

    await test("T-200 a deleted account is still in the trash after the app was closed") {
        for syncs in [false,true] {
            let phone = try Phone()
            var full = a
            full.notes = "keeps everything"; full.icon = Data("picture".utf8)
            do {
                let vault = try await phone.service.open("test")
                _ = try await vault.importAccounts([full,b])
                if syncs { Cloud.scratch = try scratchFolder(); _ = try await vault.connect(newState()) }
                try expect(sites(try await vault.remove(full)) == ["Birch"],"still on the list")
                await vault.finishSending()
            }
            try expect(phone.has("trash.v1") && (try phone.saved().trash[a.id]?.account) == full,"it is not in the file")
            let next = try await phone.service.open("test")     // a new start reads only the files
            let items = await next.trash()
            try expect(items.map(\.id) == [a.id] && items[0].daysLeft == 30 && items[0].account.token.key.isEmpty,"iCloud \(syncs): the trash has \(items.map(\.account.site))")
            let list = try await next.putBack(a.id)
            try expect(list == [b,full] && (try phone.saved().accounts) == list,"it came back as something else")
            let rest = await next.trash()
            try expect(rest.isEmpty && !phone.has("trash.v1"),"it is live and in the trash")
            await next.finishSending()
            try await refuses("put back twice") { _ = try await next.putBack(a.id) }
        }
    }
    await test("T-201 an expired account is erased with iCloud off") {
        let phone = try Phone(), first = try await phone.visit(day(0))
        _ = try await first.importAccounts([a,b,c])
        _ = try await first.remove(a)
        _ = try await phone.visit(day(10)).remove(b)
        let before = try await phone.visit(day(29))
        _ = await before.refresh()
        let left = await before.trash().map { [$0.account.site,String($0.daysLeft)] }
        try expect(left == [["Birch","11"],["Alder","1"]],"on day 29: \(left)")
        let vault = try await phone.visit(day(30))
        let shown = await vault.trash().map(\.account.site)
        try expect(shown == ["Birch"] && (try phone.saved().trash[a.id]) != nil,"shown on day 30, or gone before anything ran")
        let list = await vault.refresh()
        try expect(list == [c] && (try phone.saved().accounts) == [c],"the accounts changed")
        try expect(try phone.saved().trash.keys.map { $0 } == [b.id],"the file still has it")
        try await refuses("put back after 30 days") { _ = try await vault.putBack(a.id) }
        // A copy of the vault from when the next one was still live.
        let raw = try Data(contentsOf:phone.file), key = phone.key
        var old = try JSONDecoder().decode(DeviceFile.self,from:raw)
        old.box = try encodeBody(VaultBody(accounts:[b,c],sync:nil),key:key,aad:old.header)
        try JSONEncoder().encode(old).write(to:phone.folder.appendingPathComponent("vault.previous"))
        _ = await (try phone.visit(day(40))).refresh()
        try expect(!phone.has("vault.previous"),"the copy of the vault still has the expired key")
        try expect(!phone.has("trash.v1") && (try phone.names()) == ["Cedar"],"something is left on day 40")
        try expect(!phone.cloud.events.contains("send"),"iCloud is off and heard of it")
        let bytes = try Data(contentsOf:phone.file)
        _ = await (try phone.visit(day(41))).refresh()
        try expect(try Data(contentsOf:phone.file) == bytes,"a visit without a change wrote the vault")
    }
    await test("T-201 with iCloud on the 30 days end too, also when nothing can be combined") {
        let phone = try Phone(), vault = try await phone.visit(day(0)), state = newState()
        _ = try await vault.importAccounts([a,b])
        _ = try await vault.connect(state)
        _ = try await vault.remove(a)
        await vault.finishSending()
        // More accounts than TouchOTP takes, so combining fails.
        phone.cloud.others = [Mac(state,(0..<10_001).map { demoAccount("Site \($0)") }).shared]
        let late = try await phone.visit(day(31)), list = await late.refresh()
        try expect(list == [b],"it did combine \(list.count) accounts, so this proves nothing")
        await late.finishSending()
        let record = try phone.saved().trash[a.id]
        try expect(record != nil && record?.account == nil && record?.erased == false,"the copy is still there, or the removal was forgotten")
        try expect(phone.cloud.got?.trash[a.id] == record,"iCloud still has the copy")
    }
    await test("T-202 turning iCloud off keeps the trash") {
        let phone = try Phone(), vault = try await phone.visit(day(0)), state = newState()
        _ = try await vault.importAccounts([a,b,c])
        _ = try await vault.connect(state)
        _ = try await vault.remove(a)
        _ = try await vault.remove(b)
        _ = try await vault.erase([b.id])
        try await vault.disconnect()
        let items = await vault.trash().map(\.account.site)
        try expect(items == ["Alder"],"right after: \(items)")
        let next = try await phone.visit(day(5))
        _ = await next.refresh()
        let later = await next.trash().map { [$0.account.site,String($0.daysLeft)] }
        try expect(later == [["Alder","25"]] && (try phone.saved().sync) == nil,"after closing the app: \(later)")
        try expect(try await next.putBack(a.id) == [c,a],"it does not come back")
    }
    await test("T-203 a trash change that iCloud missed is sent at the next refresh") {
        let phone = try Phone(), first = try await phone.visit(day(0))
        _ = try await first.importAccounts([a,b])
        _ = try await first.connect(newState())
        _ = try await first.remove(a)
        await first.finishSending()
        let before = phone.cloud.got
        phone.cloud.loses = true
        _ = try await first.erase([a.id])       // the accounts stay the same: only the trash changes
        await first.finishSending()
        phone.cloud.loses = false
        try expect(phone.cloud.got == before && phone.cloud.got?.accounts == [b],"nothing was lost, so this proves nothing")
        let next = try await phone.visit(day(0))
        _ = await next.refresh()
        try expect(phone.cloud.got?.trash[a.id]?.erased == true,"iCloud still has the deleted account")
        let sends = phone.cloud.events.filter { $0 == "send" }.count
        _ = await next.refresh()
        _ = await (try phone.visit(day(1))).refresh()
        try expect(phone.cloud.events.filter { $0 == "send" }.count == sends,"sent again without a reason")
    }
    // The same with the real iCloud code, files and encryption.
    await test("T-203 a trash reaches a Mac through real files, and is sent only once") {
        Cloud.scratch = try scratchFolder()
        Cloud.scratchIsMissing = false
        Cloud.note(enabled:false)
        let phone = try Phone(), service = phone.real(PhoneCloud(keys:CloudKeys(load:{ nil },share:{ _ in true })))
        var mac = Mac(newState(),[a,b]), picture = c
        picture.icon = Data("picture".utf8)
        Cloud.push(mac.body)
        let vault = try await service.open("test")
        _ = try await vault.add(picture)
        _ = try await vault.connect(SyncState(password:mac.state.password,salt:mac.state.salt,key:mac.state.key))
        _ = try await vault.remove(a)
        _ = try await vault.remove(picture)
        await vault.finishSending()
        try mac.take(Cloud.others(mac.state))
        try expect(sites(mac.accounts) == ["Birch"] && Set(mac.body.trash.values.compactMap(\.account)) == [a,picture],"the Mac has \(sites(mac.accounts)) and \(mac.body.trash.count) deleted")
        let mine = Cloud.folder.file(try phone.saved().sync!.device), before = try Data(contentsOf:mine)
        let next = try await service.open("test")
        _ = await next.refresh()
        await next.finishSending()
        try expect(try Data(contentsOf:mine) == before,"a visit without changes wrote to iCloud")
        // Put back on the Mac, deleted for good here.
        mac.body = try Sync.putBack(a.id,in:mac.body,now:Trash.now)
        Cloud.push(mac.body)
        _ = try await next.erase([a.id,picture.id])
        let list = await next.refresh(), items = await next.trash()
        await next.finishSending()
        try expect(sites(list) == ["Alder","Birch"] && items.isEmpty,"the phone has \(sites(list))")
        try mac.take(Cloud.others(mac.state))
        try expect(sites(mac.accounts) == ["Alder","Birch"] && mac.body.trash.values.allSatisfy { $0.account == nil },"the Mac has \(sites(mac.accounts))")
    }
    await test("T-204 starting again sets the old trash aside with the old vault") {
        let phone = try Phone(), vault = try await phone.service.open("test")
        _ = try await vault.importAccounts([a,b])
        _ = try await vault.remove(a)
        let before = try Data(contentsOf:phone.folder.appendingPathComponent("trash.v1"))
        try await phone.service.setAside()
        try expect(!phone.service.exists && !phone.has("trash.v1"),"the old trash is still in place")
        let files = try FileManager.default.contentsOfDirectory(atPath:phone.folder.path), kept = files.filter { $0.hasPrefix("vault.old-") && $0.hasSuffix("-trash") }
        try expect(kept.count == 1 && files.contains(String(kept.first?.dropLast(6) ?? "")),"not beside its vault: \(files)")
        let next = try await phone.service.open("test")
        _ = try await next.importAccounts([c,d])
        _ = try await next.remove(c)
        let items = await next.trash().map(\.account.site)
        try expect(items == ["Cedar"],"the new trash has \(items)")
        try expect(try Data(contentsOf:phone.folder.appendingPathComponent(kept[0])) == before,"the old one changed")
    }
    await test("T-205 an exported backup leaves the trash out") {
        let phone = try Phone(), vault = try await phone.visit(), password = Sync.newPassword()
        _ = try await vault.importAccounts([a,b])
        _ = try await vault.remove(a)
        let file = try await vault.backup(password:password), opened = try await vault.openBackup(file,password:password)
        try expect(opened == [b],"it holds \(sites(opened))")
        let inside = try? Backup.openShared(file,key:Backup.derive(password,salt:Backup.salt(of:file)!))
        try expect(inside == nil || inside!.trash.isEmpty,"it holds a trash")
        try expect(await vault.trash().map(\.id) == [a.id],"the export emptied the trash")
    }
    await test("T-178 connecting deletes nothing on the Mac because of this phone's trash") {
        let phone = try Phone(), vault = try await phone.visit(), state = newState()
        _ = try await vault.importAccounts([a,b])
        _ = try await vault.remove(a)
        var mac = Mac(state,[a,c])
        phone.cloud.others = [mac.shared]
        let list = try await vault.connect(state), left = await vault.trash()
        try expect(sites(list) == ["Alder","Birch","Cedar"] && left.isEmpty,"the phone has \(sites(list)) and \(left.count) deleted")
        try mac.take(try phone.saved())
        try expect(sites(mac.accounts) == ["Alder","Birch","Cedar"],"the Mac has \(sites(mac.accounts))")
    }
    // The device IDs are random, so a tie would show in about half of the turns.
    await test("connecting keeps the trash, and a Put Back right after it beats what the Mac had") {
        for _ in 0..<40 {
            let phone = try Phone(), vault = try await phone.visit(), state = newState()
            var edited = a
            edited.notes = "edited on the phone"
            _ = try await vault.importAccounts([edited,b])
            _ = try await vault.remove(edited)
            _ = try await vault.connect(state)
            let kept = await vault.trash().map(\.id)
            try expect(kept == [a.id],"connecting emptied the trash")
            _ = try await vault.putBack(a.id)
            var mac = Mac(state,[a])            // connects later, with the old account
            try mac.take(try phone.saved())
            try expect(mac.accounts.first { $0.id == a.id } == edited,"the Mac has \(mac.accounts.map(\.notes))")
        }
    }
    // Turning iCloud on takes nothing for good from this phone, however old the deletion elsewhere is.
    await test("T-232 connecting puts an account that was deleted elsewhere in the Trash for 30 new days") {
        for forGood in [false,true] {
            let phone = try Phone(), first = try await phone.visit(day(0)), state = newState()
            var mac = Mac(state,[a,b])
            _ = try await first.importAccounts([a,c])
            mac.change([b],now:day(0)())
            if forGood { mac.body = Sync.erase([a.id],in:mac.body) }
            mac.body = Sync.tidied(mac.body,now:day(40)())
            phone.cloud.others = [mac.shared]
            let vault = try await phone.visit(day(40))
            let list = try await vault.connect(state), items = await vault.trash()
            try expect(!sites(list).contains("Alder") && items.map(\.id) == [a.id] && items[0].daysLeft == 30,"for good \(forGood): \(sites(list)), deleted \(items.map(\.daysLeft))")
            try expect(await vault.taken() == items,"nobody hears of it")
            _ = await vault.refresh()
            try expect(await vault.taken().isEmpty,"said twice")
            let later = try await phone.visit(day(69))
            _ = await later.refresh()
            let left = await later.trash().map(\.daysLeft)
            try expect(left == [1],"for good \(forGood): on day 69 \(left)")
            try expect(sites(try await later.putBack(a.id)).contains("Alder"),"it does not come back")
            try mac.take([try phone.saved().shared!],now:day(69)())
            try expect(sites(mac.accounts).contains("Alder"),"the Mac refuses what was put back")
        }
    }
    await test("T-237 an account that was put back with iCloud off stays after connecting") {
        for forGood in [false,true] {
            let phone = try Phone(), first = try await phone.visit(day(0)), state = newState()
            var mac = Mac(state,[a,b])
            phone.cloud.others = [mac.shared]
            _ = try await first.connect(state)
            _ = try await first.remove(a)
            await first.finishSending()
            try mac.take(try phone.saved())
            try await first.disconnect()
            _ = try await phone.visit(day(2)).putBack(a.id)
            try expect(try phone.saved().accounts.contains(a),"it was not put back")
            if forGood { mac.body = Sync.erase([a.id],in:mac.body) }
            mac.body = Sync.tidied(mac.body,now:day(40)())
            phone.cloud.others = [mac.shared]
            let vault = try await phone.visit(day(40)), list = try await vault.connect(state)
            try expect(sites(list) == ["Alder","Birch"] && list.contains(a),"for good \(forGood): the phone has \(sites(list))")
            let left = await vault.trash(), said = await vault.taken()
            try expect(left.isEmpty && said.isEmpty,"something is in the Trash, or the app says so")
            try mac.take([try phone.saved().shared!],now:day(41)())
            try expect(mac.accounts.contains(a) && mac.body.trash.isEmpty,"the Mac does not bring it back")
            // Deleted again after that, it goes like any other.
            mac.change([b],now:day(42)())
            phone.cloud.others = [mac.shared]
            let next = try await phone.visit(day(43)), rest = await next.refresh(), days = await next.trash().map(\.daysLeft)
            try expect(sites(rest) == ["Birch"] && days == [29],"a later deletion does not count: \(sites(rest)), \(days)")
            try expect(await next.taken().isEmpty,"an ordinary deletion is announced")
        }
    }
    await test("T-167 a clock that is days slow takes no days from a deletion") {
        for slow in [10,40,60] {
            let phone = try Phone(), first = try await phone.visit(day(100))
            _ = try await first.importAccounts([a,b,c])
            _ = try await first.remove(a)
            _ = await (try phone.visit(day(100-slow))).refresh()
            let next = await (try phone.visit(day(101))).trash().map(\.daysLeft)
            try expect(next == [29],"one visit on a clock \(slow) days slow left \(next)")
            // Deleted on that clock, also in the visit after it, and with iCloud.
            let state = newState()
            let on = try await phone.visit(day(101))
            _ = try await on.connect(state)
            await on.finishSending()
            let late = try await phone.visit(day(102-slow))
            _ = await late.refresh()
            _ = try await late.remove(b)
            let again = try await phone.visit(day(102-slow)), shown = await again.trash().map(\.daysLeft)
            _ = try await again.remove(c)
            await again.finishSending()
            try expect(shown == [30,30],"\(slow) days slow: the phone shows \(shown)")
            let sent = phone.cloud.got!.trash
            try expect(sent[b.id]?.at == 0 && sent[c.id]?.at == 0,"\(slow) days slow: other devices get the wrong dates")
            let right = await (try phone.visit(day(102))).trash().map { "\($0.account.site) \($0.daysLeft)" }
            try expect(right == ["Birch 30","Cedar 30","Alder 28"],"\(slow) days slow: \(right)")
        }
    }
    await test("T-239 a deletion dated before this phone was open last does not cost the account") {
        for expired in [false,true] {
            let phone = try Phone(), first = try await phone.visit(day(0)), state = newState()
            var mac = Mac(state,[a,b])
            phone.cloud.others = [mac.shared]
            _ = try await first.connect(state)
            for n in [40,57,59] { _ = await (try phone.visit(day(n))).refresh() }
            // The Mac was off for 60 days, and so was its clock.
            mac.change([b],now:day(0)()+60)
            if expired { mac.body = Sync.tidied(mac.body,now:day(60)()) }
            phone.cloud.others = [mac.shared]
            let vault = try await phone.visit(day(60)), list = await vault.refresh(), days = await vault.trash().map(\.daysLeft)
            try expect(sites(list) == ["Birch"] && days == [30],"expired there \(expired): \(sites(list)), \(days)")
            try expect(await vault.taken().isEmpty,"an ordinary deletion is announced")
            try mac.take([try phone.saved().shared!],now:day(60)())
            try expect(mac.body.trash[a.id]?.account == a,"the Mac does not get it back")
        }
    }
    await test("T-241 a trash that cannot be read for a moment is kept") {
        let phone = try Phone(), first = try await phone.visit(day(0)), trash = phone.folder.appendingPathComponent("trash.v1")
        _ = try await first.importAccounts([a,b,c])
        _ = try await first.remove(a)
        try FileManager.default.setAttributes([.posixPermissions:0],ofItemAtPath:trash.path)
        let vault = try await phone.visit(day(1))
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:trash.path)
        try expect(await vault.trash().isEmpty,"it could be read, so this proves nothing")
        _ = try await vault.remove(b)
        var edited = c
        edited.notes = "edited"
        _ = try await vault.replace(c,with:edited)
        let next = await (try phone.visit(day(2))).trash().map { "\($0.account.site) \($0.daysLeft)" }
        try expect(next == ["Birch 29","Alder 28"],"left: \(next)")
        try expect(!(try FileManager.default.contentsOfDirectory(atPath:phone.folder.path)).contains { $0.hasPrefix("trash.old-") },"a good file was set aside")
    }
    // This phone may connect with the password from iCloud Keychain before any file is here.
    await test("T-233 a removal that arrives after connecting leaves the account in the Trash") {
        for forGood in [false,true] {
            let phone = try Phone(), vault = try await phone.visit(day(40))
            var mac = Mac(newState(),[a,b])
            mac.change([b],now:day(0)())
            mac.body = forGood ? Sync.erase([a.id],in:mac.body) : Sync.tidied(mac.body,now:day(40)())
            _ = try await vault.importAccounts([a,c])
            _ = try await vault.connect(newState())
            try expect(sites(await vault.accounts()).contains("Alder"),"nothing has arrived yet")
            phone.cloud.others = [mac.shared]
            let later = try await phone.visit(day(41)), list = await later.refresh(), items = await later.trash()
            try expect(!sites(list).contains("Alder") && items.map(\.id) == [a.id] && items[0].daysLeft == 30,"for good \(forGood): \(sites(list)), deleted \(items.map(\.daysLeft))")
            try expect(await later.taken() == items,"nobody hears of it")
            try expect(sites(try await later.putBack(a.id)).contains("Alder"),"it does not come back")
        }
    }
    await test("an earlier visit can no longer put back or delete for good") {
        let phone = try Phone(), old = try await phone.service.open("test")
        _ = try await old.importAccounts([a,b])
        _ = try await old.remove(a)
        let new = try await phone.service.open("test")
        try await refuses("put back") { _ = try await old.putBack(a.id) }
        try await refuses("deleted for good") { _ = try await old.erase([a.id]) }
        try expect(await new.trash().map(\.id) == [a.id],"the trash changed")
    }

    // Backup files
    await test("T-117 a backup opens with the password shown for it") {
        let phone = try Phone(), vault = try await phone.visit(), password = Sync.newPassword()
        _ = try await vault.add(a)
        _ = try await vault.add(b)
        let file = try await vault.backup(password:password)
        try expect(looksLikeBackup(file) && !looksLikeBackup(Data("something else, and long enough to be a backup file, with even more text".utf8)),"a backup is not recognized")
        let opened = try await vault.openBackup(file,password:" \(password)\n")      // as it comes from a clipboard
        try expect(opened == [a,b],"it holds \(sites(opened))")
    }
    await test("T-119 the export password is not the iCloud password") {
        let phone = try Phone(), vault = try await phone.visit(), state = newState()
        _ = try await vault.add(a)
        _ = try await vault.connect(state)
        try await refuses("the iCloud password was accepted") { _ = try await vault.backup(password:state.password) }
        try expect(Set((0..<100).map { _ in Sync.newPassword() }).count == 100,"a made password repeats")
        // The person types the File Password; the page never fills in the Recovery Key.
        let screen = try String(contentsOfFile:(ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? "")+"/iOS/App/Vault/ExportBackupView.swift",encoding:.utf8)
        try expect(screen.contains("New File Password") && !screen.contains("Sync.newPassword()") && !screen.contains("backupPassword()"),"the export page fills in a password")
    }
    await test("T-121 importing adds only what is missing") {
        let phone = try Phone(), vault = try await phone.visit()
        var mine = a
        mine.notes = "mine"
        _ = try await vault.add(mine)
        _ = try await vault.add(b)
        let bytes = try Data(contentsOf:phone.file)
        var twin = b
        twin.id = UUID()                        // the same account from another device
        _ = try await vault.importAccounts([twin])
        try expect(try Data(contentsOf:phone.file) == bytes,"nothing new, but the file was written")
        let list = try await vault.importAccounts([twin,c])
        try expect(list == [mine,b,c] && (try phone.saved().accounts) == list,"the phone has \(sites(list))")
        // A daily copy from before the edit has an older version of the same account.
        let older = try await vault.importAccounts([a,b,c])
        try expect(older == list,"an older version came in as a second account: \(sites(older))")
        // Two versions in the file, and neither is here: losing one without a word would be worse.
        let both = try await vault.importAccounts([d,{ var x = d; x.id = UUID(); x.notes = "other"; return x }()])
        try expect(sites(both) == ["Alder","Birch","Cedar","Dogwood","Dogwood"],"the file had two versions, the phone has \(sites(both))")
    }
    await test("T-122 iCloud daily copies open without a password") {
        let phone = try Phone(), vault = try await phone.visit()
        var state = SyncState(password:Sync.newPassword(),salt:Sync.newSalt())
        state.key = try Backup.derive(state.password,salt:state.salt).withUnsafeBytes { Data($0) }
        _ = try await vault.connect(state)
        let copy = try Backup.sealShared(Mac(state,[a,b]).shared,key:SymmetricKey(data:state.key!),salt:state.salt)
        let opened = try await vault.openBackup(copy,password:nil)
        try expect(opened == [a,b],"it holds \(sites(opened))")
        let fresh = try await Phone().visit()
        try expect(await message { _ = try await fresh.openBackup(copy,password:nil) } == "Enter the File Password of this backup.","a phone without iCloud did not ask")
    }
    await test("T-123 a wrong File Password adds nothing") {
        let phone = try Phone(), vault = try await phone.visit()
        _ = try await vault.add(a)
        let before = try Data(contentsOf:phone.file), file = try Backup.seal([b],password:Sync.newPassword())
        let said = await message { _ = try await vault.importAccounts(vault.openBackup(file,password:Sync.newPassword())) }
        try expect(said == "Incorrect File Password or damaged backup. Nothing was imported.","said \(said ?? "nothing")")
        try expect(try Data(contentsOf:phone.file) == before,"the file changed")
        try expect(await vault.accounts() == [a],"the list changed")
    }
} }

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}
