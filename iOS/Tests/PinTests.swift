import CryptoKit
import Foundation

// The Access PIN with invented PINs, a chip in memory in place of the Secure Enclave and a Keychain in memory.
// The vault is the real code in a scratch folder. What only the real chip can show is in TESTING.md, "Access PIN".

private let pinRight = "482915", pinWrong = "731406"
private let recoveryKey = "PINAA-PINAB-PINAC-PIND1-PINE2-PINF3"

// What reached iCloud: every body sent there, as the other devices would read it.
private final class Heard: CloudService, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [SharedBody] = []
    var bodies: [SharedBody] { lock.withLock { sent } }
    func status() async -> CloudStatus { CloudStatus(on:true,devices:1) }
    func search() -> AsyncStream<CloudFinding> { AsyncStream { $0.yield(.nothing) } }
    func join(password: String?) async throws -> SyncState { throw Problem("Not in this test.") }
    func startNew(noOtherDevice: Bool) async throws -> SyncState { throw Problem("Not in this test.") }
    func others(_ state: SyncState) async -> [SharedBody] { [] }
    func send(_ body: VaultBody) async { if let shared = body.shared { lock.withLock { sent.append(shared) } } }
    func connected(_ state: SyncState) async {}
    func disconnected() async {}
}

// One phone: a vault folder, Face ID that counts each question and can say no, the enrolled faces, and the
// stand-ins of the Access PIN. A new vault gets a device key of its own, so a vault that was set aside is another vault.
private final class PinPhone: @unchecked Sendable {
    private let lock = NSLock()
    private var _face = "owner", _record: FaceRecord?, _time: TimeInterval = 5000, _asked = 0, _no: LockProblem?, _unread = false, _during: (@MainActor @Sendable () -> Void)?, _reading: (@Sendable () -> Void)?
    private func locked<T>(_ work: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return work() }
    var face: String { get { locked { _face } } set { locked { _face = newValue } } }
    var time: TimeInterval { get { locked { _time } } set { locked { _time = newValue } } }
    var record: FaceRecord? { get { locked { _record } } set { locked { _record = newValue } } }
    var faceID: Int { locked { _asked } }                                                   // Face ID questions so far
    var no: LockProblem? { get { locked { _no } } set { locked { _no = newValue } } }      // Face ID says this instead of yes
    var unread: Bool { get { locked { _unread } } set { locked { _unread = newValue } } }   // the record of the faces cannot be read
    var during: (@MainActor @Sendable () -> Void)? { get { locked { _during } } set { locked { _during = newValue } } }     // happens while Face ID asks
    var reading: (@Sendable () -> Void)? { get { locked { _reading } } set { locked { _reading = newValue } } }            // happens after the yes, while the vault's key is read
    let chip = DemoChip(), store = DemoPinStore(), cloud = Heard(), key = SymmetricKey(size:.bits256), folder: URL
    private(set) var service: DeviceVaultService!
    init() throws {
        folder = try scratchFolder().appendingPathComponent("TouchOTP",isDirectory:true)
        start()
    }
    // A new start of the app: only the files and the Keychain are left.
    func start() {
        let faces = FaceGuard(FaceStore(enrolled:{ Data(self.face.utf8) },load:{ if self.unread { throw NSError(domain:NSOSStatusErrorDomain,code:Int(errSecNotAvailable)) }; return self.record },save:{ self.record = $0; return true },clock:{ self.time }))
        let key = key
        service = DeviceVaultService(cloud:cloud,folder:folder,check:DeviceCheck(name:{ "Face ID" },face:{ _ in
            self.locked { self._asked += 1 }
            await self.during?()
            if let no = self.no { throw no }
            return { file in
                self.reading?()
                guard FileManager.default.fileExists(atPath:file.path) else {
                    let wrapped = Data((0..<32).map { _ in UInt8.random(in:0...255) })
                    return (nil,DeviceFile(version:1,wrapped:wrapped,peer:Data(repeating:4,count:65),box:Data()),key)
                }
                let raw = try readLimited(file)
                return (raw,try JSONDecoder().decode(DeviceFile.self,from:raw),key)
            }
        },passcode:{ _ in }),faces:faces,pins:PinGuard(chip:chip.chip,store:store.store))
    }
    var file: URL { folder.appendingPathComponent("vault.v1") }
    var header: Data { get throws { try JSONDecoder().decode(DeviceFile.self,from:Data(contentsOf:file)).header } }
    func open() async throws -> any VaultSession { try await service.open("test") }
    // Opened by Face ID, with one account and a PIN.
    func ready(syncs: Bool = false) async throws -> any VaultSession {
        let visit = try await open()
        _ = try await visit.add(demoAccount("Alder"))
        if syncs { _ = try await visit.connect(SyncState(password:recoveryKey,salt:Data(repeating:7,count:32))); await visit.finishSending() }
        try await service.setPin(pinRight,for:visit)
        return visit
    }
    func wrong(_ expected: PinProblem) async throws {
        do { _ = try await service.open(pin:pinWrong); throw Failed(message:"a wrong PIN opened it") } catch let problem as PinProblem {
            try expect(problem == expected,"\(problem), not \(expected)")
        }
    }
}

// Waits until the model has done what a task of its own does.
@MainActor private func until(_ what: String,_ ok: () -> Bool) async throws {
    for _ in 0..<400 { if ok() { return }; try await Task.sleep(for:.milliseconds(5)) }
    throw Failed(message:"never: \(what)")
}
@MainActor private func demo(_ scenario: DemoScenario,pin: Bool = true) async -> AppModel {
    UserDefaults.standard.set(pin,forKey:"pin")
    defer { UserDefaults.standard.removeObject(forKey:"pin") }
    let m = AppModel(.demo(scenario))
    await m.start()
    return m
}

enum PinTests { @MainActor static func run() async {
    await test("T-440 an Access PIN of 6 to 32 digits is set after Face ID, and runs like 123456 or 000000 are refused") {
        for weak in ["123456","000000","987654","999999","12345","48291a","",String(repeating:"4",count:33)] { try expect(PinGuard.problem(weak) != nil,"\(weak) is taken") }
        for fine in ["482915","4829157316","135792",String(repeating:"48",count:16)] { try expect(PinGuard.problem(fine) == nil,"\(fine) is refused") }
        // In Settings: Face ID is asked once more before the PIN is kept.
        let phone = try PinPhone(); let visit = try await phone.open()
        _ = try await visit.add(demoAccount("Alder"))
        try expect(phone.faceID == 1,"\(phone.faceID)")
        try await phone.service.setPin(pinRight,for:visit)
        try expect(phone.faceID == 2 && phone.store.seal != nil,"setting the PIN did not ask Face ID once more")
        try expect(await phone.service.pinState() == .ready(wrong:0),"\(await phone.service.pinState())")
        // A refused PIN asks nothing and keeps nothing. A canceled Face ID keeps nothing either.
        let other = try PinPhone(); let mine = try await other.open(); _ = try await mine.add(demoAccount("Birch"))
        do { try await other.service.setPin("123456",for:mine); throw Failed(message:"an easy PIN was set") } catch is Problem {}
        try expect(other.store.seal == nil && other.faceID == 1,"something was kept, or Face ID was asked for nothing")
        other.no = .canceled
        do { try await other.service.setPin(pinRight,for:mine); throw Failed(message:"set without Face ID") } catch LockProblem.canceled {}
        try expect(other.store.seal == nil,"kept without Face ID")
        // A face enrolled since the vault was opened sets no PIN.
        other.no = nil; other.face = "owner and somebody"
        do { try await other.service.setPin(pinRight,for:mine); throw Failed(message:"a new face set the PIN") } catch LockProblem.newFace {}
        try expect(other.store.seal == nil,"kept for a new face")
    }
    await test("T-572 a lock while Face ID asks keeps no new Access PIN, and leaves the one that was there") {
        let phone = try PinPhone()
        _ = try await phone.open().add(demoAccount("Alder"))
        let model = AppModel(Services(vault:phone.service,cloud:phone.cloud))
        @MainActor func open() async throws { await model.unlock(); try await until("open") { model.isOpen && !model.refreshing } }
        await model.start(); try await open()
        phone.during = { model.lock() }
        let asked = phone.faceID
        try expect(!(await model.setPin(pinRight,pinRight)),"a PIN was set after a lock")
        try expect(phone.faceID == asked+1,"Face ID was not asked, so this proves nothing")
        try expect(phone.store.seal == nil,"a first PIN was kept after a lock")
        try expect(model.pin.problem == nil && model.banner == nil,"something is said: \(model.pin.problem ?? "")")
        phone.during = nil
        try await open()
        try expect(await model.setPin(pinRight,pinRight),"not set without a lock: \(model.pin.problem ?? "")")
        phone.during = { model.lock() }
        try expect(!(await model.setPin(pinWrong,pinWrong)),"the PIN was changed after a lock")
        phone.during = nil
        _ = try await phone.service.open(pin:pinRight)
        try await open()
        phone.during = { model.lock() }
        await model.turnOffPin()
        phone.during = nil
        try expect(await phone.service.pinState().isOn,"the PIN was turned off after a lock")
    }
    await test("T-575 a lock right before the Access PIN is written keeps the one that was there, and a write that has begun ends before the lock does") {
        let phone = try PinPhone()
        _ = try await phone.open().add(demoAccount("Alder"))
        let model = AppModel(Services(vault:phone.service,cloud:phone.cloud))
        @MainActor func open() async throws { await model.unlock(); try await until("open") { model.isOpen && !model.refreshing } }
        await model.start(); try await open()
        // Face ID said yes, and the look at the visit is over. The lock comes before the write.
        let lock: @Sendable () -> Void = { DispatchQueue.main.sync { MainActor.assumeIsolated { model.lock() } } }
        phone.reading = lock
        try expect(!(await model.setPin(pinRight,pinRight)) && !model.isOpen,"set, or never locked")
        phone.reading = nil
        try expect(phone.store.seal == nil,"a first PIN was kept after the lock")
        try await open()
        try expect(await model.setPin(pinRight,pinRight),"not set without a lock: \(model.pin.problem ?? "")")
        let had = phone.store.seal
        phone.reading = lock
        _ = await model.setPin(pinWrong,pinWrong)
        phone.reading = nil
        try expect(phone.store.seal == had,"the PIN was changed after the lock")
        // Turned off: a pass that a lock has ended erases nothing.
        let pass = StepPass(); pass.end()
        do { try await phone.service.turnOffPin(while:pass); throw Failed(message:"turned off") } catch LockProblem.canceled {}
        try expect(phone.store.seal == had,"the PIN was turned off after the lock")
        // The page closed, or went back, while Face ID asked.
        try await open()
        phone.during = { model.endPinStep() }
        try expect(!(await model.setPin(pinWrong,pinWrong)) && model.isOpen && !model.pin.busy && model.pin.problem == nil,"changed for a page that is gone, or something is said")
        await model.turnOffPin()
        phone.during = nil
        try expect(phone.store.seal == had && model.banner?.text != "The Access PIN is turned off","changed after its page closed")
        // The write has begun: the lock waits for its end.
        let steps = Steps(), running = StepPass(), begun = DispatchSemaphore(value:0), asked = DispatchSemaphore(value:0)
        let write = Task.detached { try running.run { begun.signal(); asked.wait(); steps.add("written") } }
        let end = Task.detached { begun.wait(); asked.signal(); running.end(); steps.add("locked") }
        try await write.value; await end.value
        try expect(steps.all == ["written","locked"] && !running.holds,"\(steps.all)")
    }
    await test("T-440 the Access PIN is offered once, when the vault is made, and needs the same PIN twice") {
        let m = await demo(.cloudOff,pin:false)
        try expect(m.phase == .welcome,"\(m.phase)")
        m.sheet = .add(link:nil)
        try await m.add(demoAccount("Alder"))
        m.sheet = nil
        try await until("the offer") { m.sheet == .pin }
        try expect(m.pin.offering,"not offered as such")
        try expect(!(await m.setPin(pinRight,pinWrong)) && m.pin.problem == "The two PINs are not the same.","\(m.pin.problem ?? "")")
        try expect(!(await m.setPin("123456","123456")) && m.pin.problem != nil,"an easy PIN was taken")
        try expect(await m.setPin(pinRight,pinRight),"not set: \(m.pin.problem ?? "")")
        try expect(m.pin.state == .ready(wrong:0),"\(m.pin.state)")
        m.closePinOffer(); try expect(m.sheet == nil && !m.pin.offering,"the offer stayed")
        // Only once: the next page that closes offers nothing.
        m.sheet = .settings; m.sheet = nil
        try await Task.sleep(for:.seconds(0.8)); try expect(m.sheet == nil,"offered again")
        // A vault that was there before is not offered it.
        let later = await demo(.full,pin:false); await later.unlock()
        later.sheet = .settings; later.sheet = nil
        try await Task.sleep(for:.seconds(0.8)); try expect(later.isOpen && later.sheet == nil,"offered to a vault made before")
        try expect(await later.setPin(pinRight,pinRight),"not set in Settings")
        await later.turnOffPin(); try expect(later.pin.state == .off,"not turned off")
    }
    await test("T-441 the lock screen offers the Access PIN only after Face ID said no or the faces changed, and it opens there") {
        for scenario in [DemoScenario.canceled,.failed,.lockedOut,.notEnrolled,.turnedOff] {
            let m = await demo(scenario)
            await m.refreshPin()
            try expect(!m.offersPin,"\(scenario): offered before Face ID was asked")
            await m.unlock()
            try expect(m.offersPin && !m.isOpen,"\(scenario): not offered, \(m.phase)")
            m.usePin(); try expect(m.entersPin,"\(scenario): no field for the PIN")
            await m.open(pin:pinWrong)
            try expect(!m.isOpen && m.pin.problem == "That is not your Access PIN. Try again.","\(scenario): \(m.pin.problem ?? "")")
            await m.open(pin:Demo.accessPin)
            try expect(m.isOpen && !m.entersPin && !m.offersPin,"\(scenario): the right PIN did not open it")
            m.lock(); try expect(!m.offersPin && !m.pin.entry,"\(scenario): offered after a lock, before Face ID was asked")
        }
        // After the faces changed: beside the Recovery Key, and either one opens.
        let changed = await demo(.newFace); await changed.unlock()
        try expect(changed.phase == .locked(.newFace) && changed.offersPin,"not offered after the faces changed")
        changed.usePin(); await changed.open(pin:pinWrong)
        try expect(!changed.isOpen && changed.phase == .locked(.newFace),"a wrong PIN left the question")
        await changed.open(pin:Demo.accessPin); try expect(changed.isOpen,"the right PIN did not open after the faces changed")
        // At no other time: other problems, the hour without iCloud, an open vault, or no PIN at all.
        for scenario in [DemoScenario.noPasscode,.unopenable,.notNow,.faceUnread,.newFaceWaits] {
            let m = await demo(scenario); await m.unlock()
            try expect(!m.isOpen && !m.offersPin,"\(scenario): offered with \(m.phase)")
            m.usePin(); try expect(!m.pin.entry,"\(scenario): a field without an offer")
        }
        let open = await demo(.full); await open.unlock(); open.usePin()
        try expect(open.isOpen && !open.offersPin && !open.pin.entry,"offered while open")
        let none = await demo(.failed,pin:false); await none.unlock()
        try expect(!none.offersPin,"offered without a PIN")
    }
    await test("T-442 the right Access PIN opens the same vault, only through the chip that made its key") {
        let phone = try PinPhone(); var visit: (any VaultSession)? = try await phone.ready(); visit = nil; _ = visit
        let before = phone.chip.asked, questions = phone.faceID
        let opened = try await phone.service.open(pin:pinRight)
        try expect(await opened.accounts().map(\.site) == ["Alder"] && phone.chip.asked == before+1 && phone.faceID == questions,"it did not open with the PIN alone, through the chip")
        // A copy of the Keychain on another device: its chip does not know the key.
        let elsewhere = DemoChip(), copy = DemoPinStore(); copy.seal = phone.store.seal
        do { _ = try PinGuard(chip:elsewhere.chip,store:copy.store).open(pinRight,header:try phone.header); throw Failed(message:"the copied seal opened on another chip") } catch PinProblem.wrong(1) {}
        // The sealed key is bound to this vault's header.
        do { _ = try PinGuard(chip:phone.chip.chip,store:copy.store).open(pinRight,header:Data("another vault".utf8)); throw Failed(message:"opened for another vault") } catch PinProblem.off {}
    }
    await test("T-443 every try is counted before the chip sees it, the waits grow to 1, 5, 15 and 60 minutes, and 10 turn the PIN off") {
        // The count is in the Keychain before the chip is asked: an app that ends in the middle has used the try.
        let counted = DemoPinStore(), chip = DemoChip(), header = Data("a test vault".utf8), early = Copied()
        let watching = PinChip(make:chip.chip.make) { handle,pin,peer in
            if counted.tries.wrong != chip.asked+1 { early.add("asked before counted") }
            return try chip.chip.agree(handle,pin,peer)
        }
        let guarded = PinGuard(chip:watching,store:counted.store)
        try guarded.set(pinRight,key:SymmetricKey(size:.bits256),header:header)
        for n in 1...3 { do { _ = try guarded.open(pinWrong,header:header) } catch PinProblem.wrong(let k) { try expect(k == n,"\(k)") } }
        try expect(chip.asked == 3 && counted.tries.wrong == 3 && early.all.isEmpty,"\(chip.asked) asked, \(counted.tries.wrong) counted, \(early.all)")
        // Something that is not a PIN never reaches the chip and costs no try.
        do { _ = try guarded.open("12ab",header:header) } catch PinProblem.wrong(3) {}
        try expect(chip.asked == 3,"not a PIN reached the chip")
        // On the phone
        let phone = try PinPhone(); _ = try await phone.ready()
        for n in 1...4 { try await phone.wrong(.wrong(n)); try expect(phone.store.tries.wrong == n,"not counted") }
        try await phone.wrong(.waits(60))
        let asked = phone.chip.asked
        do { _ = try await phone.service.open(pin:pinRight); throw Failed(message:"it opened while it waits") } catch PinProblem.waits {}
        try expect(phone.chip.asked == asked && phone.store.tries.wrong == 5,"a try while it waits reached the chip or was counted")
        for (n,wait) in [(6,300.0),(7,900),(8,3600),(9,3600)] {
            phone.store.now += PinGuard.wait(after:n-1)+1
            try await phone.wrong(.waits(wait))
        }
        try expect(await phone.service.pinState() == .waits(3600),"\(await phone.service.pinState())")
        // A restart sets the clock back: the wait begins again, it never ends early.
        phone.store.now = 10
        try expect(await phone.service.pinState() == .waits(3600),"a restart ended the wait")
        phone.store.now += 3601
        try await phone.wrong(.spent)
        try expect(await phone.service.pinState() == .spent,"\(await phone.service.pinState())")
        let spent = phone.chip.asked; phone.store.now += 100_000
        do { _ = try await phone.service.open(pin:pinRight); throw Failed(message:"the right PIN opened after ten wrong ones") } catch PinProblem.spent {}
        try expect(phone.chip.asked == spent,"the chip was asked after ten wrong tries")
        try expect(PinGuard.wait(after:4) == 0 && PinGuard.wait(after:5) == 60 && PinGuard.wait(after:6) == 300 && PinGuard.wait(after:7) == 900 && PinGuard.wait(after:8) == 3600,"other waits")
        // Face ID opens, and the PIN works again from nothing.
        _ = try await phone.open()
        try expect(await phone.service.pinState() == .ready(wrong:0),"Face ID did not make the PIN work again")
        // A right PIN starts the count again too.
        for n in 1...3 { try await phone.wrong(.wrong(n)) }
        _ = try await phone.service.open(pin:pinRight); try expect(phone.store.tries.wrong == 0,"the right PIN did not start the count again")
        // And the Recovery Key after the faces changed.
        let synced = try PinPhone(); _ = try await synced.ready(syncs:true)
        for n in 1...2 { try await synced.wrong(.wrong(n)) }
        synced.face = "owner and somebody"
        do { _ = try await synced.open(); throw Failed(message:"a new face opened") } catch let changed as FaceChanged { _ = try await changed.gate.enter(recoveryKey) }
        try expect(synced.store.tries.wrong == 0,"the Recovery Key did not start the count again")
        // The words for each
        try expect(PinProblem.wrong(3).words("Face ID").contains("two more wrong tries") && PinProblem.wrong(4).words("Face ID").contains("one more wrong try"),"no warning before the wait")
        try expect(PinState.waits(61).words("Face ID") == "Too many wrong tries. Try again in 2 minutes.","\(PinState.waits(61).words("Face ID") ?? "")")
        try expect(PinState.spent.words("Face ID")?.contains("Open TouchOTP with Face ID once") == true,"\(PinState.spent.words("Face ID") ?? "")")
    }
    await test("T-444 the count stays in this device's Keychain, and a count that cannot be read counts as all tries used") {
        let phone = try PinPhone(); _ = try await phone.ready()
        for n in 1...5 { do { _ = try await phone.service.open(pin:pinWrong) } catch PinProblem.wrong(let k) { try expect(k == n,"\(k)") } catch PinProblem.waits {} }
        // A new start of the app, or a new install, finds the same count in the Keychain.
        phone.start()
        try expect(await phone.service.pinState() == .waits(60) || phone.store.tries.wrong == 5,"a new start forgot the count")
        // No answer from the Keychain: no try, and the chip is not asked.
        phone.store.unreadable = true
        let asked = phone.chip.asked
        try expect(await phone.service.pinState() == .spent,"\(await phone.service.pinState())")
        do { _ = try await phone.service.open(pin:pinRight); throw Failed(message:"opened without a count") } catch PinProblem.spent {}
        try expect(phone.chip.asked == asked,"the chip was asked without a count")
        // A count that cannot be decoded is all of them.
        try expect(PinTries.read(Data("not a count".utf8)) == PinTries(wrong:PinGuard.limit),"\(PinTries.read(Data("not a count".utf8)))")
        try expect(PinTries.read(try JSONEncoder().encode(PinTries(wrong:3,at:7))) == PinTries(wrong:3,at:7),"a good count was lost")
        // Nothing beside the vault holds it.
        try expect(try FileManager.default.contentsOfDirectory(atPath:phone.folder.path).allSatisfy { !$0.lowercased().contains("pin") && !$0.lowercased().contains("tries") },"a file of the PIN beside the vault")
    }
    await test("T-445 after the faces changed a right PIN trusts the new face with iCloud on, and without iCloud the hour still applies") {
        let synced = try PinPhone(); var visit: (any VaultSession)? = try await synced.ready(syncs:true); visit = nil; _ = visit
        synced.face = "owner and somebody"
        do { _ = try await synced.open(); throw Failed(message:"a new face opened") } catch is FaceChanged {}
        let opened = try await synced.service.open(pin:pinRight)
        try expect(await opened.accounts().map(\.site) == ["Alder"],"the PIN did not open after the faces changed")
        _ = try await synced.open()        // Face ID now opens without the Recovery Key
        // Only for this vault: the Recovery Key still is not taken from iCloud Keychain untyped by the new face.
        try expect(synced.record?.shared.face == Data("owner".utf8),"the PIN moved the trust of iCloud Keychain")
        // Without iCloud
        let alone = try PinPhone(); var mine: (any VaultSession)? = try await alone.ready(); mine = nil; _ = mine
        alone.face = "owner and somebody"
        do { _ = try await alone.open(); throw Failed(message:"a new face opened") } catch LockProblem.newFaceWaits(60) {}
        do { _ = try await alone.service.open(pin:pinRight); throw Failed(message:"the PIN shortened the hour") } catch LockProblem.newFaceWaits(let m) { try expect(m == 60,"\(m)") }
        alone.time += 1800
        do { _ = try await alone.service.open(pin:pinRight); throw Failed(message:"the PIN shortened the hour") } catch LockProblem.newFaceWaits(let m) { try expect(m == 30,"\(m)") }
        // A restart sets the clock back: the hour begins again.
        alone.time = 100
        do { _ = try await alone.service.open(pin:pinRight); throw Failed(message:"a restart shortened the hour") } catch LockProblem.newFaceWaits(60) {}
        alone.time += 3601
        _ = try await alone.service.open(pin:pinRight)
        // The right PINs during the hour were right: they cost no try.
        try expect(alone.store.tries.wrong == 0,"\(alone.store.tries)")
        // The model: without iCloud the PIN is not offered during the hour, and a PIN typed before leads to it.
        let m = await demo(.newFaceWaits); await m.unlock()
        try expect(m.phase == .locked(.newFaceWaits(58)) && !m.offersPin,"offered during the hour")
        // A record of the faces that cannot be read is no first use: the PIN opens nothing, as Face ID opens nothing then.
        for syncs in [false,true] {
            let phone = try PinPhone(); var visit: (any VaultSession)? = try await phone.ready(syncs:syncs); visit = nil; _ = visit
            phone.face = "owner and somebody"; phone.unread = true
            do { _ = try await phone.open(); throw Failed(message:"Face ID opened without a record") } catch LockProblem.faceUnread {}
            do { _ = try await phone.service.open(pin:pinRight); throw Failed(message:"the PIN opened without a record, iCloud \(syncs ? "on" : "off")") } catch LockProblem.faceUnread {}
            try expect(phone.record?.vault == Data("owner".utf8),"the record changed")
            // Once it can be read again, the face change counts as always.
            phone.unread = false
            if syncs { _ = try await phone.service.open(pin:pinRight) } else {
                do { _ = try await phone.service.open(pin:pinRight); throw Failed(message:"the PIN shortened the hour") } catch LockProblem.newFaceWaits(60) {}
            }
        }
        // An hour that began without iCloud still runs when the faces later cannot be read, as during a lockout.
        do {
            let phone = try PinPhone(); var visit: (any VaultSession)? = try await phone.ready(syncs:false); visit = nil; _ = visit
            phone.face = "owner and somebody"
            do { _ = try await phone.service.open(pin:pinRight); throw Failed(message:"the PIN shortened the hour") } catch LockProblem.newFaceWaits(60) {}
            phone.face = ""
            do { _ = try await phone.service.open(pin:pinRight); throw Failed(message:"the PIN skipped the hour while the faces could not be read") } catch LockProblem.newFaceWaits {}
        }
        // Also when the faces themselves cannot be read, as during a lockout: a record that cannot be read still stops the PIN.
        for syncs in [false,true] {
            let phone = try PinPhone(); var visit: (any VaultSession)? = try await phone.ready(syncs:syncs); visit = nil; _ = visit
            phone.face = ""; phone.unread = true
            do { _ = try await phone.service.open(pin:pinRight); throw Failed(message:"the PIN opened without a record while the faces could not be read, iCloud \(syncs ? "on" : "off")") } catch LockProblem.faceUnread {}
            phone.unread = false
            _ = try await phone.service.open(pin:pinRight)
        }
    }
    await test("T-446 nothing about the Access PIN reaches iCloud, a backup file, the vault, a log or the clipboard") {
        let phone = try PinPhone(); let visit = try await phone.ready(syncs:true)
        _ = try await visit.add(demoAccount("Birch")); await visit.finishSending()
        guard let seal = phone.store.seal else { throw Failed(message:"no seal") }
        let parts = [seal.chip,seal.box,seal.peer,seal.vault]
        // `sealed`: encrypted bytes, where any three letters can turn up by chance.
        func clean(_ name: String,_ data: Data,sealed: Bool = false) throws {
            try expect(data.range(of:Data(pinRight.utf8)) == nil,"\(name) holds the PIN")
            for part in parts+parts.map({ Data($0.base64EncodedString().utf8) }) { try expect(data.range(of:part) == nil,"\(name) holds a part of the seal") }
            if !sealed { try expect(String(decoding:data,as:UTF8.self).range(of:"\"[^\"]*pin[^\"]*\":",options:[.regularExpression,.caseInsensitive]) == nil,"\(name) has a place for a PIN") }
        }
        // iCloud: every body that was sent
        try expect(!phone.cloud.bodies.isEmpty,"nothing was sent")
        for body in phone.cloud.bodies { try clean("iCloud",JSONEncoder().encode(body)) }
        // A backup file, opened as its owner can
        let password = Sync.newPassword(), file = try await visit.backup(password:password)
        try clean("the backup file",file,sealed:true); try clean("the backup",JSONEncoder().encode(Backup.open(file,password:password)))
        // The vault, opened as only this phone can
        let raw = try Data(contentsOf:phone.file), envelope = try JSONDecoder().decode(DeviceFile.self,from:raw)
        let body = try decodeBody(envelope.box,key:phone.key,aad:envelope.header)
        try clean("the vault file",raw,sealed:true); try clean("the vault",JSONEncoder().encode(body.accounts)); try clean("the sync record",JSONEncoder().encode(body.sync))
        // The seal holds no PIN and nothing about its length.
        let kept = try JSONEncoder().encode(seal)
        try expect(kept.range(of:Data(pinRight.utf8)) == nil && String(decoding:kept,as:UTF8.self).range(of:"\"(length|count|digits)\"",options:.regularExpression) == nil,"the seal says something about the PIN")
        // The clipboard and the banners, through the whole way of the model.
        let copied = Copied()
        var phoneActions = PhoneActions(); phoneActions.copy = { text,_ in copied.add(text) }
        UserDefaults.standard.set(true,forKey:"pin"); defer { UserDefaults.standard.removeObject(forKey:"pin") }
        var services = Services.demo(.failed); services.phone = phoneActions
        let m = AppModel(services); await m.start(); await m.unlock()
        m.usePin(); await m.open(pin:pinWrong); await m.open(pin:Demo.accessPin)
        try expect(m.isOpen,"did not open")
        _ = await m.setPin(pinRight,pinRight); await m.turnOffPin()
        try expect(copied.all.isEmpty,"copied: \(copied.all.count)")
        for said in [m.banner?.text ?? "",m.pin.problem ?? ""] { try expect(!said.contains(pinRight) && !said.contains(Demo.accessPin),"said aloud: \(said)") }
        // No log of any kind in the code of the PIN.
        let repo = URL(fileURLWithPath:ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? ".")
        for path in ["Sources/AccessPin.swift","iOS/App/Logic/PinModel.swift","iOS/App/Setup/AccessPinView.swift"] {
            let code = try String(contentsOf:repo.appendingPathComponent(path),encoding:.utf8)
            try expect(code.range(of:#"\b(print|NSLog|os_log|Logger|debugPrint|dump)\("#,options:.regularExpression) == nil,"\(path) writes a log")
            try expect(code.range(of:#"UserDefaults|UIPasteboard|\.copy\("#,options:.regularExpression) == nil,"\(path) keeps or copies something")
        }
    }
    await test("T-447 the device passcode never opens the vault in place of Face ID or the Access PIN") {
        let phone = try PinPhone(); var visit: (any VaultSession)? = try await phone.ready(); visit = nil; _ = visit
        phone.start()
        phone.no = .lockedOut
        let m = AppModel(Services(vault:phone.service,cloud:phone.cloud)); await m.start(); await m.unlock()
        try expect(m.phase == .locked(.lockedOut) && m.offersPin,"\(m.phase)")
        // The passcode only makes Face ID work again. Face ID is asked after it, and still says no here.
        await m.clearLockout()
        try expect(!m.isOpen && m.phase == .locked(.lockedOut),"the passcode opened the vault: \(m.phase)")
        // The PIN field takes the PIN, not a passcode: any other digits are a wrong try.
        m.usePin(); await m.open(pin:"246802")
        try expect(!m.isOpen && phone.store.tries.wrong == 1,"another number opened it")
        await m.open(pin:pinRight); try expect(m.isOpen,"the PIN did not open during the lockout")
    }
    await test("T-448 turning the Access PIN off erases its key, and the PIN of a vault that was set aside opens nothing") {
        let phone = try PinPhone(); let visit = try await phone.ready()
        try await phone.service.turnOffPin()
        let off = await phone.service.pinState(); try expect(phone.store.seal == nil && off == .off,"the key is still there")
        do { _ = try await phone.service.open(pin:pinRight); throw Failed(message:"it opened") } catch PinProblem.off {}
        try await phone.service.setPin(pinRight,for:visit); try expect(await phone.service.pinState() == .ready(wrong:0),"not set again")
        try await phone.service.setAside()
        let gone = await phone.service.pinState(); try expect(phone.store.seal == nil && gone == .off,"the PIN of the old vault is still there")
        let fresh = try await phone.open(); _ = try await fresh.add(demoAccount("Birch"))
        try expect(await phone.service.pinState() == .off,"the old PIN counts for the new vault")
        do { _ = try await phone.service.open(pin:pinRight); throw Failed(message:"the old PIN opened the new vault") } catch PinProblem.off {}
        // A seal kept for another vault is let go the moment it is seen.
        let stale = try PinPhone(); _ = try await stale.ready()
        let old = stale.store.seal!
        try await stale.service.setAside(); stale.store.seal = old
        _ = try await stale.open().add(demoAccount("Cedar"))
        try expect(await stale.service.pinState() == .off && stale.store.seal == nil,"a PIN of another vault was kept")
    }
}}

private final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []
    func add(_ name: String) { lock.withLock { names.append(name) } }
    var all: [String] { lock.withLock { names } }
}
private final class Copied: @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    func add(_ text: String) { lock.withLock { texts.append(text) } }
    var all: [String] { lock.withLock { texts } }
}
