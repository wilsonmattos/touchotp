import CryptoKit
import Foundation

// The Devices and Daily Backups pages, with the real vault and iCloud code of pretend devices on one
// scratch folder. Made-up accounts and keys only.

private let password = "DEVA2-DEVB3-DEVC4-DEVD5-DEVE6-DEVF7"
private let salt = Data(SHA256.hash(data:Data("data-pages-tests".utf8)))
private let key = try! Backup.derive(password,salt:salt).withUnsafeBytes { Data($0) }
private let otherPassword = "OTHA2-OTHB3-OTHC4-OTHD5-OTHE6-OTHF7"
private let otherKey = try! Backup.derive(otherPassword,salt:salt).withUnsafeBytes { Data($0) }
private func state() -> SyncState { SyncState(password:password,salt:salt,key:key) }
private let blank = DeviceFile(version:1,wrapped:Data("not a real key".utf8),peer:Data(repeating:4,count:65),box:Data())
private let flags = ["cloudOn","cloudLast","cloudTrouble","cloudGone","cloudErasing","cloudAsks","passwordAdvice"]

// iCloud's own list on one device, which may name files the folder does not show yet.
private final class Lister: @unchecked Sendable {
    private let lock = NSLock()
    private var names: Set<String> = [], report: (@Sendable (Set<String>,Bool) -> Void)?, queue: DispatchQueue?
    func list(_ now: Set<String>) {
        let (queue,report) = lock.withLock { names = now; return (self.queue,self.report) }
        queue?.sync { report?(now,true) }
    }
    var sight: CloudSight {
        CloudSight(signedIn:{ true },watch:{ queue,report in
            let now = self.lock.withLock { self.queue = queue; self.report = report; return self.names }
            report(now,true)
            return { self.lock.withLock { self.report = nil } }
        })
    }
}

// One pretend iPhone: its own vault and settings, the shared scratch iCloud. iCloud Keychain says nothing.
@MainActor private final class Phone {
    let folder: URL, key = SymmetricKey(size:.bits256), lister = Lister(), cloud: PhoneCloud
    private(set) var vault: PhoneVault!
    private var settings: [String:Any] = [:]
    init(_ name: String) throws {
        folder = try scratchFolder().appendingPathComponent(name,isDirectory:true)
        cloud = PhoneCloud(keys:CloudKeys(load:{ nil },share:{ _ in true }),sight:lister.sight,pace:0.005,limit:0.3)
    }
    var file: URL { folder.appendingPathComponent("vault.v1") }
    func act<T>(_ work: () async throws -> T) async rethrows -> T {
        for k in flags { UserDefaults.standard.set(settings[k],forKey:k) }
        defer { for k in flags { settings[k] = UserDefaults.standard.object(forKey:k); UserDefaults.standard.removeObject(forKey:k) } }
        return try await work()
    }
    func open() async throws {
        let (file,cloud,key,folder) = (file,cloud,key,folder)
        vault = try await Task.detached {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            let raw = FileManager.default.fileExists(atPath:file.path) ? try readLimited(file) : nil
            let envelope = try raw.map { try JSONDecoder().decode(DeviceFile.self,from:$0) } ?? blank
            return try PhoneVault(file:file,envelope:envelope,key:key,disk:raw,cloud:cloud)
        }.value
    }
    func ready(_ sites: [String]) async throws {
        try await open()
        try await act {
            for site in sites { _ = try await vault.add(demoAccount(site)) }
            _ = try await vault.connect(state())
            await vault.finishSending()
        }
    }
    // A new visit that looks at iCloud through another service.
    func visit(_ cloud: PhoneCloud) -> @Sendable () async throws -> PhoneVault {
        let (file,key) = (file,key)
        return { try await Task.detached {
            let raw = try readLimited(file)
            return try PhoneVault(file:file,envelope:JSONDecoder().decode(DeviceFile.self,from:raw),key:key,disk:raw,cloud:cloud)
        }.value }
    }
    func refresh() async { await act { _ = await vault.refresh(); await vault.finishSending() } }
    func saved() throws -> VaultBody { try DeviceVault.read(file,envelope:JSONDecoder().decode(DeviceFile.self,from:Data(contentsOf:file)),key:key) }
    func device() throws -> UUID { try saved().sync!.device }
    func own() throws -> URL { Cloud.folder.file(try device()) }
}

private final class OneVault: VaultService, @unchecked Sendable {
    let session: PhoneVault
    private let lock = NSLock()
    private var _asked: [String] = [], _refuse = false
    var asked: [String] { lock.withLock { _asked } }
    var refuse: Bool { get { lock.withLock { _refuse } } set { lock.withLock { _refuse = newValue } } }
    init(_ session: PhoneVault) { self.session = session }
    var exists: Bool { true }
    var unlockName: String { "Face ID" }
    func open(_ reason: String) async throws -> any VaultSession { session }
    func confirm(_ reason: String) async throws { try lock.withLock { _asked.append(reason); if _refuse { throw LockProblem.canceled } } }
    func clearLockout() async throws {}
    func setAside() async throws {}
}
@MainActor private func app(_ phone: Phone) async throws -> (AppModel,OneVault) {
    let service = OneVault(phone.vault)
    let model = AppModel(Services(vault:service,cloud:phone.cloud))
    await model.start()
    await model.unlock()
    // enter() starts the refresh in a task that has not run yet: let it start, then wait for it to finish.
    for _ in 0..<400 where model.isOpen && !model.refreshing { await Task.yield(); try await Task.sleep(for:.milliseconds(1)) }
    for _ in 0..<400 where !model.isOpen || model.refreshing { try await Task.sleep(for:.milliseconds(5)) }
    try expect(model.isOpen,"the app did not open")
    return (model,service)
}
@MainActor private func settle(_ model: AppModel) async throws {
    try await Task.sleep(for:.milliseconds(20))         // the page reads in a task of its own
    for _ in 0..<400 where model.data.loading || model.data.working { try await Task.sleep(for:.milliseconds(5)) }
}
// Makes a new visit for every unlock and keeps none, as the app's own service does.
private final class FreshVault: VaultService, @unchecked Sendable {
    let make: @Sendable () async throws -> PhoneVault
    private(set) weak var last: PhoneVault?
    init(_ make: @escaping @Sendable () async throws -> PhoneVault) { self.make = make }
    var exists: Bool { true }
    var unlockName: String { "Face ID" }
    func open(_ reason: String) async throws -> any VaultSession { let made = try await make(); last = made; return made }
    func confirm(_ reason: String) async throws {}
    func clearLockout() async throws {}
    func setAside() async throws {}
}
// A disk that does not answer for as long as the test wants.
private final class Stuck: @unchecked Sendable {
    private let lock = NSCondition()
    private var _stuck = false, _waits = false
    var waits: Bool { lock.withLock { _waits } }
    func hold() { lock.withLock { _stuck = true } }
    func release() { lock.withLock { _stuck = false; lock.broadcast() } }
    func pass() { lock.withLock { while _stuck { _waits = true; lock.wait() }; _waits = false } }
}
private func fresh() throws {
    Cloud.scratch = try scratchFolder()
    Cloud.scratchIsMissing = false
    for k in flags { UserDefaults.standard.removeObject(forKey:k) }
}
// The JSON inside a device file, as any version decrypts it.
private func clear(_ url: URL) throws -> Data {
    let file = try Data(contentsOf:url), header = Backup.magic.count+32
    return try AES.GCM.open(AES.GCM.SealedBox(combined:file.dropFirst(header)),using:SymmetricKey(data:key),authenticating:file.prefix(header))
}

// The shared body exactly as TouchOTP 2.5.1 decodes it (Sources/Sync.swift at v2.5.1), to prove that a file with a name
// still opens there with everything in it.
private struct Version251Body: Decodable {
    var accounts: [Account], marks: [UUID:Mark], gone: [UUID:Mark], trash: [UUID:Trashed] = [:], off = false
    private enum Key: String, CodingKey { case accounts, marks, gone, trash, off }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy:Key.self)
        accounts = try c.decode([Account].self,forKey:.accounts)
        marks = try c.decode([UUID:Mark].self,forKey:.marks)
        gone = try c.decode([UUID:Mark].self,forKey:.gone)
        trash = (try? c.decode(TrashList.self,forKey:.trash))?.trash ?? [:]
        off = (try? c.decode(Bool.self,forKey:.off)) ?? false
    }
}

enum DataPagesTests { @MainActor static func run() async {
    defer { for k in flags { UserDefaults.standard.removeObject(forKey:k) } }

    await test("T-495 a device's name is in its own iCloud file, the default is what the device is, and TouchOTP 2.5.1 still reads the file whole") {
        try fresh()
        let phone = try Phone("A")
        try await phone.ready(["Harbor","Juniper"])
        var body = try Backup.openShared(Data(contentsOf:phone.own()),key:SymmetricKey(data:key))
        try expect(body.name == DeviceName.standard && DeviceName.standard == "iPhone","an unnamed phone sends \(String(describing:body.name))")
        _ = try await phone.act { try await phone.vault.rename("  Kitchen\niPhone ") }
        await phone.act { await phone.vault.finishSending() }
        body = try Backup.openShared(Data(contentsOf:phone.own()),key:SymmetricKey(data:key))
        try expect(body.name == "Kitchen iPhone" && (try phone.saved().sync?.name) == "Kitchen iPhone","the name is \(String(describing:body.name)) in the file, \(String(describing:try phone.saved().sync?.name)) in the vault")
        // Earlier versions: the same accounts, marks, removals and trash, and the name is skipped.
        let old = try JSONDecoder().decode(Version251Body.self,from:clear(phone.own()))
        try expect(old.accounts == body.accounts && old.marks == body.marks && old.gone == body.gone && old.trash == body.trash && !old.off,"2.5.1 reads the file differently")
        try expect(old.accounts.map(\.site).sorted() == ["Harbor","Juniper"],"2.5.1 lost accounts")
        // The name stays after the app opens again, and a second send changes nothing.
        try await phone.open()
        try expect(Cloud.holds(try phone.saved()),"the file and the vault disagree after a rename")
    }

    await test("T-495 a file without a name reads as before, a strange name is dropped, and a name is one line of 1 to 40 characters") {
        let account = demoAccount("Harbor"), mark = Mark(count:1,device:UUID())
        let plain = SharedBody(accounts:[account],marks:[account.id:mark],gone:[:])
        let without = try JSONEncoder().encode(plain)
        try expect(!String(decoding:without,as:UTF8.self).contains("\"name\""),"a body without a name writes one")
        try expect(try JSONDecoder().decode(SharedBody.self,from:without) == plain,"a body of an earlier version reads differently")
        for strange in ["\"\\u0000\\u202e\"","\"\(String(repeating:"x",count:41))\"","42","{\"a\":1}"] {
            var json = String(decoding:without,as:UTF8.self)
            json.removeLast()
            let read = try JSONDecoder().decode(SharedBody.self,from:Data((json+",\"name\":\(strange)}").utf8))
            try expect(read.name == nil && read.accounts == [account],"the name \(strange) was kept, or cost the accounts")
        }
        try expect(DeviceName.tidy("") == nil && DeviceName.tidy(" \n ") == nil && DeviceName.tidy(String(repeating:"a",count:41)) == nil,"an empty or long name passes")
        try expect(DeviceName.tidy("Office\r\nMac") == "Office Mac" && DeviceName.tidy(String(repeating:"a",count:40))?.count == 40,"tidy changed a good name")
        try expect(DeviceName.tidy("Desk\u{202E}Mac") == "DeskMac","a layout character passed")
    }

    await test("T-494 the Devices page lists this device first, then every other device in iCloud by its name and when it was last used, one only in iCloud's list too") {
        try fresh()
        let a = try Phone("A"), b = try Phone("B"), c = try Phone("C")
        try await a.ready(["Harbor"]); try await b.ready(["Juniper"]); try await c.ready(["Maple"])
        _ = try await b.act { try await b.vault.rename("Kitchen iPad") }
        await b.act { await b.vault.finishSending() }
        let used = Date(timeIntervalSince1970:1_797_811_200)        // 2026-12-21
        try FileManager.default.setAttributes([.modificationDate:used],ofItemAtPath:try b.own().path)
        // C turned iCloud off, and says so in its file. A file only in iCloud's list has no name yet.
        let cFile = try c.own().lastPathComponent
        try await c.act { try await c.vault.disconnect() }
        let late = "TouchOTP-ABCDEF12.touchotp"
        a.lister.list([late])
        let (model,_) = try await app(a)
        await a.act { model.openDevices() }
        try await settle(model)
        let list = model.data.devices
        try expect(model.data.page == .devices && list.count == 4,"the page shows \(list.map(\.file))")
        try expect(list[0].isThis && list[0].file == (try a.own().lastPathComponent) && list[0].shownName == "iPhone","this device is not first: \(list[0])")
        let kitchen = list.first { $0.file == (try? b.own().lastPathComponent) }
        try expect(kitchen?.name == "Kitchen iPad" && kitchen?.changed == used && kitchen?.isThis == false,"B shows as \(String(describing:kitchen))")
        try expect(DataWords.seen(kitchen!,on:"iPhone") == "Last used \(used.formatted(date:.abbreviated,time:.omitted))","B's line is \(DataWords.seen(kitchen!,on:"iPhone"))")
        let off = list.first { $0.file == cFile }
        try expect(off?.off == true && DataWords.seen(off!,on:"iPhone") == "iCloud is off there","C does not say that iCloud is off there")
        let unseen = list.first { $0.file == late }
        try expect(unseen?.name == nil && unseen?.changed == nil && unseen?.shownName == "Another device" && DataWords.seen(unseen!,on:"iPhone") == "Not on this iPhone yet","the listed file shows as \(String(describing:unseen))")
        // Nothing in the list is secret: no password, no key.
        try expect(!"\(list)".contains(password) && !"\(list)".contains(key.base64EncodedString()),"the list holds a secret")
    }

    await test("T-494 Rename replaces the name of this device and sends it; this device has no Remove") {
        try fresh()
        let a = try Phone("A"), b = try Phone("B")
        try await a.ready(["Harbor"]); try await b.ready(["Juniper"])
        let (model,vault) = try await app(a)
        await a.act { model.openDevices() }
        try await settle(model)
        let kept = await a.act { await model.renameDevice("Office Mac") }
        await a.act { await a.vault.finishSending() }
        try expect(kept && model.data.devices.first?.shownName == "Office Mac","the page shows \(String(describing:model.data.devices.first))")
        try expect(try Backup.openShared(Data(contentsOf:a.own()),key:SymmetricKey(data:key)).name == "Office Mac","the name did not reach A's file")
        await b.refresh()
        let seen = await b.act { await b.vault.devices() }
        try expect(seen.contains { $0.name == "Office Mac" && !$0.isThis },"B does not see the new name: \(seen.map(\.shownName))")
        let refused = await a.act { await model.renameDevice("   ") }
        try expect(!refused && model.data.problem == DeviceName.problem && model.data.devices.first?.shownName == "Office Mac","an empty name was taken")
        // This device: no question, nothing removed, Face ID not even asked.
        let this = model.data.devices[0], before = vault.asked
        await a.act { await model.askRemove(this) }
        await a.act { await model.removeChosen(this) }
        try expect(model.data.removing == nil && vault.asked == before && FileManager.default.fileExists(atPath:try a.own().path),"this device could be removed")
    }

    await test("T-494 Remove asks Face ID, then the question; Keep It changes nothing; Remove takes only the device's file and daily copies from iCloud, every account stays, and it joins again when used") {
        try fresh()
        let a = try Phone("A"), b = try Phone("B")
        try await a.ready(["Harbor"]); try await b.ready(["Juniper"])
        await a.refresh()
        try Cloud.folder.keepDaily(Data("a copy".utf8),try b.device(),day:"2026-12-01")
        let (model,vault) = try await app(a)
        await a.act { model.openDevices() }
        try await settle(model)
        let other = try expectOther(model)
        vault.refuse = true
        await a.act { await model.askRemove(other) }
        try expect(model.data.removing == nil && vault.asked.last == "Remove a device from iCloud","a no to Face ID still asked: \(vault.asked)")
        vault.refuse = false
        await a.act { await model.askRemove(other) }
        try expect(model.data.removing == other,"the question did not come")
        try expect(DataWords.removeTitle(other) == "Remove iPhone?","the question is \(DataWords.removeTitle(other))")
        model.keepDevice()
        try expect(model.data.removing == nil && FileManager.default.fileExists(atPath:try b.own().path) && !Cloud.folder.copies(try b.device()).isEmpty,"Keep It removed something")
        await a.act { await model.askRemove(other) }
        let myCopies = Cloud.folder.copies(try a.device())
        await a.act { await model.removeChosen(other) }
        try await settle(model)
        try expect(!FileManager.default.fileExists(atPath:try b.own().path) && Cloud.folder.copies(try b.device()).isEmpty,"B's file or daily copies are still in iCloud")
        try expect(FileManager.default.fileExists(atPath:try a.own().path) && Cloud.folder.copies(try a.device()) == myCopies,"A's own files changed")
        try expect(model.data.devices.map(\.file) == [try a.own().lastPathComponent] && model.data.problem == nil,"the page still lists \(model.data.devices.map(\.file))")
        try expect(model.accounts.map(\.site).sorted() == ["Harbor","Juniper"] && model.trash.isEmpty,"A lost an account or filled its Trash: \(model.accounts.map(\.site))")
        // B keeps its accounts, and its file comes back the next time it is used.
        await b.refresh()
        let bSites = await b.vault.accounts().map(\.site).sorted()
        try expect(FileManager.default.fileExists(atPath:try b.own().path) && bSites == ["Harbor","Juniper"],"B did not join again with its accounts: \(bSites)")
        await a.act { await model.reloadData() }
        try expect(model.data.devices.count == 2,"B is not listed again")
    }

    await test("T-496 Daily Backups lists the days of this device's last 30 daily copies, newest first, and no other device's") {
        try fresh()
        let a = try Phone("A"), b = try Phone("B")
        try await a.ready(["Harbor"]); try await b.ready(["Juniper"])
        let me = try a.device(), body = try a.saved().shared!
        let sealed = try Backup.sealShared(body,key:SymmetricKey(data:key),salt:salt)
        // 40 earlier days, and today's copy that connecting made: the newest 30 stay.
        for n in 1...40 { try Cloud.folder.keepDaily(sealed,me,day:SyncFolder.day(Date(timeIntervalSince1970:TimeInterval(Trash.began-(61-n)*Trash.day)))) }
        try Cloud.folder.keepDaily(sealed,try b.device(),day:"2026-12-15")
        let (model,_) = try await app(a)
        await a.act { model.openDailyBackups() }
        try await settle(model)
        let days = model.data.copies.map(\.day)
        try expect(days.count == 30 && days == days.sorted(by:>) && days.first == SyncFolder.day() && !days.contains("2026-12-15"),"the page lists \(days.count) days: \(days.prefix(3)) … \(days.suffix(2))")
        try expect(model.data.copies.allSatisfy { $0.file.hasPrefix("TouchOTP-"+me.uuidString.prefix(8)) },"another device's copy is listed")
        try expect(DailyCopy(file:"x",day:"2026-12-09").shown == "December 9, 2026","a day shows as \(DailyCopy(file:"x",day:"2026-12-09").shown)")
    }

    await test("T-496 a day shows by name what the list does not have, and bringing one back adds it with its key once, as an import does, out of the Trash") {
        try fresh()
        let a = try Phone("A")
        try await a.ready(["Harbor","Juniper","Maple"])
        let me = try a.device(), early = try a.saved().shared!
        try Cloud.folder.keepDaily(try Backup.sealShared(early,key:SymmetricKey(data:key),salt:salt),me,day:"2026-12-01")
        let juniper = early.accounts.first { $0.site == "Juniper" }!
        let (model,_) = try await app(a)
        try await a.act { try await model.remove(juniper) }
        try expect(model.trash.map(\.id) == [juniper.id],"Juniper is not in the Trash")
        await a.act { model.openDailyBackups() }
        try await settle(model)
        let day = model.data.copies.first { $0.day == "2026-12-01" }!
        await a.act { await model.openDay(day) }
        try expect(model.data.day == day && model.data.missing.map(\.site) == ["Juniper"],"the day shows \(model.data.missing.map(\.site))")
        try expect(model.data.missing.allSatisfy { $0.token.key.isEmpty },"the page holds a setup key")
        await a.act { await model.takeBack(model.data.missing[0]) }
        await a.act { await a.vault.finishSending() }
        let back = model.accounts.first { $0.site == "Juniper" }
        try expect(back?.id == juniper.id && back?.token == juniper.token && model.trash.isEmpty,"Juniper came back as \(String(describing:back?.id)) with the Trash \(model.trash.map(\.account.site))")
        try expect(model.data.missing.isEmpty && model.banner?.text == "Juniper is back in your list","the page still shows it, or the banner is \(String(describing:model.banner))")
        // Once only, also when the same account is chosen again.
        await a.act { await model.takeBack(juniper) }
        try expect(model.accounts.filter { $0.token.key == juniper.token.key }.count == 1,"Juniper was added twice")
        // It reaches iCloud as a change of this device, so the others get it too.
        try expect(try Backup.openShared(Data(contentsOf:a.own()),key:SymmetricKey(data:key)).accounts.contains { $0.id == juniper.id },"the account did not reach iCloud")
        // A lock forgets the page.
        model.lock()
        try expect(model.data.page == nil && model.data.missing.isEmpty && model.data.copies.isEmpty,"the page survived a lock")
    }

    await test("T-573 a lock lets go of the opened vault at once while iCloud is still being read, and what was saved is still sent") {
        try fresh()
        let a = try Phone("A")
        try await a.ready(["Harbor"])
        // iCloud never gives its whole list, and a look at it may take a minute.
        let slow = PhoneCloud(keys:CloudKeys(load:{ nil },share:{ _ in true }),sight:CloudSight(signedIn:{ true },watch:{ _,_ in {} }),pace:0.005,limit:60)
        let service = FreshVault(a.visit(slow)), model = AppModel(Services(vault:service,cloud:slow))
        @MainActor func open() async throws {
            await model.unlock()
            for _ in 0..<2000 where !model.refreshing { try await Task.sleep(for:.milliseconds(5)) }
            try expect(model.isOpen && model.refreshing && service.last != nil,"no look at iCloud is running, so this proves nothing")
        }
        @MainActor func gone(_ what: String) async throws {
            for _ in 0..<2000 where service.last != nil { try await Task.sleep(for:.milliseconds(5)) }
            try expect(service.last == nil,"\(what): the vault is still open 10 seconds after the lock")
        }
        try await a.act {
            await model.start(); try await open()
            model.lock()
            try await gone("the look after an unlock")
            try await open()
            let check = Task { await model.eraseCheck() }
            for _ in 0..<20 { await Task.yield() }
            model.lock()
            try await gone("Delete the iCloud Copy")
            _ = await check.value
            // Removing a device is finished also after a lock. Only the look after it ends.
            let other = CloudDevice(file:"TouchOTP-1A2B3C4D.touchotp",changed:nil), file = Cloud.folder.url.appendingPathComponent(other.file)
            try Data("a device".utf8).write(to:file)
            try await open()
            let removal = Task { _ = try? await model.removeDevice(other) }
            for _ in 0..<2000 where FileManager.default.fileExists(atPath:file.path) { try await Task.sleep(for:.milliseconds(5)) }
            model.lock()
            try await gone("Remove a device")
            await removal.value
            try expect(!FileManager.default.fileExists(atPath:file.path),"the device was not removed")
            try await open()
            try await model.add(demoAccount("Juniper"))
            model.lock()
            try await gone("a new account")
            try expect(try Backup.openShared(Data(contentsOf:a.own()),key:SymmetricKey(data:key)).accounts.map(\.site).sorted() == ["Harbor","Juniper"],"the new account never reached iCloud")
        }
    }

    await test("T-573 a read of Devices, Daily Backups or one day that hangs on this device's disk does not keep the opened vault after a lock, and its late answer is dropped") {
        try fresh()
        let a = try Phone("A"), disk = Stuck()
        defer { disk.release() }
        try await a.ready(["Harbor","Juniper"])
        try Cloud.folder.keepDaily(try Backup.sealShared(try a.saved().shared!,key:SymmetricKey(data:key),salt:salt),try a.device(),day:"2026-12-01")
        try await a.act { _ = try await a.vault.remove(await a.vault.accounts().first { $0.site == "Juniper" }!); await a.vault.finishSending() }
        let day = DailyCopy(file:"TouchOTP-"+(try a.device()).uuidString.prefix(8)+"-2026-12-01"+SyncFolder.suffix,day:"2026-12-01"), sight = a.lister.sight
        let cloud = PhoneCloud(keys:CloudKeys(load:{ nil },share:{ _ in true }),sight:CloudSight(signedIn:{ disk.pass(); return true },watch:sight.watch),pace:0.005,limit:0.3)
        let service = FreshVault(a.visit(cloud)), model = AppModel(Services(vault:service,cloud:cloud))
        let steps: [(name: String,first: @MainActor () async -> Void,run: @MainActor () async -> Void)] = [
            ("Devices",{},{ model.data.page = .devices; await model.reloadData() }),
            ("Daily Backups",{},{ model.data.page = .dailyBackups; await model.reloadData() }),
            ("one day",{ model.data.page = .dailyBackups },{ await model.openDay(day) }),
            ("Bring Back",{ model.data.page = .dailyBackups; await model.openDay(day) },{ if let one = model.data.missing.first { await model.takeBack(one) } })]
        try await a.act {
            await model.start()
            for (name,first,run) in steps {
                await model.unlock()
                for _ in 0..<400 where !model.refreshing { await Task.yield(); try await Task.sleep(for:.milliseconds(1)) }
                for _ in 0..<2000 where !model.isOpen || model.refreshing { try await Task.sleep(for:.milliseconds(5)) }
                await first()
                try expect(model.isOpen && service.last != nil,"\(name): no vault is open, so this proves nothing")
                disk.hold()
                let step = Task { await run() }
                for _ in 0..<2000 where !disk.waits { try await Task.sleep(for:.milliseconds(5)) }
                try expect(disk.waits,"\(name): nothing is being read, so this proves nothing")
                model.lock()
                for _ in 0..<400 where service.last != nil { try await Task.sleep(for:.milliseconds(5)) }
                try expect(service.last == nil && disk.waits,"\(name): the vault is still in memory while the disk hangs")
                await step.value
                disk.release()
                try expect(model.data.devices.isEmpty && model.data.copies.isEmpty && model.data.missing.isEmpty && model.data.problem == nil && model.banner == nil,"\(name): something came after the lock")
            }
            disk.hold()
            let asked = Task { await cloud.status() }        // of a visit that ends: it must not say that iCloud is off
            for _ in 0..<2000 where !disk.waits { try await Task.sleep(for:.milliseconds(5)) }
            asked.cancel()
            let said = await asked.value
            try expect(disk.waits && said.on,"a status that is canceled \(disk.waits ? "says that iCloud is off" : "waits for the disk")")
            disk.release()
            await model.unlock()
            for _ in 0..<2000 where !model.isOpen { try await Task.sleep(for:.milliseconds(5)) }
            try expect(model.accounts.map(\.site) == ["Harbor"],"the next opening has \(model.accounts.map(\.site))")
            model.lock()
        }
    }

    await test("T-438 bringing an account back from a daily backup asks Face ID first, and a no adds nothing") {
        try fresh()
        let a = try Phone("A")
        try await a.ready(["Harbor","Juniper"])
        let me = try a.device(), early = try a.saved().shared!
        try Cloud.folder.keepDaily(try Backup.sealShared(early,key:SymmetricKey(data:key),salt:salt),me,day:"2026-12-01")
        let juniper = early.accounts.first { $0.site == "Juniper" }!
        let (model,vault) = try await app(a)
        try await a.act { try await model.remove(juniper) }
        await a.act { model.openDailyBackups() }
        try await settle(model)
        await a.act { await model.openDay(model.data.copies.first { $0.day == "2026-12-01" }!) }
        try expect(model.data.missing.map(\.site) == ["Juniper"],"the day shows \(model.data.missing.map(\.site))")
        vault.refuse = true
        let asked = vault.asked.count
        await a.act { await model.takeBack(model.data.missing[0]) }
        try expect(vault.asked.count == asked+1,"Face ID was not asked before bringing it back")
        try expect(!model.accounts.contains { $0.site == "Juniper" } && model.data.missing.map(\.site) == ["Juniper"],"a no brought Juniper back")
        try expect(model.data.problem == nil,"a no shows a problem: \(String(describing:model.data.problem))")
        vault.refuse = false
        await a.act { await model.takeBack(model.data.missing[0]) }
        try expect(vault.asked.last == "Bring back Juniper" && model.accounts.contains { $0.site == "Juniper" },"a yes did not bring Juniper back, asked \(vault.asked)")
        await a.act { await a.vault.finishSending() }       // takeBack starts an iCloud send; it must land before the next test swaps the scratch folder
    }
    await test("T-496 a day locked with a Recovery Key this device does not have says so and changes nothing; one locked with a key it replaced opens") {
        try fresh()
        let a = try Phone("A")
        try await a.ready(["Harbor"])
        let me = try a.device(), body = try a.saved().shared!
        let strange = SharedBody(accounts:[demoAccount("Stranger")],marks:[:],gone:[:])
        try Cloud.folder.keepDaily(try Backup.sealShared(strange,key:SymmetricKey(data:otherKey),salt:Sync.newSalt()),me,day:"2026-12-02")
        let (model,_) = try await app(a)
        await a.act { model.openDailyBackups() }
        try await settle(model)
        let day = model.data.copies.first { $0.day == "2026-12-02" }!
        let before = try Data(contentsOf:a.file)
        await a.act { await model.openDay(day) }
        try expect(model.data.day == nil && model.data.problem == Cloud.copyOldKey,"the page says \(String(describing:model.data.problem))")
        try expect(try Data(contentsOf:a.file) == before && model.accounts.map(\.site) == ["Harbor"],"something changed")
        // After Change Recovery Key the vault keeps the old key while a file needs it, and a day of the old key opens.
        let oldDay = "2026-12-03"
        try Cloud.folder.keepDaily(try Backup.sealShared(body,key:SymmetricKey(data:key),salt:salt),me,day:oldDay)
        let newSalt = Sync.newSalt(), newKey = SymmetricKey(size:.bits256).withUnsafeBytes { Data($0) }
        let changed = try a.saved().sync!.taking(password:otherPassword,salt:newSalt,key:newKey,changedHere:true)
        let opened = try Cloud.accounts(in:DailyCopy(file:"TouchOTP-"+me.uuidString.prefix(8)+"-"+oldDay+SyncFolder.suffix,day:oldDay),changed)
        try expect(opened.map(\.site) == ["Harbor"],"a day of the replaced key did not open")
        // A name that is not one of this device's days is not read.
        try await refuses("a file outside the days was read") { _ = try Cloud.accounts(in:DailyCopy(file:"../vault.v1",day:oldDay),changed) }
    }
} }

@MainActor private func expectOther(_ model: AppModel) throws -> CloudDevice {
    guard let other = model.data.devices.first(where:{ !$0.isThis }) else { throw Failed(message:"no other device is listed") }
    return other
}
