import CryptoKit
import Foundation

// Change Recovery Key, Start Over in iCloud and Delete the iCloud Copy, with the real vault and iCloud code of
// several pretend devices on one scratch folder. iCloud Keychain is the small shelf below. Made-up accounts only.

private let oldPassword = "OLDA2-OLDB3-OLDC4-OLDD5-OLDE6-OLDF7"
private let oddPassword = "ODDA2-ODDB3-ODDC4-ODDD5-ODDE6-ODDF7"
private let oldSalt = Data(SHA256.hash(data:Data("cloud-tools-tests".utf8)))
private let oldKey = try! Backup.derive(oldPassword,salt:oldSalt).withUnsafeBytes { Data($0) }
private let oddKey = try! Backup.derive(oddPassword,salt:oldSalt).withUnsafeBytes { Data($0) }
private func oldState() -> SyncState { SyncState(password:oldPassword,salt:oldSalt,key:oldKey) }
private let blank = DeviceFile(version:1,wrapped:Data("not a real key".utf8),peer:Data(repeating:4,count:65),box:Data())
private let flags = ["cloudOn","cloudLast","cloudTrouble","cloudGone","cloudErasing","cloudAsks","passwordAdvice"]

// iCloud Keychain of one Apple Account. A device that is frozen sees only what was there when it froze, as when
// iCloud Keychain has not brought it a newer key yet.
private final class Shelf: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [CloudKey] = [], frozen: [String:Set<Data>] = [:], _stuck = false
    var stuck: Bool { get { lock.withLock { _stuck } } set { lock.withLock { _stuck = newValue } } }      // iCloud Keychain refuses to delete
    var keys: [CloudKey] { lock.withLock { kept } }
    func freeze(_ name: String,to salts: Set<Data>? = nil) { lock.withLock { frozen[name] = salts ?? Set(kept.map(\.salt)) } }
    func thaw(_ name: String) { lock.withLock { frozen[name] = nil } }
    func view(_ name: String) -> CloudKeys {
        let seen: @Sendable () -> [CloudKey] = { self.lock.withLock { self.kept.filter { key in self.frozen[name].map { $0.contains(key.salt) } ?? true } } }
        return CloudKeys(load:{ seen().first },share:{ state in self.lock.withLock {
            if let first = self.kept.first { return first.password == state.password }
            self.kept.append(CloudKey(password:state.password,salt:state.salt)); return true
        } },all:seen,shareChanged:{ state in self.lock.withLock {
            if !self.kept.contains(where:{ $0.salt == state.salt }) { self.kept.append(CloudKey(password:state.password,salt:state.salt)) }
            return true
        } },forgetAll:{ self.lock.withLock { let n = self.kept.count; if self._stuck { return (0,n) }; self.kept = []; return (n,0) } })
    }
}
// What iCloud's own list says on one device. The folder may not show it yet.
private final class Lister: @unchecked Sendable {
    private let lock = NSLock()
    private var names: Set<String> = [], report: (@Sendable (Set<String>,Bool) -> Void)?, queue: DispatchQueue?
    private var whole = true
    func list(_ now: Set<String>,complete: Bool = true) {
        let (queue,report) = lock.withLock { names = now; whole = complete; return (self.queue,self.report) }
        queue?.sync { report?(now,complete) }
    }
    var sight: CloudSight {
        CloudSight(signedIn:{ true },watch:{ queue,report in
            let (now,whole) = self.lock.withLock { self.queue = queue; self.report = report; return (self.names,self.whole) }
            report(now,whole)
            return { self.lock.withLock { self.report = nil } }
        })
    }
}

// One pretend iPhone: its own vault folder, its own settings, and the shared iCloud folder and Keychain.
@MainActor private final class Phone {
    let name: String, folder: URL, key = SymmetricKey(size:.bits256), lister = Lister(), cloud: PhoneCloud, keys: CloudKeys
    func forget(_ setting: String) { settings[setting] = nil }
    private(set) var vault: PhoneVault!
    private var settings: [String:Any] = [:]
    init(_ name: String,_ shelf: Shelf) throws {
        self.name = name
        folder = try scratchFolder().appendingPathComponent(name,isDirectory:true)
        keys = shelf.view(name)
        cloud = PhoneCloud(keys:keys,sight:lister.sight,pace:0.005,limit:0.3)
    }
    var file: URL { folder.appendingPathComponent("vault.v1") }
    // Every step runs with this phone's own settings, as on its own device.
    var sky: URL?                   // this device's own copy of iCloud, see T-470. nil: the one shared by every phone
    func act<T>(_ work: () async throws -> T) async rethrows -> T {
        if let sky { Cloud.scratch = sky }
        for k in flags { UserDefaults.standard.set(settings[k],forKey:k) }
        defer { for k in flags { settings[k] = UserDefaults.standard.object(forKey:k); UserDefaults.standard.removeObject(forKey:k) } }
        return try await work()
    }
    func setting(_ k: String) -> Any? { settings[k] }
    // Opening the app again: a new visit to the same vault.
    func open(clock: @escaping @Sendable () -> Int = { Trash.now },via other: (any CloudService)? = nil) async throws {
        let (file,cloud,key,folder) = (file,cloud,key,folder)
        vault = try await Task.detached {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            let raw = FileManager.default.fileExists(atPath:file.path) ? try readLimited(file) : nil
            let envelope = try raw.map { try JSONDecoder().decode(DeviceFile.self,from:$0) } ?? blank
            return try PhoneVault(file:file,envelope:envelope,key:key,disk:raw,cloud:other ?? cloud,clock:clock)
        }.value
    }
    func connect(_ state: SyncState) async throws { try await act { _ = try await vault.connect(state); await vault.finishSending() } }
    func add(_ site: String) async throws { try await act { _ = try await vault.add(demoAccount(site)); await vault.finishSending() } }
    func remove(_ site: String) async throws {
        try await act { _ = try await vault.remove(await vault.accounts().first { $0.site == site }!); await vault.finishSending() }
    }
    func refresh() async { await act { _ = await vault.refresh(); await vault.finishSending() } }
    func status() async -> CloudStatus { await act { await cloud.status() } }
    func sites() async -> [String] { await vault.accounts().map(\.site).sorted() }
    func saved() throws -> VaultBody { try DeviceVault.read(file,envelope:JSONDecoder().decode(DeviceFile.self,from:Data(contentsOf:file)),key:key) }
    func state() throws -> SyncState? { try saved().sync }
    func own() throws -> URL { Cloud.folder.file(try state()!.device) }
}

// The one vault service the app sees: Face ID is a yes or a no from the test.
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
    for _ in 0..<400 where !model.isOpen || model.refreshing { try await Task.sleep(for:.milliseconds(5)) }
    try expect(model.isOpen,"the app did not open")
    return (model,service)
}

private func fresh() throws -> URL {
    let folder = try scratchFolder()
    Cloud.scratch = folder
    Cloud.scratchIsMissing = false
    for k in flags { UserDefaults.standard.removeObject(forKey:k) }
    return folder
}
private func contents(_ folder: URL) throws -> [String:Data] {
    var all: [String:Data] = [:]
    for path in try FileManager.default.subpathsOfDirectory(atPath:folder.path) {
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath:folder.appendingPathComponent(path).path,isDirectory:&isFolder), !isFolder.boolValue {
            all[path] = try Data(contentsOf:folder.appendingPathComponent(path))
        }
    }
    return all
}
private func salt(_ url: URL) throws -> Data { try Backup.salt(of:Data(contentsOf:url)).map { $0 } ?? Data() }
private func opens(_ url: URL,_ password: String) -> [String]? {
    guard let data = try? Data(contentsOf:url), let salt = Backup.salt(of:data), let key = try? Backup.derive(password,salt:salt),
          let body = try? Backup.openShared(data,key:key) else { return nil }
    return body.accounts.map(\.site).sorted()
}
@MainActor private func copies(_ phone: Phone) throws -> [URL] { Cloud.folder.copies(try phone.state()!.device) }
// A daily copy of an earlier day, locked with the key the phone has now.
@MainActor private func earlierCopy(_ phone: Phone) throws {
    let state = try phone.state()!, body = try phone.saved().shared!
    try Cloud.folder.keepDaily(try Backup.sealShared(body,key:SymmetricKey(data:state.key!),salt:state.salt),state.device,day:"2026-12-01")
}

// One device whose Recovery Key K0 (oldPassword) was changed to K1. iCloud Keychain has both, K0 first. Returns K1.
@MainActor private func changed(_ phone: Phone) async throws -> String {
    try await phone.open(); try await phone.add("Harbor"); try await phone.connect(oldState())
    let made = try await phone.act { try await phone.vault.changeKey() }
    await phone.act { await phone.vault.finishSending() }
    try expect(FileManager.default.fileExists(atPath:Cloud.folder.note(oldSalt).path),"no note names K1, so this proves nothing")
    return made
}
// What Connect says in the end: each look at the clock is a second later, so minutes pass at once.
@MainActor private func settledFinding(_ phone: Phone) async -> CloudFinding? {
    let clock = Ticks(), cloud = PhoneCloud(keys:phone.keys,sight:phone.lister.sight,clock:{ clock.next() },pace:0.001,limit:0.3)
    let reader = Task { () -> CloudFinding? in
        var last: CloudFinding?
        for await each in cloud.search() { last = each }
        return last
    }
    for _ in 0..<2000 where clock.count < 300 { try? await Task.sleep(for:.milliseconds(5)) }
    reader.cancel()
    return await reader.value
}
private final class Ticks: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> TimeInterval { lock.withLock { n += 1; return TimeInterval(n) } }
    var count: Int { lock.withLock { n } }
}

enum CloudToolsTests { @MainActor static func run() async {
    defer { for k in flags { UserDefaults.standard.removeObject(forKey:k) } }

    await test("T-460 Change Recovery Key asks Face ID, keeps the new key in iCloud Keychain beside the old one, and shows it as not saved yet") {
        _ = try fresh()
        let shelf = Shelf(), phone = try Phone("A",shelf)
        try await phone.open()
        try await phone.add("Harbor")
        try await phone.connect(oldState())
        let (model,vault) = try await app(phone)
        vault.refuse = true
        try await refuses("a no to Face ID still changed the key") { _ = try await phone.act { try await model.changeRecoveryKey() } }
        try expect(try phone.state()!.password == oldPassword && shelf.keys.count == 1,"a no to Face ID changed something")
        vault.refuse = false
        let made = try await phone.act { try await model.changeRecoveryKey() }
        await phone.act { await phone.vault.finishSending() }
        try expect(vault.asked.last == "Change the Recovery Key","Face ID was asked as \(vault.asked)")
        let state = try phone.state()!
        try expect(made != oldPassword && state.password == made && state.salt != oldSalt && madePassword(made) == made,"the vault does not have the new key")
        try expect(shelf.keys.map(\.password) == [oldPassword,made],"iCloud Keychain has \(shelf.keys.count) keys, the old one first? \(shelf.keys.first?.password == oldPassword)")
        try expect(phone.setting("passwordAdvice") as? Bool == true,"the new key is not marked as not saved yet")
        try expect(try salt(phone.own()) == state.salt && opens(try phone.own(),made) == ["Harbor"],"the device file was not sealed with the new key")
        try expect(state.earlier == nil,"a lone device keeps the old key although no file needs it: \(String(describing:state.earlier?.count))")
        // Only while connected.
        try await phone.act { try await phone.vault.disconnect() }
        try await refuses("a key was changed with iCloud off") { _ = try await phone.vault.changeKey() }
    }

    await test("T-461 after a key change every device seals its files again, takes the key from iCloud Keychain or asks for it, and the old key stays until no file uses it") {
        let folder = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf), c = try Phone("C",shelf)
        for (phone,site) in [(a,"Harbor"),(b,"Juniper"),(c,"Maple")] { try await phone.open(); try await phone.add(site); try await phone.connect(oldState()) }
        for phone in [a,b,c,a] { await phone.refresh() }
        for phone in [a,b,c] { try earlierCopy(phone) }
        try expect(await b.sites() == ["Harbor","Juniper","Maple"],"not in step before the change")
        // B has not received the new key through iCloud Keychain. C has.
        shelf.freeze("B")
        let made = try await a.act { try await a.vault.changeKey() }
        await a.act { await a.vault.finishSending() }
        let new = try a.state()!
        try expect(new.earlier?.map(\.salt) == [oldSalt] && new.earlier?.first?.changedHere == true,"the old key is not kept on A")
        try expect(try salt(a.own()) == new.salt && opens(try a.own(),made) != nil,"A's file is not sealed with the new key")
        for copy in try copies(a) { try expect(try salt(copy) == new.salt && opens(copy,made) != nil,"A's daily copy \(copy.lastPathComponent) is not sealed again") }
        let note = try Data(contentsOf:Cloud.folder.note(oldSalt))
        try expect(KeyNote.open(note,key:SymmetricKey(data:oldKey)) == new.salt && KeyNote.open(note,key:SymmetricKey(data:new.key!)) == nil,"the note does not name the new key for the old one only")
        try expect(!String(decoding:note,as:UTF8.self).contains(made),"the note holds the new password")
        // C takes it by itself and seals its own files again.
        await c.refresh()
        try expect(try c.state()!.password == made && opens(try c.own(),made) != nil,"C did not take the new key from iCloud Keychain")
        for copy in try copies(c) { try expect(try salt(copy) == new.salt,"C's daily copy is still locked with the old key") }
        // B goes on with the old key and is asked. A still reads it, because A keeps the old key.
        await b.refresh()
        let asked = await b.status()
        let kept = try b.state()!.salt
        try expect(asked.asks == "changed" && kept == oldSalt,"B was not asked for the new key: \(asked)")
        try await b.add("Cedar")
        await a.refresh()
        try expect(await a.sites() == ["Cedar","Harbor","Juniper","Maple"],"A no longer reads B: \(await a.sites())")
        try expect(try a.state()!.earlier != nil,"A dropped the old key while B's file uses it")
        // The old key is refused on B's page, the new one connects.
        try await refuses("B connected with the old key") { _ = try await b.act { try await b.cloud.join(password:oldPassword) } }
        let typed = try await b.act { try await b.cloud.join(password:made) }
        try await b.connect(typed)
        await b.refresh()
        try expect(opens(try b.own(),made) != nil,"B's file is not sealed with the new key")
        for copy in try copies(b) { try expect(try salt(copy) == new.salt,"B's daily copy is still locked with the old key") }
        for phone in [a,b,c,a,b,c] { await phone.refresh() }
        for phone in [a,b,c] {
            try expect(await phone.sites() == ["Cedar","Harbor","Juniper","Maple"],"\(phone.name) has \(await phone.sites())")
            try expect(try phone.state()!.earlier == nil,"\(phone.name) keeps the old key after every file was sealed again")
        }
        for (path,data) in try contents(folder) where path.hasSuffix(SyncFolder.suffix) {
            try expect(Backup.salt(of:data) == new.salt,"\(path) is still locked with the old key")
        }
    }

    await test("T-463 Start Over in iCloud is offered only without the Recovery Key, and moves every file byte for byte into a Set Aside folder that nothing touches") {
        let folder = try fresh()
        let shelf = Shelf(), old = try Phone("Old",shelf), phone = try Phone("New",shelf)
        try await old.open(); try await old.add("Harbor"); try await old.connect(oldState()); try earlierCopy(old)
        try Data("a file of somebody else".utf8).write(to:folder.appendingPathComponent("notes.txt"))
        try await phone.open(); try await phone.add("Maple")
        // Offered: files here, and no key that opens them. Not offered with the key, or without files.
        shelf.freeze("New",to:[])
        var finding: CloudFinding?
        for await each in phone.cloud.search() { finding = each; if case .needsPassword = each { break } }
        try expect(finding == .needsPassword(1),"without the key: \(String(describing:finding))")
        let withKey = PhoneCloud(keys:shelf.view("Old"),sight:Lister().sight,pace:0.005,limit:0.3)
        for await each in withKey.search() { finding = each; if case .ready = each { break } }
        try expect(finding == .ready(1),"with the key: \(String(describing:finding))")
        let before = try contents(folder).filter { $0.key != "notes.txt" }
        let state = try await phone.act { try await phone.cloud.startOver() }
        let asides = Cloud.folder.asideFolders()
        try expect(asides.count == 1,"\(asides.count) Set Aside folders")
        let aside = try contents(asides[0])
        try expect(aside == before,"not moved byte for byte: \(aside.keys.sorted()) from \(before.keys.sorted())")
        try expect(try FileManager.default.contentsOfDirectory(atPath:folder.path).filter { !$0.hasPrefix(SyncFolder.asidePrefix) } == ["notes.txt"],"something else stayed or went")
        try expect(state.salt != oldSalt && state.password != oldPassword,"no new key")
        // The new iCloud never reads, writes or erases in there: connecting, adding, deleting, deleting for good, the 30 days.
        try await phone.connect(state)
        try await phone.add("Cedar"); try await phone.remove("Cedar")
        try await phone.act { _ = try await phone.vault.erase(Set(await phone.vault.trash().map(\.id))); await phone.vault.finishSending() }
        await phone.refresh()
        try expect(await phone.sites() == ["Maple"],"an account came in from the folder that was set aside: \(await phone.sites())")
        try expect(try contents(asides[0]) == before,"the folder that was set aside changed")
    }

    await test("T-571 a Start Over that cannot move everything puts it all back, says so, and the other devices go on") {
        let folder = try fresh()
        let shelf = Shelf(), old = try Phone("Old",shelf), late = try Phone("Late",shelf), phone = try Phone("New",shelf)
        try await old.open(); try await old.add("Harbor"); try await old.connect(oldState()); try earlierCopy(old)
        try await late.open(); try await late.add("Juniper"); try await late.connect(oldState())
        for each in [old,late,old] { await each.refresh() }
        try await phone.open(); try await phone.add("Maple")
        shelf.freeze("New",to:[])
        let files = FileManager.default, before = try contents(folder), top = try files.contentsOfDirectory(atPath:folder.path).sorted()
        // Every device file moves, and then the daily copies do not.
        try files.setAttributes([.immutable:true],ofItemAtPath:Cloud.folder.history.path)
        defer { try? files.setAttributes([.immutable:false],ofItemAtPath:Cloud.folder.history.path) }
        var moved: [String] = [], said = ""
        Cloud.movedAside = { moved.append($0) }
        defer { Cloud.movedAside = nil }
        do { _ = try await phone.act { try await phone.cloud.startOver() } } catch { said = error.localizedDescription }
        try expect(moved.count == 2,"this proves nothing: moved \(moved)")
        try expect(said == CloudText.notAside,"said '\(said)'")
        try expect(try contents(folder) == before,"not everything went back: \(try contents(folder).keys.sorted())")
        try expect(try files.contentsOfDirectory(atPath:folder.path).sorted() == top,"left at the top: \(try files.contentsOfDirectory(atPath:folder.path).sorted())")
        try files.setAttributes([.immutable:false],ofItemAtPath:Cloud.folder.history.path)
        try await old.add("Cedar"); await old.refresh(); await late.refresh()
        let status = await late.status()
        try expect(status.asks == nil && status.problem == nil,"the other device stopped: \(status)")
        try expect(await late.sites() == ["Cedar","Harbor","Juniper"],"sync does not go on: \(await late.sites())")
        // Once nothing is in the way, Start Over works.
        _ = try await phone.act { try await phone.cloud.startOver() }
        try expect(Cloud.folder.asideFolders().count == 1,"Start Over does not work anymore")
    }

    await test("T-571 a file that came to the top meanwhile is never overwritten, and nothing that cannot go back is lost") {
        let folder = try fresh()
        let shelf = Shelf(), old = try Phone("Old",shelf), late = try Phone("Late",shelf)
        try await old.open(); try await old.add("Harbor"); try await old.connect(oldState())
        try await late.open(); try await late.add("Juniper"); try await late.connect(oldState())
        for each in [old,late,old] { await each.refresh() }
        let files = FileManager.default, own = try old.own(), name = own.lastPathComponent, first = try Data(contentsOf:own), before = try contents(folder)
        let newer = try Backup.sealShared(try old.saved().shared!,key:SymmetricKey(data:oldKey),salt:oldSalt)
        try files.setAttributes([.immutable:true],ofItemAtPath:Cloud.folder.history.path)
        defer { try? files.setAttributes([.immutable:false],ofItemAtPath:Cloud.folder.history.path) }
        Cloud.movedAside = { if $0 == name { try! newer.write(to:own) } }
        defer { Cloud.movedAside = nil }
        try await refuses("it did not fail, so this proves nothing") { _ = try Cloud.setAsideAll() }
        try expect(newer != first && (try Data(contentsOf:own)) == newer,"the file that came meanwhile was overwritten")
        let now = try contents(folder)
        for (path,data) in before where path != name { try expect(now[path] == data,"\(path) did not go back") }
        try expect(now.contains { $0.key.hasPrefix("Not Put Back ") && $0.key.hasSuffix("/"+name) && $0.value == first } && now.count == before.count+1,"the older file is lost: \(now.keys.sorted())")
        // Its folder is no Set Aside folder anymore, so no device stops.
        try expect(Cloud.folder.asideFolders().isEmpty,"a Set Aside folder is left: \(Cloud.folder.asideFolders())")
        try files.setAttributes([.immutable:false],ofItemAtPath:Cloud.folder.history.path)
        try await old.add("Cedar"); await old.refresh(); await late.refresh()
        let (status,sites) = (await late.status(),await late.sites())
        try expect(status.asks == nil && sites == ["Cedar","Harbor","Juniper"],"sync does not go on: \(sites) \(status)")
    }

    await test("T-571 a lock before the new key is taken puts everything back, and the next Start Over works") {
        let folder = try fresh()
        let shelf = Shelf(), old = try Phone("Old",shelf), phone = try Phone("New",shelf)
        try await old.open(); try await old.add("Harbor"); try await old.connect(oldState())
        let cloud = LockingCloud(phone.cloud)
        try await phone.open(via:cloud); try await phone.add("Maple")
        shelf.freeze("New",to:[])
        let model = AppModel(Services(vault:OneVault(phone.vault),cloud:cloud))
        await model.start(); await model.unlock()
        for _ in 0..<400 where !model.isOpen || model.refreshing { try await Task.sleep(for:.milliseconds(5)) }
        let before = try contents(folder)
        var over = 0
        cloud.lockWhenOver = { over = Cloud.folder.asideFolders().count; model.lock() }
        try await refuses("Start Over went on after a lock") { _ = try await phone.act { try await model.startOverInCloud() } }
        try expect(over == 1,"nothing was set aside, so this proves nothing")
        try expect(try contents(folder) == before && Cloud.folder.asideFolders().isEmpty,"not everything went back: \(try contents(folder).keys.sorted())")
        try expect(try phone.state() == nil && model.newKey == nil,"a new key was taken after the lock")
        await old.refresh()
        try expect(await old.status().asks == nil,"the other device stopped")
        cloud.lockWhenOver = nil
        await model.unlock()
        for _ in 0..<400 where !model.isOpen || model.refreshing { try await Task.sleep(for:.milliseconds(5)) }
        let made = try await phone.act { try await model.startOverInCloud() }
        try expect(opens(try phone.own(),made) == ["Maple"],"the next Start Over did not work")
    }

    await test("T-574 a Start Over that cannot put everything back says where the files are and what to do, and the device files go back last") {
        for how in ["a file does not move","the new key is not taken","a lock"] {
            let folder = try fresh(), files = FileManager.default
            let shelf = Shelf(), old = try Phone("Old",shelf), phone = try Phone("New",shelf)
            try await old.open(); try await old.add("Harbor"); try await old.connect(oldState()); try earlierCopy(old)
            try files.createDirectory(at:Cloud.folder.keys,withIntermediateDirectories:true)
            try Data("a note".utf8).write(to:Cloud.folder.keys.appendingPathComponent("00"))
            let cloud = LockingCloud(phone.cloud)
            try await phone.open(via:cloud); try await phone.add("Maple")
            shelf.freeze("New",to:[])
            let model = AppModel(Services(vault:OneVault(phone.vault),cloud:cloud))
            await model.start(); await model.unlock()
            for _ in 0..<400 where !model.isOpen || model.refreshing { try await Task.sleep(for:.milliseconds(5)) }
            let own = try old.own(), name = own.lastPathComponent, first = try Data(contentsOf:own)
            // The file of the old device comes to the top again meanwhile, so the older one cannot go back.
            let again = { try! Data("came meanwhile".utf8).write(to:own) }
            defer { Cloud.movedAside = nil; Cloud.movedBack = nil; try? files.setAttributes([.immutable:false],ofItemAtPath:Cloud.folder.history.path) }
            var back: [String] = []
            Cloud.movedBack = { back.append($0) }
            switch how {
            case "a file does not move":
                try files.setAttributes([.immutable:true],ofItemAtPath:Cloud.folder.history.path)
                Cloud.movedAside = { if $0 == name { again() } }
            case "a lock": cloud.lockWhenOver = { again(); model.lock() }
            default: cloud.lockWhenOver = { again(); try! files.setAttributes([.posixPermissions:0o500],ofItemAtPath:phone.folder.path) }
            }
            var said = ""
            do { _ = try await phone.act { try await model.startOverInCloud() } } catch { said = model.reason(error) ?? "" }
            try? files.setAttributes([.posixPermissions:0o700],ofItemAtPath:phone.folder.path)
            let left = try files.contentsOfDirectory(atPath:folder.path).filter { $0.hasPrefix("Not Put Back ") }
            try expect(left.count == 1 && (try Data(contentsOf:folder.appendingPathComponent(left[0]+"/"+name))) == first,"\(how): nothing stayed, so this proves nothing: \(left)")
            try expect(said.hasSuffix(CloudText.notPutBack(left[0])) && said.contains(left[0]),"\(how): said '\(said)'")
            try expect(how == "a lock" ? said == CloudText.notPutBack(left[0]) : said.count > CloudText.notPutBack(left[0]).count,"\(how): the reason is lost, or one is made up: '\(said)'")
            try expect(back.last == name && Set(back) == (how == "a file does not move" ? [name] : [name,"History","Keys"]),"\(how): went back in this order: \(back)")
        }
        // Everything went back: the reason alone.
        try expect(Cloud.undone(Problem("No."),left:nil).localizedDescription == "No.","something is added")
    }

    // The app ended in the middle of the moves: nothing runs that could put them back.
    await test("T-571 after an end in the middle of a Start Over it is offered again, and doing it again finishes it") {
        let folder = try fresh()
        let shelf = Shelf(), old = try Phone("Old",shelf), late = try Phone("Late",shelf), phone = try Phone("New",shelf)
        try await old.open(); try await old.add("Harbor"); try await old.connect(oldState())
        try await late.open(); try await late.add("Juniper"); try await late.connect(oldState())
        for each in [old,late,old] { await each.refresh() }
        try await phone.open(); try await phone.add("Maple")
        shelf.freeze("New",to:[])
        let half = folder.appendingPathComponent(SyncFolder.asideName(),isDirectory:true), own = try old.own()
        try FileManager.default.createDirectory(at:half,withIntermediateDirectories:false)
        try FileManager.default.moveItem(at:own,to:half.appendingPathComponent(own.lastPathComponent))
        // The devices of the old key stop, keep their accounts and write nothing.
        let before = try contents(folder)
        for each in [old,late] {
            await each.refresh()
            let (status,sites) = (await each.status(),await each.sites())
            try expect(status.asks == "over" && sites == ["Harbor","Juniper"],"\(each.name): \(sites) \(status)")
        }
        try expect(try contents(folder) == before,"a device that stopped wrote in iCloud")
        var finding: CloudFinding?
        for await each in phone.cloud.search() { finding = each; if each != .looking { break } }
        try expect(finding == .needsPassword(1),"Start Over is not offered: \(String(describing:finding))")
        let (model,_) = try await app(phone)
        let made = try await phone.act { try await model.startOverInCloud() }
        try expect(Cloud.folder.files().allSatisfy { Cloud.salt($0) != oldSalt },"a file of the old key is still at the top")
        for each in [old,late] { try await each.connect(try await each.act { try await each.cloud.join(password:made) }) }
        try await phone.open()
        for each in [phone,old,late] { await each.refresh() }
        for each in [phone,old,late] { try expect(await each.sites() == ["Harbor","Juniper","Maple"],"\(each.name): \(await each.sites())") }
    }

    // K0 was changed to K1, and a Start Over made K2.
    await test("T-576 with no device file at the top a Recovery Key that was replaced is never chosen: a Start Over that ended early, its new file on the way, files removed by hand") {
        for how in ["ended early","the new file is on its way","removed by hand"] {
            _ = try fresh()
            let shelf = Shelf(), a = try Phone("A",shelf), x = try Phone("X",shelf), new = try Phone("New",shelf)
            let k1 = try await changed(a)
            var k2: String?
            switch how {
            case "ended early": try Cloud.setAsideAll()
            case "removed by hand": try FileManager.default.removeItem(at:a.own())
            default:
                try await x.open(); try await x.add("Maple"); shelf.freeze("X",to:[])
                let (model,_) = try await app(x)
                k2 = try await x.act { try await model.startOverInCloud() }
                await x.act { await x.vault.finishSending() }
                try FileManager.default.moveItem(at:x.own(),to:try scratchFolder().appendingPathComponent("later"))
            }
            try expect(shelf.keys.first?.password == oldPassword && shelf.keys.contains { $0.password == k1 },"this proves nothing: \(shelf.keys.count) keys")
            try expect(Cloud.folder.files().isEmpty,"a device file is at the top, so this proves nothing")
            let got = try? await new.act { try await new.cloud.join(password:nil) }
            try expect(got == nil,"\(how): Connect took \(got?.password == oldPassword ? "K0, which was changed" : got?.password == k1 ? "K1" : "K2, which no file proves")")
            let finding = await settledFinding(new)
            try expect(finding == (how == "ended early" ? .nothing : .unproven),"\(how): the page says \(String(describing:finding))")
            // Typed, a replaced key is refused with plain words, and the newest one connects.
            for (name,old) in how == "removed by hand" ? [("K0",oldPassword)] : [("K0",oldPassword),("K1",k1)] {
                var said = ""
                do { _ = try await new.act { try await new.cloud.join(password:old) } } catch { said = error.localizedDescription }
                try expect(said == CloudText.replaced,"\(how): \(name), typed: \(said.isEmpty ? "connected" : said)")
            }
            if let good = k2 ?? (how == "removed by hand" ? k1 : nil) {
                let typed = try await new.act { try await new.cloud.join(password:good) }
                try expect(typed.password == good,"\(how): the newest key is refused")
            } else {
                // Turn On begins a new copy with a new key, and iCloud Keychain gets it beside the old ones.
                let clock = Ticks(), cloud = PhoneCloud(keys:new.keys,sight:new.lister.sight,clock:{ clock.next() },pace:0.001,limit:0.3)
                let page = Task { for await _ in cloud.search() {} }         // the page keeps looking
                defer { page.cancel() }
                try await new.open(via:cloud); try await new.add("Willow")
                let model = AppModel(Services(vault:OneVault(new.vault),cloud:cloud))
                await model.start(); await model.unlock()
                for _ in 0..<2000 where !model.isOpen || model.refreshing || clock.count < 100 { try await Task.sleep(for:.milliseconds(5)) }
                try await new.act { try await model.startNewBackup(); await new.vault.finishSending() }
                let made = try new.state()!.password
                try expect(![oldPassword,k1].contains(made) && shelf.keys.contains { $0.password == made } && opens(try new.own(),made) == ["Willow"],"Turn On did not begin a new copy")
                let next = try Phone("Next",shelf), joined = try await next.act { try await next.cloud.join(password:nil) }
                try expect(joined.password == made,"the next device does not connect to the new copy")
            }
        }
    }
    await test("T-576 a device file at the top that only a replaced key opens connects nobody, and Start Over is offered") {
        _ = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), new = try Phone("New",shelf)
        _ = try await changed(a)
        try Cloud.setAsideAll()
        // A device that was offline since before the change writes its file with K0.
        let cedar = [demoAccount("Cedar")], late = VaultBody(accounts:cedar,sync:Sync.record(cedar,over:[],in:oldState()))
        try Backup.sealShared(late.shared!,key:SymmetricKey(data:oldKey),salt:oldSalt).write(to:Cloud.folder.file(late.sync!.device))
        let got = try? await new.act { try await new.cloud.join(password:nil) }
        try expect(got == nil,"Connect took \(got?.password == oldPassword ? "K0" : "another key")")
        let finding = await settledFinding(new)
        try expect(finding == .needsPassword(1),"the page says \(String(describing:finding))")
        var said = ""
        do { _ = try await new.act { try await new.cloud.join(password:oldPassword) } } catch { said = error.localizedDescription }
        try expect(said == CloudText.replaced,"K0, typed: \(said.isEmpty ? "connected" : said)")
    }
    await test("T-576 a connected device that still has K0 after a Start Over stops and asks, and no other device is asked to take K0") {
        _ = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), c = try Phone("C",shelf), x = try Phone("X",shelf)
        // C is connected with K0 and has no file in iCloud, so nothing of it is set aside.
        try await c.open(); try await c.add("Juniper"); try await c.connect(oldState())
        try FileManager.default.removeItem(at:c.own()); c.forget("cloudLast")
        _ = try await changed(a)
        try await x.open(); try await x.add("Maple"); shelf.freeze("X",to:[])
        try await x.connect(try await x.act { try await x.cloud.startOver() })
        let k2 = try x.state()!
        await x.act { await x.cloud.shareChanged(k2) }
        shelf.freeze("C",to:[oldSalt])
        await c.refresh()
        let status = await c.status(), file = try c.own()
        try expect(!FileManager.default.fileExists(atPath:file.path),"C went on with K0 and wrote a file with it")
        try expect(status.asks == "over" && status.problem == CloudText.startedOver,"C is not asked for the new key: \(status)")
        let kept = await c.sites(); try expect(kept == ["Juniper"],"C lost an account")
        // The same device with 2.7.6 writes that file. X must not be led to K0.
        try Backup.sealShared(try c.saved().shared!,key:SymmetricKey(data:oldKey),salt:oldSalt).write(to:file)
        await x.refresh(); shelf.thaw("X")
        let seen = await x.status()
        try expect(seen.strangers == 0 && seen.stillOld == 1 && seen.problem == CloudText.stillOld,"X is asked to reconnect: \(seen)")
        let got = try? await x.act { try await x.cloud.join(password:nil) }
        try expect(got?.password != oldPassword,"X took K0")
        // C enters the new key, and both come together.
        try await c.connect(try await c.act { try await c.cloud.join(password:k2.password) })
        for each in [c,x,c] { await each.refresh() }
        let (one,two) = (await c.sites(),await x.sites())
        try expect(one == ["Juniper","Maple"] && two == one,"not together: \(one) \(two)")
    }
    await test("T-576 a changed key whose successor nobody has seen still connects, and stops once the new one is known") {
        _ = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf), new = try Phone("New",shelf)
        for (phone,site) in [(a,"Harbor"),(b,"Juniper")] { try await phone.open(); try await phone.add(site); try await phone.connect(oldState()) }
        func join(_ typed: String?) async -> String? { try? await new.act { try await new.cloud.join(password:typed) }.password }
        // A wrote its note and was lost before anything else: K1 is nowhere.
        let k1 = "NEWA2-NEWB3-NEWC4-NEWD5-NEWE6-NEWF7", s1 = Sync.newSalt()
        try FileManager.default.createDirectory(at:Cloud.folder.keys,withIntermediateDirectories:true)
        try KeyNote.seal(next:s1,key:SymmetricKey(data:oldKey),salt:oldSalt).write(to:Cloud.folder.note(oldSalt))
        let first = await settledFinding(new), (taken,typed) = (await join(nil),await join(oldPassword))
        try expect(first == .ready(2) && taken == oldPassword && typed == oldPassword,"the good key is refused: \(String(describing:first)), \(taken ?? "none"), typed \(typed ?? "none")")
        // K1 arrives after all, first in iCloud Keychain, then with a file.
        _ = shelf.view("A").shareChanged(SyncState(password:k1,salt:s1))
        let early = await join(nil), (then,given) = (await settledFinding(new),await join(k1))
        try expect(early == nil,"connected with \(early == oldPassword ? "K0" : "K1") before K1 has a file")
        try expect(then == .unproven && given == k1,"the page says \(String(describing:then)), and K1, typed, gives \(given ?? "nothing")")
        await b.refresh(); await b.act { await b.vault.finishSending() }
        try expect(try b.state()!.password == k1,"B did not follow the note")
        let last = await join(nil)
        try expect(last == k1,"K1 does not connect once a file has it")
    }
    await test("T-576 nothing is chosen from iCloud Keychain before iCloud's list is complete, or while a set-aside file is on its way") {
        let folder = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), new = try Phone("New",shelf)
        let k1 = try await changed(a)
        func join() async -> String? { try? await new.act { try await new.cloud.join(password:nil) }.password }
        // Nothing of iCloud is on this new device yet, and iCloud Keychain has brought only the first key.
        Cloud.scratch = try scratchFolder()
        shelf.freeze("New",to:[oldSalt])
        new.lister.list([],complete:false)
        let early = await join()
        try expect(early == nil,"connected with \(early == oldPassword ? "K0" : "K1") before the list was complete")
        let finding = await settledFinding(new)
        try expect(finding == .looking,"the page says \(String(describing:finding)) before the list was complete")
        shelf.thaw("New")
        // The list names a set-aside device file that is not here.
        Cloud.scratch = folder
        new.lister.list(["Set Aside 2026-12-01 10.00.00/TouchOTP-1A2B3C4D.touchotp"])
        let waits = await join()
        try expect(waits == nil,"chose a key while a set-aside file was on its way")
        // It never comes: after two minutes the page asks for the key, which still connects when it is typed.
        let clock = Ticks(), page = PhoneCloud(keys:new.keys,sight:new.lister.sight,clock:{ clock.next() },pace:0.001,limit:0.3)
        let reader = Task { () -> CloudFinding? in
            var last: CloudFinding?
            for await each in page.search() { last = each }
            return last
        }
        for _ in 0..<2000 where clock.count < 300 { try? await Task.sleep(for:.milliseconds(5)) }
        let typed = try? await new.act { try await page.join(password:k1) }
        reader.cancel()
        let asked = await reader.value
        try expect(asked == .missing(1) && typed?.password == k1,"after a long wait the page says \(String(describing:asked)), and the typed key gives \(typed == nil ? "nothing" : "a connection")")
        // The same for a note that iCloud names and has not brought: the key at the top may be the one it is about.
        new.lister.list(["Set Aside 2026-12-01 10.00.00/Keys/"+SyncFolder.noteName(try a.state()!.salt)])
        let unread = await join()
        try expect(unread == nil,"chose a key while a note about it was on its way")
        new.lister.list([])
        let last = await join()
        try expect(last == k1,"the current key does not connect")
    }
    await test("T-576 after a Start Over that could not put everything back, Start Over is offered again and no old key connects, and a device follows a note that stayed in that folder") {
        let folder = try fresh(), files = FileManager.default
        let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf), new = try Phone("New",shelf)
        try await b.open(); try await b.add("Juniper"); try await b.connect(oldState())
        let k1 = try await changed(a)
        let left = folder.appendingPathComponent(SyncFolder.leftPrefix+"2026-12-22 10.00.00")
        try files.createDirectory(at:left,withIntermediateDirectories:false)
        try files.moveItem(at:Cloud.folder.keys,to:left.appendingPathComponent("Keys"))
        await b.refresh(); await b.act { await b.vault.finishSending() }
        try expect(try b.state()!.password == k1,"B did not follow the note")
        // Every device file stayed there too, and this device has only K0.
        for each in Cloud.folder.files() { try files.moveItem(at:each,to:left.appendingPathComponent(each.lastPathComponent)) }
        shelf.freeze("New",to:[oldSalt])
        let got = try? await new.act { try await new.cloud.join(password:nil) }, finding = await settledFinding(new)
        try expect(got == nil && finding == .unproven,"connected with \(got?.password == oldPassword ? "K0" : "nothing"), and the page says \(String(describing:finding))")
        var said = ""
        do { _ = try await new.act { try await new.cloud.join(password:oldPassword) } } catch { said = error.localizedDescription }
        try expect(said == CloudText.replaced,"K0, typed: \(said.isEmpty ? "connected" : said)")
        let state = try await new.act { try await new.cloud.startOver() }
        try expect(![oldPassword,k1].contains(state.password),"Start Over gave an old key")
    }
    await test("T-576 two devices that changed the key at the same moment, and then a Start Over that ended early: they end on one key") {
        _ = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf), new = try Phone("New",shelf)
        for (phone,site) in [(a,"Harbor"),(b,"Juniper")] { try await phone.open(); try await phone.add(site); try await phone.connect(oldState()) }
        for each in [a,b,a] { await each.refresh() }
        shelf.freeze("A"); shelf.freeze("B")
        let k1 = try await a.act { try await a.vault.changeKey() }, k1b = try await b.act { try await b.vault.changeKey() }
        for each in [a,b] { await each.act { await each.vault.finishSending() } }
        shelf.thaw("A"); shelf.thaw("B")
        for each in [a,b,a,b] { await each.refresh() }
        let won = try a.state()!.password
        try expect(try b.state()!.password == won && [k1,k1b].contains(won),"two keys before the Start Over, so this proves nothing")
        try Cloud.setAsideAll()
        for each in [a,b] { await each.refresh(); let asks = await each.status().asks; try expect(asks == "over","\(each.name) does not stop") }
        // The key that lost has no note and no file. It is not chosen, and typing it is still possible.
        let lost = won == k1 ? k1b : k1, got = try? await new.act { try await new.cloud.join(password:nil) }
        try expect(got == nil,"chose \(got?.password == lost ? "the key that lost" : "a replaced key")")
        try await new.open(); try await new.add("Maple")
        try await new.connect(try await new.act { try await new.cloud.join(password:lost) })
        for each in [a,b] { try await each.connect(try await each.act { try await each.cloud.join(password:lost) }) }
        for each in [new,a,b,new,a,b] { await each.refresh() }
        for each in [new,a,b] {
            let sites = await each.sites()
            try expect(try each.state()!.password == lost && sites == ["Harbor","Juniper","Maple"],"\(each.name): \(sites)")
        }
    }

    await test("T-464 after Start Over the new key is shown, this device's accounts are the new iCloud copy, and a device with the old key stops and asks") {
        let folder = try fresh()
        let shelf = Shelf(), old = try Phone("Old",shelf), phone = try Phone("New",shelf), late = try Phone("Late",shelf)
        try await old.open(); try await old.add("Harbor"); try await old.connect(oldState())
        try await late.open(); try await late.add("Juniper"); try await late.connect(oldState())
        for each in [old,late,old] { await each.refresh() }
        try await phone.open(); try await phone.add("Maple")
        shelf.freeze("New",to:[])
        let (model,vault) = try await app(phone)
        let made = try await phone.act { try await model.startOverInCloud() }
        try expect(model.sheet == .newKey && model.newKey == made,"the new key is not shown: \(String(describing:model.sheet))")
        model.lock()
        try expect(model.newKey == nil && model.sheet == nil,"the new key outlives a lock")
        try await phone.open()          // the lock ended that visit
        try expect(vault.asked.last == "Start over in iCloud","Face ID was asked as \(vault.asked)")
        try expect(phone.setting("passwordAdvice") as? Bool == true,"the new key is not marked as not saved yet")
        let state = try phone.state()!
        try expect(state.password == made && shelf.keys.contains { $0.password == made },"the new key is not kept")
        try expect(opens(try phone.own(),made) == ["Maple"],"this device's accounts are not the new iCloud copy")
        // The device with the old key stops: nothing read, written or sent.
        let aside = try contents(Cloud.folder.asideFolders()[0])
        await old.refresh()
        let stopped = await old.status()
        try expect(stopped.asks == "over" && stopped.problem == CloudText.startedOver,"the old device was not asked: \(stopped)")
        try await old.add("Cedar")
        try expect(!FileManager.default.fileExists(atPath:try old.own().path) && (try contents(Cloud.folder.asideFolders()[0])) == aside,"the old device wrote in iCloud")
        try expect(await old.sites() == ["Cedar","Harbor","Juniper"],"the old device lost an account: \(await old.sites())")
        // Its page refuses the old key and takes the new one. Then both come together.
        try await refuses("the old key connected") { _ = try await old.act { try await old.cloud.join(password:oldPassword) } }
        try await old.connect(try await old.act { try await old.cloud.join(password:made) })
        for each in [old,phone,old] { await each.refresh() }
        let (here,there) = (await phone.sites(),await old.sites())
        try expect(here == ["Cedar","Harbor","Juniper","Maple"] && there == here,"not together: \(here) \(there)")
        // A late file of a device of the old key is no key to connect to.
        // It was in the middle of a visit when the files were set aside. Its code now would refuse, so the bytes are written here.
        try Backup.sealShared(try late.saved().shared!,key:SymmetricKey(data:oldKey),salt:oldSalt).write(to:try late.own())
        await late.refresh()
        try expect(await late.status().asks == "over","the late device does not stop")
        try expect(FileManager.default.fileExists(atPath:try late.own().path),"this proves nothing: the late file was not written")
        await phone.refresh()
        let seen = await phone.status()
        try expect(seen.stillOld == 1 && seen.strangers == 0 && seen.problem == CloudText.stillOld,"the late file is offered: \(seen)")
        try await refuses("the started-over device connects to the late file's key") { _ = try await phone.act { try await phone.cloud.join(password:oldPassword) } }
        _ = folder
    }

    await test("T-465 Delete the iCloud Copy is available only when no other device uses iCloud and every account is here, and asks Face ID") {
        let folder = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf)
        for (phone,site) in [(a,"Harbor"),(b,"Juniper")] { try await phone.open(); try await phone.add(site); try await phone.connect(oldState()) }
        let first = await a.act { await a.vault.eraseCheck() }
        try expect(first.devices.map(\.file) == [try b.own().lastPathComponent] && !first.mayErase,"B was not listed: \(first)")
        try await refuses("an erase went on while B uses iCloud") { _ = try await a.act { try await a.vault.eraseCloud() } }
        try expect(try a.state() != nil && FileManager.default.fileExists(atPath:try b.own().path),"a refusal changed something")
        // B adds one more and turns iCloud off, which it says in its file. Then nothing uses it, and A has it all.
        try await b.add("Cedar")
        try await b.act { try await b.vault.disconnect() }
        let second = await a.act { await a.vault.eraseCheck() }
        try expect(second.mayErase,"B still counts after Turn Off: \(second)")
        try expect(await a.sites() == ["Cedar","Harbor","Juniper"],"an account is not on this device: \(await a.sites())")
        // A file that this device cannot read counts, until it is removed. Its daily copies go with it.
        let odd = Sync.record([demoAccount("Odd")],over:[],in:SyncState(password:oddPassword,salt:oldSalt,key:oddKey))
        let oddBody = VaultBody(accounts:[demoAccount("Odd")],sync:odd).shared!
        try Backup.sealShared(oddBody,key:SymmetricKey(data:oddKey),salt:oldSalt).write(to:Cloud.folder.file(odd.device))
        try Cloud.folder.keepDaily(Data("noise".utf8),odd.device)
        let third = await a.act { await a.vault.eraseCheck() }
        try expect(third.devices.map(\.short) == [String(odd.device.uuidString.prefix(8))],"a file of another key does not count: \(third)")
        let fourth = try await a.act { try await a.vault.removeDevice(third.devices[0]); return await a.vault.eraseCheck() }
        try expect(fourth.mayErase && !FileManager.default.fileExists(atPath:Cloud.folder.file(odd.device).path) && Cloud.folder.copies(odd.device).isEmpty,"Remove left something: \(fourth)")
        // Face ID first. A no changes nothing.
        let (model,vault) = try await app(a)
        let before = try contents(folder)
        vault.refuse = true
        try await refuses("a no to Face ID still erased") { _ = try await a.act { try await model.eraseCloud(rest:false) } }
        try expect(try contents(folder) == before && (try a.state()) != nil,"a no to Face ID changed something")
        vault.refuse = false
        let erased = try await a.act { try await model.eraseCloud(rest:false) }
        try expect(vault.asked.last == "Delete the iCloud copy" && erased.left == 0,"\(vault.asked) \(erased)")
    }

    await test("T-466 Delete erases the device files first and the keys last, a failure midway keeps this device and the key, and Delete the Rest finishes it after a restart") {
        let folder = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf)
        try await a.open()
        for site in ["Harbor","Juniper","Maple"] { try await a.add(site) }
        try await a.connect(oldState())
        try await a.remove("Maple")
        try earlierCopy(a)
        _ = try await a.act { try await a.vault.changeKey() }        // a note in Keys, and a second key in the Keychain
        await a.act { await a.vault.finishSending() }
        let aside = folder.appendingPathComponent(SyncFolder.asideName(),isDirectory:true)
        try FileManager.default.createDirectory(at:aside,withIntermediateDirectories:true)
        try Data("set aside".utf8).write(to:aside.appendingPathComponent("TouchOTP-00000000.touchotp"))
        try expect(shelf.keys.count == 2,"this proves nothing: \(shelf.keys.count) keys")
        let trash = await a.vault.trash().map(\.account.site)
        // The daily copies cannot be erased. The device file goes all the same, and the keys stay.
        let history = Cloud.folder.history
        try FileManager.default.setAttributes([.posixPermissions:0o500],ofItemAtPath:history.path)
        let partly = try await a.act { try await a.vault.eraseCloud() }
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:history.path)
        try expect(partly.left > 0 && partly.devices == 1 && partly.keys == 0 && shelf.keys.count == 2,"\(partly), \(shelf.keys.count) keys")
        try expect(a.setting("cloudErasing") as? Bool == true && a.setting("cloudOn") as? Bool != true,"the unfinished erase is not remembered")
        try expect(try a.state() == nil && (try a.saved().accounts.map(\.site).sorted()) == ["Harbor","Juniper"],"this device changed")
        try expect(await a.status().erasing,"Settings does not offer Delete the Rest")
        // After a restart, Delete the Rest.
        try await a.open()
        let rest = try await a.act { try await a.vault.eraseRest() }
        try expect(rest.left == 0 && rest.keys == 2 && shelf.keys.isEmpty,"\(rest), \(shelf.keys.count) keys")
        try expect(try FileManager.default.contentsOfDirectory(atPath:folder.path).isEmpty,"left in iCloud: \(try FileManager.default.contentsOfDirectory(atPath:folder.path))")
        let unfinished = await a.status().erasing
        try expect(a.setting("cloudErasing") == nil && !unfinished,"still says unfinished")
        let (left,binned) = (await a.sites(),await a.vault.trash().map(\.account.site))
        try expect(left == ["Harbor","Juniper"] && binned == trash,"an account or the Trash changed")
        try await refuses("Delete the Rest ran twice") { _ = try await a.act { try await a.vault.eraseRest() } }
        // The words.
        try expect(Erased(devices:2,copies:5,folders:1,keys:1).words == "Erased from iCloud: 2 device files, 5 daily copies and 1 Set Aside folder. The Recovery Key was removed from iCloud Keychain.",Erased(devices:2,copies:5,folders:1,keys:1).words)
    }

    await test("T-467 a device that returns to an empty iCloud keeps every account and Trash item, writes nothing, turns iCloud off and says so") {
        let folder = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf)
        for (phone,site) in [(a,"Harbor"),(b,"Juniper")] { try await phone.open(); try await phone.add(site); try await phone.connect(oldState()) }
        try await b.add("Cedar"); try await b.remove("Cedar")
        for each in [a,b,a] { await each.refresh() }
        let accounts = await b.sites(), trash = await b.vault.trash().map(\.account.site)
        try expect(trash == ["Cedar"],"this proves nothing: \(trash)")
        let erasedFile = try a.own().lastPathComponent
        // The iCloud copy is deleted, as Delete the iCloud Copy on A does it, or the iCloud settings.
        for name in try FileManager.default.contentsOfDirectory(atPath:folder.path) { try FileManager.default.removeItem(at:folder.appendingPathComponent(name)) }
        // iCloud's list still names an erased file: B waits and writes nothing.
        b.lister.list([erasedFile])
        await b.refresh()
        try expect(try FileManager.default.contentsOfDirectory(atPath:folder.path).isEmpty,"B wrote while the list still named erased files")
        try expect(try b.state() != nil,"B turned iCloud off on an old list")
        // The whole list is empty: the copy was deleted.
        b.lister.list([])
        await b.refresh()
        try expect(try FileManager.default.contentsOfDirectory(atPath:folder.path).isEmpty,"B wrote in the empty iCloud")
        try expect(try b.state() == nil && b.setting("cloudOn") as? Bool != true,"B did not turn iCloud off")
        let (kept,binned) = (await b.sites(),await b.vault.trash().map(\.account.site))
        try expect(kept == accounts && binned == trash,"B lost an account or a Trash item")
        let said = await b.status()
        try expect(said.gone && !said.on,"B does not say that the copy was deleted: \(said)")
    }

    await test("T-466 a Recovery Key that iCloud Keychain keeps leaves Delete the Rest offered, also after a restart") {
        let folder = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf)
        try await a.open(); try await a.add("Harbor"); try await a.connect(oldState())
        shelf.stuck = true
        let partly = try await a.act { try await a.vault.eraseCloud() }
        try expect(partly.left == 0 && partly.keysLeft == 1 && !partly.finished,"\(partly)")
        try expect(try FileManager.default.contentsOfDirectory(atPath:folder.path).isEmpty,"files were left, so this proves nothing")
        try expect(a.setting("cloudErasing") as? Bool == true,"the unfinished erase was forgotten while a Recovery Key is still in iCloud Keychain")
        let asked = await a.status()
        try expect(asked.erasing,"Settings does not offer Delete the Rest: \(asked)")
        try await a.open()
        shelf.stuck = false
        let rest = try await a.act { try await a.vault.eraseRest() }
        try expect(rest.finished && rest.keys == 1 && shelf.keys.isEmpty && a.setting("cloudErasing") == nil,"\(rest), \(shelf.keys.count) keys")
    }

    await test("T-464 a device whose Recovery Key was set aside still ends the 30 days of its Trash, in its own files only") {
        let folder = try fresh()
        let shelf = Shelf(), old = try Phone("Old",shelf)
        let deleted = Trash.began+40*Trash.day, clock = Clock(deleted)
        try await old.open(clock:clock.now); try await old.add("Harbor"); try await old.add("Juniper"); try await old.connect(oldState())
        try await old.remove("Juniper")
        try expect(try old.saved().trash.values.contains { $0.account?.site == "Juniper" },"nothing in the Trash, so this proves nothing")
        // Another device starts over, so this one is held. 31 days later it is opened again.
        try Cloud.setAsideAll()
        let before = try contents(folder)
        clock.set(deleted+31*Trash.day)
        try await old.open(clock:clock.now)
        await old.refresh()
        try expect(await old.status().asks == "over","this device is not held, so this proves nothing")
        let trash = try old.saved().trash
        try expect(!trash.values.contains { $0.account != nil },"the 30 days did not end while iCloud was held: \(trash.values.compactMap { $0.account?.site })")
        try expect(try contents(folder) == before,"a held device wrote in iCloud")
        try expect(await old.sites() == ["Harbor"],"an account changed: \(await old.sites())")
    }

    await test("T-461 two devices that change the Recovery Key at the same time end with one key, and the one that lost says so") {
        let folder = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf)
        for (phone,site) in [(a,"Harbor"),(b,"Juniper")] { try await phone.open(); try await phone.add(site); try await phone.connect(oldState()) }
        for phone in [a,b,a] { await phone.refresh() }
        // Both change it before either has read the other's note.
        let first = try await a.act { try await a.vault.changeKey() }
        await a.act { await a.vault.finishSending() }
        _ = try await b.act { try await b.vault.changeKey() }
        await b.act { await b.vault.finishSending() }
        let winner = try a.state()!.salt
        let note = try Data(contentsOf:Cloud.folder.note(oldSalt))
        try expect(KeyNote.open(note,key:SymmetricKey(data:oldKey)) == winner,"the note that was there first was overwritten")
        for phone in [b,a,b,a] { await phone.refresh() }
        try expect(try b.state()!.salt == winner && b.state()!.password == first,"B did not take the key that came first")
        let said = await b.status()
        try expect(said.asks == "both","B does not say that its key was replaced: \(said)")
        try expect(try a.state()!.earlier == nil && b.state()!.earlier == nil,"an old key stayed")
        for (path,data) in try contents(folder) where path.hasSuffix(SyncFolder.suffix) {
            try expect(Backup.salt(of:data) == winner,"\(path) is locked with another key: sync split")
        }
        try await b.add("Cedar"); await a.refresh()
        try expect(await a.sites() == ["Cedar","Harbor","Juniper"],"not in step: \(await a.sites())")
    }

    await test("T-466 Delete the Rest erases everything that is left, also a copy that another device began meanwhile, and every device keeps its accounts") {
        let folder = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf)
        for (phone,site) in [(a,"Harbor"),(b,"Juniper")] { try await phone.open(); try await phone.add(site); try await phone.connect(oldState()) }
        for phone in [a,b,a] { await phone.refresh() }
        try await b.act { try await b.vault.disconnect() }          // B turns iCloud off, so A may delete
        let history = Cloud.folder.history
        try FileManager.default.setAttributes([.posixPermissions:0o500],ofItemAtPath:history.path)
        let partly = try await a.act { try await a.vault.eraseCloud() }
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:history.path)
        try expect(partly.left > 0 && a.setting("cloudErasing") as? Bool == true,"the erase finished, so this proves nothing: \(partly)")
        // Meanwhile B turns iCloud on again: a new copy, as TouchSafe accepts, which Delete the Rest erases too.
        try await b.connect(oldState())
        try await b.add("Cedar")
        try expect(try contents(folder).keys.contains(try b.own().lastPathComponent),"B wrote no file, so this proves nothing")
        try await a.open()
        let rest = try await a.act { try await a.vault.eraseRest() }
        try expect(try FileManager.default.contentsOfDirectory(atPath:folder.path).isEmpty,"left in iCloud: \(try FileManager.default.contentsOfDirectory(atPath:folder.path))")
        try expect(rest.finished && shelf.keys.isEmpty && a.setting("cloudErasing") == nil,"\(rest), \(shelf.keys.count) keys")
        let (here,there) = (await a.sites(),await b.sites())
        try expect(here == ["Harbor","Juniper"] && there == ["Cedar","Harbor","Juniper"],"a device lost an account: \(here) \(there)")
    }

    await test("T-461 a note that another device wrote between this device's look and its write is never replaced") {
        defer { Cloud.beforeNote = nil }
        let folder = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf)
        try await a.open(); try await a.add("Harbor"); try await a.connect(oldState())
        // Another device's note for the same old key, naming a key that A does not have, lands just after A looked.
        let other = Data(SHA256.hash(data:Data("another device's new key".utf8)))
        try Backup.sealShared(try a.saved().shared!,key:SymmetricKey(size:.bits256),salt:other).write(to:Cloud.folder.file(UUID()))       // and its file
        Cloud.beforeNote = { url in try? KeyNote.seal(next:other,key:SymmetricKey(data:oldKey),salt:oldSalt).write(to:url) }
        _ = try await a.act { try await a.vault.changeKey() }
        await a.act { await a.vault.finishSending() }
        Cloud.beforeNote = nil
        let note = try Data(contentsOf:Cloud.folder.note(oldSalt))
        try expect(KeyNote.open(note,key:SymmetricKey(data:oldKey)) == other,"the note that came first was replaced")
        try expect(try FileManager.default.contentsOfDirectory(atPath:Cloud.folder.keys.path) == [Cloud.folder.note(oldSalt).lastPathComponent],"a temporary file was left: \(try FileManager.default.contentsOfDirectory(atPath:Cloud.folder.keys.path))")
        // A follows that note: the other key is not here, so it is asked for.
        await a.refresh()
        let asked = await a.status()
        try expect(asked.asks == "changed","A does not follow the note that came first: \(asked)")
        _ = folder
    }

    await test("T-461 a change saved while an old key settles is still sent to iCloud") {
        let folder = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf)
        try await a.open(); try await a.add("Harbor"); try await a.connect(oldState())
        let slow = SlowSettle(a.cloud)
        try await a.open(via:slow)
        _ = try await a.act { try await a.vault.changeKey() }        // an old key to settle, after the send
        try await slow.waiting()
        try await a.act { _ = try await a.vault.add(demoAccount("Cedar")) }
        slow.release()
        await a.act { await a.vault.finishSending() }
        let state = try a.state()!, there = try Backup.openShared(Data(contentsOf:Cloud.folder.file(state.device)),key:SymmetricKey(data:state.key!))
        try expect(there.accounts.map(\.site).sorted() == ["Cedar","Harbor"],"the change saved meanwhile never reached iCloud: \(there.accounts.map(\.site))")
        _ = folder
    }

    await test("T-470 two devices that wrote a key note before iCloud had either one: none forgets the old key while its note is not iCloud's newest, has not left the device or has a double; the note in its place wins, and both end on it") {
        defer { Cloud.noteFacts = nil }
        _ = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf)
        a.sky = try scratchFolder(); b.sky = try scratchFolder()
        // What iCloud says about a note on each device. Each device sees its own copy of iCloud; the test carries the rest.
        let facts = NoteFacts()
        Cloud.noteFacts = { url in facts.of(url) }
        @MainActor func carry(_ from: Phone,_ to: Phone) throws {
            let fm = FileManager.default
            for (path,data) in try contents(from.sky!) where !path.hasPrefix("Keys/") {
                let (source,target) = (from.sky!.appendingPathComponent(path),to.sky!.appendingPathComponent(path))
                if (try? Data(contentsOf:target)) == data { continue }
                let date = (try fm.attributesOfItem(atPath:source.path))[.modificationDate] as! Date
                if let there = (try? fm.attributesOfItem(atPath:target.path))?[.modificationDate] as? Date, there >= date { continue }
                try fm.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
                try data.write(to:target)
                try fm.setAttributes([.modificationDate:date],ofItemAtPath:target.path)
            }
        }
        @MainActor func rounds(_ n: Int) async throws { for _ in 0..<n { await a.refresh(); try carry(a,b); try carry(b,a); await b.refresh(); try carry(b,a); try carry(a,b) } }
        @MainActor func keepsOld(_ phone: Phone) throws -> Bool { let s = try phone.state()!; return s.salt == oldSalt || s.earlierSalts.contains(oldSalt) }
        @MainActor func named(_ phone: Phone,_ path: String) -> Data? { (try? Data(contentsOf:phone.sky!.appendingPathComponent(path))).flatMap { KeyNote.open($0,key:SymmetricKey(data:oldKey)) } }
        for (phone,site) in [(a,"Harbor"),(b,"Juniper")] { try await phone.open(); try await phone.add(site); try await phone.connect(oldState()); try carry(phone,phone === a ? b : a) }
        try await rounds(3)
        let (sa,sb) = (await a.sites(),await b.sites())
        try expect(sa == ["Harbor","Juniper"] && sb == sa,"the two devices did not come together: \(sa) \(sb)")
        // Both change the key, and neither note has left its device: each finds no note and writes its own.
        let note = "Keys/"+Cloud.folder.note(oldSalt).lastPathComponent, double = note+" 2"
        facts.set(a,note,sent:false); facts.set(b,note,sent:false)
        // Each finishes sending inside its own turn: every phone here has its own copy of iCloud.
        let ka = try await a.act { let k = try await a.vault.changeKey(); await a.vault.finishSending(); return k }
        let kb = try await b.act { let k = try await b.vault.changeKey(); await b.vault.finishSending(); return k }
        try await rounds(4)
        let (newA,newB) = (try a.state()!.salt,try b.state()!.salt)
        try expect(named(a,note) == newA && named(b,note) == newB,"each device did not write its own note")
        try expect(try keepsOld(a) && keepsOld(b),"a device forgot the old key while its own note had not left it")
        // iCloud has b's note and has not brought it to a yet: a's is not the newest, so it is not trusted.
        facts.set(a,note,sent:true,current:false); try await rounds(3)
        try expect(try keepsOld(a),"a note that is not iCloud's newest was trusted")
        // iCloud kept b's note in its place and made a double of a's, on both sides; a's iCloud list still names the double after a removed it.
        let (mineA,mineB) = (try Data(contentsOf:a.sky!.appendingPathComponent(note)),try Data(contentsOf:b.sky!.appendingPathComponent(note)))
        try mineB.write(to:a.sky!.appendingPathComponent(note)); try mineA.write(to:a.sky!.appendingPathComponent(double)); try mineA.write(to:b.sky!.appendingPathComponent(double))
        facts.set(a,note,sent:true,current:true); a.lister.list([double])
        try await rounds(3)
        try expect(try a.state()!.password == kb && named(a,note) == newB,"the device whose note became the double did not follow the one in its place")
        try expect(try keepsOld(a) && keepsOld(b),"a device forgot the old key while its note had a double")
        try expect(!FileManager.default.fileExists(atPath:a.sky!.appendingPathComponent(double).path) && FileManager.default.fileExists(atPath:b.sky!.appendingPathComponent(double).path),
                   "a double was kept where the note in its place is newest and sent, or removed where it had not left the device")
        // iCloud is done: one note on both sides, naming b's key.
        a.lister.list([]); facts.set(b,note,sent:true)
        try await rounds(5)
        for phone in [a,b] {
            let all = try contents(phone.sky!)
            let keys = all.keys.filter { $0.hasPrefix("Keys/") }
            try expect(keys == [note] && named(phone,note) == newB,"\(phone.name) sees \(keys.sorted())")
            let locked = all.filter { $0.key.hasSuffix(SyncFolder.suffix) }.compactMapValues(Backup.salt)
            try expect(!locked.isEmpty && locked.values.allSatisfy { $0 == newB },"\(phone.name): not all sealed with the key that won: \(locked.filter { $0.value != newB }.keys.sorted())")
            let (state,sites) = (try phone.state()!,await phone.sites())
            try expect(state.password == kb && state.earlier == nil && sites == ["Harbor","Juniper"],"\(phone.name): \(sites), \(state.earlier?.count ?? 0) old keys")
        }
        _ = ka
    }

    // Two devices, each with its own copy of iCloud, that both changed the key from the old one. Each wrote its own note and
    // sealed its files again; iCloud has not renamed either note yet. Shared by T-471 and T-472.
    @MainActor func splitPair() async throws -> (a: Phone,b: Phone,facts: NoteFacts,note: String,carry: (Phone,Phone) throws -> Void) {
        _ = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf)
        a.sky = try scratchFolder(); b.sky = try scratchFolder()
        let facts = NoteFacts()
        Cloud.noteFacts = { url in facts.of(url) }
        @MainActor func carry(_ from: Phone,_ to: Phone) throws {
            let fm = FileManager.default
            for (path,data) in try contents(from.sky!) where !path.hasPrefix("Keys/") {
                let (source,target) = (from.sky!.appendingPathComponent(path),to.sky!.appendingPathComponent(path))
                if (try? Data(contentsOf:target)) == data { continue }
                let date = (try fm.attributesOfItem(atPath:source.path))[.modificationDate] as! Date
                if let there = (try? fm.attributesOfItem(atPath:target.path))?[.modificationDate] as? Date, there >= date { continue }
                try fm.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
                try data.write(to:target)
                try fm.setAttributes([.modificationDate:date],ofItemAtPath:target.path)
            }
        }
        for (phone,site) in [(a,"Harbor"),(b,"Juniper")] { try await phone.open(); try await phone.add(site); try await phone.connect(oldState()); try carry(phone,phone === a ? b : a) }
        for _ in 0..<3 { await a.refresh(); try carry(a,b); await b.refresh(); try carry(b,a) }
        let note = "Keys/"+Cloud.folder.note(oldSalt).lastPathComponent
        _ = try await a.act { let k = try await a.vault.changeKey(); await a.vault.finishSending(); return k }
        _ = try await b.act { let k = try await b.vault.changeKey(); await b.vault.finishSending(); return k }
        return (a,b,facts,note,carry)
    }

    await test("T-471 a note that looks sent and single before iCloud's rename arrives does not let a device forget the old key while another device file is on another key") {
        defer { Cloud.noteFacts = nil }
        let (a,b,_,note,carry) = try await splitPair()
        let (newA,newB) = (try a.state()!.salt,try b.state()!.salt)
        // On a, its own note is in the place, iCloud calls it newest and sent, and no double shows yet. But b's file, carried
        // here, is sealed with b's key: the two keys have not become one.
        try carry(b,a)
        for _ in 0..<3 { await a.refresh() }
        let bFile = try contents(a.sky!).filter { $0.key == (try? b.own().lastPathComponent) }.values.first.flatMap(Backup.salt)
        try expect(bFile == newB,"b's file did not reach a, so this proves nothing")
        try expect(try a.state()!.earlierSalts.contains(oldSalt),"a forgot the old key while a device file is sealed with another key")
        // iCloud's rename arrives: b's note is in the place on a. a follows it, and in the end both are on b's key.
        try Data(contentsOf:b.sky!.appendingPathComponent(note)).write(to:a.sky!.appendingPathComponent(note))
        for _ in 0..<5 { await a.refresh(); try carry(a,b); await b.refresh(); try carry(b,a) }
        for phone in [a,b] {
            let state = try phone.state()!
            try expect(state.salt == newB && state.earlier == nil,"\(phone.name) is on \(state.salt == newA ? "a's" : "another") key with \(state.earlier?.count ?? 0) old keys")
        }
    }

    await test("T-472 a note whose state iCloud does not give is read and followed, but never lets a device forget the old key, and its doubles stay") {
        defer { Cloud.noteFacts = nil }
        let (a,b,facts,note,carry) = try await splitPair()
        let newB = try b.state()!.salt
        // iCloud kept b's note in the place, on both sides, and made a double of a's on a. iCloud says nothing of either state on a.
        let double = note+" 2"
        try Data(contentsOf:a.sky!.appendingPathComponent(note)).write(to:a.sky!.appendingPathComponent(double))
        try Data(contentsOf:b.sky!.appendingPathComponent(note)).write(to:a.sky!.appendingPathComponent(note))
        facts.set(a,note,sent:nil,current:nil)
        for _ in 0..<3 { await a.refresh(); try carry(a,b); await b.refresh(); try carry(b,a) }
        try expect(try a.state()!.salt == newB,"a did not follow the note in the place when iCloud said nothing of it")
        try expect(try a.state()!.earlierSalts.contains(oldSalt),"a forgot the old key on a note whose state iCloud does not give")
        try expect(FileManager.default.fileExists(atPath:a.sky!.appendingPathComponent(double).path),"a double was removed on a note whose state iCloud does not give")
        // The same with only the upload state missing.
        facts.set(a,note,sent:nil,current:true)
        for _ in 0..<3 { await a.refresh(); try carry(a,b); await b.refresh(); try carry(b,a) }
        try expect(try a.state()!.earlierSalts.contains(oldSalt) && FileManager.default.fileExists(atPath:a.sky!.appendingPathComponent(double).path),"a trusted a note whose upload state iCloud does not give")
    }

    await test("T-490 leaving Settings takes its page and Export or Import with it, and a setup link waits until Settings has gone") {
        _ = try fresh()
        let phone = try Phone("A",Shelf())
        try await phone.open(); try await phone.add("Harbor")
        let (model,_) = try await app(phone)
        model.sheet = .settings
        (model.settingsPage,model.settingsBackup) = (.trash,.export)
        model.sheet = .settings
        try expect(model.settingsPage == .trash && model.settingsBackup == .export,"Settings again dropped its page")
        model.data.page = .devices
        model.sheet = nil
        try expect(model.settingsPage == nil && model.settingsBackup == nil && model.data.page == nil,"a page of Settings outlives Settings")
        // A sheet cannot come while a full page goes away: Settings closes first, and the link comes after.
        model.sheet = .settings
        model.settingsPage = .recoveryKey
        let link = URL(string:"otpauth://totp/Demo:alex@example.com?secret=GEZDGNBVGY3TQOJQ&issuer=Demo")!
        model.openLink(link)
        try expect(model.sheet == nil && model.settingsPage == nil,"the link went over Settings: \(String(describing:model.sheet))")
        for _ in 0..<400 where model.sheet == nil { try await Task.sleep(for:.milliseconds(5)) }
        try expect(model.sheet == .add(link:link.absoluteString),"the link never came: \(String(describing:model.sheet))")
    }

    await test("T-491 a question over a page is gone after a lock, and Start Over from Settings shows the new key on a page over Settings") {
        _ = try fresh()
        let shelf = Shelf(), old = try Phone("Old",shelf), phone = try Phone("New",shelf)
        try await old.open(); try await old.add("Harbor"); try await old.connect(oldState())
        await old.refresh()
        try await phone.open(); try await phone.add("Maple")
        shelf.freeze("New",to:[])
        let (model,_) = try await app(phone)
        model.sheet = .settings
        model.settingsPage = .connect
        let made = try await phone.act { try await model.startOverInCloud() }
        try expect(model.sheet == .settings && model.settingsPage == .recoveryKey && model.newKey == made,
                   "the new key is not on the Recovery Key page over Settings: \(String(describing:model.sheet)) \(String(describing:model.settingsPage))")
        try expect(model.keyUnsaved,"the new key is not marked as not saved yet")
        var answered = false
        model.question = Question("Turn off iCloud on this iPhone?","Words.",stay:"Leave It On",.init(title:"Keep the iCloud Copy") { answered = true })
        model.lock()
        try expect(model.question == nil && !answered,"a question outlives a lock")
        try expect(model.newKey == nil,"the new key outlives a lock")
    }

    await test("T-460 a lock during Change Recovery Key drops the new key from the screen, and the next visit says it is not saved yet") {
        _ = try fresh()
        let phone = try Phone("A",Shelf()), cloud = LockingCloud(phone.cloud)
        try await phone.open(via:cloud); try await phone.add("Harbor"); try await phone.connect(oldState())
        let model = AppModel(Services(vault:OneVault(phone.vault),cloud:cloud))
        await model.start(); await model.unlock()
        for _ in 0..<400 where !model.isOpen || model.refreshing { try await Task.sleep(for:.milliseconds(5)) }
        cloud.lockOnce { model.lock() }
        _ = try? await phone.act { try await model.changeRecoveryKey() }
        try expect(model.newKey == nil && model.settingsPage == nil && model.sheet != .newKey,"a key of an ended visit is on the screen: \(String(describing:model.newKey))")
        try expect(phone.setting("passwordAdvice") as? Bool == true,"the changed key is not marked as not saved yet")
    }
    await test("T-464 a lock during Start Over in iCloud drops the new key from the screen, and the next visit says it is not saved yet") {
        _ = try fresh()
        let shelf = Shelf(), old = try Phone("Old",shelf), phone = try Phone("New",shelf)
        try await old.open(); try await old.add("Harbor"); try await old.connect(oldState())
        await old.refresh()
        let cloud = LockingCloud(phone.cloud)
        try await phone.open(via:cloud); try await phone.add("Maple")
        shelf.freeze("New",to:[])
        let model = AppModel(Services(vault:OneVault(phone.vault),cloud:cloud))
        await model.start(); await model.unlock()
        for _ in 0..<400 where !model.isOpen || model.refreshing { try await Task.sleep(for:.milliseconds(5)) }
        model.sheet = .settings
        cloud.lockOnce { model.lock() }
        _ = try? await phone.act { try await model.startOverInCloud() }
        try expect(model.newKey == nil && model.settingsPage != .recoveryKey && model.sheet != .newKey,
                   "a key of an ended visit is on the screen: \(String(describing:model.newKey)) \(String(describing:model.sheet)) \(String(describing:model.settingsPage))")
        try expect(phone.setting("passwordAdvice") as? Bool == true,"the new key is not marked as not saved yet")
    }
    await test("T-492 the Recovery Key page offers Later and Saved after a new key until Saved, which also ends the reminder") {
        _ = try fresh()
        let phone = try Phone("A",Shelf())
        try await phone.open(); try await phone.add("Harbor"); try await phone.connect(oldState())
        let (model,_) = try await app(phone)
        try expect(!model.keyUnsaved,"a key nobody made here is not saved")
        let made = try await phone.act { try await model.changeRecoveryKey() }
        try expect(model.keyUnsaved && model.newKey == made,"the changed key is not shown as not saved yet")
        await phone.act { model.recoveryKeyIsSaved() }
        try expect(!model.keyUnsaved && phone.setting("passwordAdvice") == nil,"Saved did not end the reminder")
        // The next opening still knows.
        let (again,_) = try await phone.act { try await app(phone) }
        try expect(!again.keyUnsaved,"the next opening says not saved yet")
        _ = try await phone.act { try await again.changeRecoveryKey() }
        let (later,_) = try await phone.act { try await app(phone) }
        try expect(later.keyUnsaved,"Later forgot that the key is not saved yet")
    }
    await test("T-499 Export takes any File Password the person types twice, refuses only two different or empty ones, and asks Face ID") {
        _ = try fresh()
        let phone = try Phone("A",Shelf())
        try await phone.open(); try await phone.add("Harbor"); try await phone.add("Juniper")
        let (model,vault) = try await app(phone)
        for (one,two,what) in [("abc","abd","two different ones"),("","","an empty one"),("   ","   ","only spaces")] {
            try await refuses("\(what) was taken") { _ = try await model.exportBackup(one,two) }
        }
        try expect(vault.asked.isEmpty,"Face ID was asked for a File Password that was refused: \(vault.asked)")
        vault.refuse = true
        try await refuses("exported without Face ID") { _ = try await model.exportBackup("abc","abc") }
        vault.refuse = false
        let file = try await model.exportBackup("abc","abc")
        try expect(vault.asked.last == "Export your accounts","Face ID was asked as \(vault.asked)")
        try expect(try Backup.open(file,password:"abc").map(\.site).sorted() == ["Harbor","Juniper"],"a short File Password does not open its file")
        // The words recommend 12 or more characters and say why, on every export page and in otp.
        let repo = ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? ""
        for path in ["iOS/App/Vault/ExportBackupView.swift","Sources/SettingsPages.swift","Sources/Forms.swift"] {
            let text = try String(contentsOfFile:repo+"/"+path,encoding:.utf8)
            try expect(text.contains("FileWords.advice") && text.contains("FileWords.keep"),"\(path) does not give the advice")
        }
        try expect(FileWords.advice.contains("12 or more characters") && FileWords.advice.contains("protects"),"the advice changed: \(FileWords.advice)")
    }
} }

// What iCloud says about a key note on one device: whether the copy here is its newest, and whether it has left the device.
private final class NoteFacts: @unchecked Sendable {
    private let lock = NSLock()
    private var facts: [String:(current: Bool?,sent: Bool?)] = [:]
    @MainActor func set(_ phone: Phone,_ path: String,sent: Bool?,current: Bool? = true) { let key = phone.sky!.appendingPathComponent(path).standardizedFileURL.path; lock.withLock { facts[key] = (current,sent) } }
    func of(_ url: URL) -> (current: Bool?,sent: Bool?) { lock.withLock { facts[url.standardizedFileURL.path] ?? (true,true) } }
}

// The real iCloud of a test phone that locks the app while a new Recovery Key is announced: in the middle of Change
// Recovery Key and of Start Over in iCloud, between their awaits.
private final class LockingCloud: CloudService, @unchecked Sendable {
    private let inner: PhoneCloud, lock = NSLock()
    private var during: (@MainActor () -> Void)?
    init(_ inner: PhoneCloud) { self.inner = inner }
    func lockOnce(_ act: @escaping @MainActor () -> Void) { lock.withLock { during = act } }
    func shareChanged(_ state: SyncState) async {
        if let act = lock.withLock({ () -> (@MainActor () -> Void)? in let a = during; during = nil; return a }) { await act() }
        await inner.shareChanged(state)
    }
    func status() async -> CloudStatus { await inner.status() }
    func search() -> AsyncStream<CloudFinding> { inner.search() }
    func join(password: String?) async throws -> SyncState { try await inner.join(password:password) }
    func startNew(noOtherDevice: Bool) async throws -> SyncState { try await inner.startNew(noOtherDevice:noOtherDevice) }
    func others(_ state: SyncState) async -> [SharedBody] { await inner.others(state) }
    func send(_ body: VaultBody) async { await inner.send(body) }
    func connected(_ state: SyncState) async { await inner.connected(state) }
    func disconnected() async { await inner.disconnected() }
    func held(_ state: SyncState) async -> String? { await inner.held(state) }
    func copyGone(_ state: SyncState) async -> Bool { await inner.copyGone(state) }
    func taking(after state: SyncState) async -> SyncState? { await inner.taking(after:state) }
    func settled(_ state: SyncState) async -> Bool { await inner.settled(state) }
    func leave(_ body: VaultBody) async { await inner.leave(body) }
    func eraseCheck(_ state: SyncState) async -> EraseCheck { await inner.eraseCheck(state) }
    func remove(_ device: CloudDevice) async throws { try await inner.remove(device) }
    func eraseAll() async -> Erased { await inner.eraseAll() }
    var lockWhenOver: (@MainActor () -> Void)?          // locks right after everything was set aside
    func startOver() async throws -> SyncState { let state = try await inner.startOver(); await lockWhenOver?(); return state }
    func undoStartOver() async -> String? { await inner.undoStartOver() }
}

// The real iCloud of a test phone, whose first answer to settled waits until the test lets it go.
private final class SlowSettle: CloudService, @unchecked Sendable {
    private let inner: PhoneCloud, lock = NSLock()
    private var held: CheckedContinuation<Void,Never>?, arrived = false, done = false
    init(_ inner: PhoneCloud) { self.inner = inner }
    func waiting() async throws { for _ in 0..<400 { if lock.withLock({ arrived }) { return }; try await Task.sleep(for:.milliseconds(5)) }; throw Failed(message:"settle never came") }
    func release() { lock.withLock { done = true; held?.resume(); held = nil } }
    func settled(_ state: SyncState) async -> Bool {
        if !lock.withLock({ done }) { await withCheckedContinuation { go in lock.withLock { arrived = true; if done { go.resume() } else { held = go } } } }
        return await inner.settled(state)
    }
    func status() async -> CloudStatus { await inner.status() }
    func search() -> AsyncStream<CloudFinding> { inner.search() }
    func join(password: String?) async throws -> SyncState { try await inner.join(password:password) }
    func startNew(noOtherDevice: Bool) async throws -> SyncState { try await inner.startNew(noOtherDevice:noOtherDevice) }
    func others(_ state: SyncState) async -> [SharedBody] { await inner.others(state) }
    func send(_ body: VaultBody) async { await inner.send(body) }
    func connected(_ state: SyncState) async { await inner.connected(state) }
    func disconnected() async { await inner.disconnected() }
    func held(_ state: SyncState) async -> String? { await inner.held(state) }
    func copyGone(_ state: SyncState) async -> Bool { await inner.copyGone(state) }
    func taking(after state: SyncState) async -> SyncState? { await inner.taking(after:state) }
    func shareChanged(_ state: SyncState) async { await inner.shareChanged(state) }
    func leave(_ body: VaultBody) async { await inner.leave(body) }
    func eraseCheck(_ state: SyncState) async -> EraseCheck { await inner.eraseCheck(state) }
    func remove(_ device: CloudDevice) async throws { try await inner.remove(device) }
    func eraseAll() async -> Erased { await inner.eraseAll() }
    func startOver() async throws -> SyncState { try await inner.startOver() }
}

// A clock that a test moves.
private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: Int
    init(_ time: Int) { self.time = time }
    func set(_ new: Int) { lock.withLock { time = new } }
    var now: @Sendable () -> Int { { self.lock.withLock { self.time } } }
}
