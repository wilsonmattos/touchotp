import CryptoKit
import Foundation
import LocalAuthentication

// Somebody with the phone and its passcode adds a face of their own. The vault,
// the sync and the iCloud files are the real code in scratch folders. Only the
// Secure Enclave, the Keychain and the enrollment are made up here.

private let password = "FACEA-FACEB-FACEC-FACED-FACEE-FACEF"
private let planted = "THEFA-THEFB-THEFC-THEFD-THEFE-THEFF"
private let salt = Data(SHA256.hash(data:Data("face-tests".utf8)))

private final class Owned: @unchecked Sendable {
    private let lock = NSLock()
    private var _face = "owner", _record: FaceRecord?, _time: TimeInterval = 5000, _broken = false, _forgetful = false, _unusable: LockProblem?, _key: CloudKey?, _keyProblem: Error?
    private func locked<T>(_ work: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return work() }
    var face: String { get { locked { _face } } set { locked { _face = newValue } } }                  // "": iOS gives none
    var record: FaceRecord? { get { locked { _record } } set { locked { _record = newValue } } }
    var time: TimeInterval { get { locked { _time } } set { locked { _time = newValue } } }
    var broken: Bool { get { locked { _broken } } set { locked { _broken = newValue } } }              // the Keychain cannot be read
    var forgetful: Bool { get { locked { _forgetful } } set { locked { _forgetful = newValue } } }     // or not written
    var unusable: LockProblem? { get { locked { _unusable } } set { locked { _unusable = newValue } } }
    var shared: CloudKey? { get { locked { _key } } set { locked { _key = newValue } } }               // iCloud Keychain
    var keyProblem: Error? { get { locked { _keyProblem } } set { locked { _keyProblem = newValue } } }
    let key = SymmetricKey(size:.bits256), folder: URL
    // An app of the test before this one may still be writing to the shared folder.
    @MainActor static var apps: [AppModel] = []
    @MainActor static func new() async throws -> Owned {
        for m in apps { try await close(m) }
        apps = []
        return try Owned()
    }
    private init() throws {
        folder = try scratchFolder().appendingPathComponent("TouchOTP",isDirectory:true)
        Cloud.scratch = try scratchFolder()
        Cloud.scratchIsMissing = false
        for k in ["cloudOn","cloudLast","cloudTrouble","cloudDeclined","cloudExpecting","passwordAdvice"] { UserDefaults.standard.removeObject(forKey:k) }
    }
    var file: URL { folder.appendingPathComponent("vault.v1") }
    var store: FaceStore {
        FaceStore(enrolled:{ if let no = self.unusable { throw no }; return Data(self.face.utf8) },
                  load:{ if self.broken { throw NSError(domain:NSOSStatusErrorDomain,code:Int(errSecNotAvailable)) }; return self.record },
                  save:{ next in if self.forgetful { return false }; self.record = next; return true },clock:{ self.time })
    }
    // Each call is a new start of the app: nothing is left in memory.
    func start() -> (service: DeviceVaultService,cloud: PhoneCloud) {
        let faces = FaceGuard(store), key = key
        let ticks = Ticks()
        let cloud = PhoneCloud(keys:CloudKeys(load:{ self.shared },share:{ state in
            if let now = self.shared { return now.password == state.password }
            self.shared = CloudKey(password:state.password,salt:state.salt)
            return true
        }),clock:{ ticks.next() },pace:0.005,limit:1,faces:faces)
        let blank = DeviceFile(version:1,wrapped:Data("not a real key".utf8),peer:Data(repeating:4,count:65),box:Data())
        let service = DeviceVaultService(cloud:cloud,folder:folder,check:DeviceCheck(name:{ Device.unlockName(Device.isPad ? .touchID : .faceID) },face:{ _ in { file in
            if let no = self.keyProblem { throw no }
            guard FileManager.default.fileExists(atPath:file.path) else { return (nil,blank,key) }
            let raw = try readLimited(file)
            return (raw,try JSONDecoder().decode(DeviceFile.self,from:raw),key)
        } },passcode:{ _ in }),faces:faces)
        return (service,cloud)
    }
    @MainActor func app() async throws -> AppModel {
        let (service,cloud) = start()
        let m = AppModel(Services(vault:service,cloud:cloud))
        Self.apps.append(m)
        await m.start()
        if m.phase == .locked(nil) { await m.unlock() }
        return m
    }
    // iOS removes the app's files and settings. The Keychain stays.
    func reinstall() throws {
        try FileManager.default.removeItem(at:folder)
        for k in ["cloudOn","cloudLast","cloudTrouble","cloudDeclined","cloudExpecting","passwordAdvice"] { UserDefaults.standard.removeObject(forKey:k) }
    }
    // A Mac with one account, whose password has reached this phone's Keychain.
    func mac(_ site: String = "Harbor",_ secret: String = password) throws {
        let accounts = [demoAccount(site)]
        let state = SyncState(password:secret,salt:salt,key:try Backup.derive(secret,salt:salt).withUnsafeBytes { Data($0) })
        Cloud.push(VaultBody(accounts:accounts,sync:Sync.record(accounts,over:[],in:state)))
        if let problem = Cloud.problem { throw Failed(message:problem) }
        UserDefaults.standard.removeObject(forKey:"cloudLast")
        if secret == password { shared = CloudKey(password:secret,salt:salt) }
    }
    // The owner's phone: connected with one tap, then closed.
    @MainActor func connected() async throws {
        try mac()
        let m = try await app()
        try await m.connect(password:nil)
        try expect(sites(m) == ["Harbor"],"the first one-tap Connect gave \(sites(m))")
        try await close(m)
    }
    // Without iCloud: one account, then closed.
    @MainActor func alone() async throws {
        let m = try await app()
        try await m.add(demoAccount("Juniper"))
        try await close(m)
    }
}
private final class Ticks: @unchecked Sendable {
    private let lock = NSLock()
    private var time: TimeInterval = 0
    func next() -> TimeInterval { lock.withLock { time += 1; return time } }
}
@MainActor private func sites(_ m: AppModel) -> [String] { m.accounts.map(\.site).sorted() }
@MainActor private func close(_ m: AppModel) async throws {
    for _ in 0..<600 where m.refreshing { try await Task.sleep(for:.milliseconds(5)) }
    m.lock()
    try await Task.sleep(for:.milliseconds(30))
}
private func message(_ body: () async throws -> Void) async -> String? {
    do { try await body(); return nil } catch { return (error as? LockProblem).map { "\($0)" } ?? error.localizedDescription }
}
private func finding(_ cloud: PhoneCloud) async -> CloudFinding? {
    for await each in cloud.search() where each != .looking { return each }
    return nil
}
// Everything a person could try without the password.
@MainActor private func showsNothing(_ m: AppModel,_ when: String) async throws {
    try expect(m.accounts.isEmpty && m.results.isEmpty && !m.isOpen,"\(when): \(sites(m)) can be seen")
    try expect(m.trash.isEmpty,"\(when): the trash can be seen")
    let deleted = TrashItem(demoAccount("Harbor"),daysLeft:30)
    try await refuses("\(when): an account was put back") { try await m.putBack(deleted) }
    try await refuses("\(when): an account was deleted for good") { try await m.erase([deleted]) }
    let secret = await m.backupPassword()
    try expect(secret == nil,"\(when): the Recovery Key was shown")
    try await refuses("\(when): a backup was exported") { _ = try await m.exportBackup("demo-file-password","demo-file-password") }
    try await refuses("\(when): iCloud was turned off") { try await m.turnOffCloud() }
    try await refuses("\(when): an account was added") { try await m.add(demoAccount("Dummy")) }
    await m.showSetupQR(demoAccount("Harbor"))
    try expect(m.sheet == nil,"\(when): a setup QR was shown")
}

enum FaceTests { @MainActor static func run() async {
    let unopenable = NSError(domain:"CryptoTokenKit",code:-3)

    await test("T-40 a new face opens nothing with the passcode alone") {
        let phone = try await Owned.new()
        try await phone.connected()
        phone.face = "owner and thief"
        let (service,_) = phone.start()
        try await service.clearLockout()        // the passcode
        do { _ = try await service.open("test"); throw Failed(message:"opened") } catch is FaceChanged {}
    }
    await test("T-140 nothing is in reach until the password of this vault is given") {
        let phone = try await Owned.new()
        try await phone.connected()
        for face in ["owner and thief","thief",""] {        // added, set up again, and no answer from iOS
            phone.face = face
            let m = try await phone.app()
            try expect(m.phase == .locked(.newFace),"\(face): \(m.phase)")
            try await showsNothing(m,"asked")
            m.moved(to:.background); m.moved(to:.active)        // gone to fetch the password, and back
            for _ in 0..<400 where m.phase != .locked(.newFace) { try await Task.sleep(for:.milliseconds(5)) }
            try await showsNothing(m,"after leaving")
            m.moved(to:.background)
            try await m.prove(password)                         // the way in was dropped with the lock
            try await Task.sleep(for:.milliseconds(30))
        }
        phone.face = "owner"                // the added face was removed again
        let m = try await phone.app()
        try expect(sites(m) == ["Harbor"],"the old enrollment no longer opens: \(m.phase)")
    }
    await test("T-271 a finger added to an iPad opens nothing until the password is given") {
        Device.isPad = true
        defer { Device.isPad = false }
        let pad = try await Owned.new()
        try await pad.connected()
        pad.face = "the owner's finger and another"
        let m = try await pad.app()
        try expect(m.phase == .locked(.newFace) && m.unlockName == "Touch ID","\(m.phase), \(m.unlockName)")
        try await showsNothing(m,"asked")
        try expect(LockProblem.newFace.words(m.unlockName)?.title == "Touch ID changed on this iPad","\(LockProblem.newFace.words(m.unlockName)?.title ?? "")")
        try await refuses("a wrong password was taken") { try await m.prove(planted) }
        try await showsNothing(m,"after a wrong password")
        try await m.prove(password)
        try expect(sites(m) == ["Harbor"],"the right password gave \(sites(m))")
        try await close(m)
        let next = try await pad.app()
        try expect(sites(next) == ["Harbor"],"asked again for the same fingers: \(next.phase)")
    }
    await test("T-140 the trash waits for the password too") {
        let phone = try await Owned.new()
        try await phone.connected()
        let before = try await phone.app()
        try await before.add(demoAccount("Juniper"))
        try await before.remove(before.accounts.first { $0.site == "Juniper" }!)
        try expect(before.trash.map(\.account.site) == ["Juniper"],"nothing was deleted, so this proves nothing")
        try await close(before)
        let files = try ["vault.v1","trash.v1"].map { try Data(contentsOf:phone.folder.appendingPathComponent($0)) }
        phone.face = "owner and thief"
        let m = try await phone.app()
        try await showsNothing(m,"asked")
        try await refuses("a wrong password") { try await m.prove(planted) }
        try await showsNothing(m,"after a wrong password")
        try expect(try ["vault.v1","trash.v1"].map { try Data(contentsOf:phone.folder.appendingPathComponent($0)) } == files,"a file changed")
        try await m.prove(password)
        try expect(m.trash.map(\.account.site) == ["Juniper"],"the owner's trash is gone: \(m.trash.count)")
        try await m.putBack(m.trash[0])
        try expect(sites(m) == ["Harbor","Juniper"],"not put back: \(sites(m))")
    }
    // The password of some file in iCloud is no proof. Anybody can put one there.
    await test("T-140 the password of another iCloud file does not open this vault") {
        let phone = try await Owned.new()
        try await phone.connected()
        try phone.mac("Planted",planted)
        phone.shared = CloudKey(password:planted,salt:salt)
        phone.face = "thief"
        let m = try await phone.app()
        try expect(await message { try await m.prove(planted) } == FaceGuard.wrong,"accepted")
        try await showsNothing(m,"a planted password")
        try await m.prove(password)
        try expect(m.isOpen && m.accounts.contains { $0.site == "Harbor" },"its own password does not open it: \(m.phase) \(sites(m))")
    }
    await test("T-141 the password once, and the new enrollment is the trusted one") {
        let phone = try await Owned.new()
        try await phone.connected()
        phone.face = "new glasses"
        let m = try await phone.app()
        try await m.prove(password)
        try expect(sites(m) == ["Harbor"] && m.syncing,"not open: \(m.phase)")
        try await close(m)
        let next = try await phone.app()
        try expect(sites(next) == ["Harbor"],"asked again: \(next.phase)")
        let shown = await next.backupPassword()
        try expect(shown == password,"the sensitive pages refuse")
        try await close(next)
        try phone.reinstall()               // and one tap connects again
        let again = try await phone.app()
        try await again.connect(password:nil)
        try expect(sites(again) == ["Harbor"],"one tap no longer connects")
        try await close(again)
        phone.face = "owner"                // the old enrollment is not trusted beside the new one
        let old = try await phone.app()
        try expect(old.phase == .locked(.newFace),"two enrollments are trusted")
    }
    await test("T-141 a Keychain that cannot be written asks once per start, never in circles") {
        let phone = try await Owned.new()
        try await phone.connected()
        (phone.face,phone.forgetful) = ("new glasses",true)
        let m = try await phone.app()
        try await m.prove(password)
        let shown = await m.backupPassword()
        try expect(m.isOpen && shown == password,"locked out by the next question: \(m.phase)")
        try await close(m)
        await m.unlock()
        try expect(m.isOpen,"asked twice in one start")
        try await close(m)
        let next = try await phone.app()
        try expect(next.phase == .locked(.newFace),"trusted without being remembered")
    }
    await test("T-142 the password as people type and paste it") {
        for typed in [password,password.lowercased()," \(password)\n",password.replacingOccurrences(of:"-",with:""),password.lowercased().replacingOccurrences(of:"-",with:" ")] {
            let phone = try await Owned.new()
            try await phone.connected()
            phone.face = "new glasses"
            let m = try await phone.app()
            try await m.prove(typed)
            try expect(m.isOpen,"\(typed) is not understood")
            try await close(m)
        }
        // The same on the Connect page, also before the first file has arrived.
        for files in [true,false] {
            let phone = try await Owned.new()
            if files { try phone.mac() } else { phone.shared = CloudKey(password:password,salt:salt) }
            let state = try await phone.start().cloud.join(password:password.lowercased().replacingOccurrences(of:"-",with:" "))
            try expect(state.password == password,"\(files ? "with" : "without") files: not understood")
            try expect(await message { _ = try await phone.start().cloud.join(password:planted) } == CloudWords.wrong,"\(files ? "with" : "without") files: a wrong one is not called wrong")
        }
    }
    await test("T-143 a wrong password loses nothing, and the next try still works") {
        let phone = try await Owned.new()
        try await phone.connected()
        phone.face = "new glasses"
        let before = try Data(contentsOf:phone.file), record = phone.record
        let m = try await phone.app()
        for wrong in ["","  ","wrong",planted,String(password.dropLast()),password+"X",String(repeating:"x",count:5000)] {
            try expect(await message { try await m.prove(wrong) } == FaceGuard.wrong,"\(wrong.prefix(40)): accepted, or no reason given")
            try expect(m.phase == .locked(.newFace) && m.accounts.isEmpty,"\(wrong.prefix(40)): \(m.phase)")
        }
        try expect(try Data(contentsOf:phone.file) == before && phone.record == record,"a wrong password changed something")
        try await m.prove(password)
        try expect(sites(m) == ["Harbor"],"the right one no longer opens it")
    }
    await test("T-144 a vault from before this check opens and is remembered") {
        let phone = try await Owned.new()
        try await phone.connected()
        phone.record = nil
        let m = try await phone.app()
        try expect(sites(m) == ["Harbor"],"an update locked the owner out: \(m.phase)")
        try expect(phone.record?.vault == Data("owner".utf8) && phone.record?.shared.face == Data("owner".utf8),"not remembered")
        try await close(m)
        phone.face = "thief"
        let next = try await phone.app()
        try expect(next.phase == .locked(.newFace),"not checked after that")
        // A Keychain that gives no answer is not an empty one.
        phone.broken = true
        phone.face = "owner"
        let odd = try await phone.app()
        try expect(odd.phase == .locked(.faceUnread) && odd.accounts.isEmpty,"opened without knowing: \(odd.phase)")
        phone.broken = false
        await odd.unlock()
        try expect(sites(odd) == ["Harbor"],"the next try does not open it")
        // Something unreadable in the Keychain asks for the password. It must not lock the owner out.
        let damaged = FaceRecord.read(Data("damaged".utf8))
        try expect(damaged.vault != Data() && damaged != FaceRecord.read(try JSONEncoder().encode(phone.record)),"a damaged record is trusted")
        try expect(FaceRecord.read(try JSONEncoder().encode(phone.record)) == phone.record,"a good record does not come back")
    }
    await test("T-145 without iCloud a change waits one hour, then opens") {
        let phone = try await Owned.new()
        try await phone.alone()
        let before = try Data(contentsOf:phone.file)
        phone.face = "new glasses"
        let m = try await phone.app()
        try expect(m.phase == .locked(.newFaceWaits(60)),"\(m.phase)")
        try await showsNothing(m,"waiting")
        phone.time += 3599
        let late = try await phone.app()                // closing the app does not start the hour again
        try expect(late.phase == .locked(.newFaceWaits(1)),"\(late.phase)")
        try expect(try Data(contentsOf:phone.file) == before,"waiting changed the file")
        phone.time += 1
        await late.unlock()
        try expect(sites(late) == ["Juniper"],"still locked after the hour: \(late.phase)")
        try await close(late)
        let next = try await phone.app()
        try expect(next.isOpen,"waits again: \(next.phase)")
        try await close(next)
        // Another change, another hour.
        phone.face = "thief"
        phone.time += 9000
        let again = try await phone.app()
        try expect(again.phase == .locked(.newFaceWaits(60)),"an old wait counted: \(again.phase)")
        phone.time += 3000
        phone.face = "thief and friend"
        let third = try await phone.app()
        try expect(third.phase == .locked(.newFaceWaits(60)),"the wait of another face counted: \(third.phase)")
        phone.face = "new glasses"
        let back = try await phone.app()
        try expect(back.isOpen && phone.record?.wait == nil,"the trusted face has to wait too")
    }
    await test("T-146 a restart makes the hour longer, never shorter") {
        let phone = try await Owned.new()
        try await phone.alone()
        phone.face = "thief"
        for start in [5000.0,20] {          // the phone had been on for a long time, or only just
            phone.time = start
            phone.record?.wait = nil
            _ = try await phone.app()
            phone.time = 10                 // restarted
            let m = try await phone.app()
            try expect(m.phase == .locked(.newFaceWaits(60)),"\(m.phase)")
            phone.time = 3600               // not yet an hour since
            let early = try await phone.app()
            try expect(early.phase == .locked(.newFaceWaits(1)),"\(early.phase)")
            phone.time = 3610
            let open = try await phone.app()
            try expect(open.isOpen,"never opens: \(open.phase)")
            try await close(open)
            phone.record?.vault = Data("owner".utf8)
        }
        // Anybody can set the wall clock in Settings, so it must not be asked.
        let code = try source("FaceGuard.swift")
        try expect(code.contains("CLOCK_MONOTONIC_RAW") && !code.contains("Date("),"the hour follows a clock that can be set")
    }
    await test("T-147 a face enrolled during a visit locks the app at the next question") {
        let phone = try await Owned.new()
        try await phone.connected()
        let m = try await phone.app()
        try expect(m.isOpen,"not open")
        phone.face = "owner and thief"
        let secret = await m.backupPassword()
        try expect(secret == nil && m.accounts.isEmpty && !m.isOpen,"the password was shown, or the codes stay")
        for _ in 0..<400 where m.phase != .locked(.newFace) { try await Task.sleep(for:.milliseconds(5)) }
        try expect(m.phase == .locked(.newFace) && m.notice == nil,"\(m.phase)")
        try await m.prove(password)
        let shown = await m.backupPassword()
        try expect(shown == password,"still refused")
    }
    await test("T-148 what is remembered stays on this phone and says nothing about the password") {
        let code = try source("FaceGuard.swift").filter { !$0.isWhitespace }
        try expect(code.contains("kSecAttrAccessible]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly") && code.contains("kSecAttrSynchronizable:false"),"it may leave the phone")
        // Deleting first would leave a moment without it, and nothing remembered means trusted.
        try expect(!code.contains("SecItemDelete"),"it can be deleted")
        try expect(code.contains("#if!TESTING"),"tests can reach the real Keychain")
        let phone = try await Owned.new()
        try await phone.connected()
        phone.face = "new glasses"
        let m = try await phone.app()
        try await m.prove(password)
        let kept = String(decoding:try JSONEncoder().encode(phone.record),as:UTF8.self)
        try expect(phone.record?.shared.password != nil && !kept.contains("FACEA") && !kept.contains(Data(password.utf8).base64EncodedString()),"the password is in it")
        // Paired watches and Macs have a value of their own. Pairing one is not a new face.
        try expect(code.contains("domainState.biometry.stateHash"),"something else than the faces is compared")
    }
    await test("T-152 after a change one tap takes nothing from iCloud Keychain") {
        for files in [true,false] {
            let phone = try await Owned.new()
            try await phone.connected()
            try phone.reinstall()
            if !files { Cloud.scratch = try scratchFolder() }
            let same = await finding(phone.start().cloud)
            try expect(same == .ready(files ? 2 : 0),"the owner is asked too: \(String(describing:same))")
            phone.face = "thief"
            let (_,cloud) = phone.start(), found = await finding(cloud)
            try expect(found == .asksPassword(files ? 2 : 0),"the page offers \(String(describing:found))")
            let m = try await phone.app()
            try expect(await message { try await m.connect(password:nil) } == "\(LockProblem.newFace)","connected, or no reason given")
            try expect(m.phase == .welcome && !FileManager.default.fileExists(atPath:phone.file.path),"a vault was made")
            try await m.connect(password:password)
            try expect(m.isOpen && sites(m) == (files ? ["Harbor"] : []),"the typed one does not connect: \(sites(m))")
            try await close(m)
        }
        // Face ID that cannot be asked is a problem of its own, with its own way out.
        let phone = try await Owned.new()
        try await phone.connected()
        try phone.reinstall()
        phone.unusable = .lockedOut
        let (_,cloud) = phone.start(), found = await finding(cloud)
        try expect(found == .ready(2),"too many tries look like a new face: \(String(describing:found))")
        try expect(await message { _ = try await cloud.join(password:nil) } == "\(LockProblem.lockedOut)","the passcode is not offered")
    }
    // The whole way round, as somebody would try it.
    await test("T-153 a new vault gives a new face no right to iCloud") {
        for way in ["install again","start again","unopenable"] {
            let phone = try await Owned.new()
            try await phone.connected()
            phone.face = "thief"
            if way == "install again" { try phone.reinstall() } else {
                if way == "unopenable" { phone.keyProblem = unopenable }
                let m = try await phone.app()
                await m.startAgain()
                phone.keyProblem = nil
                try expect(m.phase == .welcome,"\(way): \(m.phase)")
                let kept = try FileManager.default.contentsOfDirectory(atPath:phone.folder.path)
                try expect(kept.contains { $0.hasPrefix("vault.old-") },"\(way): the old vault is gone")
            }
            var m = try await phone.app()
            try await m.add(demoAccount("Dummy"))
            try await close(m)
            m = try await phone.app()
            try expect(sites(m) == ["Dummy"],"\(way): the new vault does not open: \(m.phase)")
            let first = m
            try expect(await message { try await first.connect(password:nil) } == "\(LockProblem.newFace)","\(way): one tap connected")
            try await refuses("\(way): a second password was made") { try await first.startNewBackup() }
            try expect(sites(m) == ["Dummy"],"\(way): \(sites(m))")
            // The thief knows the password of a file that the thief put there.
            try phone.mac("Planted",planted)
            try await m.connect(password:planted)
            try expect(sites(m) == ["Dummy","Planted"],"\(way): \(sites(m))")
            try await close(m)
            try phone.reinstall()
            m = try await phone.app()
            let second = m
            try expect(await message { try await second.connect(password:nil) } == "\(LockProblem.newFace)","\(way): the planted password bought the real one")
            try expect(m.accounts.isEmpty,"\(way): \(sites(m))")
            try await m.connect(password:password)
            try expect(sites(m).contains("Harbor"),"\(way): the owner's password does not connect")
            try await close(m)
        }
    }
    await test("T-153 the hour of a vault without iCloud gives no right to iCloud either") {
        let phone = try await Owned.new()
        try await phone.alone()
        try phone.mac()                     // the Macs sync, this phone never did
        phone.face = "thief"
        _ = try await phone.app()
        phone.time += 3600
        let m = try await phone.app()
        try expect(sites(m) == ["Juniper"],"\(m.phase)")
        try expect(await message { try await m.connect(password:nil) } == "\(LockProblem.newFace)","one tap connected")
        try expect(sites(m) == ["Juniper"],"\(sites(m))")
    }
    await test("T-160 no answer about the faces never offers to give up a healthy vault") {
        let phone = try await Owned.new()
        try await phone.connected()
        let before = try Data(contentsOf:phone.file)
        phone.broken = true
        let m = try await phone.app()
        guard case .locked(let problem?) = m.phase else { throw Failed(message:"\(m.phase)") }
        try expect(!problem.mayStartAgain && problem.step == .again,"\(problem) offers Start Again")
        await m.startAgain()
        try expect(try Data(contentsOf:phone.file) == before && m.phase == .locked(problem),"the vault was set aside")
        try expect(await message { _ = try await phone.start().cloud.join(password:nil) } == "\(problem)","the Connect page offers it")
        // The same when Face ID itself gives an odd answer to that question.
        try expect(try source("FaceGuard.swift").components(separatedBy:".notNow").count == 1,"an odd answer about the faces becomes another problem")
        phone.broken = false
        await m.unlock()
        try expect(sites(m) == ["Harbor"],"trying again does not open it: \(m.phase)")
    }
    // Proof of one password, in the moment when the Keychain cannot say what was trusted before.
    await test("T-153 an unreadable Keychain does not make a typed password count for every other") {
        let phone = try await Owned.new()
        try await phone.connected()
        phone.face = "thief"
        try phone.reinstall()
        try phone.mac("Planted",planted)
        var m = try await phone.app()
        try await m.connect(password:planted)       // the thief's own vault, with a known password
        try await close(m)
        phone.face = "thief with glasses"
        m = try await phone.app()
        try expect(m.phase == .locked(.newFace),"\(m.phase)")
        phone.broken = true
        try await m.prove(planted)
        try expect(m.isOpen,"its own password does not open it")
        phone.broken = false
        try await close(m)
        try phone.reinstall()
        m = try await phone.app()
        let last = m
        try expect(await message { try await last.connect(password:nil) } == "\(LockProblem.newFace)","one tap took the owner's password")
        try expect(!sites(m).contains("Harbor"),"\(sites(m))")
    }
    // Apple Passwords opens with every enrolled face and with the passcode, so it gives a thief the way in.
    await test("T-159 no page before unlocking says where on this iPhone the password may be") {
        let pages = [LockProblem.newFace.words("Face ID")?.text,CloudFinding.asksPassword(2).text,CloudFinding.needsPassword(2).text]
        for text in pages.compactMap({ $0 }) { try expect(!text.lowercased().contains("password manager") && text.contains("Your Mac shows it"),text) }
        // An iPad's owner may have no Mac. The iPhone is no more on the iPad than the Mac is.
        Device.isPad = true
        let wide = [LockProblem.newFace.words("Touch ID")?.text,CloudFinding.asksPassword(2).text,CloudFinding.needsPassword(2).text]
        Device.isPad = false
        for text in wide.compactMap({ $0 }) { try expect(!text.lowercased().contains("password manager") && text.contains("Your Mac or iPhone shows it") && !text.contains("this iPad shows"),text) }
        // And who is told to store a password hears where not to.
        var told = 0
        for (file,count) in [("Logic/AppModel.swift",1),("Setup/RecoveryKeyView.swift",1),("Vault/ExportBackupView.swift",0)] {
            let code = try source("../"+file)
            for line in code.split(separator:"\n") where line.contains("a password manager that has its own password") {
                try expect(line.contains("Apple Passwords"),"\(file): \(line)"); told += 1
            }
            try expect(told >= count && !code.contains("tore it in your password manager") && !code.contains("a copy in your password manager") && !code.contains("tore the password in your password manager"),"\(file) points to any password manager")
            told = 0
        }
    }
    await test("T-155 the first Recovery Key comes with the advice to keep it") {
        @MainActor func advised(_ m: AppModel) async throws -> Bool {
            for _ in 0..<240 where m.notice == nil { try await Task.sleep(for:.milliseconds(5)) }
            return m.notice?.text.contains("Show Recovery Key") == true
        }
        let phone = try await Owned.new(), m = try await phone.app()
        try await m.startNewBackup()
        try expect(m.isOpen && m.notice == nil,"an alert on a page that is closing ends the app")
        m.lock()                                // gone before anybody could read it
        var now = try await advised(m)
        try expect(!now,"shown over the lock screen")
        for start in 1...2 {                    // closed without an answer, so it comes again
            let next = try await phone.app()
            now = try await advised(next)
            try expect(next.isOpen && now,"start \(start): said \(next.notice?.text ?? "nothing")")
            if start == 2, let shown = next.notice { next.dismiss(shown) }
            try await close(next)
        }
        let last = try await phone.app()
        now = try await advised(last)
        try expect(last.isOpen && !now,"said again after the answer")
        // Who connects to other devices can look it up there.
        let other = try await Owned.new()
        try await other.connected()
        let joined = try await other.app()
        now = try await advised(joined)
        try expect(!now,"said without a new password")
    }
    for k in ["cloudOn","cloudLast","cloudTrouble","cloudDeclined","cloudExpecting","passwordAdvice"] { UserDefaults.standard.removeObject(forKey:k) }
} }

private func source(_ name: String) throws -> String {
    try String(contentsOfFile:(ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? "")+"/iOS/App/Logic/"+name,encoding:.utf8)
}
