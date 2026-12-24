import CryptoKit
import Foundation

// What a lock ends on iPhone and iPad: questions of Face ID and Touch ID that nobody answered, waits for iCloud, and answers
// that come after it, on the lock screen or in the next opening. The vault, the Face ID rules and the Access PIN are the real
// code in a scratch folder; the questions, iCloud and the chip are made up here.

private let lateKey = "LATEA-LATEB-LATEC-LATED-LATEE-LATEF"
private let laterKey = "LATEG-LATEH-LATEJ-LATEK-LATEL-LATEM"
private let latePin = "482915"
private let lateSettings = ["cloudOn","cloudLast","cloudTrouble","cloudGone","cloudErasing","cloudAsks","cloudDeclined","cloudExpecting","passwordAdvice"]

// The questions of Face ID, Touch ID and the passcode. Every one gets a yes, or nobody answers and it stays on the screen.
private final class Questions: @unchecked Sendable {
    private let lock = NSLock()
    private var _no: LockProblem?, _quiet = false, _open = 0, _asked = 0, _face = "owner", _record: FaceRecord?
    var quiet: Bool { get { lock.withLock { _quiet } } set { lock.withLock { _quiet = newValue } } }
    var face: String { get { lock.withLock { _face } } set { lock.withLock { _face = newValue } } }
    var no: LockProblem? { get { lock.withLock { _no } } set { lock.withLock { _no = newValue } } }     // the answer in place of a yes
    var open: Int { lock.withLock { _open } }           // on the screen now
    var asked: Int { lock.withLock { _asked } }
    func ask() async throws {
        lock.withLock { _asked += 1 }
        if let no { throw no }
        guard quiet else { return }
        lock.withLock { _open += 1 }
        defer { lock.withLock { _open -= 1 } }
        while quiet, !Task.isCancelled { try? await Task.sleep(for:.milliseconds(5)) }
        if Task.isCancelled { throw LockProblem.canceled }
    }
    var faces: FaceGuard {
        FaceGuard(FaceStore(enrolled:{ Data(self.face.utf8) },load:{ self.lock.withLock { self._record } },save:{ next in self.lock.withLock { self._record = next }; return true }))
    }
}
// iCloud, with one step that can be held. A wait that changes nothing ends when it is canceled, unless it is `stubborn`.
private final class LateCloud: CloudService, @unchecked Sendable {
    private let lock = NSLock()
    private var _old: OldKey?, held: String?, _waits = false, _stubborn = false, skips = 0, _looks = 0, _did: [String] = []
    var waits: Bool { lock.withLock { _waits } }
    var looks: Int { lock.withLock { _looks } }
    var did: [String] { lock.withLock { _did } }
    var old: OldKey? { get { lock.withLock { _old } } set { lock.withLock { _old = newValue } } }       // what a typed key turns out to be
    // `after`: lets so many of them pass first.
    func hold(_ name: String,stubborn: Bool = false,after skip: Int = 0) { lock.withLock { (held,_stubborn,skips) = (name,stubborn,skip) } }
    func release() { lock.withLock { held = nil } }
    private func pass(_ name: String,changes: Bool) async throws {
        if lock.withLock({ let one = held == name && skips > 0; if one { skips -= 1 }; return one }) { return }
        while lock.withLock({ held == name }) {
            if Task.isCancelled, !changes, !lock.withLock({ _stubborn }) { lock.withLock { _waits = false }; throw CancellationError() }
            lock.withLock { _waits = true }
            await withCheckedContinuation { next in DispatchQueue.global().asyncAfter(deadline:.now()+0.005) { next.resume() } }
        }
        lock.withLock { _waits = false; if !["status","devices","copies","a day"].contains(name) { _did.append(name) } }      // these only read
    }
    private var new: SyncState { SyncState(password:laterKey,salt:Data(repeating:9,count:32),key:Data(repeating:3,count:32)) }
    func status() async -> CloudStatus { lock.withLock { _looks += 1 }; try? await pass("status",changes:true); return CloudStatus(on:true,devices:1) }
    func search() -> AsyncStream<CloudFinding> { AsyncStream { $0.yield(.nothing) } }
    func join(password: String?) async throws -> SyncState { try await pass("join",changes:false); if let old { throw old }; return new }
    func startNew(noOtherDevice: Bool) async throws -> SyncState { try await pass("startNew",changes:false); return new }
    func startOver() async throws -> SyncState { try await pass("startOver",changes:false); return new }
    func undoStartOver() async -> String? { try? await pass("undoStartOver",changes:true); return nil }
    func others(_ state: SyncState) async -> [SharedBody] { [] }
    func send(_ body: VaultBody) async { Cloud.push(body,[]) }       // a new Recovery Key needs this device's own file there
    func connected(_ state: SyncState) async {}
    func disconnected() async {}
    func leave(_ body: VaultBody) async { try? await pass("leave",changes:true) }
    func shareChanged(_ state: SyncState) async { try? await pass("shareChanged",changes:true) }
    func eraseCheck(_ state: SyncState) async -> EraseCheck { EraseCheck() }
    func eraseAll() async -> Erased { try? await pass("eraseAll",changes:true); return Erased(devices:1) }
    func remove(_ device: CloudDevice) async throws { try await pass("remove",changes:true) }
    // The pages of Settings. One daily copy, which has an account that the list has not.
    static let day = DailyCopy(file:"TouchOTP-1A2B3C4D-2026-12-20.touchotp",day:"2026-12-20")
    func devices(_ state: SyncState) async -> [CloudDevice] { try? await pass("devices",changes:false); return [] }
    func copies(_ state: SyncState) async -> [DailyCopy] { try? await pass("copies",changes:false); return [Self.day] }
    func accounts(in copy: DailyCopy,_ state: SyncState) async throws -> [Account] { try await pass("a day",changes:false); return [demoAccount("Willow")] }
}
// The app's own vault service, which keeps no visit, and neither does this: `last` says whether the vault is still in memory.
private final class LateVault: VaultService, @unchecked Sendable {
    let inner: DeviceVaultService
    private(set) weak var last: PhoneVault?
    init(_ inner: DeviceVaultService) { self.inner = inner }
    var exists: Bool { inner.exists }
    var unlockName: String { inner.unlockName }
    var hasPin: Bool { inner.hasPin }
    func open(_ reason: String) async throws -> any VaultSession {
        do {
            let made = try await inner.open(reason)
            last = made as? PhoneVault
            return made
        } catch let changed as FaceChanged {        // opened, and behind the page for the Recovery Key
            last = Mirror(reflecting:changed.gate).children.compactMap { $0.value as? PhoneVault }.first
            throw changed
        }
    }
    func confirm(_ reason: String) async throws { try await inner.confirm(reason) }
    func clearLockout() async throws { try await inner.clearLockout() }
    func setAside() async throws { try await inner.setAside() }
    func pinState() async -> PinState { await inner.pinState() }
    func setPin(_ pin: String,for session: any VaultSession,while pass: StepPass) async throws { try await inner.setPin(pin,for:session,while:pass) }
    func turnOffPin(while pass: StepPass) async throws { try await inner.turnOffPin(while:pass) }
}
private final class Hit: @unchecked Sendable {
    private let lock = NSLock()
    private var _was = false
    var was: Bool { lock.withLock { _was } }
    func hit() { lock.withLock { _was = true } }
}
// What iOS was asked to give time for, until that ends.
@MainActor private final class Running { var names: [String] = [] }
@MainActor private final class LatePhone {
    let ask = Questions(), cloud = LateCloud(), store = DemoPinStore(), vault: LateVault, model: AppModel
    private let given = Running()
    var running: [String] { given.names }
    private var time = Date(timeIntervalSince1970:1_800_000_000)
    func wait(_ seconds: TimeInterval) { time += seconds }
    init(share: ShareDevice? = DemoSharing.own()) throws {
        for k in lateSettings { UserDefaults.standard.removeObject(forKey:k) }
        Cloud.scratch = try scratchFolder()
        let ask = ask, key = SymmetricKey(size:.bits256), folder = try scratchFolder().appendingPathComponent("TouchOTP",isDirectory:true)
        let check = DeviceCheck(name:{ "Face ID" },face:{ _ in
            try await ask.ask()
            return { file in
                guard FileManager.default.fileExists(atPath:file.path) else {
                    return (nil,DeviceFile(version:1,wrapped:Data("not a real key".utf8),peer:Data(repeating:4,count:65),box:Data()),key)
                }
                let raw = try readLimited(file)
                return (raw,try JSONDecoder().decode(DeviceFile.self,from:raw),key)
            }
        },passcode:{ _ in try await ask.ask() })
        vault = LateVault(DeviceVaultService(cloud:cloud,folder:folder,check:check,faces:ask.faces,pins:PinGuard(chip:DemoChip().chip,store:store.store),share:share))
        var phone = PhoneActions()
        let given = given
        phone.keepRunning = { name in
            given.names.append(name)
            return { if let i = given.names.firstIndex(of:name) { given.names.remove(at:i) } }
        }
        model = AppModel(Services(vault:vault,cloud:cloud,phone:phone))
        model.now = { [unowned self] in self.time }
    }
    func open() async throws {
        let before = cloud.looks
        await model.unlock()
        try await late("open") { self.model.isOpen && self.cloud.looks > before && !self.model.refreshing }      // the look at iCloud is over
    }
    // Open, with one account, and connected to iCloud when it `syncs`.
    static func ready(syncs: Bool,share: ShareDevice? = DemoSharing.own()) async throws -> LatePhone {
        let phone = try LatePhone(share:share)
        await phone.model.start()
        phone.model.moved(to:.active)
        try await phone.model.add(demoAccount("Harbor"))
        if syncs {
            _ = try await phone.vault.last!.connect(SyncState(password:lateKey,salt:Data(repeating:7,count:32),key:Data(repeating:5,count:32)))
            await phone.vault.last!.finishSending()
        }
        phone.model.lock()
        try await phone.open()
        try await late("rest") { phone.running.isEmpty }
        return phone
    }
}
// Until it is so, for 10 seconds at the most.
@MainActor private func late(_ what: String,_ ok: () -> Bool) async throws {
    for _ in 0..<2000 { if ok() { return }; try await Task.sleep(for:.milliseconds(5)) }
    throw Failed(message:"never: \(what)")
}
// Everything the model still has, as text, without the pretend phone behind it.
@MainActor private func inMemory(_ m: AppModel) -> String {
    var all = ""
    for part in Mirror(reflecting:m).children where part.label != "services" { dump(part.value,to:&all,name:part.label) }
    return all
}
private func lateSource(_ path: String) throws -> String {
    try String(contentsOfFile:(ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? "")+"/iOS/App/"+path,encoding:.utf8)
}
// What a step said: nothing for a cancel, or that it went through.
@MainActor private func outcome(_ m: AppModel,_ step: () async throws -> Void) async -> String? {
    do { try await step(); return "it went through" } catch { return m.reason(error) }
}

enum LateTests { @MainActor static func run() async {
    await test("T-600 a lock takes an unanswered question of Face ID or Touch ID off the screen, the opened vault goes out of memory at once, and nothing that was asked for happens") {
        let steps: [(name: String,run: @MainActor (AppModel) async -> Void)] = [
            ("set an Access PIN",{ _ = await $0.setPin(latePin,latePin) }),
            ("turn off the Access PIN",{ await $0.turnOffPin() }),
            ("show the setup QR",{ await $0.showSetupQR($0.accounts[0]) }),
            ("show the Recovery Key",{ _ = await $0.backupPassword() }),
            ("export",{ _ = try? await $0.exportBackup("demo-file-password","demo-file-password") }),
            ("import",{ _ = try? await $0.importAccounts([demoAccount("Juniper")]) }),
            ("remove a device",{ $0.openDevices(); await $0.askRemove(CloudDevice(file:"TouchOTP-1A2B3C4D.touchotp",changed:nil)) }),
            ("turn off iCloud",{ try? await $0.turnOffCloud() }),
            ("change the Recovery Key",{ _ = try? await $0.changeRecoveryKey() }),
            ("start over in iCloud",{ _ = try? await $0.startOverInCloud() }),
            ("delete the iCloud copy",{ _ = try? await $0.eraseCloud(rest:false) }),
            ("enter the passcode",{ await $0.clearLockout() })]
        var wrong: [String] = []
        for (name,run) in steps {
            let phone = try await LatePhone.ready(syncs:true), m = phone.model
            defer { phone.ask.quiet = false }
            try expect(phone.vault.last != nil,"\(name): no vault is open, so this proves nothing")
            phone.ask.quiet = true
            let step = Task { await run(m) }
            try await late("the question to \(name)") { phone.ask.open == 1 }
            m.lock()
            for _ in 0..<400 where phone.ask.open > 0 || phone.vault.last != nil { try await Task.sleep(for:.milliseconds(5)) }
            if phone.ask.open > 0 { wrong.append("\(name): the question is still there") }
            if phone.vault.last != nil { wrong.append("\(name): the vault is still in memory") }
            phone.ask.quiet = false
            await step.value
            try expect(!m.isOpen && m.banner == nil && m.notice == nil && m.newKey == nil && m.data.removing == nil && !m.asking && m.sheet == nil,"\(name): something came after the lock: \(m.notice?.title ?? m.banner?.text ?? "")")
            try expect(phone.store.seal == nil && phone.cloud.did.isEmpty,"\(name): it was done after the lock: \(phone.cloud.did)")
            try await phone.open()
            try expect(m.syncing && m.accounts.map(\.site) == ["Harbor"],"\(name): the next opening has \(m.accounts.map(\.site))")
            m.lock()
        }
        // The question that opens the app is one of them.
        let phone = try await LatePhone.ready(syncs:false), m = phone.model
        defer { phone.ask.quiet = false }
        m.lock()
        phone.ask.quiet = true
        let step = Task { await m.unlock() }
        try await late("the question at the start") { phone.ask.open == 1 }
        m.moved(to:.background)
        for _ in 0..<400 where phone.ask.open > 0 { try await Task.sleep(for:.milliseconds(5)) }
        if phone.ask.open > 0 { wrong.append("unlock: the question is still there") }
        phone.ask.quiet = false
        await step.value
        try expect(m.phase == .locked(nil) && m.notice == nil,"unlock: \(m.phase)")
        try expect(wrong.isEmpty,"\n         "+wrong.joined(separator:"\n         "))
        // The real question ends with the wait for it.
        let live = try lateSource("Logic/DeviceVaultService.swift")
        try expect(live.contains("withTaskCancellationHandler(operation:{ try await ctx.evaluatePolicy") && live.contains("onCancel:{ asking.invalidate() }"),"the question of iOS is not ended with its wait")
    }
    await test("T-31 a yes that took longer than three minutes counts as use, so it is not followed by a lock") {
        for what in ["confirm","Access PIN"] {
            let phone = try await LatePhone.ready(syncs:false), m = phone.model
            defer { phone.ask.quiet = false }
            m.touched()
            phone.ask.quiet = true
            let step = Task { what == "confirm" ? await m.confirm("Test") : await m.setPin(latePin,latePin) }
            try await late("the question") { phone.ask.open == 1 }
            m.moved(to:.inactive)
            phone.wait(200)
            phone.ask.quiet = false
            let yes = await step.value
            m.moved(to:.active); m.tick()
            try expect(yes && m.isOpen,"\(what): locked right after the yes")
            phone.wait(179); m.tick(); try expect(m.isOpen,"\(what): locked too early")
            phone.wait(1); m.tick(); try expect(!m.isOpen,"\(what): it no longer locks")
        }
    }
    await test("T-601 the page for the Recovery Key after the faces changed locks after three minutes without use, and the vault behind it goes out of memory") {
        for how in ["in front","behind Control Center"] {
            let phone = try await LatePhone.ready(syncs:true), m = phone.model
            m.lock()
            phone.ask.face = "owner and somebody"
            await m.unlock()
            try expect(m.phase == .locked(.newFace) && phone.vault.last != nil,"no vault waits behind the page, so this proves nothing: \(m.phase)")
            phone.wait(170); m.tick(); try expect(m.phase == .locked(.newFace),"\(how): locked too early")
            m.touched()
            phone.wait(170); m.tick(); try expect(m.phase == .locked(.newFace) && phone.vault.last != nil,"\(how): a touch is no use")
            if how == "in front" { phone.wait(10); m.tick() } else { m.moved(to:.inactive); phone.wait(10); m.moved(to:.active) }
            try expect(m.phase == .locked(nil),"\(how): the page is still there: \(m.phase)")
            try await late("\(how): the vault out of memory") { phone.vault.last == nil }
            // Face ID leads back to the page, and the Recovery Key opens it as before.
            await m.unlock()
            try expect(m.phase == .locked(.newFace),"\(how): \(m.phase)")
            try await m.prove(lateKey)
            try expect(m.isOpen && m.accounts.map(\.site) == ["Harbor"],"\(how): the Recovery Key no longer opens it")
            m.lock()
        }
    }
    await test("T-602 what a panel of iOS answers after a lock, or in the next opening, is dropped, and an older panel never answers for a newer one") {
        for welcome in [false,true] { for (how,over) in [("in its own opening",false),("locked",true),("opened again",true)] {
            let phone = welcome ? try LatePhone() : try await LatePhone.ready(syncs:false), m = phone.model
            if welcome { await m.start(); m.moved(to:.active); try expect(m.phase == .welcome,"\(m.phase)") }
            var panel = SystemPanel(), used = 0
            try expect(!panel.answer(m) {},"a panel that nobody opened may answer")
            panel.show(m)
            try expect(panel.open && panel.number == 1,"it does not open")
            let first = panel
            if over { if welcome { m.moved(to:.background) } else { m.lock() } }
            if how == "opened again" { if welcome { m.moved(to:.active) } else { try await phone.open() } }
            first.answer(m) { used += 1 }
            try expect(used == (over ? 0 : 1),"\(welcome ? "welcome" : "open"), \(how): the answer was \(over ? "used" : "lost")")
            if how == "locked" { if !welcome { var next = SystemPanel(); next.show(m); try expect(!next.open,"it opens over the lock screen") }; continue }
            panel.show(m)
            try expect(panel.number == 2 && panel.answer(m) {},"the next panel is refused")
            try expect(!over || !first.answer(m) {},"the older panel speaks for the newer one")
            if !welcome { m.lock() }
        } }
        // Every panel comes in this way, and each is a view of its own.
        for file in ["Add/AddView.swift","Vault/ImportBackupView.swift","Vault/ExportBackupView.swift"] {
            let page = try lateSource(file)
            for direct in [".photosPicker(",".fileImporter(",".fileExporter("] { try expect(!page.contains(direct),"\(file) opens a panel by itself") }
        }
        let panels = try lateSource("SystemPanels.swift")
        try expect(panels.contains(".id(panel.number)") && panels.contains(".onChange(of:model.visit) { panel.open = false }"),"a panel stays through a lock")
    }
    await test("T-602 a photo, a copy or a file that is still being read at a lock never comes in after it, and the page says so") {
        let link = "otpauth://totp/Maple:alex@example.com?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Maple"
        for kind in [LateRead.Kind.photo,.copy,.file] { for welcome in [false,true] { for (how,over) in [("no lock",false),("locked",true),("opened again",true)] {
            let phone = welcome ? try LatePhone() : try await LatePhone.ready(syncs:false), m = phone.model, name = "\(kind), \(welcome ? "welcome" : "open"), \(how)"
            if welcome { await m.start(); m.moved(to:.active) }
            let reading = LateRead(), cloud = phone.cloud
            var draft: AccountDraft?
            cloud.hold("join",stubborn:true)            // stands in for iCloud Photos, which takes its time
            let step = reading.read(kind,m) { _ = try await cloud.join(password:nil); return try AccountDraft(link:link) } then: { draft = try? $0.get() }
            try await LateTests.arrives(cloud)
            try expect(reading.now == kind,"\(name): the page does not say that it is reading")
            if over { if welcome { m.moved(to:.background) } else { m.lock() } }
            if how == "opened again" { if welcome { m.moved(to:.active) } else { try await phone.open() } }
            let said = over ? reading.locked() : nil
            cloud.release()
            await step.value
            try expect((draft == nil) == over,"\(name): \(over ? "it filled the form" : "it is lost")")
            try expect(reading.now == nil && said == (over ? kind.dropped : nil),"\(name): it says \(said ?? "nothing")")
            try expect(reading.locked() == nil,"\(name): said twice")
            if !welcome { m.lock() }
        } } }
        try expect(LateRead.Kind.photo.dropped.hasPrefix("The photo was not used"),"\(LateRead.Kind.photo.dropped)")
        // The newest one counts.
        let phone = try await LatePhone.ready(syncs:false), reading = LateRead()
        var got: [String] = []
        phone.cloud.hold("join",stubborn:true)
        let slow = reading.read(.photo,phone.model) { _ = try await phone.cloud.join(password:nil); return "photo" } then: { got.append((try? $0.get()) ?? "") }
        try await LateTests.arrives(phone.cloud)
        await reading.read(.copy,phone.model) { "copy" } then: { got.append((try? $0.get()) ?? "") }.value
        phone.cloud.release(); await slow.value
        try expect(got == ["copy"],"it took \(got)")
        // A copy for a field of a form that stays.
        phone.cloud.hold("join",stubborn:true)
        let paste = Task { await outcome(phone.model) { _ = try await phone.model.unlessLocked { try await phone.cloud.join(password:nil) } } }
        try await LateTests.arrives(phone.cloud)
        phone.model.lock(); try await phone.open()
        phone.cloud.release()
        let said = await paste.value
        try expect(said == nil,"a copy came in after the lock: \(said ?? "")")
        for (file,words) in [("Add/AddView.swift","reading.locked()"),("Vault/ImportBackupView.swift","reading.locked()"),("Add/AccountForm.swift","LateRead.Kind.copy.dropped")] {
            try expect(try lateSource(file).contains(words),"\(file) does not say that something was dropped")
        }
        try expect(try lateSource("Add/AddView.swift").contains("guard !model.showsCover else { return }"),"a code that the camera sees at the lock fills the form")
    }
    await test("T-603 a Recovery Key that was typed on the Connect page is gone at a lock, from its field and from memory") {
        for welcome in [false,true] {
            let phone = welcome ? try LatePhone() : try await LatePhone.ready(syncs:false), m = phone.model
            if welcome { await m.start(); m.moved(to:.active) }
            m.sheet = .connect
            m.typedKey = laterKey
            try expect(inMemory(m).contains(laterKey),"it was never there, so this proves nothing")
            m.moved(to:.background)
            try expect(m.typedKey.isEmpty && !inMemory(m).contains(laterKey),"it outlives the lock")
        }
        let page = try lateSource("Setup/ConnectView.swift")
        try expect(!page.contains("var typed") && page.contains("Bindable(model).typedKey") && page.contains("onChange(of:model.visit) { now.locked() }"),"the page keeps a key of its own")
    }
    await test("T-604 Connect, a new iCloud copy and Start Over that wait over a lock end there: they never go on in the next opening") {
        let steps: [(name: String,at: String,run: @MainActor (AppModel) async throws -> Void)] = [
            ("Connect","join",{ try await $0.connect(password:laterKey) }),
            ("a new iCloud copy","startNew",{ try await $0.startNewBackup() }),
            ("Start Over","startOver",{ _ = try await $0.startOverInCloud() })]
        for (name,at,run) in steps {
            // The wait ends with the lock.
            if at != "join" {
                let phone = try await LatePhone.ready(syncs:false), m = phone.model
                defer { phone.cloud.release() }
                phone.cloud.hold(at)
                let step = Task { await outcome(m) { try await run(m) } }
                try await arrives(phone.cloud)
                m.lock()
                try await late("\(name): the end of the wait") { !phone.cloud.waits }
                let said = await step.value
                try expect(said == nil && m.notice == nil,"\(name): it says \(said ?? m.notice?.title ?? "")")
                try expect(phone.cloud.did.isEmpty,"\(name): it did \(phone.cloud.did)")
                try await late("\(name): the time iOS gave") { phone.running.isEmpty }
            }
            // iCloud answers all the same, when the vault is open again.
            let phone = try await LatePhone.ready(syncs:false), m = phone.model
            defer { phone.cloud.release() }
            phone.cloud.hold(at,stubborn:true)
            let step = Task { await outcome(m) { try await run(m) } }
            try await arrives(phone.cloud)
            m.lock()
            try await phone.open()
            phone.cloud.release()
            let said = await step.value, on = await phone.vault.last?.syncing()
            try expect(said == nil,"\(name): the next opening says \(said ?? "")")
            try expect(m.isOpen && on == false && !m.syncing,"\(name): the next opening was connected")
            try expect(m.newKey == nil && m.sheet == nil && !m.keyUnsaved && m.notice == nil,"\(name): the next opening shows something of it")
            try expect(phone.cloud.did == (at == "startOver" ? [at,"undoStartOver"] : [at]),"\(name): it did \(phone.cloud.did)")
            m.lock()
        }
        // On the welcome there is nothing to lock, and leaving the app ends it too.
        let phone = try LatePhone(), m = phone.model
        defer { phone.cloud.release() }
        await m.start(); m.moved(to:.active)
        phone.cloud.hold("join",stubborn:true)
        let step = Task { await outcome(m) { try await m.connect(password:laterKey) } }
        try await arrives(phone.cloud)
        m.moved(to:.background); m.moved(to:.active)
        phone.cloud.release()
        let said = await step.value
        try expect(said == nil && m.phase == .welcome && phone.ask.asked == 0 && !phone.vault.exists,"the welcome went on: \(said ?? ""), \(m.phase)")
    }
    await test("T-604 the lock screen says nothing about iCloud or an import that ended, and neither does the next opening") {
        let phone = try await LatePhone.ready(syncs:false), m = phone.model, turn = m.visit
        m.lock()
        m.say("iCloud is on")
        try expect(m.banner == nil,"the lock screen says \(m.banner?.text ?? "")")
        try await phone.open()
        m.say("Imported 2 accounts",from:turn)
        try expect(m.banner == nil,"the next opening says \(m.banner?.text ?? "")")
        m.say("Imported 2 accounts",from:m.visit)
        try expect(m.banner?.text == "Imported 2 accounts","its own opening says nothing")
        let connect = try lateSource("Setup/ConnectView.swift"), restore = try lateSource("Vault/ImportBackupView.swift")
        try expect(connect.contains("model.say(\"iCloud is on\",from:turn)") && restore.contains("model.say(\"Imported \\(count(added))\",from:turn)"),"a page does not name its opening")
        m.lock()
    }
    await test("T-605 changing the Recovery Key, turning iCloud off, deleting the iCloud copy and removing a device ask iOS for time, and finish after a lock") {
        let other = CloudDevice(file:"TouchOTP-1A2B3C4D.touchotp",changed:nil)
        let steps: [(name: String,at: String,run: @MainActor (AppModel) async throws -> Void,done: @MainActor (AppModel) async -> Bool)] = [
            ("Change Recovery Key","shareChanged",{ _ = try await $0.changeRecoveryKey() },{ m in let key = await m.backupPassword(); return key != nil && key != lateKey && m.keyUnsaved }),
            ("Turn Off iCloud","leave",{ try await $0.turnOffCloud() },{ !$0.syncing }),
            ("Delete the iCloud Copy","eraseAll",{ _ = try await $0.eraseCloud(rest:false) },{ !$0.syncing }),
            ("Remove a device","remove",{ _ = try await $0.removeDevice(other) },{ $0.syncing }),
            ("Remove on the Devices page","remove",{ $0.data.removing = other; await $0.removeChosen(other) },{ $0.syncing })]
        for (name,at,run,done) in steps {
            let phone = try await LatePhone.ready(syncs:true), m = phone.model
            defer { phone.cloud.release() }
            phone.cloud.hold(at)
            let step = Task { _ = try? await run(m) }
            try await arrives(phone.cloud)
            let asked = phone.running
            m.lock()
            phone.cloud.release()
            await step.value
            try expect(!asked.isEmpty,"\(name): iOS was not asked for time")
            try expect(phone.cloud.did == [at],"\(name): it was not finished: \(phone.cloud.did)")
            try await late("\(name): the end of that time") { phone.running.isEmpty }
            try expect(m.banner == nil && m.newKey == nil,"\(name): the lock screen shows something")
            await m.unlock()
            try await late("\(name): open again") { m.isOpen && !m.refreshing }
            try expect(await done(m) && m.accounts.map(\.site) == ["Harbor"],"\(name): what was done is gone")
            m.lock()
        }
    }
    await test("T-573 a lock lets go of the opened vault at once while Devices, Daily Backups or one day is still being read, also after a removal and a new name, which are kept, and while the status is asked for") {
        let other = CloudDevice(file:"TouchOTP-1A2B3C4D.touchotp",changed:nil)
        let steps: [(name: String,at: String,skip: Int,run: @MainActor (AppModel) async -> Void)] = [
            ("Devices","devices",0,{ $0.openDevices() }),
            ("Daily Backups","copies",0,{ $0.openDailyBackups() }),
            ("one day","a day",0,{ $0.data.page = .dailyBackups; await $0.openDay(LateCloud.day) }),
            ("Bring Back","a day",1,{ m in m.data.page = .dailyBackups; await m.openDay(LateCloud.day); if let one = m.data.missing.first { await m.takeBack(one) } }),
            ("Rename","devices",0,{ $0.data.page = .devices; _ = await $0.renameDevice("Den") }),
            ("Remove","devices",0,{ $0.data.page = .devices; $0.data.removing = other; await $0.removeChosen(other) }),
            ("the status after a look","status",1,{ await $0.refresh() })]
        var wrong: [String] = []
        for (name,at,skip,run) in steps {
            let phone = try await LatePhone.ready(syncs:true), m = phone.model
            defer { phone.cloud.release() }
            phone.cloud.hold(at,after:skip)
            let step = Task { await run(m) }
            try await arrives(phone.cloud)
            try expect(phone.vault.last != nil,"\(name): no vault is open, so this proves nothing")
            m.lock()
            for _ in 0..<400 where phone.vault.last != nil { try await Task.sleep(for:.milliseconds(5)) }
            if phone.vault.last != nil { wrong.append("\(name): the vault is still in memory") }
            phone.cloud.release()
            await step.value
            try expect(m.data.devices.isEmpty && m.data.copies.isEmpty && m.data.missing.isEmpty && m.data.problem == nil && m.banner == nil && !m.isOpen,"\(name): something came after the lock")
            try await phone.open()
            try expect(m.accounts.map(\.site) == ["Harbor"],"\(name): the next opening has \(m.accounts.map(\.site))")
            if name == "Remove" { try expect(phone.cloud.did.first == "remove","the device was not removed") }
            if name == "Rename" { let list = await phone.vault.last!.devices(); try expect(list.first?.name == "Den","the new name is lost") }
            m.lock()
        }
        try expect(wrong.isEmpty,"\n         "+wrong.joined(separator:"\n         "))
    }
    await test("T-606 only the card goes to the thread that finds the 6 words, never People, and the words stay the same") {
        let code = try lateSource("Logic/AppModel.swift")
        for line in code.split(separator:"\n") where line.contains("nonisolated static func words(") {
            try expect(!line.contains("SharingBook"),"all of People goes along: \(line.trimmingCharacters(in:.whitespaces))")
        }
        let book = DemoSharing.book, reply = DemoSharing.reply("Riley Chen",DemoSharing.riley,to:DemoSharing.sent), plain = DemoSharing.card("Riley Chen",DemoSharing.riley)
        try expect(book.answered(reply) != nil && book.answered(plain) == nil,"both cards are of one kind, so this proves nothing")
        for card in [reply,plain] {
            let found = try await AppModel.words(for:card,answered:book.answered(card))
            try expect(try found == book.words(for:card) && found.count == 6,"other words: \(found)")
        }
    }
    await test("T-155 the advice to keep a new Recovery Key waits while another message is on the screen, and comes after it") {
        let phone = try await LatePhone.ready(syncs:false), m = phone.model
        try await m.startNewBackup()
        let first = Notice(title:"Something else",text:"Words.")
        m.notice = first
        // A time on purpose: the advice looks 0.8 s after its key was made, and it must find the other message there.
        try await Task.sleep(for:.seconds(1.2))
        try expect(m.notice == first,"it took the place of the other message")
        m.dismiss(first)
        try await late("the advice") { m.notice?.title == "Keep your Recovery Key" }
        if let shown = m.notice { m.dismiss(shown) }
        try expect(!m.keyUnsaved,"the answer does not count")
        // Answered on its page while it waits: it does not come anymore.
        try await m.startNewBackup()
        m.notice = first
        m.recoveryKeyIsSaved()
        m.dismiss(first)
        try await Task.sleep(for:.seconds(1.2))         // on purpose: nothing may come
        try expect(m.notice == nil,"it asks again after Saved")
        m.lock()
    }
    await oldAccounts()
    await findings()
    for k in lateSettings { UserDefaults.standard.removeObject(forKey:k) }
}
    // What the Connect page says when iCloud cannot tell which key counts.
    @MainActor private static func findings() async {
        final class Pace: @unchecked Sendable {
            private let lock = NSLock()
            private var time: TimeInterval = 0, _step = 0.001
            var step: TimeInterval { get { lock.withLock { _step } } set { lock.withLock { _step = newValue } } }
            func next() -> TimeInterval { lock.withLock { time += _step; return time } }
            var now: TimeInterval { lock.withLock { time } }
        }
        let salts = [Data(repeating:1,count:32),Data(repeating:2,count:32)], body = SharedBody(accounts:[demoAccount("Birch")],marks:[:],gone:[:])
        // iCloud as one new device sees it: the files that are here, and those that are only named.
        @MainActor func cloud(_ pace: Pace,keychain: [CloudKey] = [],named: Set<String> = []) -> PhoneCloud {
            PhoneCloud(keys:CloudKeys(load:{ keychain.first },share:{ _ in true },all:{ keychain }),
                       sight:CloudSight(signedIn:{ true },watch:{ queue,report in queue.async { report(named,true) }; return {} }),clock:{ pace.next() },pace:0.002,limit:0.3,
                       faces:FaceGuard(FaceStore(enrolled:{ Data("owner".utf8) },load:{ nil },save:{ _ in true })))
        }
        // What the page says once `seconds` have passed.
        @MainActor func says(_ cloud: PhoneCloud,_ pace: Pace,after seconds: TimeInterval) async -> CloudFinding? {
            final class Page { var last: CloudFinding? }
            let page = Page(), reader = Task { for await each in cloud.search() { page.last = each } }, end = pace.now+seconds
            pace.step = 1
            for _ in 0..<2000 where pace.now < end { try? await Task.sleep(for:.milliseconds(5)) }
            pace.step = 0.001
            try? await late("an answer") { page.last != nil }
            reader.cancel()
            return page.last
        }
        @MainActor func note() throws {
            try FileManager.default.createDirectory(at:Cloud.folder.note(salts[0]).deletingLastPathComponent(),withIntermediateDirectories:true)
            try KeyNote.seal(next:salts[1],key:try Backup.derive(lateKey,salt:salts[0]),salt:salts[0]).write(to:Cloud.folder.note(salts[0]))
        }
        await test("T-591 the Connect page says so when iCloud named files and never brought them, and when no file shows which Recovery Key is the newest") {
            Cloud.scratch = try scratchFolder(); Cloud.scratchIsMissing = false
            let pace = Pace(), away = await says(cloud(pace,named:[SyncFolder.name(UUID())]),pace,after:400)
            try expect(away == .missing(1),"files that never came: \(String(describing:away))")
            // The key was changed, and the file of the new one is nowhere.
            Cloud.scratch = try scratchFolder(); try note()
            let other = Pace(), nothing = await says(cloud(other,keychain:[CloudKey(password:laterKey,salt:salts[1])]),other,after:400)
            try expect(nothing == .unproven,"nothing shows the newest: \(String(describing:nothing))")
            for finding in [CloudFinding.missing(1),.unproven] { try expect(finding.title == "One more step" && finding.text != CloudFinding.needsPassword(1).text && !finding.waits,"\(finding)") }
            // Both have the field, and Start Over as their words say.
            let page = try lateSource("Setup/ConnectView.swift")
            try expect(page.contains("case .needsPassword, .missing, .unproven, .asksPassword:\n            entry") && page.contains("case .unproven: return true"),"the page offers no way on")
        }
        await test("T-591 a typed Recovery Key whose note is still on its way is answered at once, and the page shows that it waits") {
            Cloud.scratch = try scratchFolder(); Cloud.scratchIsMissing = false
            try Backup.sealShared(body,key:try Backup.derive(lateKey,salt:salts[0]),salt:salts[0]).write(to:Cloud.folder.file(UUID()))
            let pace = Pace(), sky = cloud(pace,named:["Keys/"+SyncFolder.noteName(salts[0])]), first = await says(sky,pace,after:20)
            try expect(first == .needsPassword(1),"\(String(describing:first))")
            var said: String?
            let reader = Task { for await _ in sky.search() {} }        // the page is open, so iCloud's list stays
            defer { reader.cancel() }
            for _ in 0..<400 { do { _ = try await sky.join(password:lateKey) } catch { said = error.localizedDescription }; if said == CloudWords.downloading { break }; try await Task.sleep(for:.milliseconds(5)) }
            try expect(said == CloudWords.downloading,"it says \(said ?? "nothing")")
            let page = try lateSource("Setup/ConnectView.swift")
            try expect(page.contains("private var keyWaits: Bool { now.problem == CloudWords.downloading }") && page.contains("if waits || working || keyWaits { ProgressView()"),"no sign that it waits")
        }
    }
    // Get My Accounts, from the typed key to what the page says. What comes and the words are in OldAccountsTests.
    @MainActor private static func oldAccounts() async {
        let birch = demoAccount("Birch"), cedar = demoAccount("Cedar")
        func replaced(_ accounts: [Account],connects: Bool = false,unread: Unread = Unread()) -> OldKey {
            OldKey(certain:true,connects:connects,bodies:[SharedBody(accounts:accounts,marks:[:],gone:[:])],others:1,newest:nil,unread:unread)
        }
        // What the page does with a typed key: the question, and with its answer the step.
        @MainActor func type(_ m: AppModel,_ go: @escaping @MainActor (OldKey) -> Void = { _ in }) async -> String? {
            m.typedKey = laterKey
            do { try await m.connect(password:m.typedKey); return "it connected" } catch let old as OldKey { m.ask(old) { go(old) }; return nil } catch { return m.reason(error) ?? "nothing" }
        }
        await test("T-594 a replaced Recovery Key that is typed on the Connect page asks first, then Face ID, and then the accounts are here, the page stays, and Start Over is named only while it is offered") {
            for connects in [false,true] {
                let phone = try await LatePhone.ready(syncs:false), m = phone.model
                let old = replaced([demoAccount("Harbor"),birch,cedar],connects:connects,unread:Unread(broken:1))
                phone.cloud.old = old
                m.sheet = .connect
                var step: Task<String?,Never>?
                let said = await type(m) { old in step = Task { await outcome(m) { try await m.getOldAccounts(old) } } }
                try expect(said == nil,"it says \(said ?? "")")
                guard let question = m.question else { throw Failed(message:"no question") }
                try expect(question.title == old.title && question.text == old.text(Device.name,now:m.now()) && question.stay == "Cancel" && question.answers.map(\.title) == ["Go On Without It"],"the question is \(question)")
                let asked = phone.ask.asked
                try expect(m.accounts.map(\.site) == ["Harbor"] && m.typedKey.isEmpty,"something came before the answer, or the key is still in the field")
                m.question = nil; question.answers[0].act()
                let done = await step?.value
                try expect(done == "it went through" && phone.ask.asked == asked+1,"\(done ?? "nothing"), Face ID asked \(phone.ask.asked-asked) times")
                try expect(m.accounts.map(\.site).sorted() == ["Birch","Cedar","Harbor"] && !m.syncing && m.sheet == .connect,"\(m.accounts.map(\.site)), \(String(describing:m.sheet))")
                guard let result = m.notice else { throw Failed(message:"no result") }
                try expect(result.title == "Your accounts are here" && result.text.hasPrefix("2 accounts came.") && result.text.contains("damaged"),"\(result)")
                try expect(result.text.contains("Start Over") == !connects && question.text.contains("Start Over") == !connects,"Start Over is \(connects ? "" : "not ")named")
                m.lock()
                try expect(m.notice == nil && m.sheet == .connect,"the lock screen names what came")
                try await phone.open()
                try expect(m.accounts.count == 3,"it was not kept: \(m.accounts.map(\.site))")
                m.lock()
            }
        }
        await test("T-594 on the welcome the accounts begin a new vault after one question of Face ID, and the Access PIN is offered as after an import") {
            let phone = try LatePhone(), m = phone.model
            await m.start(); m.moved(to:.active)
            phone.cloud.old = replaced([birch,cedar])
            m.sheet = .connect
            _ = await type(m)
            try expect(m.question != nil && phone.ask.asked == 0 && !phone.vault.exists,"asked for a face, or begun, before the answer")
            m.question = nil
            try await m.getOldAccounts(phone.cloud.old!)
            try expect(m.isOpen && phone.ask.asked == 1 && phone.vault.exists && m.accounts.map(\.site).sorted() == ["Birch","Cedar"] && !m.syncing,"\(m.phase), asked \(phone.ask.asked) times, \(m.accounts.map(\.site))")
            try expect(m.sheet == .connect,"the page closed")
            if let shown = m.notice { m.dismiss(shown) }
            m.sheet = nil
            try await late("the offer of the Access PIN") { m.sheet == .pin }
            m.lock()
            // Nothing in the files: that begins no vault.
            let other = try LatePhone(), n = other.model
            await n.start(); n.moved(to:.active)
            try await n.getOldAccounts(replaced([]))
            try expect(n.phase == .welcome && !other.vault.exists && other.ask.asked == 0 && n.notice?.title == "No accounts are missing here","\(n.phase), \(n.notice?.title ?? "no result")")
            try expect(DemoSharing.isWhole,"the demo iPhone of the other tests lost its sharing keys")
        }
        await test("T-594 a no to Face ID adds nothing, and iCloud that was turned on meanwhile is said and adds nothing") {
            let phone = try await LatePhone.ready(syncs:false), m = phone.model, old = replaced([birch])
            phone.ask.no = .canceled
            var said = await outcome(m) { try await m.getOldAccounts(old) }
            try expect(said == nil && m.accounts.map(\.site) == ["Harbor"] && m.notice == nil,"after a no: \(said ?? ""), \(m.accounts.map(\.site))")
            phone.ask.no = nil
            let on = try await LatePhone.ready(syncs:true), n = on.model
            said = await outcome(n) { try await n.getOldAccounts(old) }
            try expect(said == "iCloud is on here now. Nothing was changed." && n.accounts.map(\.site) == ["Harbor"] && n.notice == nil,"\(said ?? "nothing"), \(n.accounts.map(\.site))")
            m.lock(); n.lock()
        }
        await test("T-594 a device without sharing keys gets the accounts too") {
            let phone = try await LatePhone.ready(syncs:false,share:nil), m = phone.model
            let said = await outcome(m) { try await m.getOldAccounts(replaced([birch])) }
            try expect(said == "it went through" && m.accounts.map(\.site).sorted() == ["Birch","Harbor"],"\(said ?? "nothing"), \(m.accounts.map(\.site))")
            m.lock()
        }
        await test("T-596 the vault adds nothing for an opening that has ended, for a visit that has ended, or while iCloud is on") {
            let phone = try await LatePhone.ready(syncs:false), vault = phone.vault.last!, old = replaced([birch])
            let over = StepPass(); over.end()
            do { _ = try await vault.getOldAccounts(old,while:over); throw Failed(message:"added after the lock") } catch LockProblem.canceled {}
            _ = await vault.retire()
            for each in [old,replaced([])] {
                do { _ = try await vault.getOldAccounts(each); throw Failed(message:"a visit that has ended answered") } catch LockProblem.canceled {}
            }
            let list = await vault.accounts()
            try expect(list.map(\.site) == ["Harbor"],"\(list.map(\.site))")
            let on = try await LatePhone.ready(syncs:true), said = await outcome(on.model) { _ = try await on.vault.last!.getOldAccounts(old) }
            try expect(said == "iCloud is on here now. Nothing was changed.","\(said ?? "nothing")")
            phone.model.lock(); on.model.lock()
        }
        await test("T-595 the result carries what the question knew of files that nobody could read, and names the accounts that are here in another version") {
            var other = demoAccount("Harbor"); other.notes = "from the old file"
            let phone = try await LatePhone.ready(syncs:false), m = phone.model
            other.id = m.accounts[0].id
            let found = try await m.getOldAccounts(replaced([other,birch],unread:Unread(away:1,broken:2,newer:3)))
            try expect(found.unread == Unread(away:1,broken:2,newer:3) && !found.connects && found.left == ["Harbor"] && found.accounts == ["Birch"],"\(found)")
            try expect(m.notice?.text == found.words(Device.name) && m.accounts.first { $0.site == "Harbor" }?.notes == "","\(m.notice?.text ?? "no result")")
            m.lock()
        }
        await test("T-596 a lock during the question, during Face ID or before the save forgets the replaced key, and adds nothing, also not in the next opening") {
            final class Held {}
            for at in ["the typed key","the question","Face ID","the save"] {
                let phone = try await LatePhone.ready(syncs:false), m = phone.model
                defer { phone.ask.quiet = false; phone.cloud.release() }
                phone.cloud.old = replaced([birch])
                var step: Task<String?,Never>?
                weak var held: Held?
                let blocked = DispatchSemaphore(value:0), began = Hit()
                if at == "the typed key" {
                    phone.cloud.hold("join",stubborn:true)
                    let typing = Task { await type(m) }
                    try await arrives(phone.cloud)
                    m.lock(); phone.cloud.release()
                    let said = await typing.value
                    try expect(said == "nothing" && m.question == nil,"\(at): the lock screen has a question")
                } else {
                    do {
                        let mark = Held(); held = mark
                        _ = await type(m) { old in _ = mark; step = Task { await outcome(m) { try await m.getOldAccounts(old) } } }
                    }
                    try expect(held != nil && m.question != nil,"\(at): no question holds the key, so this proves nothing")
                    if at != "the question", let answer = m.question?.answers.first {
                        if at == "Face ID" { phone.ask.quiet = true } else {
                            // The vault is busy with something else, so the save waits its turn.
                            let vault = phone.vault.last!
                            Task { try? await vault.sharing { body,_,_,_ in began.hit(); blocked.wait(); return ((),body) } }
                            try await late("the busy vault") { began.was }
                        }
                        m.question = nil; answer.act()
                        try await late(at) { at == "Face ID" ? phone.ask.open == 1 : phone.running.contains("Saving") }
                    }
                    m.lock()
                    blocked.signal()
                    phone.ask.quiet = false
                    let said = await step?.value ?? nil
                    try expect(said == nil && m.question == nil && m.notice == nil,"\(at): it says \(said ?? m.notice?.title ?? "")")
                    try await late("\(at): the key out of memory") { held == nil }
                }
                try expect(m.typedKey.isEmpty && !inMemory(m).contains("Birch"),"\(at): something of it is still in memory")
                try await phone.open()
                try expect(m.accounts.map(\.site) == ["Harbor"] && m.question == nil && m.notice == nil,"\(at): the next opening has \(m.accounts.map(\.site))")
                m.lock()
            }
        }
        await test("T-594 the Connect page asks with the words of the replaced key, keeps nothing after Not Now, and lets a key be typed beside one that connects by itself") {
            let page = try lateSource("Setup/ConnectView.swift")
            try expect(page.contains("catch let old as OldKey") && page.contains("model.ask(old) { run(gets:true) { try await model.getOldAccounts(old) } }") && page.contains("if gets { return }"),"the page does not ask, or closes")
            try expect(page.contains("{ now.forget(); model.typedKey = \"\"; close() }"),"Not Now keeps what was typed")
            try expect(page.contains("\"Type Another Recovery Key\"") && page.contains("\"Use the Key from iCloud Keychain\""),"no field beside Connect")
        }
    }
    @MainActor private static func arrives(_ cloud: LateCloud) async throws { try await late("iCloud") { cloud.waits } }
}
