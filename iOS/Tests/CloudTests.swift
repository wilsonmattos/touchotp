import CryptoKit
import Foundation

// iCloud is a scratch folder here, other devices are written by the shared code,
// and the Keychain is the small box below.

private let macPassword = "DEMA2-DEMB3-DEMC4-DEMD5-DEME6-DEMF7"
private let oddPassword = "ODDA2-ODDB3-ODDC4-ODDD5-ODDE6-ODDF7"
private let salt = Data(SHA256.hash(data:Data("cloud-tests".utf8)))
// Deriving a key takes a moment, so each one is made once.
private let macKey = try! Backup.derive(macPassword,salt:salt).withUnsafeBytes { Data($0) }
private let oddKey = try! Backup.derive(oddPassword,salt:salt).withUnsafeBytes { Data($0) }
private func macState() -> SyncState { SyncState(password:macPassword,salt:salt,key:macKey) }
private func oddState() -> SyncState { SyncState(password:oddPassword,salt:salt,key:oddKey) }

// Everything the pretend phone can see besides the folder.
private final class Outside: @unchecked Sendable {
    private let lock = NSLock()
    private var _key: CloudKey?, _shared: [String] = [], _asked: [String] = [], _listed: Set<String> = []
    private var _late: Set<String> = [], _signedIn = true, _gathered = true, _time: TimeInterval = 0, _step: TimeInterval = 1, _looks = 0, _stopsAfter = Int.max, _watching = 0
    private var _report: (@Sendable (Set<String>,Bool) -> Void)?, _queue: DispatchQueue?
    private func locked<T>(_ work: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return work() }

    var key: CloudKey? { get { locked { _key } } set { locked { _key = newValue } } }
    var shared: [String] { locked { _shared } }                 // passwords given to the Keychain
    var asked: [String] { locked { _asked } }                   // downloads asked for
    var watching: Int { locked { _watching } }
    var signedIn: Bool { get { locked { _signedIn } } set { locked { _signedIn = newValue } } }
    var step: TimeInterval { get { locked { _step } } set { locked { _step = newValue } } }
    var looks: Int { locked { _looks } }
    var stopsAfter: Int { get { locked { _stopsAfter } } set { locked { _stopsAfter = newValue } } }
    var late: Set<String> { get { locked { _late } } set { locked { _late = newValue } } }    // here, but not downloaded
    // What iCloud's own list says. The folder may not show it.
    func list(_ names: Set<String>,gathered: Bool = true) {
        let (queue,report) = locked { _listed = names; _gathered = gathered; return (_queue,_report) }
        queue?.sync { report?(names,gathered) }
    }
    func phone(limit: TimeInterval = 1) -> PhoneCloud {
        let keys = CloudKeys(load:{ self.key },share:{ state in
            self.locked {
                self._shared.append(state.password)
                if let now = self._key { return now.password == state.password }
                self._key = CloudKey(password:state.password,salt:state.salt)
                return true
            }
        })
        var sight = CloudSight(signedIn:{ self.signedIn },watch:{ queue,report in
            let (names,done) = self.locked { self._queue = queue; self._report = report; self._watching += 1; return (self._listed,self._gathered) }
            report(names,done)
            return { self.locked { self._watching -= 1; self._report = nil } }
        })
        let real = sight.copy
        sight.copy = { self.late.contains($0.lastPathComponent) ? .missing : real($0) }
        sight.fetch = { url in self.locked { self._asked.append(url.lastPathComponent) } }
        // Each look at the clock is one second later, so ten seconds pass at once.
        return PhoneCloud(keys:keys,sight:sight,clock:{ self.locked {
            self._looks += 1
            if self._looks <= self._stopsAfter { self._time += self._step }
            return self._time
        } },pace:0.005,limit:limit)
    }
}

// Starts from nothing every time: the folder and the settings are shared by all tests.
private func fresh() throws -> (Outside,URL) {
    let folder = try scratchFolder()
    forget()
    Cloud.scratch = folder
    return (Outside(),folder)
}
private func forget() {
    Cloud.scratchIsMissing = false
    for k in ["cloudOn","cloudLast","cloudTrouble","cloudDeclined","cloudExpecting","look","websiteIcons"] { UserDefaults.standard.removeObject(forKey:k) }
}
// A Mac writes its file with the shared code. Returns the file's name.
@discardableResult private func mac(_ state: SyncState,_ sites: String...) throws -> String {
    let accounts = sites.map { demoAccount($0) }
    return try mac(VaultBody(accounts:accounts,sync:Sync.record(accounts,over:[],in:state)))
}
@discardableResult private func mac(_ body: VaultBody) throws -> String {
    Cloud.push(body)
    if let problem = Cloud.problem { throw Failed(message:"the pretend Mac could not write: \(problem)") }
    for k in ["cloudLast","cloudTrouble"] { UserDefaults.standard.removeObject(forKey:k) }      // that was not the phone
    return Cloud.folder.file(body.sync!.device).lastPathComponent
}
private func first(_ cloud: PhoneCloud) async -> CloudFinding? {
    for await finding in cloud.search() { return finding }
    return nil
}
private func reaches(_ cloud: PhoneCloud,_ wanted: CloudFinding) async throws {
    let reader = Task { () -> [CloudFinding] in
        var seen: [CloudFinding] = []
        for await finding in cloud.search() { seen.append(finding); if finding == wanted { break } }
        return seen
    }
    let limit = Task { try await Task.sleep(for:.seconds(5)); reader.cancel() }
    let seen = await reader.value
    limit.cancel()
    try expect(seen.last == wanted,"never said \(wanted), only \(seen)")
}
private func message(_ work: () async throws -> Void) async -> String? {
    do { try await work(); return nil } catch { return error.localizedDescription }
}
private func contents(_ folder: URL) throws -> [String:Data] {
    var all: [String:Data] = [:]
    for path in try FileManager.default.subpathsOfDirectory(atPath:folder.path) {
        if let data = FileManager.default.contents(atPath:folder.appendingPathComponent(path).path) { all[path] = data }
    }
    return all
}

enum CloudTests { @MainActor static func run() async {
    defer { forget() }
    await test("T-89 no password is made before somebody says that no other device uses TouchOTP") {
        let (outside,folder) = try fresh()
        let cloud = outside.phone()
        try await reaches(cloud,.nothing)
        try await refuses("connected to nothing") { _ = try await cloud.join(password:nil) }
        try await refuses("made a password without the answer") { _ = try await cloud.startNew(noOtherDevice:false) }
        try expect(try contents(folder).isEmpty && outside.shared.isEmpty,"something was written while looking")
        let made = try await cloud.startNew(noOtherDevice:true)
        try Backup.checkRecoveryKey(made.password)
        try expect(made.key == (try Backup.derive(made.password,salt:made.salt).withUnsafeBytes { Data($0) }),"the key does not fit")
        try expect(outside.shared.isEmpty,"the password was shared before the vault was saved")
    }
    await test("T-89 the answer does not help when iCloud knows better by then") {
        for what in ["password","file","placeholder","list","own file"] {
            let (outside,folder) = try fresh()
            let cloud = outside.phone()
            try await reaches(cloud,.nothing)
            switch what {
            case "password": outside.key = CloudKey(password:macPassword,salt:salt)
            case "file": try mac(macState(),"Harbor")
            case "placeholder": try Data().write(to:folder.appendingPathComponent(".TouchOTP-1A2B3C4D.touchotp.icloud"))
            case "list": outside.list(["TouchOTP-1A2B3C4D.touchotp"])
            default:
                let state = macState()
                await cloud.send(VaultBody(accounts:[demoAccount("Harbor")],sync:state))
            }
            let said = await message { _ = try await cloud.startNew(noOtherDevice:true) }
            try expect(said == CloudWords.taken,"\(what): \(said ?? "made a second password")")
        }
        let (outside,_) = try fresh()
        outside.list([],gathered:false)
        let said = await message { _ = try await outside.phone().startNew(noOtherDevice:true) }
        try expect(said == CloudWords.slow,"without an answer from iCloud: \(said ?? "made a password")")
    }
    await test("T-90 nothing is said only after the first full answer and ten seconds") {
        try expect(CloudKnown.patience == 10,"patience is \(CloudKnown.patience)")
        try expect(cloudFinding(CloudKnown(gathered:false,looked:600)) == .looking,"spoke before iCloud answered")
        try expect(cloudFinding(CloudKnown(gathered:true,looked:9.9)) == .looking,"spoke too early")
        try expect(cloudFinding(CloudKnown(gathered:true,looked:10)) == .nothing,"never speaks")
        try expect(CloudFinding.nothing.title == "Nothing in iCloud yet","the title is \(CloudFinding.nothing.title)")
        let (outside,_) = try fresh()
        outside.list([],gathered:false)
        let cloud = outside.phone()
        let early = Task { () -> [CloudFinding] in
            var seen: [CloudFinding] = []
            for await finding in cloud.search() { seen.append(finding); if finding == .nothing { break } }
            return seen
        }
        try await Task.sleep(for:.milliseconds(200))        // far more than ten pretend seconds
        outside.list([],gathered:true)
        let seen = await early.value
        try expect(seen == [.looking,.nothing],"said \(seen)")
        // iOS pauses apps. An hour asleep is not an hour of looking.
        let (paused,_) = try fresh()
        paused.step = 3600
        paused.stopsAfter = 3           // looks, and after that no time passes
        let cloud2 = paused.phone(), reader = Task { () -> [CloudFinding] in
            var seen: [CloudFinding] = []
            for await finding in cloud2.search() { seen.append(finding) }
            return seen
        }
        for _ in 0..<1000 where paused.looks < 10 { try await Task.sleep(for:.milliseconds(5)) }
        reader.cancel()
        let said = await reader.value
        try expect(paused.looks >= 10 && said == [.looking],"being asleep counted as looking: \(said)")
    }
    await test("T-91 a password that arrives before the files connects with the same password") {
        let (outside,_) = try fresh()
        let cloud = outside.phone()
        outside.list([],gathered:false)
        outside.key = CloudKey(password:macPassword,salt:salt)
        // Not before iCloud's whole list: it may show that this key was replaced (T-576).
        let found = await first(cloud), said = await message { _ = try await cloud.join(password:nil) }
        try expect(found == .looking && said == CloudWords.slow,"said \(String(describing:found)) and \(said ?? "connected") before the list was complete")
        outside.list([])
        try await reaches(cloud,.ready(0))
        try expect(CloudFinding.ready(0).title != CloudFinding.ready(1).title && CloudFinding.ready(0).text != CloudFinding.ready(1).text,"says the accounts are here")
        let state = try await cloud.join(password:nil)
        try expect(state.password == macPassword && state.salt == salt && state.key == macKey,"not the Macs' password")
        await cloud.connected(state)
        try mac(macState(),"Harbor")
        let bodies = await cloud.others(state), status = await cloud.status()
        try expect(bodies.flatMap(\.accounts).map(\.site) == ["Harbor"],"the late file did not open")
        try expect(status.strangers == 0 && status.problem == nil,"\(status)")
    }
    await test("T-92 files on their way are downloading, never missing") {
        for shared in [false,true] {
            let (outside,_) = try fresh()
            if shared { outside.key = CloudKey(password:macPassword,salt:salt) }
            outside.list(["TouchOTP-1A2B3C4D.touchotp"])            // iCloud names it, the folder does not show it
            let name = try mac(macState(),"Harbor")
            outside.late = [name]                                   // shown, without its contents
            let cloud = outside.phone()
            let found = await first(cloud)
            try expect(found == .downloading(2),"said \(String(describing:found))")
            try expect(Set(outside.asked) == ["TouchOTP-1A2B3C4D.touchotp",name],"asked for \(outside.asked)")
            let said = await message { _ = try await cloud.join(password:oddPassword) }
            try expect(said == CloudWords.downloading,"a wrong password is blamed for a late file: \(said ?? "joined")")
            outside.list([])
            outside.late = []
            try await reaches(cloud,shared ? .ready(1) : .needsPassword(1))
        }
        for n in [1,5] {
            for password in [false,true] { for opens in [false,true] {
                let found = cloudFinding(CloudKnown(files:5,waiting:n,password:password,opens:opens,gathered:true,looked:99))
                try expect(found == .downloading(n),"\(found)")
            } }
        }
    }
    await test("T-92 a late file is waited for, then left for the next time") {
        let (outside,_) = try fresh()
        let state = macState(), name = try mac(macState(),"Harbor")
        outside.late = [name]
        let cloud = outside.phone(limit:20)
        await cloud.connected(state)
        let none = await cloud.others(state)
        try expect(none.isEmpty && outside.asked.contains(name),"asked for \(outside.asked)")
        let during = await cloud.status()
        try expect(during.strangers == 0,"a late file is called a stranger")
        outside.step = 0.01         // now there is time
        let waiting = Task { await cloud.others(state) }
        try await Task.sleep(for:.milliseconds(50))
        outside.late = []
        let bodies = await waiting.value
        try expect(bodies.count == 1,"the file that came in time was not read")
    }
    // The first launch on a new iPhone: the password is here, the file comes later.
    await test("T-136 files that arrive after connecting come in by themselves") {
        let (outside,_) = try fresh()
        outside.key = CloudKey(password:macPassword,salt:salt)
        let cloud = outside.phone(), key = SymmetricKey(size:.bits256), folder = try scratchFolder()
        let blank = DeviceFile(version:1,wrapped:Data("not a real key".utf8),peer:Data(repeating:4,count:65),box:Data())
        let vault = DeviceVaultService(cloud:cloud,folder:folder,check:DeviceCheck(name:{ "Face ID" },face:{ _ in { file in
            guard FileManager.default.fileExists(atPath:file.path) else { return (nil,blank,key) }
            let raw = try readLimited(file)
            return (raw,try JSONDecoder().decode(DeviceFile.self,from:raw),key)
        } },passcode:{ _ in }))
        // What RootView does every five seconds, only faster.
        @MainActor func ticks(_ model: AppModel,_ what: String,_ done: () -> Bool) async throws {
            for _ in 0..<400 { if done() { return }; model.tick(); try await Task.sleep(for:.milliseconds(10)) }
            throw Failed(message:"never happened: \(what)")
        }
        let model = AppModel(Services(vault:vault,cloud:cloud))
        await model.start(); model.moved(to:.active)
        try await model.connect(password:nil)
        try expect(model.isOpen && model.accounts.isEmpty && model.awaitsAccounts,"says that there is nothing to wait for")
        try await ticks(model,"settling") { !model.refreshing }
        try expect(model.awaitsAccounts,"gave up waiting")
        // The app is closed meanwhile. The next start still knows.
        let again = AppModel(Services(vault:vault,cloud:cloud))
        await again.start(); again.moved(to:.active)
        try await ticks(again,"open") { again.isOpen && !again.refreshing }
        try expect(again.awaitsAccounts,"forgot that more is coming")
        let harbor = [demoAccount("Harbor")]
        var theirs = VaultBody(accounts:harbor,sync:Sync.record(harbor,over:[],in:macState()))
        let name = try mac(theirs)
        outside.late = [name]
        try await ticks(again,"the file on its way") { again.cloud.waiting == 1 }
        try expect(again.accounts.isEmpty && again.awaitsAccounts,"not waiting for a file that iCloud names")
        outside.late = []
        try await ticks(again,"the late accounts") { again.accounts.map(\.site) == ["Harbor"] }
        try expect(!again.awaitsAccounts,"still waiting")
        // And a change on the Mac while the phone is open.
        try await Task.sleep(for:.milliseconds(20))
        theirs = Sync.change(theirs,to:harbor+[demoAccount("Juniper")],now:Trash.now)
        try mac(theirs)
        try await ticks(again,"the change") { again.accounts.contains { $0.site == "Juniper" } }
        try await ticks(again,"the end") { !again.refreshing && !again.cloud.news }
    }
    await test("T-93 hidden placeholder names count as TouchOTP files") {
        for (name,wanted) in [(".TouchOTP-1A2B3C4D.touchotp.icloud","TouchOTP-1A2B3C4D.touchotp"),("TouchOTP-1A2B3C4D.touchotp","TouchOTP-1A2B3C4D.touchotp"),
                              ("TouchOTP-1A2B3C4D-2026-12-16.touchotp",nil),(".TouchOTP-1A2B3C4D-2026-12-16.touchotp.icloud",nil),
                              ("TouchOTP-1765933200.touchotp",nil),("TouchOTP-1A2B3C4D 2.touchotp",nil),("TouchOTP-1A2B3C4D.txt",nil),
                              (".icloud",nil),("History",nil),(".DS_Store",nil),("",nil)] as [(String,String?)] {
            try expect(deviceFileName(name) == wanted,"\(name) is \(deviceFileName(name) ?? "nothing")")
        }
        let (outside,folder) = try fresh()
        try Data().write(to:folder.appendingPathComponent(".TouchOTP-1A2B3C4D.touchotp.icloud"))
        try Data().write(to:folder.appendingPathComponent("TouchOTP-1765933200.touchotp"))
        let found = await first(outside.phone())
        try expect(found == .downloading(1),"said \(String(describing:found))")
        try expect(outside.asked.first == "TouchOTP-1A2B3C4D.touchotp","asked for \(outside.asked)")
        // The same file twice, by both names, is one device.
        outside.list(["TouchOTP-1A2B3C4D.touchotp"])
        let again = await first(outside.phone())
        try expect(again == .downloading(1),"said \(String(describing:again))")
    }
    await test("T-94 files without their password ask for it, and a pasted one connects") {
        let (outside,_) = try fresh()
        try mac(macState(),"Harbor")
        try mac(macState(),"Juniper")
        let cloud = outside.phone()
        let found = await first(cloud)
        try expect(found == .needsPassword(2),"said \(String(describing:found))")
        let said = await message { _ = try await cloud.join(password:nil) }
        try expect(said == CloudWords.late,said ?? "joined without a password")
        let state = try await cloud.join(password:" \(macPassword)\n")
        try expect(state.password == macPassword && state.key == macKey,"not the Macs' password")
        // Typed from the Mac's screen. The Mac does not let a copy leave it.
        for typed in ["dema2-demb3-demc4-demd5-deme6-demf7","DEMA2 DEMB3 DEMC4 DEMD5 DEME6 DEMF7","DEMA2DEMB3DEMC4DEMD5DEME6DEMF7\n"] {
            let same = try await cloud.join(password:typed)
            try expect(same.password == macPassword && same.key == macKey,"\(typed) is not understood")
        }
        try expect(madePassword("my own long password, with words") == nil && madePassword("dema2") == nil,"changes what is not one of ours")
        for words in [CloudFinding.needsPassword(1).text] { try expect(!words.lowercased().contains("copy it on your mac"),"leads to a button that cannot work") }
        // The same screen moves on by itself when the Keychain catches up.
        var seen: [CloudFinding] = []
        for await finding in cloud.search() {
            seen.append(finding)
            if finding == .needsPassword(2) { outside.key = CloudKey(password:macPassword,salt:salt) } else { break }
        }
        try expect(seen == [.needsPassword(2),.ready(2)],"said \(seen)")
    }
    await test("T-95 a password that opens no file changes nothing") {
        let (outside,folder) = try fresh()
        try mac(macState(),"Harbor")
        let before = try contents(folder)
        for scenario in [DemoScenario.cloudPassword,.full] {        // without a vault, and with one
            let cloud = outside.phone(), vault = DemoVault(scenario,cloud:cloud), had = vault.body
            let model = AppModel(Services(vault:vault,cloud:cloud))
            await model.start()
            await model.unlock()
            for wrong in [oddPassword,"","  ",String(repeating:"x",count:5000)] {
                let said = await message { try await model.connect(password:wrong) }
                try expect(said == CloudWords.wrong,"\(scenario): \(said ?? "connected")")
            }
            try expect(vault.body == had && model.accounts == (had?.accounts ?? []),"the phone changed")
            try expect(vault.exists == (had != nil),"a vault was made")
        }
        try expect(try contents(folder) == before,"iCloud changed")
        try expect(outside.shared.isEmpty && outside.key == nil && !Cloud.enabled && Cloud.updated == nil,"something was noted")
    }
    await test("T-105 a missing iCloud folder is never a finished backup") {
        for gone in ["folder","account"] {
            let (outside,folder) = try fresh()
            let cloud = outside.phone(), state = macState()
            await cloud.connected(state)
            if gone == "folder" { Cloud.scratchIsMissing = true } else { outside.signedIn = false }
            let found = await first(cloud)
            try expect(found == .off,"said \(String(describing:found))")
            for work in [{ _ = try await cloud.join(password:macPassword) },{ _ = try await cloud.startNew(noOtherDevice:true) }] as [() async throws -> Void] {
                let said = await message(work)
                try expect(said == CloudWords.off,said ?? "went ahead without iCloud")
            }
            await cloud.send(VaultBody(accounts:[demoAccount("Harbor")],sync:state))
            let status = await cloud.status()
            try expect(status.on && status.updated == nil && status.problem == CloudWords.off,"\(gone): \(status)")
            try expect(try contents(folder).isEmpty,"something was written")
            // It is still owed once iCloud is back, so the next refresh sends it.
            Cloud.scratchIsMissing = false
            outside.signedIn = true
            let owed = await cloud.status()
            try expect(owed.problem != nil,"the missing update was forgotten")
            await cloud.send(VaultBody(accounts:[demoAccount("Harbor")],sync:state))
            let sent = await cloud.status()
            try expect(sent.problem == nil && sent.updated != nil && sent.devices == 1,"\(sent)")
        }
        // Reading without iCloud also leaves a mark, so a refresh sends again.
        let (outside,_) = try fresh()
        let cloud = outside.phone(), state = macState()
        await cloud.connected(state)
        Cloud.scratchIsMissing = true
        let bodies = await cloud.others(state)
        try expect(bodies.isEmpty && Cloud.problem == CloudWords.off,"\(Cloud.problem ?? "no problem")")
    }
    await test("T-103 an update that could not be written is a problem in Settings") {
        let (outside,folder) = try fresh()
        let cloud = outside.phone(), state = macState()
        await cloud.connected(state)
        try FileManager.default.createDirectory(at:Cloud.folder.file(state.device),withIntermediateDirectories:true)   // in the way
        await cloud.send(VaultBody(accounts:[demoAccount("Harbor")],sync:state))
        let bad = await cloud.status()
        try expect(bad.problem != nil && bad.updated == nil,"\(bad)")
        try FileManager.default.removeItem(at:folder.appendingPathComponent(Cloud.folder.file(state.device).lastPathComponent))
        await cloud.send(VaultBody(accounts:[demoAccount("Harbor")],sync:state))
        let good = await cloud.status()
        try expect(good.problem == nil && good.updated != nil,"\(good)")
    }
    await test("T-107 one dated copy for each day with changes") {
        let (outside,folder) = try fresh()
        let cloud = outside.phone(), state = macState(), history = Cloud.folder.history
        await cloud.connected(state)
        try Cloud.folder.keepDaily(Data("an earlier day".utf8),state.device,day:"2026-01-02")
        let harbor = [demoAccount("Harbor")], one = VaultBody(accounts:harbor,sync:Sync.record(harbor,over:[],in:state))
        for body in [one,Sync.change(one,to:harbor+[demoAccount("Juniper")],now:Trash.now)] { await cloud.send(body) }
        let device = state.device.uuidString.prefix(8)
        let copies = try FileManager.default.contentsOfDirectory(atPath:history.path).sorted()
        try expect(copies == ["TouchOTP-\(device)-2026-01-02.touchotp","TouchOTP-\(device)-\(SyncFolder.day()).touchotp"],"\(copies)")
        let today = try readLimited(history.appendingPathComponent(copies[1]))
        try expect(try Backup.openShared(today,key:SymmetricKey(data:macKey)).accounts.map(\.site) == ["Harbor","Juniper"],"not the newest accounts")
        try expect(try Data(contentsOf:folder.appendingPathComponent("TouchOTP-\(device).touchotp")) == today,"the device file differs")
        let status = await cloud.status()
        try expect(status.devices == 1,"daily copies count as devices: \(status)")
    }
    await test("T-203 our own file counts as sent only with the same trash") {
        let (outside,folder) = try fresh()
        let cloud = outside.phone(), accounts = [demoAccount("Harbor"),demoAccount("Juniper")], now = Trash.began+40*Trash.day
        let before = VaultBody(accounts:accounts,sync:Sync.record(accounts,over:[],in:macState()))
        let deleted = Sync.change(before,to:[accounts[0]],now:now), erased = Sync.erase([accounts[1].id],in:deleted)
        await cloud.connected(before.sync!)
        for body in [before,deleted,erased] {
            try expect(!Cloud.holds(body),"holds something that was never sent")
            await cloud.send(body)
            try expect(Cloud.holds(body),"what was just sent does not count as sent, so it would be sent for good")
        }
        try expect(!Cloud.holds(deleted) && !Cloud.holds(Sync.alone(erased)),"another trash, or no iCloud at all, counts as the same")
        for (path,data) in try contents(folder) where path.hasPrefix("History/") {
            try expect(try Backup.openShared(data,key:SymmetricKey(data:macKey)).trash.isEmpty,"a daily copy holds the trash")
        }
    }
    await test("T-248 our own file is read too, and waited for, but is no other device") {
        let (outside,_) = try fresh()
        let state = macState(), own = try mac(state,"Maple")
        try mac(macState(),"Harbor")
        let cloud = outside.phone()
        await cloud.connected(state)
        let bodies = await cloud.others(state), status = await cloud.status()
        try expect(Set(bodies.flatMap(\.accounts).map(\.site)) == ["Harbor","Maple"],"read \(bodies.flatMap(\.accounts).map(\.site))")
        try expect(status.devices == 2 && status.strangers == 0 && !status.news && status.waiting == 0,"\(status)")
        // iOS took it away to make room. It has to come back before anybody writes a new one.
        outside.late = [own]
        outside.step = 0.01
        let waiting = Task { await cloud.others(state) }
        try await Task.sleep(for:.milliseconds(50))
        try expect(outside.asked.contains(own),"never asked for it")
        outside.late = []
        let again = await waiting.value
        try expect(again.count == 2,"did not wait for it")
        // With another password it is still not a stranger, and proves nothing about the others.
        var next = oddState()
        next.device = state.device
        _ = await cloud.others(next)
        let odd = await cloud.status()
        try expect(odd.strangers == 1,"\(odd)")
    }
    await test("T-253 nothing is sent over our own file before it was read") {
        let (outside,folder) = try fresh()
        let cloud = outside.phone(), accounts = [demoAccount("Harbor"),demoAccount("Juniper")], now = Trash.began+40*Trash.day
        let before = VaultBody(accounts:accounts,sync:Sync.record(accounts,over:[],in:macState()))
        let deleted = Sync.change(before,to:[accounts[0]],now:now), file = Cloud.folder.file(before.sync!.device)
        await cloud.connected(before.sync!)
        await cloud.send(deleted)
        let sent = try Data(contentsOf:file)
        // The trash could not be read. Juniper is now only in that file.
        var less = Sync.change(deleted,to:deleted.accounts+[demoAccount("Cedar")],now:now)
        less.trash = [:]
        await cloud.send(less)
        try expect(try Data(contentsOf:file) == sent,"the last copy of a deleted account is gone")
        let behind = await cloud.status()
        try expect(behind.problem == Cloud.behind,"nobody hears that it was not sent: \(behind)")
        // iCloud took the file away, and only its own list names it.
        let kept = folder.appendingPathComponent("kept")
        try FileManager.default.moveItem(at:file,to:kept)
        outside.list([file.lastPathComponent])
        await cloud.send(less)
        let waits = await cloud.status()
        try expect(!FileManager.default.fileExists(atPath:file.path) && waits.problem == Cloud.waiting && !waits.news,"wrote a new one without asking: \(waits)")
        try expect(outside.asked.contains(file.lastPathComponent),"never asked for it")
        // Once it is here the open app looks again by itself, combines both and sends that.
        try FileManager.default.moveItem(at:kept,to:file)
        let back = await cloud.status()
        try expect(back.news,"the open app never goes on")
        // As every visit does: held first, then the files.
        let stop = await cloud.held(before.sync!), bodies = await cloud.others(before.sync!)
        try expect(stop == nil,"\(stop ?? "")")
        await cloud.send(try Sync.merge(less,with:bodies,now:now))
        let done = await cloud.status(), there = try Backup.openShared(readLimited(file),key:SymmetricKey(data:macKey))
        try expect(done.problem == nil && !done.news && there.trash[accounts[1].id]?.account == accounts[1] && there.accounts.count == 2,"\(done)")
        // Nobody can open this one, so there is nothing to wait for.
        try Data("noise".utf8).write(to:file)
        await cloud.send(less)
        try expect(Cloud.holds(less),"a broken file stops everything")
    }
    await test("T-108 files with a different password are counted") {
        let (outside,_) = try fresh()
        let cloud = outside.phone(), state = macState()
        try mac(macState(),"Harbor")
        try mac(oddState(),"Juniper")
        try mac(oddState(),"Cedar")
        await cloud.connected(state)
        await cloud.send(VaultBody(accounts:[demoAccount("Maple")],sync:state))
        for _ in 0..<2 {        // the second time from memory
            let bodies = await cloud.others(state), status = await cloud.status()
            try expect(bodies.flatMap(\.accounts).map(\.site) == ["Harbor","Maple"],"read \(bodies.flatMap(\.accounts).map(\.site))")
            try expect(status.strangers == 2 && status.devices == 2 && status.on,"\(status)")
        }
        await cloud.disconnected()
        let off = await cloud.status()
        try expect(off == CloudStatus(),"\(off)")
    }
    await test("T-108 reconnecting goes by the files that refused, not by our own") {
        let (outside,_) = try fresh()
        let cloud = outside.phone(), ours = oddState()
        // The split this app must never cause, but has to get out of.
        await cloud.connected(ours)
        await cloud.send(VaultBody(accounts:[demoAccount("Maple")],sync:ours))
        try expect(outside.key?.password == oddPassword,"not shared")
        try mac(macState(),"Harbor")
        _ = await cloud.others(ours)
        let found = await first(cloud)
        try expect(found == .needsPassword(1),"our own file is proof enough: \(String(describing:found))")
        for password in [nil,oddPassword] {
            let said = await message { _ = try await cloud.join(password:password) }
            try expect(said == (password == nil ? CloudWords.late : CloudWords.wrong),said ?? "joined with our own password again")
        }
        var next = try await cloud.join(password:macPassword)
        next.device = ours.device
        let bodies = await cloud.others(next)
        await cloud.connected(next)
        await cloud.send(VaultBody(accounts:[demoAccount("Maple")],sync:next))
        let status = await cloud.status()
        try expect(bodies.count == 1 && status.strangers == 0 && status.devices == 2 && status.problem == nil,"\(status)")
    }
    await test("T-108 with some files open, reconnecting is about the others") {
        let (outside,_) = try fresh()
        let cloud = outside.phone(), state = macState()
        outside.key = CloudKey(password:macPassword,salt:salt)
        try mac(macState(),"Harbor")
        try mac(oddState(),"Juniper")
        await cloud.connected(state)
        _ = await cloud.others(state)
        let found = await first(cloud)
        try expect(found == .needsPassword(1),"offers the password that is in use already: \(String(describing:found))")
        let other = try await cloud.join(password:oddPassword)
        try expect(other.key == oddKey,"the other file's password is refused")
    }
    await test("T-108 a different password in the Keychain shows before its files do") {
        let (outside,_) = try fresh()
        let cloud = outside.phone(), ours = oddState()
        outside.key = CloudKey(password:macPassword,salt:salt)      // arrived while Face ID was asking
        await cloud.connected(ours)
        await cloud.send(VaultBody(accounts:[demoAccount("Maple")],sync:ours))
        let split = await cloud.status()
        try expect(split.problem == CloudWords.split,"\(split)")
        try await reaches(cloud,.ready(0))
        var next = try await cloud.join(password:nil)
        try expect(next.password == macPassword,"still our own password")
        next.device = ours.device
        await cloud.connected(next)
        await cloud.send(VaultBody(accounts:[demoAccount("Maple")],sync:next))
        let status = await cloud.status()
        try expect(status.problem == nil,"\(status)")
    }
    await test("T-96 iCloud Drive turned off is said first") {
        try expect(cloudFinding(CloudKnown(reachable:false,files:3,password:true,opens:true,gathered:true,looked:99)) == .off,"not off")
        let (outside,_) = try fresh()
        outside.signedIn = false
        let cloud = outside.phone(), found = await first(cloud)
        try expect(found == .off,"said \(String(describing:found))")
        outside.signedIn = true
        try await reaches(cloud,.nothing)       // and it notices when that changes
    }
    await test("T-90 looking stops when nobody reads it") {
        let (outside,_) = try fresh()
        let cloud = outside.phone()
        _ = await first(cloud)
        for _ in 0..<200 where outside.watching > 0 { try await Task.sleep(for:.milliseconds(5)) }
        try expect(outside.watching == 0,"still looking")
        await cloud.connected(macState())
        _ = await first(cloud)
        try await Task.sleep(for:.milliseconds(50))
        try expect(outside.watching == 1,"a connected phone keeps one list: \(outside.watching)")
        await cloud.disconnected()
        try expect(outside.watching == 0,"still looking after turning iCloud off")
    }
} }
