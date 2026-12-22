import Foundation

// Holds an answer back until the test lets it go.
@MainActor private final class Gate {
    private var open: Bool, waiting: [CheckedContinuation<Void,Never>] = []
    private(set) var arrived = 0
    init(open: Bool = true) { self.open = open }
    func pass() async {
        arrived += 1
        if !open { await withCheckedContinuation { waiting.append($0) } }
    }
    func close() { open = false }
    func release() { open = true; waiting.forEach { $0.resume() }; waiting = [] }
}

@MainActor private final class Stage {
    var accounts = [demoAccount("Harbor"),demoAccount("Juniper")]
    var trash: [Account] = []
    var exists = true, syncs = true
    var answers: [LockProblem?] = []        // one for each question; nil means yes
    var opened = 0, confirmed = 0, finished = 0, iconRequests = 0, declinedNew = false
    var copied: [String] = [], reaches: [CopyReach] = [], running: [String] = [], joinError: Error?
    let opening = Gate(), confirming = Gate(), refreshing = Gate(), adding = Gate(), icon = Gate(), reading = Gate(), changing = Gate(), day = Gate()
    var refusal: Error?                     // what an edit or a deletion says instead of saving
    var iconFor: [Account] = []             // what each icon request was told about its account
    var daily: [Account] = []               // what the one daily backup holds
    var remote: [Account] = [], remoteTrash: [Account] = []
    var takes: [Account] = [], taken: [Account] = []        // what the next connection moves to the trash
    var news = false, waiting = 0, settings = 0, devices = 1
    var now = Date(timeIntervalSince1970:1_700_000_000)
    func answer() throws { if !answers.isEmpty, let no = answers.removeFirst() { throw no } }

    func model() -> AppModel {
        for k in ["look","websiteIcons","hideCodes","cloudDeclined","cloudExpecting"] { UserDefaults.standard.removeObject(forKey:k) }
        var phone = PhoneActions()
        phone.copy = { self.copied.append($0); self.reaches.append($1) }
        phone.keepRunning = { name in self.running.append(name); return { self.running.removeAll { $0 == name } } }
        phone.fetchIcon = { await self.iconAnswer($0) }
        phone.openSettings = { self.settings += 1 }
        let m = AppModel(Services(vault:StageVault(stage:self),cloud:StageCloud(stage:self),phone:phone))
        m.now = { self.now }
        return m
    }
    private func iconAnswer(_ entry: Account) async -> Data? { iconFor.append(entry); iconRequests += 1; await icon.pass(); return Data([1,2,3]) }
    // Open and settled, as after a normal launch.
    func opened() async throws -> AppModel {
        let m = model()
        await m.start()
        m.moved(to:.active)
        try await wait("open") { m.isOpen && !m.refreshing && self.refreshing.arrived > 0 }
        return m
    }
}
@MainActor private func wait(_ what: String,tries: Int = 400,_ done: () -> Bool) async throws {
    for _ in 0..<tries { if done() { return }; try await Task.sleep(for:.milliseconds(5)) }
    throw Failed(message:"never happened: \(what)")
}
// Everything the model still has, its pages included, as text. Not the pretend phone behind it.
@MainActor private func kept(_ m: AppModel) -> String {
    var all = ""
    for part in Mirror(reflecting:m).children where part.label != "services" { dump(part.value,to:&all,name:part.label) }
    return all
}
// Long enough for anything wrong to show itself.
private func settle() async throws { try await Task.sleep(for:.milliseconds(60)) }

private final class StageVault: VaultService, @unchecked Sendable {
    let stage: Stage
    init(stage: Stage) { self.stage = stage }
    var exists: Bool { MainActor.assumeIsolated { stage.exists } }
    var unlockName: String { "Face ID" }
    @MainActor func open(_ reason: String) async throws -> any VaultSession {
        stage.opened += 1
        await stage.opening.pass()
        try stage.answer()
        return StageSession(stage:stage)
    }
    @MainActor func confirm(_ reason: String) async throws {
        stage.confirmed += 1
        await stage.confirming.pass()
        try stage.answer()
    }
    @MainActor func clearLockout() async throws { try stage.answer() }
    @MainActor func setAside() async throws { stage.exists = false; stage.accounts = [] }
}
private final class StageSession: VaultSession, @unchecked Sendable {
    let stage: Stage
    init(stage: Stage) { self.stage = stage }
    @MainActor func accounts() async -> [Account] { stage.accounts }
    @MainActor func add(_ entry: Account) async throws -> [Account] {
        await stage.adding.pass()
        guard !stage.accounts.contains(where:{ $0.token.key == entry.token.key }) else { throw Problem("already here") }
        stage.accounts.append(entry); stage.exists = true
        return stage.accounts
    }
    @MainActor func replace(_ old: Account,with new: Account) async throws -> [Account] {
        await stage.changing.pass(); if let no = stage.refusal { throw no }
        guard let i = stage.accounts.firstIndex(of:old) else { throw Problem("changed") }
        stage.accounts[i] = new
        return stage.accounts
    }
    @MainActor func remove(_ account: Account) async throws -> [Account] {
        await stage.changing.pass(); if let no = stage.refusal { throw no }
        stage.accounts.removeAll { $0 == account }
        stage.trash.insert(account,at:0)
        return stage.accounts
    }
    @MainActor func trash() async -> [TrashItem] { stage.trash.map { TrashItem($0,daysLeft:30) } }
    @MainActor func putBack(_ id: UUID) async throws -> [Account] {
        guard let i = stage.trash.firstIndex(where:{ $0.id == id }) else { throw Problem("This account is no longer in the Trash.") }
        stage.accounts.append(stage.trash.remove(at:i))
        return stage.accounts
    }
    @MainActor func erase(_ ids: Set<UUID>) async throws -> [Account] { stage.trash.removeAll { ids.contains($0.id) }; return stage.accounts }
    @MainActor func fillIcon(_ icon: Data,for id: UUID) async throws -> [Account] {
        for i in stage.accounts.indices where stage.accounts[i].id == id { stage.accounts[i].icon = icon }
        return stage.accounts
    }
    @MainActor func importAccounts(_ incoming: [Account]) async throws -> [Account] { stage.accounts = try merge(incoming,into:stage.accounts); return stage.accounts }
    func backup(password: String) async throws -> Data { Data(password.utf8) }
    func copies() async -> [DailyCopy] { [DailyCopy(file:"TouchOTP-00000000-2026-12-20.touchotp",day:"2026-12-20")] }
    @MainActor func accounts(in copy: DailyCopy) async throws -> [Account] { await stage.day.pass(); return stage.daily }
    @MainActor func openBackup(_ file: Data,password: String?) async throws -> [Account] { await stage.reading.pass(); return [demoAccount("From a file")] }
    @MainActor func syncing() async -> Bool { stage.syncs }
    @MainActor func refresh() async -> [Account] {
        await stage.refreshing.pass()
        stage.accounts += stage.remote
        stage.trash += stage.remoteTrash
        stage.accounts.removeAll { each in stage.remoteTrash.contains { $0.id == each.id } }
        (stage.remote,stage.remoteTrash) = ([],[])
        stage.news = false
        return stage.accounts
    }
    @MainActor func finishSending() async { stage.finished += 1 }
    @MainActor func connect(_ state: SyncState) async throws -> [Account] {
        stage.syncs = true; stage.exists = true
        stage.accounts.removeAll { stage.takes.contains($0) }
        stage.trash = stage.takes+stage.trash
        (stage.taken,stage.takes) = (stage.taken+stage.takes,[])
        return stage.accounts
    }
    @MainActor func taken() async -> [TrashItem] { defer { stage.taken = [] }; return stage.taken.map { TrashItem($0,daysLeft:30) } }
    @MainActor func disconnect() async throws { stage.syncs = false }
    func backupPassword() async -> String? { "the-backup-password" }
}
private final class StageCloud: CloudService, @unchecked Sendable {
    let stage: Stage
    init(stage: Stage) { self.stage = stage }
    @MainActor func status() async -> CloudStatus { CloudStatus(on:stage.syncs,devices:stage.devices,waiting:stage.waiting,news:stage.news) }
    func search() -> AsyncStream<CloudFinding> { AsyncStream { $0.yield(.nothing) } }
    @MainActor func join(password: String?) async throws -> SyncState {
        if let error = stage.joinError { throw error }
        return SyncState(password:"joined",salt:Data())
    }
    @MainActor func startNew(noOtherDevice: Bool) async throws -> SyncState { SyncState(password:"new",salt:Data()) }
    func others(_ state: SyncState) async -> [SharedBody] { [] }
    func send(_ body: VaultBody) async {}
    func connected(_ state: SyncState) async {}
    func disconnected() async {}
}

enum AppModelTests { @MainActor static func run() async {
    await unlocking()
    await codes()
    await changes()
    await cloud()
    await demo()
}

@MainActor private static func unlocking() async {
    await test("T-25 one question at launch, in either order, and one for each return") {
        for frontFirst in [false,true] {
            let s = Stage(), m = s.model()
            if frontFirst { m.moved(to:.inactive); m.moved(to:.active); await m.start() } else { await m.start(); m.moved(to:.active) }
            try await wait("open") { m.isOpen }
            try expect(s.opened == 1,"asked \(s.opened) times at launch")
            m.moved(to:.inactive); m.moved(to:.background)
            try expect(m.phase == .locked(nil),"not locked")
            m.moved(to:.inactive); m.moved(to:.active)
            try await wait("open again") { m.isOpen }
            try await settle()
            try expect(s.opened == 2,"asked \(s.opened-1) times on return")
        }
    }
    await test("T-25 a cancel waits for the button, and two taps ask once") {
        let s = Stage(), m = s.model()
        s.answers = [.canceled]
        await m.start(); m.moved(to:.active)
        try await wait("the cancel") { m.phase == .locked(.canceled) }
        m.moved(to:.inactive); m.moved(to:.active)      // the Face ID sheet going away
        try await settle()
        try expect(s.opened == 1 && m.notice == nil,"asked again, or complained")
        s.opening.close()
        let taps = [Task { await m.unlock() },Task { await m.unlock() }]
        try await wait("the question") { s.opening.arrived > 1 }
        try await settle()
        s.opening.release()
        for tap in taps { await tap.value }
        try expect(m.isOpen && s.opened == 2,"two taps asked \(s.opened-1) times")
    }
    await test("T-25 a lock waits for the button") {
        let s = Stage(), m = try await s.opened()
        m.lock()
        m.moved(to:.inactive); m.moved(to:.active)
        try await settle()
        try expect(m.phase == .locked(nil) && s.opened == 1,"unlocked by itself")
    }
    await test("T-552 the account action is named Share via TouchOTP, with the two-people symbol, and no other label calls it Share") {
        let repo = ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? FileManager.default.currentDirectoryPath
        func source(_ path: String) throws -> String { try String(contentsOf:URL(fileURLWithPath:repo+"/iOS/App/"+path),encoding:.utf8) }
        let detail = try source("Codes/AccountDetailView.swift"), pages = try source("Share/SharePages.swift")
        try expect(detail.contains("BigButton(\"Share via TouchOTP\",symbol:\"person.line.dotted.person\""),"the account page lacks the new button")
        try expect(!detail.contains("BigButton(\"Share\"") && !detail.contains("person.2"),"the account page still has the old label or symbol")
        try expect(!pages.contains("\"Share \\(site)\"") && pages.contains("Share via TouchOTP"),"the share page's heading repeats the old name")
    }
    await test("T-550 Settings has no Lock Now: leaving the app locks it") {
        let repo = ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? FileManager.default.currentDirectoryPath
        let settings = try String(contentsOf:URL(fileURLWithPath:repo+"/iOS/App/Setup/SettingsView.swift"),encoding:.utf8)
        try expect(!settings.contains("\"Lock Now\"") && !settings.contains("model.lock()"),"Settings still has a Lock Now row")
        try expect(settings.contains("SettingsRow(\"Access PIN\""),"the Unlock group lost the Access PIN")
        let s = Stage(), m = try await s.opened()
        m.moved(to:.inactive); m.moved(to:.background)
        try expect(m.phase == .locked(nil),"leaving the app did not lock it")
    }
    await test("T-26 the background locks and hands the last change to iCloud") {
        let s = Stage(), m = try await s.opened()
        m.moved(to:.background)
        try expect(m.phase == .locked(nil),"still open")
        try await wait("the sending") { s.finished == 1 && s.running.isEmpty }
    }
    await test("T-26 an unlock that answers after the lock opens nothing") {
        let s = Stage(), m = s.model()
        s.opening.close()
        await m.start(); m.moved(to:.active)
        try await wait("the question") { m.phase == .unlocking }
        m.moved(to:.background)
        s.opening.release()
        try await settle()
        try expect(m.phase == .locked(nil) && m.accounts.isEmpty,"opened in the background")
    }
    await test("T-27 locking empties the list, and a late iCloud answer does not refill it") {
        let s = Stage(), m = try await s.opened()
        try expect(m.accounts.count == 2,"nothing to lock")
        s.refreshing.close()
        let before = s.refreshing.arrived
        let late = Task { await m.refresh() }
        try await wait("the refresh") { s.refreshing.arrived > before }
        m.lock()
        try expect(m.accounts.isEmpty && m.results.isEmpty,"accounts are still there")
        s.refreshing.release()
        await late.value
        try expect(m.accounts.isEmpty,"refilled after the lock")
        try expect(!m.refreshing,"still refreshing")
    }
    await test("T-27 a save that finishes after the lock does not refill it either") {
        let s = Stage(), m = try await s.opened()
        s.adding.close()
        let save = Task { try await m.add(demoAccount("Late")) }
        try await wait("the save") { s.adding.arrived == 1 }
        try expect(s.running.contains("Saving"),"iOS was not asked for time to save")
        m.moved(to:.background)
        s.adding.release()
        try await save.value
        try expect(m.accounts.isEmpty && s.accounts.count == 3,"lost, or shown while locked")
        try expect(s.finished == 2,"the late save was not handed to iCloud")
    }
    await test("T-27 accounts read from a backup stay away after a lock") {
        let s = Stage(), m = try await s.opened()
        s.reading.close()
        let read = Task { try await m.readBackup(Data(),password:nil) }
        try await wait("the reading") { s.reading.arrived == 1 }
        m.lock()
        s.reading.release()
        try await refuses("a locked app returned accounts") { _ = try await read.value }
    }
    await test("T-573 an account from a daily backup that is still being read at the lock is not brought back, and fills no list") {
        let s = Stage(), m = try await s.opened()
        let day = DailyCopy(file:"TouchOTP-00000000-2026-12-20.touchotp",day:"2026-12-20")
        s.daily = [demoAccount("Willow")]
        m.openDailyBackups()
        await m.openDay(day)
        try expect(m.data.missing.map(\.site) == ["Willow"],"nothing to bring back, so this proves nothing")
        s.day.close()
        let before = s.day.arrived, missing = m.data.missing[0]
        let back = Task { await m.takeBack(missing) }
        try await wait("the reading of the day") { s.day.arrived > before }
        m.lock()
        s.day.release()
        await back.value
        try expect(!m.isOpen && m.accounts.isEmpty && m.trash.isEmpty,"behind the lock screen: \(m.accounts.map(\.site))")
        try expect(!s.accounts.contains { $0.site == "Willow" },"added after the lock")
        try expect(!kept(m).contains("Willow"),"the locked app still has the name")
        // The next visit goes on as ever.
        await m.unlock()
        try await wait("the refresh") { !m.refreshing }
        m.openDailyBackups()
        await m.openDay(day)
        await m.takeBack(m.data.missing[0])
        try expect(m.accounts.contains { $0.site == "Willow" },"it can no longer be brought back: \(m.data.problem ?? "")")
    }
    await test("T-573 a change that ends after the lock is saved, and the locked app has no name of it") {
        for what in ["add","edit","delete"] {
            let s = Stage(), m = try await s.opened(), old = s.accounts[0], gate = what == "add" ? s.adding : s.changing
            gate.close()
            let before = gate.arrived
            var new = old; new.site = "Willow"
            let step = Task { [new] in switch what { case "add": try await m.add(demoAccount("Willow")); case "edit": try await m.replace(old,with:new); default: try await m.remove(old) } }
            try await wait("the save") { gate.arrived > before }
            m.lock()
            gate.release()
            try await step.value
            try expect(what == "delete" ? !s.accounts.contains(old) : s.accounts.contains { $0.site == "Willow" },"\(what): the save was lost")
            try expect(m.banner == nil,"\(what): the lock screen says \(m.banner?.text ?? "")")
            let left = kept(m)
            for name in ["Harbor","Juniper","Willow"] { try expect(!left.contains(name),"\(what): the locked app still has \(name)") }
        }
    }
    await test("T-573 a change that fails after the lock says so without the account, and a failure in an open app says why") {
        let s = Stage(), m = try await s.opened(), old = s.accounts[0]
        s.refusal = Problem("The disk is full.")
        do { try await m.remove(old); throw Failed(message:"it did not fail") } catch let no as Problem { try expect(no.localizedDescription == "The disk is full.","said \(no)") }
        try expect(m.notice == nil,"said twice")
        s.changing.close()
        let before = s.changing.arrived
        let step = Task { try await m.remove(old) }
        try await wait("the save") { s.changing.arrived > before }
        m.lock()
        s.changing.release()
        do { try await step.value; throw Failed(message:"it did not fail") } catch LockProblem.canceled {}
        try expect(m.notice?.title == "Your last change was not saved" && !kept(m).contains("Harbor"),"said \(String(describing:m.notice))")
    }
    await test("T-573 the message about accounts that went to the Trash waits for the next unlock without their names") {
        let s = Stage()
        s.syncs = false
        s.takes = [s.accounts[0]]
        let m = try await s.opened()
        try await m.connect(password:nil)
        m.lock()
        try expect(!kept(m).contains("Harbor"),"the locked app still has the name")
        await m.unlock()
        try await wait("the message") { m.notice?.title == "Harbor went to TouchOTP's Trash" }
    }
    await test("T-573 the website is asked for an icon without the setup key") {
        let s = Stage(), m = try await s.opened()
        var entry = demoAccount("Quiet Site"); entry.url = "quiet.example.com"
        try await m.add(entry)
        try await wait("the icon") { m.account(entry.id)?.icon != nil }
        try expect(s.iconFor.map(\.site) == ["Quiet Site"] && s.iconFor[0].token.key.isEmpty,"the key waits with the request")
    }
    await test("T-28 the Face ID sheet covers the app and does not lock it") {
        let s = Stage(), m = try await s.opened()
        s.confirming.close()
        let asked = Task { await m.confirm("Test") }
        try await wait("the question") { m.asking }
        m.moved(to:.inactive)
        try expect(m.covered && m.isOpen && m.accounts.count == 2,"locked by its own question")
        m.moved(to:.active)
        s.confirming.release()
        let yes = await asked.value
        try expect(yes && m.isOpen && !m.asking && s.opened == 1,"asked for unlock again")
    }
    await test("T-29 covered whenever it is not in front") {
        let s = Stage(), m = s.model()
        try expect(m.covered,"not covered before it is in front")
        await m.start(); m.moved(to:.active)
        try expect(!m.covered,"covered in front")
        m.moved(to:.inactive); try expect(m.covered,"not covered when inactive")
        m.moved(to:.background); try expect(m.covered,"not covered in the background")
    }
    await test("T-31 three minutes without a touch") {
        let s = Stage(), m = try await s.opened()
        s.now += 179; m.tick(); try expect(m.isOpen,"locked too early")
        m.touched()
        s.now += 179; m.tick(); try expect(m.isOpen,"the touch did not count")
        s.now += 1; m.tick(); try expect(m.phase == .locked(nil) && m.accounts.isEmpty,"still open")
        try await settle()
        try expect(s.opened == 1,"asked by itself with nobody there")
    }
    await test("T-32 an open form and the account page survive a lock") {
        let s = Stage(), m = try await s.opened()
        m.sheet = .add(link:nil)
        m.path = [s.accounts[0].id]
        m.moved(to:.background); m.moved(to:.active)
        try await wait("open again") { m.isOpen }
        try expect(m.sheet == .add(link:nil) && m.path == [s.accounts[0].id],"the form is gone")
    }
    await test("T-32 the first form of all survives too") {
        let s = Stage()
        s.exists = false; s.accounts = []
        let m = s.model()
        await m.start(); m.moved(to:.active)
        m.sheet = .add(link:nil)
        m.moved(to:.background); m.moved(to:.active)
        try await settle()
        try expect(m.phase == .welcome && m.sheet == .add(link:nil) && s.opened == 0,"the welcome changed")
    }
    await test("T-32 a setup link from another app waits for an unfinished form") {
        let s = Stage(), m = try await s.opened(), link = "otpauth://totp/Demo:a?secret=GEZDGNBVGY3TQOJQ"
        m.sheet = .add(link:nil)
        m.holdsWork = true
        m.moved(to:.background)
        m.openLink(URL(string:link)!)
        try expect(m.sheet == .add(link:nil) && m.notice != nil,"the form is gone, or nobody was told")
        m.moved(to:.active)
        try await wait("open again") { m.isOpen }
        try await settle()
        try expect(m.sheet == .add(link:nil),"the form is gone after the lock")
        m.holdsWork = false
        m.sheet = nil
        try await wait("the link") { m.sheet == .add(link:link) }
        m.holdsWork = true; m.notice = nil
        m.openLink(URL(string:link)!)       // the same link once more is already here
        try expect(m.notice == nil,"complained about the form that shows this link")
        m.holdsWork = false; m.sheet = nil
        // A time on purpose: nothing may come, so there is nothing to wait for. The app holds a link 0.6 s; 3 s is a wide margin.
        try await Task.sleep(for:.seconds(3))
        try expect(m.sheet == nil,"the link came twice")
        m.sheet = .settings                 // nothing to lose: it covers the screen, so it goes first and the form comes right after
        m.openLink(URL(string:link)!)
        try expect(m.notice == nil,"complained about Settings")
        try await wait("the link after Settings") { m.sheet == .add(link:link) }
    }
    await test("T-33 a setup QR closes at the lock, also when Face ID answers later") {
        let s = Stage(), m = try await s.opened()
        await m.showSetupQR(s.accounts[0])
        try expect(m.sheet == .setupQR(s.accounts[0].id),"not shown")
        m.lock()
        try expect(m.sheet == nil,"still open")
        await m.unlock()
        s.confirming.close()
        let before = s.confirming.arrived
        let late = Task { await m.showSetupQR(s.accounts[0]) }
        try await wait("the question") { s.confirming.arrived > before }
        m.lock()
        s.confirming.release()
        await late.value
        try expect(m.sheet == nil,"opened after the lock")
    }
    await test("T-25 lockout: the passcode, then Face ID again") {
        let s = Stage(), m = s.model()
        s.answers = [.lockedOut,.canceled,nil,nil]
        await m.start(); m.moved(to:.active)
        try await wait("the lockout") { m.phase == .locked(.lockedOut) }
        await m.clearLockout()
        try expect(m.phase == .locked(.lockedOut),"a canceled passcode hid the way out")
        await m.clearLockout()
        try expect(m.isOpen && s.opened == 2,"not open after the passcode")
    }
    await test("T-37 the passcode helps on a new iPhone and inside the open app too") {
        let s = Stage()
        s.exists = false; s.accounts = []; s.syncs = false
        let m = s.model(), first = demoAccount("First")
        await m.start(); m.moved(to:.active)
        s.answers = [.lockedOut]
        var way: LockStep?
        do { try await m.add(first) } catch { way = m.wayOut(error); try expect(m.reason(error)?.hasPrefix("Face ID needs your passcode. ") == true,"said \(m.reason(error) ?? "nothing")") }
        try expect(way == .passcode && m.phase == .welcome,"no way out on the page")
        s.answers = [.canceled]
        let no = await m.solve(.passcode)
        try expect(!no && m.notice == nil && !m.asking,"a canceled passcode counts, or complains")
        let yes = await m.solve(.passcode)
        try expect(yes && m.phase == .welcome && !m.asking,"not solved, or the page is gone")
        try await m.add(first)
        try expect(m.isOpen,"not saved after the passcode")
        // Inside the open app the way out is in the alert.
        s.answers = [.lockedOut]
        await m.showSetupQR(first)
        guard let shown = m.notice else { throw Failed(message:"no alert") }
        try expect(shown.wayOut == .passcode && m.sheet == nil,"the alert has no button")
        await m.solve(shown)
        try expect(m.notice == nil && m.isOpen && m.banner?.text == "Face ID works again. Try once more.","said \(m.banner?.text ?? "nothing")")
        await m.showSetupQR(first)
        try expect(m.sheet == .setupQR(first.id),"still refused")
    }
    await test("T-36 Face ID turned off leads to the iPhone's settings from every page") {
        let s = Stage(), m = try await s.opened()
        s.answers = [.turnedOff]
        _ = await m.backupPassword()
        guard let shown = m.notice, shown.wayOut == .settings else { throw Failed(message:"the alert has no button") }
        await m.solve(shown)
        try expect(s.settings == 1 && m.notice == nil,"settings opened \(s.settings) times")
        s.answers = [.turnedOff]
        _ = await m.confirm("Test")
        m.lock()
        try expect(m.notice == nil,"the old alert covers the lock screen")
        s.answers = [.failed]
        await m.unlock(); await m.unlock()
        s.answers = [.failed]
        _ = await m.confirm("Test")
        try expect(m.notice != nil && m.notice?.wayOut == nil,"a button that does not help")
    }
    await test("T-81 starting again leads to the welcome, and only when nothing else helps") {
        let s = Stage(), m = try await s.opened()
        await m.startAgain()
        try expect(s.exists,"set a good vault aside")
        s.answers = [.turnedOff]
        m.lock(); await m.unlock()
        await m.startAgain()
        try expect(s.exists && m.phase == .locked(.turnedOff),"set a vault aside for a problem with Face ID")
        s.answers = [.notNow,nil]
        await m.unlock()
        try expect(m.phase == .locked(.notNow),"not said")
        await m.unlock()                // Try Again
        try expect(m.isOpen,"trying again does not open it")
        s.answers = [.unopenable]
        m.lock(); await m.unlock()
        try expect(m.phase == .locked(.unopenable),"not unopenable")
        m.path = [UUID()]
        await m.startAgain()
        try expect(m.phase == .welcome && m.path.isEmpty,"no welcome")
    }
    // A passing error says nothing about the accounts, so giving them up is never offered for it.
    await test("T-436 Start Again is offered for a vault this device cannot open and for a changed face, never after a passing error") {
        for problem in [LockProblem.failed,.lockedOut,.notEnrolled,.turnedOff,.noPasscode,.notNow,.faceUnread,.newFaceWaits(5)] {
            try expect(!problem.mayStartAgain,"\(problem) offers Start Again")
        }
        try expect(LockProblem.unopenable.mayStartAgain && LockProblem.newFace.mayStartAgain,"a vault that cannot open, or a changed face, does not offer it")
        let s = Stage(), m = try await s.opened()
        s.answers = [.notNow]
        m.lock(); await m.unlock()
        try expect(m.phase == .locked(.notNow),"not said")
        await m.startAgain()
        try expect(s.exists && m.phase == .locked(.notNow),"a passing error let the accounts go")
    }
}

@MainActor private static func codes() async {
    await test("T-46 one call copies the current code of that account") {
        let s = Stage(), m = try await s.opened(), a = s.accounts[1]
        m.copyCode(a)
        try expect(s.copied == [a.token.current(s.now.timeIntervalSince1970).code],"copied \(s.copied.count) things")
        try expect(m.copied == a.id,"no check mark")
        s.now += 30
        m.copyCode(a)
        try expect(s.copied.last == a.token.current(s.now.timeIntervalSince1970).code && s.copied[0] != s.copied[1],"an old code")
    }
    await test("T-46 nothing is copied while locked") {
        let s = Stage(), m = try await s.opened(), a = s.accounts[0]
        m.lock(); m.copyCode(a)
        try expect(s.copied.isEmpty,"copied")
    }
    await test("T-47 digits only, for 6, 7 and 8 digits") {
        let s = Stage(), m = try await s.opened()
        for n in 6...8 {
            m.copyCode(demoAccount("Digits",digits:n))
            try expect(s.copied.last!.count == n && s.copied.last!.allSatisfy { $0.isASCII && $0.isNumber },"not \(n) plain digits")
        }
    }
    await test("T-380 codes show unless Hide codes was turned on, and the choice is remembered") {
        let s = Stage(), m = s.model()
        try expect(!m.hideCodes && UserDefaults.standard.object(forKey:"hideCodes") == nil,"on, or saved, at the first start")
        m.hideCodes = true
        try expect(AppModel(m.services).hideCodes,"not remembered")
        m.hideCodes = false
        try expect(!AppModel(m.services).hideCodes,"stuck")
    }
    await test("T-382 with Hide codes on, a row opens its account and copies nothing") {
        let s = Stage(), m = try await s.opened(), a = s.accounts[1]
        m.hideCodes = true
        for beside in [false,true] {
            m.path = []
            m.choose(a,beside:beside)
            try expect(m.path == [a.id] && s.copied.isEmpty && m.banner == nil,"beside \(beside): path \(m.path.count), copied \(s.copied.count)")
        }
        m.copyCode(a)       // the button on the account page
        try expect(s.copied.count == 1,"the account page cannot copy")
        m.path = []; m.lock(); m.choose(a,beside:false)
        try expect(m.path.isEmpty,"opened while locked")
    }
    await test("T-383 with Hide codes off, a row copies and opens its account only beside the list") {
        let s = Stage(), m = try await s.opened(), a = s.accounts[1]
        m.choose(a,beside:false)
        try expect(s.copied.count == 1 && m.path.isEmpty,"not only copied")
        m.choose(a,beside:true)
        try expect(s.copied.count == 2 && m.path == [a.id],"not copied and shown")
    }
    await test("T-390 a code and the Recovery Key may reach nearby devices, any other password never does") {
        let s = Stage(), m = try await s.opened()
        m.copyCode(s.accounts[0])
        m.copyRecoveryKey("a-recovery-key")
        try expect(s.reaches == [.nearbyDevices,.nearbyDevices],"\(s.reaches)")
        // A File Password is typed by the person, and the app never copies it.
        let screen = try String(contentsOfFile:(ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? "")+"/iOS/App/Vault/ExportBackupView.swift",encoding:.utf8)
        try expect(!screen.contains("model.copy") && !screen.contains("copyRecoveryKey"),"the export page copies a password")
        let repo = ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? ""
        let live = try String(contentsOfFile:repo+"/iOS/App/Live.swift",encoding:.utf8), mac = try String(contentsOfFile:repo+"/Sources/Browser.swift",encoding:.utf8)
        try expect(live.contains(".localOnly:reach == .thisDevice,.expirationDate:Date().addingTimeInterval(30)"),"the iPhone's clipboard does not follow")
        try expect(mac.contains("pb.prepareForNewContents(with:reach == .thisMac ? .currentHostOnly : [])"),"the Mac's clipboard does not follow")
        let callers = try ["SettingsPages","Vault","Store","main"].flatMap { try String(contentsOfFile:repo+"/Sources/\($0).swift",encoding:.utf8).split(separator:"\n").filter { $0.contains("Paste.put(") } }
        try expect(callers.count == 4 && callers.allSatisfy { $0.contains(".nearbyDevices") },"a Mac copy with the wrong reach: \(callers)")
    }
    await test("T-435 a copied Recovery Key goes to the Universal Clipboard and is gone after 30 seconds") {
        let s = Stage(), m = try await s.opened()
        m.copyRecoveryKey("recovery-key-demo")
        try expect(s.copied == ["recovery-key-demo"] && s.reaches == [.nearbyDevices],"copied \(s.copied.count) things, reach \(s.reaches)")
        try expect(m.banner?.text == "Copied for 30 seconds","banner: \(m.banner?.text ?? "none")")
        // What the phone does with a copy that may travel: kept off the device-only list, ended after 30 seconds, marked concealed and transient.
        let repo = ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? ""
        func source(_ path: String) throws -> String { try String(contentsOfFile:repo+"/"+path,encoding:.utf8) }
        let live = try source("iOS/App/Live.swift")
        try expect(live.contains(".localOnly:reach == .thisDevice,.expirationDate:Date().addingTimeInterval(30)"),"the copy does not end after 30 seconds")
        try expect(live.contains("org.nspasteboard.ConcealedType") && live.contains("org.nspasteboard.TransientType"),"the copy lost its marks")
        // The Recovery Key screen asks for that copy, and the file password's screen never does.
        let key = try source("iOS/App/Setup/RecoveryKeyView.swift"), file = try source("iOS/App/Vault/ExportBackupView.swift")
        try expect(key.contains("model.copyRecoveryKey(") && !key.contains("model.copy("),"the Recovery Key screen copies the wrong way")
        try expect(!file.contains("copyRecoveryKey") && !file.contains("model.copy("),"the File Password screen copies something")
    }
    await test("T-50 the banner names the site, then goes away") {
        let s = Stage(), m = try await s.opened()
        m.copyCode(s.accounts[0])
        try expect(m.banner?.text == "Copied the code for Harbor","banner: \(m.banner?.text ?? "none")")
        try await Task.sleep(for:.seconds(1.5))
        let second: ContinuousClock.Instant = ContinuousClock.now
        m.copyCode(s.accounts[0])       // a second copy starts the time again
        // Times on purpose. The first mark and banner would end 0.5 s and 1 s from now, and the second mark stays 2 s.
        // Only a look taken inside those 2 s counts, so a slow Mac cannot fail this.
        while true {
            let shown: Bool = m.banner != nil && m.copied != nil
            let passed: Duration = second.duration(to:ContinuousClock.now)
            if passed >= Duration.seconds(2) { break }
            try expect(shown,"the first copy ended the second")
            try await Task.sleep(for:.milliseconds(20))
        }
        // Both must go. The limit of at least 10 s is a wide margin.
        try await wait("the banner goes",tries:2000) { m.banner == nil && m.copied == nil }
    }
    await test("T-53 search by site, username, address, tag or note") {
        let s = Stage()
        var a = demoAccount("Harbor Mail")
        (a.username,a.url,a.tags,a.notes,a.customLoginURL) = ("morgan","mail.example.com","work","Blue folder","login.example.com/team")
        s.accounts = [a,demoAccount("Juniper")]
        let m = try await s.opened()
        for q in ["harbor","MORGAN","mail.example","work","folder","team","harbor blue"] {
            m.query = q
            try expect(m.results.map(\.site) == ["Harbor Mail"],"not found by \(q)")
        }
        m.query = "nothing like it"; try expect(m.results.isEmpty,"found something")
        m.query = ""; try expect(m.results.count == 2,"no search hides accounts")
    }
    await test("T-63 the setup QR asks every time, and a no shows nothing") {
        let s = Stage(), m = try await s.opened(), a = s.accounts[0]
        s.answers = [.canceled]
        await m.showSetupQR(a)
        try expect(m.sheet == nil && s.confirmed == 1 && m.notice == nil,"shown after a cancel, or an alert for it")
        await m.showSetupQR(a); m.sheet = nil; await m.showSetupQR(a)
        try expect(m.sheet == .setupQR(a.id) && s.confirmed == 3,"asked \(s.confirmed) times")
    }
    await test("T-76 a setup link opens the form, other links do nothing") {
        let s = Stage(), m = try await s.opened(), link = "otpauth://totp/Demo:a?secret=GEZDGNBVGY3TQOJQ"
        m.openLink(URL(string:"https://example.com")!)
        try expect(m.sheet == nil,"a web link opened something")
        m.openLink(URL(string:link)!)
        try expect(m.sheet == .add(link:link),"no form")
        m.lock(); try expect(m.sheet == .add(link:link),"lost at the lock")
    }
}

@MainActor private static func changes() async {
    await test("T-439 a secret shown right after Face ID said yes survives the cover of its sheet for a moment, never longer") {
        let s = Stage(), m = try await s.opened()
        var clock = Date(timeIntervalSince1970:1_000_000); m.now = { clock }
        try expect(!m.justConfirmed,"counted a yes that never was")
        let yes = await m.confirm("Show your Recovery Key")
        try expect(yes && m.justConfirmed,"the yes was not noted")
        clock += 1; try expect(m.justConfirmed,"forgot the yes after one second")
        clock += 1; try expect(!m.justConfirmed,"a cover two seconds after the yes still counts as the sheet")
        s.answers = [.canceled]
        let no = await m.confirm("Show your Recovery Key")
        try expect(!no && !m.justConfirmed,"a no counted as a yes")
    }
    await test("T-451 turning the Access PIN off asks Face ID first, and a no changes nothing") {
        let s = Stage(), m = try await s.opened()
        let before = s.confirmed
        s.answers = [.canceled]
        await m.turnOffPin()
        try expect(s.confirmed == before+1 && m.banner == nil,"turned off without Face ID, or asked \(s.confirmed-before) times")
        await m.turnOffPin()
        try expect(s.confirmed == before+2 && m.banner?.text == "The Access PIN is turned off","said \(m.banner?.text ?? "nothing")")
    }
    await test("T-438 importing into an open vault asks Face ID first, and a no adds nothing") {
        let s = Stage(), m = try await s.opened()
        let before = s.confirmed, count = s.accounts.count
        s.answers = [.canceled]
        do { _ = try await m.importAccounts([demoAccount("Stranger")]); throw Problem("imported without Face ID") } catch LockProblem.canceled {}
        try expect(s.confirmed == before+1 && s.accounts.count == count,"asked \(s.confirmed-before), now \(s.accounts.count)")
        let added = try await m.importAccounts([demoAccount("Friend")])
        try expect(s.confirmed == before+2 && added == 1 && s.accounts.count == count+1,"asked \(s.confirmed-before), added \(added)")
    }
    await test("T-81 the first account: one question, then the vault exists") {
        let s = Stage()
        s.exists = false; s.accounts = []; s.syncs = false
        let m = s.model()
        await m.start(); m.moved(to:.active)
        try expect(m.phase == .welcome && s.opened == 0,"asked before there was a reason")
        s.answers = [.canceled]
        try await refuses("saved after a cancel") { try await m.add(demoAccount("First")) }
        try expect(m.phase == .welcome && !s.exists,"a cancel changed something")
        try await m.add(demoAccount("First"))
        try expect(m.isOpen && s.exists && m.accounts.map(\.site) == ["First"],"not saved")
        try expect(s.opened == 2 && s.confirmed == 0,"more than one question for one save")
    }
    await test("T-81 leaving during that question saves nothing and keeps the form") {
        let s = Stage()
        s.exists = false; s.accounts = []
        let m = s.model()
        await m.start(); m.moved(to:.active)
        m.sheet = .add(link:nil)
        s.opening.close()
        let save = Task { try await m.add(demoAccount("First")) }
        try await wait("the question") { s.opened == 1 }
        m.moved(to:.background)
        s.opening.release()
        try await refuses("saved in the background") { try await save.value }
        try expect(m.phase == .welcome && m.accounts.isEmpty && m.sheet == .add(link:nil),"something changed")
    }
    await test("T-82 a save returns before the website answers") {
        let s = Stage(), m = try await s.opened()
        s.icon.close()
        var entry = demoAccount("Slow Site"); entry.url = "slow.example.com"
        defer { s.icon.release() }
        var saved = false
        _ = Task { try await m.add(entry); saved = true }
        try await wait("the end of the save") { saved }
        try expect(m.accounts.contains { $0.id == entry.id && $0.icon == nil },"not saved yet")
    }
    await test("T-83 the icon arrives later in the same visit, never after a lock") {
        let s = Stage(), m = try await s.opened()
        s.icon.close()
        var entry = demoAccount("Slow Site"); entry.url = "slow.example.com"
        try await m.add(entry)
        try await wait("the request") { s.iconRequests == 1 }
        s.icon.release()
        try await wait("the icon") { m.account(entry.id)?.icon != nil }
        s.icon.close()
        var other = demoAccount("Other Site"); other.url = "other.example.com"
        try await m.add(other)
        try await wait("the request") { s.iconRequests == 2 }
        m.lock()
        s.icon.release()
        try await settle()
        try expect(m.accounts.isEmpty && s.accounts.last?.icon == nil,"changed after the lock")
    }
    await test("T-116 no icon request when website icons are off") {
        let s = Stage(), m = try await s.opened()
        m.websiteIcons = false
        try expect(!SiteIcon.enabled,"the shared switch did not move")
        var entry = demoAccount("Quiet Site"); entry.url = "quiet.example.com"
        try await m.add(entry)
        var edited = entry; edited.notes = "changed"
        try await m.replace(entry,with:edited)
        try await settle()
        try expect(s.iconRequests == 0,"asked \(s.iconRequests) times")
        try expect(!AppModel(m.services).websiteIcons,"not remembered")
        m.websiteIcons = true
    }
    await test("T-116 settings are saved when changed, never by reading them") {
        let s = Stage(), m = s.model()
        try expect(UserDefaults.standard.object(forKey:"look") == nil,"a start saved something")
        m.look = .dark
        try expect(AppModel(m.services).look == .dark,"not remembered")
        m.look = .system
        try expect(AppModel(m.services).look == .system,"stuck")
    }
    await test("T-87 the offer comes with the first account and stays away after Not Now") {
        let s = Stage()
        s.accounts = []; s.syncs = false
        let m = try await s.opened()
        try expect(!m.offersCloud,"offered with nothing to keep")
        try await m.add(demoAccount("First"))
        try expect(m.offersCloud,"not offered")
        m.declineCloud()
        try await m.add(demoAccount("Second"))
        m.lock(); await m.unlock()
        try await wait("the refresh") { !m.refreshing }
        try await settle()
        try expect(!m.offersCloud,"offered again")
    }
    await test("T-87 no offer when iCloud is on") {
        let s = Stage(), m = try await s.opened()
        try await m.add(demoAccount("Another"))
        try expect(!m.offersCloud,"offered")
    }
    await test("T-98 edits and deletions reach the list, refusals reach the form") {
        let s = Stage(), m = try await s.opened(), old = s.accounts[0]
        var new = old; new.notes = "new"
        try await m.replace(old,with:new)
        try expect(m.account(old.id)?.notes == "new","not shown")
        try await refuses("an old copy was accepted") { try await m.replace(old,with:new) }
        try await m.remove(new)
        try expect(m.account(old.id) == nil,"still listed")
        try expect(m.trash.map(\.id) == [old.id] && m.banner?.text == "Moved Harbor to the Trash","not in the trash, or no word about it")
    }
    await test("T-211 an account comes back from the trash, or goes for good") {
        let s = Stage()
        s.trash = [demoAccount("Cedar"),demoAccount("Maple"),demoAccount("Orbit")]
        let m = try await s.opened(), shown = m.trash
        try expect(shown.map(\.account.site) == ["Cedar","Maple","Orbit"],"an open app shows \(shown.count)")
        try await m.putBack(shown[0])
        try expect(m.account(shown[0].id) != nil && m.trash.count == 2 && m.banner?.text == "Cedar is back in your list","not put back, or said \(m.banner?.text ?? "nothing")")
        try await refuses("put back twice") { try await m.putBack(shown[0]) }
        try await m.erase([shown[1]])
        try expect(m.trash.map(\.account.site) == ["Orbit"] && m.banner?.text == "Deleted Maple for good" && m.accounts.count == 3,"deleted something else")
    }
    await test("T-246 only a search that finds nothing else looks in the Trash") {
        let s = Stage()
        s.trash = [demoAccount("Harbor Old"),demoAccount("Maple")]
        let m = try await s.opened()
        try expect(m.foundInTrash == 0,"without a search")
        m.query = "maple"
        try expect(m.results.isEmpty && m.foundInTrash == 1,"Maple: \(m.foundInTrash)")
        m.query = "harbor"
        try expect(m.results.map(\.site) == ["Harbor"] && m.foundInTrash == 0,"the list has an answer of its own")
        m.query = "no such site"
        try expect(m.foundInTrash == 0,"nothing matches")
        m.query = "maple"
        m.lock()
        try expect(m.foundInTrash == 0,"a locked app tells what is in the Trash")
    }
    await test("T-213 emptying the Trash spares what came in after the question") {
        let s = Stage()
        s.trash = [demoAccount("Cedar"),demoAccount("Maple")]
        let m = try await s.opened(), asked = m.trash
        s.trash.append(demoAccount("Late"))
        try await m.erase(asked)
        try expect(m.trash.map(\.account.site) == ["Late"] && m.banner?.text == "Deleted 2 accounts for good","left: \(m.trash.map(\.account.site)), said \(m.banner?.text ?? "nothing")")
        s.trash.append(demoAccount("Later"))
        await m.refresh()
        try await m.erase(m.trash)
        try expect(m.trash.isEmpty && m.banner?.text == "Trash is empty","said \(m.banner?.text ?? "nothing")")
    }
    await test("T-206 locking empties the trash list, and nothing late fills it") {
        let s = Stage()
        s.trash = [demoAccount("Cedar")]
        let m = try await s.opened()
        try expect(m.trash.count == 1,"nothing to see while open")
        s.refreshing.close()
        let late = Task { await m.refresh() }
        try await wait("the refresh") { m.refreshing }
        m.lock()
        try expect(m.trash.isEmpty,"still there after the lock")
        s.refreshing.release()
        await late.value
        try await settle()
        try expect(m.trash.isEmpty && m.accounts.isEmpty,"a late answer filled it")
        try await refuses("put back while locked") { try await m.putBack(TrashItem(s.trash[0],daysLeft:30)) }
        try await refuses("deleted for good while locked") { try await m.erase([TrashItem(s.trash[0],daysLeft:30)]) }
        try expect(s.trash.count == 1,"the trash changed while locked")
        await m.unlock()
        try expect(m.trash.count == 1,"gone after the next unlock")
    }
    await test("T-238 the app says so when connecting moves an account to the Trash") {
        let s = Stage()
        s.syncs = false
        s.takes = [s.accounts[0]]
        let m = try await s.opened()
        try await m.connect(password:nil)
        try expect(m.accounts.map(\.site) == ["Juniper"] && m.trash.map(\.account.site) == ["Harbor"],"nothing moved, so this proves nothing")
        try await wait("the message") { m.notice != nil }
        try expect(m.notice?.title == "Harbor went to TouchOTP's Trash" && m.notice?.opensTrash == true,m.notice?.title ?? "nothing")
        try expect(m.notice?.text == "It had been deleted from your accounts in iCloud. You can put it back for 30 days.",m.notice?.text ?? "nothing")
        // The phone locks before there was an answer. A locked app names nothing, and asks again later.
        m.lock()
        try expect(m.notice == nil,"still there on the lock screen")
        await m.unlock()
        try await wait("the message once more") { m.notice?.opensTrash == true }
        // One tap leads to the account, and then it has been said.
        m.openTrash(m.notice!)
        try expect(m.notice == nil,"the message stays")
        try await wait("the Trash") { m.sheet == .trash }
        m.sheet = nil
        m.lock(); await m.unlock()
        try await Task.sleep(for:.seconds(1.1))
        try expect(m.isOpen && m.notice == nil,"said twice")
        try await m.connect(password:nil)
        try await Task.sleep(for:.seconds(1.1))
        try expect(m.notice == nil,"said without a reason")
        // The Trash is opened before anything was said.
        s.takes = s.accounts
        try await m.connect(password:nil)
        m.sheet = .trash
        try await Task.sleep(for:.seconds(1.1))
        try expect(m.notice == nil && m.trash.count == 2,"said about what is on the screen")
    }
    await test("T-238 the message waits for a form, and counts several accounts") {
        let s = Stage()
        s.syncs = false
        s.takes = s.accounts
        let m = try await s.opened()
        m.sheet = .add(link:nil)
        m.holdsWork = true
        try await m.connect(password:nil)
        try await Task.sleep(for:.seconds(1.1))
        try expect(m.notice == nil,"over a form, where its button would throw the form away")
        m.holdsWork = false; m.sheet = nil
        try await wait("the message") { m.notice != nil }
        try expect(m.notice?.title == "2 accounts went to TouchOTP's Trash" && m.notice?.text == "They had been deleted from your accounts in iCloud. You can put them back for 30 days.",m.notice?.title ?? "nothing")
        m.dismiss(m.notice!)
        m.lock(); await m.unlock()
        try await Task.sleep(for:.seconds(1.1))
        try expect(m.notice == nil && m.sheet == nil,"OK is an answer too")
        // A late file moves one, and the phone locks before the list is here. It is said after unlocking.
        let late = demoAccount("Late")
        s.accounts = [late]
        await m.refresh()
        s.refreshing.close()
        let refresh = Task { await m.refresh() }
        try await wait("the refresh") { m.refreshing }
        (s.remoteTrash,s.taken) = ([late],[late])
        m.lock()
        s.refreshing.release()
        await refresh.value
        try expect(m.notice == nil,"said on the lock screen")
        await m.unlock()
        try await wait("the message") { m.notice?.title == "Late went to TouchOTP's Trash" }
        // Put back in the meantime: there is nothing left to say.
        m.notice = nil
        m.lock(); await m.unlock()
        try await m.putBack(m.trash.first { $0.id == late.id }!)
        try await Task.sleep(for:.seconds(1.1))
        try expect(m.notice == nil,"said about an account that is back")
    }
    await test("T-62 the question before deleting knows about iCloud before iCloud answers, and after every switch") {
        let s = Stage(), m = s.model()
        s.refreshing.close()
        await m.start(); m.moved(to:.active)
        try await wait("the refresh") { m.isOpen && m.refreshing }
        try expect(!m.cloud.on && m.syncing,"would say that only this iPhone moves it")
        s.refreshing.release()
        try await wait("the end") { !m.refreshing }
        try await m.turnOffCloud()
        try expect(!m.syncing,"still syncing after turning it off")
        try await m.connect(password:nil)
        try expect(m.syncing,"not syncing after connecting")
        m.lock()
        try expect(!m.syncing,"known while locked")
    }
    await test("T-121 a new iPhone opens a backup first and asks for Face ID only to keep it") {
        let s = Stage()
        s.exists = false; s.accounts = []; s.syncs = false
        let m = s.model(), file = try Backup.seal([demoAccount("Kept"),demoAccount("Safe")],password:"DEMO2-ONLY3-NOT45-REAL6-PASS7-WORD8")
        await m.start(); m.moved(to:.active)
        try await refuses("opened without a password") { _ = try await m.readBackup(file,password:nil) }
        try await refuses("a wrong password opened it") { _ = try await m.readBackup(file,password:"wrong") }
        let found = try await m.readBackup(file,password:" DEMO2-ONLY3-NOT45-REAL6-PASS7-WORD8\n")
        try expect(found.count == 2 && m.newAccounts(in:found) == 2 && m.phase == .welcome && s.opened == 0,"asked too early")
        s.answers = [.canceled]
        try await refuses("imported after a cancel") { try await m.importAccounts(found) }
        try expect(m.phase == .welcome && !s.exists,"a cancel changed something")
        let added = try await m.importAccounts(found)
        try expect(added == 2 && m.isOpen && m.accounts.map(\.site) == ["Kept","Safe"] && s.opened == 2,"added \(added), asked \(s.opened) times")
    }
    await test("T-98 an import counts only what is new") {
        let s = Stage(), m = try await s.opened(), file = s.accounts+[demoAccount("New")]
        try expect(m.newAccounts(in:file) == 1,"says \(m.newAccounts(in:file))")
        let added = try await m.importAccounts(file)
        try expect(added == 1 && m.accounts.count == 3 && m.newAccounts(in:file) == 0,"added \(added)")
        var older = file[0]
        older.notes = "before an edit"
        try expect(m.newAccounts(in:[older]) == 0,"an older version counts as new")
    }
}

@MainActor private static func cloud() async {
    await test("T-98 the phone's accounts show before iCloud answers") {
        let s = Stage(), m = s.model()
        s.refreshing.close()
        s.remote = [demoAccount("From a Mac")]
        await m.start(); m.moved(to:.active)
        try await wait("the refresh") { m.isOpen && m.refreshing }
        try expect(m.accounts.count == 2,"\(m.accounts.count) accounts while waiting")
        s.refreshing.release()
        try await wait("the rest") { m.accounts.count == 3 }
        try await wait("the end") { !m.refreshing }
    }
    await test("T-136 an open app reads what arrives, and nothing when nothing did") {
        let s = Stage(), m = try await s.opened(), before = s.refreshing.arrived
        for _ in 0..<5 { m.tick(); try await settle() }
        try expect(s.refreshing.arrived == before,"read everything again without a reason")
        s.remote = [demoAccount("From a Mac")]; s.news = true
        m.tick()
        try await wait("the new account") { m.accounts.count == 3 }
        try await wait("the end") { !m.refreshing }
        s.remoteTrash = [s.accounts[0]]; s.news = true
        m.tick()
        try await wait("the deletion") { m.accounts.count == 2 }
        try await wait("the end") { !m.refreshing }
        try expect(m.trash.map(\.account.site) == ["Harbor"],"the page of that account could not offer the Trash")
        s.news = true
        m.moved(to:.inactive); m.tick()
        try await settle()
        try expect(s.refreshing.arrived == before+2,"worked behind the cover")
        m.moved(to:.active); m.lock(); m.tick()
        try await settle()
        try expect(s.refreshing.arrived == before+2 && m.accounts.isEmpty,"worked while locked")
    }
    await test("T-136 an empty list says whether more is coming") {
        @MainActor func new() async -> (Stage,AppModel) {
            let s = Stage()
            s.exists = false; s.accounts = []; s.syncs = false
            let m = s.model()
            await m.start(); m.moved(to:.active)
            return (s,m)
        }
        let (first,alone) = await new()
        try await alone.startNewBackup()
        try await wait("the end") { !alone.refreshing }
        try expect(alone.isOpen && alone.syncing && !alone.awaitsAccounts,"the first device waits for nobody")
        first.waiting = 1
        await alone.refreshStatus()
        try expect(alone.awaitsAccounts,"iCloud names a file, and the page does not say so")
        let (s,m) = await new()
        try await m.connect(password:nil)
        try await wait("the end") { !m.refreshing }
        try expect(m.awaitsAccounts,"connected to others, and asks for a first account")
        s.devices = 2
        await m.refreshStatus()
        try expect(!m.awaitsAccounts,"the other device has nothing either, and it waits for good")
        s.devices = 1
        await m.refreshStatus()
        try await m.add(demoAccount("Own")); try await m.remove(m.accounts[0])
        try expect(m.accounts.isEmpty && !m.awaitsAccounts,"waits again after the last account was deleted")
    }
    await test("T-111 the Recovery Key needs a fresh look every time") {
        let s = Stage(), m = try await s.opened()
        s.answers = [.canceled]
        let no = await m.backupPassword(), yes = await m.backupPassword()
        try expect(no == nil && yes == "the-backup-password" && s.confirmed == 2,"asked \(s.confirmed) times")
        m.lock()
        let locked = await m.backupPassword()
        try expect(locked == nil && s.confirmed == 2,"given while locked")
    }
    await test("T-81 a wrong iCloud password never gets as far as Face ID") {
        let s = Stage()
        s.exists = false; s.accounts = []; s.joinError = Problem("wrong")
        let m = s.model()
        await m.start(); m.moved(to:.active)
        try await refuses("connected") { try await m.connect(password:"wrong") }
        try expect(s.opened == 0 && m.phase == .welcome,"something happened")
        s.joinError = nil
        try await m.connect(password:nil)
        try expect(s.opened == 1 && m.isOpen && m.cloud.on,"not connected")
    }
    await test("T-111 turning iCloud off asks first and keeps the accounts") {
        let s = Stage(), m = try await s.opened()
        s.answers = [.canceled]
        try await refuses("turned off after a cancel") { try await m.turnOffCloud() }
        try expect(s.syncs && m.notice == nil,"off, or an alert for a cancel")
        try await m.turnOffCloud()
        try expect(!s.syncs && !m.cloud.on && m.accounts.count == 2 && !m.offersCloud,"not simply off")
    }
    await test("T-63 a cancel is never an alert, anything else is") {
        let s = Stage(), m = try await s.opened()
        m.explain(LockProblem.canceled,"Title")
        try expect(m.notice == nil,"an alert for a cancel")
        m.explain(Problem("The reason."),"Title")
        try expect(m.notice?.title == "Title" && m.notice?.text == "The reason.","no reason")
        try expect(m.reason(LockProblem.canceled) == nil && m.reason(Problem("The reason.")) == "The reason." && m.reason(LockProblem.failed) == "Face ID did not recognize you. Try again.","a page says something else")
    }
}

// The made-up services behave like the real ones, or the pictures would lie.
@MainActor private static func demo() async {
    await test("T-13 every demo scenario reaches its screen") {
        for scenario in DemoScenario.allCases where scenario != .locked {
            let m = AppModel(.demo(scenario))
            await m.start(); m.moved(to:.active)
            let end: AppModel.Phase = !scenario.hasVault ? .welcome : scenario.problem.map { .locked($0) } ?? .open
            try await wait("\(scenario)") { m.phase == end }
            if end == .open { try await wait("\(scenario) settles") { !m.refreshing } }
            try expect(m.isOpen ? m.accounts.count >= scenario.accounts.count : m.accounts.isEmpty,"\(scenario) has \(m.accounts.count)")
        }
        try expect(Demo.full.count >= 8 && Demo.many.count == 200,"too few accounts")
        for a in Demo.full+Demo.digits+Demo.many+Demo.mac { try a.validate() }
        try expect(Set(Demo.full.map { $0.icon == nil }).count == 2,"icons on all or on none")
    }
    await test("T-13 the demo adds, refuses, edits and remembers") {
        let m = AppModel(.demo(.full))
        await m.start(); m.moved(to:.active)
        try await wait("open") { m.isOpen }
        let a = demoAccount("New One"), count = m.accounts.count
        try await m.add(a)
        try await refuses("took the same key twice") { try await m.add(demoAccount("New One")) }
        var b = a; b.notes = "kept"; b.token = demoAccount("Other").token
        try await m.replace(a,with:b)
        try expect(m.account(a.id)?.notes == "kept" && m.account(a.id)?.token == a.token,"the key changed")
        try await refuses("edited an old copy") { try await m.replace(a,with:b) }
        m.lock(); await m.unlock()
        try expect(m.accounts.count == count+1,"forgot after the lock")
    }
    await test("T-13 the demo keeps deleted accounts like the real one") {
        let m = AppModel(.demo(.trash))
        await m.start(); m.moved(to:.active)
        try await wait("open") { m.isOpen && !m.refreshing }
        try expect(m.trash.map(\.daysLeft) == [30,12,2,1] && m.accounts == Demo.full,"days: \(m.trash.map(\.daysLeft))")
        let first = m.trash[0]
        try await m.putBack(first)
        try expect(m.accounts.count == Demo.full.count+1 && m.trash.count == 3,"not put back")
        try await m.remove(m.account(first.id)!)
        try expect(m.trash[0].id == first.id && m.trash[0].daysLeft == 30,"a new deletion is not on top")
        try await m.erase(m.trash)
        m.lock(); await m.unlock()
        try expect(m.trash.isEmpty && m.accounts == Demo.full,"not empty after emptying")
        let alone = AppModel(.demo(.trashOnly))
        await alone.start(); alone.moved(to:.active)
        try await wait("open") { alone.isOpen && !alone.refreshing }
        try expect(alone.accounts.isEmpty && alone.trash.count == 2,"\(alone.accounts.count) accounts, \(alone.trash.count) deleted")
        for (account,_) in Demo.deleted { try account.validate() }
    }
    await test("T-13 the demo connects and combines") {
        let m = AppModel(.demo(.cloudPassword))
        await m.start(); m.moved(to:.active)
        try await refuses("connected without a password") { try await m.connect(password:nil) }
        try await refuses("took a wrong password") { try await m.connect(password:"wrong") }
        try await m.connect(password:" \(Demo.password)\n")
        try expect(m.isOpen && m.accounts.count == Demo.mac.count && m.cloud.on && m.cloud.devices == 3,"\(m.accounts.count) accounts, \(m.cloud.devices) devices")
    }
} }
