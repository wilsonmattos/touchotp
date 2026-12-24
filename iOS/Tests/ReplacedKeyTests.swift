import CryptoKit
import Foundation

// Which Recovery Key counts, how a device follows a changed one, and what it never writes over: T-577 to T-593, T-597, T-598.
// The real vault and iCloud code of several pretend devices on one scratch folder. Made-up accounts only.
// A line that starts with "note" says what happened, for the reader.
//
// K0 is oldPassword. A "typed" key is one that a person reads on one device and types on the other.

private let oldPassword = "OLDA2-OLDB3-OLDC4-OLDD5-OLDE6-OLDF7"
private let oldSalt = Data(SHA256.hash(data:Data("cloud-tools-tests".utf8)))
private let oldKey = try! Backup.derive(oldPassword,salt:oldSalt).withUnsafeBytes { Data($0) }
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
    private let hand = Hand()
    func forget(_ setting: String) { settings[setting] = nil }
    private(set) var vault: PhoneVault!
    private var settings: [String:Any] = [:]
    init(_ name: String,_ shelf: Shelf) throws {
        self.name = name
        folder = try scratchFolder().appendingPathComponent(name,isDirectory:true)
        keys = shelf.view(name)
        cloud = PhoneCloud(keys:keys,sight:lister.sight,clock:{ [hand] in hand.now },pace:0.005,limit:0.3)
    }
    // The app is open for so many seconds more: it asks for the status every five, and goes to iCloud when that has news.
    // Returns how often it went.
    @discardableResult func stays(_ seconds: Int) async -> Int {
        var visits = 0
        for _ in 0..<seconds/5 { hand.move(5); if await status().news { visits += 1; await refresh() } }
        return visits
    }
    // The Connect page is open for so many seconds, over the same iCloud.
    func looks(_ seconds: Int) async { for _ in 0..<seconds { hand.move(1); _ = await act { for await _ in cloud.search() { break } } } }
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
    // The vault as another version of the app left it. Open it again after this.
    func put(_ body: VaultBody) throws {
        let raw = try Data(contentsOf:file), envelope = try JSONDecoder().decode(DeviceFile.self,from:raw), key = key, file = file, old = try saved()
        _ = try DeviceVault.write(body,over:old,to:file,envelope:envelope,key:key,expecting:raw)
    }
}

private func fresh() throws -> URL {
    let folder = try scratchFolder()
    Cloud.scratch = folder
    Cloud.scratchIsMissing = false
    for k in flags { UserDefaults.standard.removeObject(forKey:k) }
    return folder
}
private func opens(_ url: URL,_ password: String) -> [String]? { (try? Data(contentsOf:url)).flatMap { opens($0,password) } }
private func opens(_ data: Data,_ password: String) -> [String]? {
    guard let salt = Backup.salt(of:data), let key = try? Backup.derive(password,salt:salt),
          let body = try? Backup.openShared(data,key:key) else { return nil }
    return body.accounts.map(\.site).sorted()
}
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

private final class Hand: @unchecked Sendable {
    private let lock = NSLock()
    private var ahead: TimeInterval = 0
    func move(_ seconds: TimeInterval) { lock.withLock { ahead += seconds } }
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime+lock.withLock { ahead } }
}

private func note(_ words: String) { print("       note  ",words) }
// Names for keys in the messages, never the keys: the tests make them up as they go.
@MainActor private final class Names {
    var all: [(String,String)] = [("K0",oldPassword)]
    func add(_ name: String,_ key: String) { all.append((name,key)) }
    func of(_ key: String?) -> String { key.map { key in all.first { $0.1 == key }?.0 ?? "a key without a name" } ?? "nothing" }
    func say(_ phone: Phone) async throws -> String {
        let status = await phone.status(), state = try phone.state()
        let before = (state?.earlier ?? []).map { of($0.password)+($0.changedHere == true ? " (changed here)" : "") }
        return "\(phone.name) has \(of(state?.password)), earlier \(before), asks \(status.asks ?? "nothing"), says \(status.problem ?? "nothing"), strangers \(status.strangers), accounts \(await phone.sites())"
    }
}
@MainActor private func start(_ phones: (Phone,String)...) async throws {
    for (phone,site) in phones { try await phone.open(); try await phone.add(site); try await phone.connect(oldState()) }
    for _ in 0..<2 { for (phone,_) in phones { await phone.refresh() } }
}
@MainActor private func change(_ phone: Phone) async throws -> String {
    let made = try await phone.act { try await phone.vault.changeKey() }
    await phone.act { await phone.vault.finishSending() }
    return made
}
@MainActor private func join(_ phone: Phone,_ typed: String? = nil) async -> SyncState? { try? await phone.act { try await phone.cloud.join(password:typed) } }
// What a typed key gives that was replaced and opens files.
@MainActor private func oldKey(_ phone: Phone,_ typed: String) async -> OldKey? {
    do { _ = try await phone.act { try await phone.cloud.join(password:typed) } } catch { return error as? OldKey }
    return nil
}
@MainActor private func refusal(_ phone: Phone,_ typed: String?) async -> String? {
    do { _ = try await phone.act { try await phone.cloud.join(password:typed) } } catch { return error.localizedDescription }
    return nil
}
@MainActor private func type(_ phone: Phone,_ key: String) async throws { try await phone.connect(try await phone.act { try await phone.cloud.join(password:key) }) }
// Turn On after everything was replaced or erased: a new Recovery Key, and iCloud Keychain gets it.
@MainActor private func turnOn(_ phone: Phone,_ key: String) async throws {
    let salt = Sync.newSalt(), state = SyncState(password:key,salt:salt,key:try Backup.derive(key,salt:salt).withUnsafeBytes { Data($0) })
    try await phone.connect(state)
    await phone.act { await phone.cloud.shareChanged(state) }
}

enum ReplacedKeyTests { @MainActor static func run() async {
    defer { for k in flags { UserDefaults.standard.removeObject(forKey:k) } }

    // MARK: T-577. K0 -> K1 -> K2, and K1 is nowhere.

    // A changes the key twice. Its new keys do not reach the others: iCloud Keychain is off on A, or late.
    @MainActor func twice(_ names: Names,_ shelf: Shelf,_ a: Phone,frozen: [String]) async throws -> String {
        for each in frozen { shelf.freeze(each,to:[oldSalt]) }
        names.add("K1",try await change(a)); names.add("K2",try await change(a))
        return names.all[2].1
    }
    for typed in [false,true] {
        await test("T-577 a new device does not connect with K0 after two changes while an old K0 file is at the top, \(typed ? "typed" : "from iCloud Keychain")") {
            _ = try fresh()
            let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf), new = try Phone("New",shelf)
            try await start((a,"Harbor"),(b,"Juniper"))
            try await b.act { try await b.vault.disconnect() }          // its last file stays, with K0
            let k2 = try await twice(names,shelf,a,frozen:["New","B"])
            note("the page says \(String(describing:await settledFinding(new)))")
            let k2Works = await join(new,k2)
            try expect(k2Works?.password == k2,"K2, typed, does not connect")
            let got = await join(new,typed ? oldPassword : nil)
            try expect(got == nil,"connected with \(names.of(got?.password))")
        }
    }
    await test("T-577 a device that turns iCloud on again after two changes and types nothing seals nothing with K0") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf)
        try await start((a,"Harbor"),(b,"Juniper"))
        try await b.act { try await b.vault.disconnect() }
        let k2 = try await twice(names,shelf,a,frozen:["B"])
        try await a.add("Alder")
        guard let state = await join(b) else { return }
        try await b.connect(state); try await b.add("Birch")
        for each in [a,b,a,b] { await each.refresh() }
        note(try await names.say(a)); note(try await names.say(b))
        let sealed = opens(try b.own(),oldPassword)
        note("B's file in iCloud opens with K0: \(sealed ?? []); its daily copies: \(Cloud.folder.copies(try b.state()!.device).compactMap { opens($0,oldPassword) })")
        try await type(b,k2)
        for each in [a,b,a,b] { await each.refresh() }
        note("after K2 is typed on B"); note(try await names.say(a)); note(try await names.say(b))
        note("still locked with K0 at the top: \(Cloud.folder.files().filter { Cloud.salt($0) == oldSalt }.count) file")
        try expect(sealed == nil,"B's new account is in iCloud, locked with K0: \(sealed ?? [])")
    }
    await test("T-577 a connected device that missed both changes is asked, and K2, typed, brings both together") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf)
        try await start((a,"Harbor"),(b,"Juniper"))
        let k2 = try await twice(names,shelf,a,frozen:["B"])
        try await a.add("Alder")
        await b.refresh(); try await b.add("Birch"); await a.refresh()
        note(try await names.say(a)); note(try await names.say(b))
        try expect(await b.status().asks == "changed","B is not asked")
        try await type(b,k2)
        for _ in 0..<3 { for each in [a,b] { await each.refresh() } }
        note(try await names.say(a)); note(try await names.say(b))
        let (one,two) = (await a.sites(),await b.sites()), status = await b.status()
        try expect(one == two && one.count == 4 && status.asks == nil && status.problem == nil,"not together")
    }
    await test("T-577 after two changes the old keys are forgotten once every file has K2") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf)
        try await start((a,"Harbor"),(b,"Juniper"))
        _ = try await twice(names,shelf,a,frozen:[])
        for _ in 0..<5 { for each in [b,a] { await each.refresh() } }
        note(try await names.say(a)); note(try await names.say(b))
        try expect(try b.state()!.password == a.state()!.password,"not on one key")
        try expect(Cloud.folder.files().allSatisfy { Cloud.salt($0) != oldSalt },"a file has K0, so this proves nothing")
        try expect(try a.state()!.earlier == nil,"A keeps K0 for good")
    }
    await test("T-577 iCloud Keychain brought K2 and not K1: a new device takes K2, never K0") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf), new = try Phone("New",shelf)
        try await start((a,"Harbor"),(b,"Juniper"))
        _ = try await twice(names,shelf,a,frozen:["B"])
        shelf.freeze("New",to:[oldSalt,try a.state()!.salt]); shelf.freeze("B",to:[oldSalt,try a.state()!.salt])
        await b.refresh(); note(try await names.say(b)); note("B's page says \(String(describing:await settledFinding(b)))")
        let got = await join(new)
        try expect(names.of(got?.password) == "K2","connected with \(names.of(got?.password))")
    }
    await test("T-577 the device with K2 is lost: the one that is asked for it finds a way on") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf)
        try await start((a,"Harbor"),(b,"Juniper"))
        _ = try await twice(names,shelf,a,frozen:["B"])
        await b.refresh(); note("A is lost. "+(try await names.say(b)))
        try await b.act { try await b.vault.disconnect() }
        note("B turned iCloud off. The page says \(String(describing:await settledFinding(b))): Start Over is offered only where it asks for the key")
        let state = await join(b)
        note("B connects with \(names.of(state?.password))")
        if let state { try await b.connect(state); await b.refresh(); note(try await names.say(b)) }
        try expect(state == nil,"B is back on K0 and asked for a key that nobody has")
    }
    // Nobody can tell this file from one that has K2, so K0 connects nothing. It still gives what it opens.
    await test("T-577 K0, typed, counts as probably replaced beside a file with a key that no note names, and what it opens is handed over") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf), new = try Phone("New",shelf)
        try await start((a,"Harbor"),(b,"Juniper"))
        _ = try await twice(names,shelf,a,frozen:["B","New"])
        // A is lost, and its file was removed. Another device had made a key of its own when it was set up.
        try FileManager.default.removeItem(at:a.own())
        let salt = Sync.newSalt(), key = try Backup.derive("ODDA2-ODDB3-ODDC4-ODDD5-ODDE6-ODDF7",salt:salt), odd = SyncState(password:"",salt:salt)
        try Backup.sealShared(VaultBody(accounts:[],sync:odd).shared!,key:key,salt:salt).write(to:Cloud.folder.file(odd.device))
        let own = await join(new), old = await oldKey(new,oldPassword)
        try expect(own == nil,"connected with \(names.of(own?.password)) from iCloud Keychain")
        try expect(old?.certain == false && old?.bodies.flatMap(\.accounts).map(\.site).sorted() == ["Harbor","Juniper"] && old?.others == 1,"K0 gives \(String(describing:old?.bodies.count)) files, certain \(String(describing:old?.certain))")
        // Without that file K0 connects: a note alone does not say that a key is gone.
        try FileManager.default.removeItem(at:Cloud.folder.file(odd.device))
        let got = await join(new,oldPassword)
        try expect(got?.password == oldPassword,"the good K0 is refused")
    }

    // MARK: T-578. A key that was set aside since, and the note of two changes at once.

    // A and B change K0 at the same moment. A's note is the one iCloud keeps, and B has not seen it yet. Then a Start Over.
    @MainActor func together(_ names: Names,_ shelf: Shelf,_ a: Phone,_ b: Phone) async throws {
        try await start((a,"Harbor"),(b,"Juniper"))
        shelf.freeze("A"); shelf.freeze("B")
        names.add("K1a",try await change(a)); names.add("K1b",try await change(b))
        try expect(KeyNote.open(try Data(contentsOf:Cloud.folder.note(oldSalt)),key:SymmetricKey(data:oldKey)) == (try a.state()!.salt),"the note does not name K1a, so this proves nothing")
        try expect(try b.state()!.earlier?.first?.changedHere == true,"B did not change it, so this proves nothing")
    }
    for (how,arrived) in [("a whole Start Over",true),("a Start Over that ended before Keys was moved, then Turn On, K1a in iCloud Keychain",true),("a Start Over that ended before Keys was moved, then Turn On, K1a not in iCloud Keychain",false)] {
        await test("T-578 the device that lost the draw connects with the new key and stays on it: \(how)") {
            let folder = try fresh()
            let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf), x = try Phone("X",shelf)
            try await together(names,shelf,a,b)
            let k3 = "NEWA2-NEWB3-NEWC4-NEWD5-NEWE6-NEWF7"; names.add("K3",k3)
            if how == "a whole Start Over" { try Cloud.setAsideAll() }
            else {
                let keys = try scratchFolder().appendingPathComponent("Keys")
                try FileManager.default.moveItem(at:Cloud.folder.keys,to:keys)
                try Cloud.setAsideAll()
                try FileManager.default.moveItem(at:keys,to:folder.appendingPathComponent("Keys"))
            }
            try await x.open(); try await x.add("Maple"); try await turnOn(x,k3)
            if arrived { shelf.thaw("B") } else { shelf.freeze("B",to:[oldSalt,try x.state()!.salt]) }
            await b.refresh(); note("first "+(try await names.say(b)))
            var after: [String] = []
            for n in 1...2 {
                try await type(b,k3)
                note("K3 typed, time \(n): "+(try await names.say(b)))
                for _ in 0..<3 { await b.refresh(); await x.refresh() }
                note("three visits later: "+(try await names.say(b)))
                after.append("\(names.of(try b.state()!.password)), asked \(await b.status().asks ?? "nothing")")
            }
            // The way out: Turn Off iCloud, then on again.
            try await b.act { try await b.vault.disconnect() }
            try await type(b,k3)
            for _ in 0..<3 { await b.refresh(); await x.refresh() }
            note("off and on again: "+(try await names.say(b))); note(try await names.say(x))
            try expect(after[0] == "K3, asked nothing","after K3 was typed once B is on \(after[0])")
        }
    }

    // MARK: T-579. A person's choice of a key, on a device that had changed the key itself.

    for keychain in ["nothing","K1a","K1a and K2a"] {
        await test("T-579 the device that lost the draw is given the newest key by a person and stays on it, with \(keychain) from iCloud Keychain") {
            _ = try fresh()
            let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf)
            try await together(names,shelf,a,b)
            let k1a = try a.state()!.salt, own = try b.state()!.salt
            let k2 = try await change(a); names.add("K2a",k2)
            await b.refresh(); note("first "+(try await names.say(b)))
            try await type(b,k2)
            note("K2a typed: "+(try await names.say(b)))
            shelf.freeze("B",to:keychain == "nothing" ? [oldSalt,own] : keychain == "K1a" ? [oldSalt,own,k1a] : [oldSalt,own,k1a,try a.state()!.salt])
            var used: Set<String> = []
            for n in 1...4 {
                await b.refresh(); used.insert(names.of(try b.state()!.password)); await a.refresh()
                note("visit \(n): "+(try await names.say(b)))
            }
            note("after it was typed B had \(used.sorted()); its file opens with K1a: \(opens(try b.own(),names.all[1].1) != nil)")
            note(try await names.say(a))
            let status = await b.status(), on = try b.state()!.password
            try await type(b,k2)
            for _ in 0..<3 { await b.refresh() }
            note("K2a typed once more: "+(try await names.say(b)))
            try await b.act { try await b.vault.disconnect() }
            try await type(b,k2)
            for _ in 0..<3 { await b.refresh() }
            note("off and on again: "+(try await names.say(b)))
            try expect(on == k2 && used == ["K2a"] && status.asks == nil && status.problem == nil,"B had \(used.sorted()), is on \(names.of(on)) and asked \(status.asks ?? "nothing")")
        }
    }

    // MARK: T-580. A device whose own file was removed, and a key at the top that it never had.

    for (how,arrives) in [("the iCloud copy was deleted and begun again",false),("the iCloud copy was deleted and begun again",true),("the Recovery Key was changed",false),("the Recovery Key was changed",true)] {
        await test("T-580 a device that was removed on another one, before \(how) there, is told about the new key, which iCloud Keychain \(arrives ? "brought" : "did not bring")") {
            _ = try fresh()
            let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf)
            try await start((a,"Harbor"),(b,"Juniper"))
            let devices = await a.act { await a.vault.devices() }
            try await a.act { try await a.vault.removeDevice(devices.first { !$0.isThis }!) }
            shelf.freeze("B")
            let new: String
            if how == "the Recovery Key was changed" { new = try await change(a) }
            else {
                let erased = try await a.act { try await a.vault.eraseCloud() }
                try expect(erased.finished,"not erased, so this proves nothing: \(erased.words)")
                new = "NEWA2-NEWB3-NEWC4-NEWD5-NEWE6-NEWF7"
                try await turnOn(a,new)
            }
            names.add("the new key",new)
            if arrives { shelf.thaw("B") }
            for _ in 0..<3 { await b.refresh() }
            let status = await b.status()
            note(try await names.say(b))
            try await b.add("Birch"); await a.refresh()
            note("after a change on B: "+(try await names.say(a)))
            // The way out today: Turn Off iCloud, then on again.
            let off = try? await b.act { try await b.vault.disconnect(); return true }
            note("Turn Off works: \(off == true). The page then says \(String(describing:await settledFinding(b)))")
            let back = await join(b,arrives ? nil : new)
            if let back { try await b.connect(back) }
            for each in [a,b,a] { await each.refresh() }
            note("on again: "+(try await names.say(b)))
            let (one,two) = (await a.sites(),await b.sites())
            note("together: \(one == two), \(one)")
            try expect(status.problem != CloudText.gathering,"B waits for files that never come: \(status.problem ?? "")")
        }
    }

    // A changed the key, and the app ended after the note and before A's file was sealed again. Then somebody started over, and
    // the app ended there too: A's file is set aside with the key from before, and A's own key is in no file.
    for way in ["another device has a new copy","no other device has a new key"] {
        await test("T-580 a device whose file was set aside while its own key change was half done is told that iCloud was started over, and goes on when \(way)") {
            _ = try fresh()
            let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf), x = try Phone("X",shelf)
            try await start((a,"Harbor"),(b,"Juniper"))
            try await b.act { try await b.vault.disconnect() }
            await a.refresh()
            let own = try a.own(), before = try Data(contentsOf:own), slow = SlowCloud(a.cloud,.settled)
            try await a.open(via:slow)
            let k1 = try await a.act { try await a.vault.changeKey() }; names.add("K1",k1)
            try await slow.waiting()
            try before.write(to:own)
            slow.release(); await a.act { await a.vault.finishSending() }
            try await a.open()
            try expect(try a.state()!.password == k1 && a.state()!.earlierSalts == [oldSalt] && Cloud.salt(own) == oldSalt,"the change is not half done, so this proves nothing")
            try Cloud.setAsideAll()
            await a.refresh(); await a.stays(130)
            let status = await a.status()
            note(try await names.say(a))
            try expect(status.problem == CloudText.startedOver && status.asks == "over","A says \(status.problem ?? "nothing")")
            try expect(Cloud.folder.files().isEmpty,"A wrote a file before the person decided")
            if way == "another device has a new copy" {
                let k3 = "NEWA2-NEWB3-NEWC4-NEWD5-NEWE6-NEWF7"; names.add("K3",k3)
                try await x.open(); try await x.add("Maple"); try await turnOn(x,k3)
                await a.refresh(); let beside = await a.status().asks
                try expect(beside == "over","beside the new copy A is asked \(beside ?? "nothing")")
                try await type(a,k3)
                for each in [a,x,a,x] { await each.refresh() }
                let (one,two) = (await a.sites(),await x.sites())
                try expect(one == ["Harbor","Juniper","Maple"] && two == one,"not together: \(one) \(two)")
            } else {
                // What the message says: iCloud off here, and on again.
                try expect(CloudText.startedOver.contains("If no other device has one, turn iCloud off on this device and on again."),"it does not say the way out")
                try await a.act { try await a.vault.disconnect() }
                try await type(a,k1); await a.refresh()
                let after = await a.status()
                try expect(after.problem == nil && opens(try a.own(),k1) == ["Harbor","Juniper"],"A says \(after.problem ?? "nothing")")
            }
        }
    }
    await test("T-580 a device that joined the new copy after a Start Over and was removed later is not told again that iCloud was started over, though its old file stays in that folder") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), x = try Phone("X",shelf)
        try await start((a,"Harbor"))
        let k3 = "NEWA2-NEWB3-NEWC4-NEWD5-NEWE6-NEWF7"; names.add("K3",k3)
        try Cloud.setAsideAll(); try await x.open(); try await x.add("Maple"); try await turnOn(x,k3)
        await a.refresh(); try await type(a,k3); for each in [a,x,a] { await each.refresh() }
        let own = try a.own()
        // Beside a file of the new copy it writes its file again at once.
        try FileManager.default.removeItem(at:own); await a.refresh()
        let beside = await a.status()
        try expect(beside.problem == nil && opens(own,k3) != nil,"beside the other device A says \(beside.problem ?? "nothing")")
        // With no file at the top it waits a while, in case the copy is just being deleted, and then goes on by itself.
        for each in Cloud.folder.files() { try FileManager.default.removeItem(at:each) }
        await a.refresh()
        let first = await a.status()
        try expect(first.problem == CloudText.gathering && !FileManager.default.fileExists(atPath:own.path),"alone A says \(first.problem ?? "nothing") at once")
        await a.stays(130)
        let late = await a.status()
        try expect(late.problem == nil && late.asks == nil && opens(own,k3) == ["Harbor","Maple"],"after two minutes A says \(late.problem ?? "nothing")")
    }

    // MARK: T-581. A key that works must not be refused.

    await test("T-581 a connected device takes K2, typed, while a third device's K1 file is still at the top") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf), c = try Phone("C",shelf)
        try await start((a,"Harbor"),(b,"Juniper"),(c,"Cedar"))
        shelf.freeze("B",to:[oldSalt])
        let k1 = try await change(a); names.add("K1",k1)
        for _ in 0..<2 { await c.refresh() }                // C follows, and is off from now on
        try expect(try c.state()!.password == k1 && opens(try c.own(),k1) != nil,"C has no K1 file, so this proves nothing")
        let k2 = try await change(a); names.add("K2",k2)
        await b.refresh(); note(try await names.say(b))
        let old = await join(b,k1)
        note("K1, typed on B, connects with \(names.of(old?.password))")
        do { try await type(b,k2) } catch { throw Failed(message:"K2, typed, is refused: \(error.localizedDescription)") }
        for each in [a,b,a,b] { await each.refresh() }
        note(try await names.say(b)); note(try await names.say(a))
        let (one,two) = (await a.sites(),await b.sites())
        try expect(try b.state()!.password == k2 && one == two && one.count == 3,"not together")
    }
    await test("T-581 every device with the newer key is lost: K0, typed, connects nothing and hands over what its files hold") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf), new = try Phone("New",shelf)
        try await start((a,"Harbor"),(b,"Juniper"))
        for each in ["B","New"] { shelf.freeze(each,to:[oldSalt]) }
        names.add("K1",try await change(a))
        let own = await join(new), old = await oldKey(new,oldPassword), changed = (try FileManager.default.attributesOfItem(atPath:a.own().path))[.modificationDate] as? Date
        try expect(own == nil,"connected with \(names.of(own?.password))")
        guard let old else { throw Failed(message:"K0 opens a file and is refused: \(await refusal(new,oldPassword) ?? "it connects")") }
        try expect(old.certain && !old.connects && old.bodies.flatMap(\.accounts).map(\.site).sorted() == ["Harbor","Juniper"],"certain \(old.certain), connects \(old.connects), \(old.bodies.count) files")
        try expect(old.others == 1 && old.newest == changed && old.unread == Unread(),"\(old.others) other files, the newest of \(String(describing:old.newest)), \(old.unread)")
        // A connected device is not given this: it types the newer one.
        await b.refresh()
        let said = await refusal(b,oldPassword); try expect(said == nil || said == CloudText.replaced,"B: \(said ?? "")")
        // iCloud Keychain brought K1 after all: Connect works. A damaged file and one that never came are counted.
        shelf.thaw("New")
        var damaged = try Data(contentsOf:b.own()); damaged[damaged.count-1] ^= 1
        try damaged.write(to:Cloud.folder.url.appendingPathComponent("TouchOTP-0A0A0A0A.touchotp"))
        new.lister.list(["TouchOTP-1A2B3C4D.touchotp"])
        let early = await refusal(new,oldPassword)
        try expect(early == CloudWords.downloading,"not waited for the file on its way: \(early ?? "connected")")
        await new.looks(125)
        let late = await oldKey(new,oldPassword)
        try expect(late?.connects == true && late?.unread == Unread(away:1,broken:1),"connects \(String(describing:late?.connects)), \(String(describing:late?.unread))")
    }

    // MARK: T-582. A note that iCloud names and has not brought.

    await test("T-582 a replaced key, typed, does not connect while its note is still on its way") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf), new = try Phone("New",shelf)
        try await start((a,"Harbor"),(b,"Juniper"))
        shelf.freeze("New",to:[]); shelf.freeze("B",to:[oldSalt])
        names.add("K1",try await change(a))
        let there = await join(new,oldPassword)
        try expect(there == nil,"K0 connects with the note here, so this proves nothing")
        try FileManager.default.moveItem(at:Cloud.folder.note(oldSalt),to:try scratchFolder().appendingPathComponent("note"))
        new.lister.list(["Keys/"+Cloud.folder.note(oldSalt).lastPathComponent])
        note("the page says \(String(describing:await settledFinding(new)))")
        let got = await join(new,oldPassword), said = await refusal(new,oldPassword)
        try expect(got == nil && said == CloudWords.downloading,"connected with \(names.of(got?.password)), says \(said ?? "nothing")")
        // It never comes, so nobody can say that K0 is still good: it connects nothing, and gives what it opens.
        await new.looks(125)
        let old = await oldKey(new,oldPassword)
        try expect(old?.certain == false && old?.bodies.isEmpty == false,"after two minutes: \(await refusal(new,oldPassword) ?? "connected")")
    }

    // MARK: T-583. A change of the key that never reached iCloud.

    await test("T-583 the Recovery Key is not changed while this device's own file is not here, so no change can be forgotten") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf)
        try await start((a,"Harbor"),(b,"Juniper"))
        let own = try a.own(), away = try scratchFolder().appendingPathComponent("own")
        try FileManager.default.moveItem(at:own,to:away)
        a.lister.list([own.lastPathComponent])
        var said = ""
        do { names.add("K1",try await change(a)) } catch { said = error.localizedDescription }
        note(try await names.say(a))
        try expect(said == CloudText.changeWaits,"the key was changed, and no note tells of it: \(FileManager.default.fileExists(atPath:Cloud.folder.note(oldSalt).path) ? "a note" : "no note")")
        try expect(try a.state()!.password == oldPassword && shelf.keys.count == 1,"a refusal changed something")
        // The same while iCloud Drive is off.
        try FileManager.default.moveItem(at:away,to:own)
        a.lister.list([])
        Cloud.scratchIsMissing = true
        try await refuses("the key was changed without iCloud") { _ = try await change(a) }
        Cloud.scratchIsMissing = false
        let k1 = try await change(a); names.add("K1",k1)
        try expect(try a.state()!.password == k1 && opens(own,k1) != nil && FileManager.default.fileExists(atPath:Cloud.folder.note(oldSalt).path),"not changed once the file is here")
        try await a.act { try await a.vault.disconnect() }
        let got = await join(a)
        try expect(got?.password == k1,"iCloud off and on: one touch connects with \(names.of(got?.password))")
    }

    // MARK: T-584. A vault that came back from a copy older than a change of the key.

    await test("T-584 a device whose own file has a key that its vault never had never writes over it, asks for that key, and gets what only that file held") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf)
        try await start((a,"Harbor"),(b,"Juniper"))
        let copy = try scratchFolder().appendingPathComponent("copy")
        try FileManager.default.copyItem(at:a.folder,to:copy)
        shelf.freeze("B"); let k1 = try await change(a); names.add("K1",k1)
        try await a.add("Fresh")
        try FileManager.default.removeItem(at:a.folder); try FileManager.default.copyItem(at:copy,to:a.folder)
        shelf.freeze("A",to:[oldSalt])
        try await a.open()
        let own = try a.own(), before = try Data(contentsOf:own)
        try expect(opens(own,k1)?.contains("Fresh") == true && (try a.state()!.password) == oldPassword,"not restored, so this proves nothing")
        func same(_ what: String) throws { try expect((try? Data(contentsOf:own)) == before,"\(what) wrote over the only file that has Fresh") }
        await a.refresh(); try same("a visit")
        let asked = await a.status()
        try expect(asked.asks == "changed" && asked.problem == CloudText.changed,"A is not asked for the key: \(asked)")
        try await a.add("Birch"); try same("a change")
        try await refuses("the key was changed over a file that A cannot open") { _ = try await change(a) }
        try same("Change Recovery Key")
        let check = await a.act { await a.vault.eraseCheck() }
        try expect(!check.mayErase,"Delete the iCloud Copy is offered")
        try await type(a,k1)
        await a.refresh()
        try expect(await a.sites() == ["Birch","Fresh","Harbor","Juniper"],"A has \(await a.sites())")
        // Turn Off leaves the file alone too.
        let c = try Phone("C",shelf)
        try await c.open(); try await c.add("Cedar"); try await c.connect(oldState())
        try stranger(try c.state()!.device,"C's newer key",["Only here"])
        let theirs = try Data(contentsOf:c.own()), file = try c.own()
        try await c.act { try await c.vault.disconnect() }
        try expect(try Data(contentsOf:file) == theirs,"Turn Off wrote over it")
    }

    // A came back from an older copy, and so did its own file on this device: both know nothing of Fresh. iCloud has the newer file.
    @MainActor func cameBack(_ a: Phone,_ b: Phone) async throws -> (own: URL,old: Data,newer: Data) {
        try await start((a,"Harbor"),(b,"Juniper"))
        let own = try a.own(), old = try Data(contentsOf:own), copy = try scratchFolder().appendingPathComponent("copy")
        try FileManager.default.copyItem(at:a.folder,to:copy)
        try await a.add("Fresh")
        let newer = try Data(contentsOf:own)
        try FileManager.default.removeItem(at:a.folder); try FileManager.default.copyItem(at:copy,to:a.folder)
        try old.write(to:own)
        let path = own.standardizedFileURL.path
        Cloud.noteFacts = { url in url.standardizedFileURL.path == path ? (false,true) : (true,true) }
        try await a.open(); await a.refresh()
        try expect(await a.sites() == ["Harbor","Juniper"] && opens(newer,oldPassword)?.contains("Fresh") == true,"not an older copy, so this proves nothing")
        return (own,old,newer)
    }
    await test("T-584 while iCloud has a newer copy of this device's own file nothing is written over the one here: a change is kept on the device, and is sent by itself once the newer one came and both are together") {
        defer { Cloud.noteFacts = nil }
        _ = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf), (own,old,newer) = try await cameBack(a,b)
        try await a.add("Birch")
        let waits = await a.status()
        try expect(try Data(contentsOf:own) == old,"a save wrote over it")
        try expect(waits.problem == Cloud.waiting && (try a.saved().accounts.contains { $0.site == "Birch" }),"says \(waits.problem ?? "nothing"), or the change is not kept")
        try await refuses("the key was changed, and no note tells of it") { _ = try await change(a) }
        let idle = await a.stays(30)
        try expect(try Data(contentsOf:own) == old && a.state()!.password == oldPassword && idle == 0,"written over later, or \(idle) visits for nothing")
        Cloud.noteFacts = nil; try newer.write(to:own)
        let visits = await a.stays(10), done = await a.status(), all = ["Birch","Fresh","Harbor","Juniper"]
        try expect(visits > 0 && done.problem == nil,"\(visits) visits, and it says \(done.problem ?? "nothing")")
        try expect(await a.sites() == all && opens(own,oldPassword) == all,"A has \(await a.sites()), and its file \(opens(own,oldPassword) ?? [])")
        await b.refresh(); try expect(await b.sites() == all,"B has \(await b.sites())")
    }
    await test("T-584 while this device's own file is here and cannot be read nothing is written over it, it is not erased, and a change is sent by itself once it can") {
        defer { Cloud.noteFacts = nil }
        _ = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf), (own,_,newer) = try await cameBack(a,b), files = FileManager.default
        Cloud.noteFacts = nil; try newer.write(to:own)
        try files.setAttributes([.posixPermissions:0],ofItemAtPath:own.path)
        try await a.add("Birch")
        let waits = await a.status(), idle = await a.stays(30), check = await a.act { await a.vault.eraseCheck() }
        try files.setAttributes([.posixPermissions:0o600],ofItemAtPath:own.path)
        try expect(try Data(contentsOf:own) == newer,"a save wrote over it")
        try expect(waits.problem == Cloud.waiting && !check.mayErase && idle == 0,"says \(waits.problem ?? "nothing"), may erase: \(check.mayErase), \(idle) visits for nothing")
        let visits = await a.stays(10), done = await a.status(), all = ["Birch","Fresh","Harbor","Juniper"]
        try expect(visits > 0 && done.problem == nil,"\(visits) visits, and it says \(done.problem ?? "nothing")")
        try expect(await a.sites() == all && opens(own,oldPassword) == all,"A has \(await a.sites()), and its file \(opens(own,oldPassword) ?? [])")
        // An empty one has nothing to lose.
        try Data().write(to:own); try await a.add("Elm")
        try expect(opens(own,oldPassword) == (all+["Elm"]).sorted(),"an empty file stops everything")
    }
    await test("T-584 Turn Off writes nothing over this device's own file while iCloud has a newer copy of it") {
        defer { Cloud.noteFacts = nil }
        _ = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf), (own,old,_) = try await cameBack(a,b)
        try await a.act { try await a.vault.disconnect() }
        try expect(try Data(contentsOf:own) == old,"the last word went over it")
        try expect(try a.state() == nil && a.setting("cloudOn") == nil || a.setting("cloudOn") as? Bool == false,"iCloud is not off here")
    }
    await test("T-584 however long iCloud does not bring the newer copy of this device's own file, nothing is written over the one here; after two minutes the words name the way out, and hours later the change is sent by itself once it came") {
        defer { Cloud.noteFacts = nil }
        _ = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf), (own,old,newer) = try await cameBack(a,b)
        try await a.add("Birch"); await a.stays(60)
        try await a.open(); await a.refresh()
        let first = await a.status()
        try expect(first.problem == Cloud.waiting,"after a minute and a lock it says \(first.problem ?? "nothing")")
        let visits = await a.stays(3*3600), later = await a.status()
        try expect(try Data(contentsOf:own) == old,"after three hours it was written over")
        try expect(later.problem == Cloud.ownNever && later.problem?.contains("turn iCloud off on this device and on again") == true,"it says \(later.problem ?? "nothing")")
        try expect(visits == 1,"\(visits) visits in three hours, one is for the words")
        try await a.add("Cedar"); try expect(try Data(contentsOf:own) == old,"another change wrote over it")
        Cloud.noteFacts = nil; try newer.write(to:own)
        let after = await a.stays(10), done = await a.status(), all = ["Birch","Cedar","Fresh","Harbor","Juniper"]
        try expect(after > 0 && done.problem == nil && opens(own,oldPassword) == all,"\(after) visits, says \(done.problem ?? "nothing"), sent \(opens(own,oldPassword) ?? [])")
    }
    await test("T-584 the way out while the newer copy never comes: iCloud off and on makes a new file, leaves the old one alone and takes in the newer copy whenever it comes, also after a change of the key; the old file is listed, and can be removed") {
        defer { Cloud.noteFacts = nil }
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf), (own,old,newer) = try await cameBack(a,b)
        try await a.add("Birch"); await a.stays(130)
        try await a.act { try await a.vault.disconnect() }
        guard let state = await join(a) else { throw Failed(message:"one touch does not connect") }
        try await a.connect(state); await a.refresh()
        let new = try a.own(), status = await a.status()
        try expect(new != own && opens(new,oldPassword) == ["Birch","Harbor","Juniper"] && status.problem == nil,"its new file has \(opens(new,oldPassword) ?? []), and it says \(status.problem ?? "nothing")")
        try expect(try Data(contentsOf:own) == old,"the old file was written over")
        let k1 = try await change(a); names.add("K1",k1)
        for each in [b,a,b,a] { await each.refresh() }
        let listed = await a.act { await a.vault.devices() }.map(\.file), waits = await a.status()
        try expect(listed.contains(own.lastPathComponent) && waits.problem == nil,"the old file is not listed, or it says \(waits.problem ?? "nothing")")
        try expect(try a.state()!.earlierSalts == [oldSalt] && (try Data(contentsOf:own)) == old,"the change is settled over a file that nobody has read")
        Cloud.noteFacts = nil; try newer.write(to:own)
        await a.stays(10); await b.refresh()
        let (one,two) = (await a.sites(),await b.sites())
        try expect(one == ["Birch","Fresh","Harbor","Juniper"] && two == one,"A has \(one), B has \(two)")
        try await a.act { try await a.vault.removeDevice(CloudDevice(file:own.lastPathComponent,changed:nil)) }
        for each in [a,b,a] { await each.refresh() }
        try expect(try a.state()!.earlier == nil,"the change is not settled once the old file is gone")
        try expect(await a.sites() == one,"an account went with the old file")
    }

    // MARK: T-585, T-586. A change that lost.

    // B changed K0 to K1b and that to K2b. Both lost: other devices had changed K0 to K1a, and K1b to K2c.
    @MainActor func lostTwice(_ names: Names,_ shelf: Shelf,_ b: Phone) async throws -> (a: UUID,c: UUID) {
        try await start((b,"Juniper"))
        let (a,c) = (UUID(),UUID())
        for each in ["K1a","K2c"] { names.add(each,words(each)); _ = shelf.view("A").shareChanged(made(each)) }
        try stranger(a,"K1a",["Harbor"]); try tell(oldSalt,oldKey,"K1a"); names.add("K1b",try await change(b))
        let mid = try b.state()!
        try stranger(c,"K2c",["Cedar"]); try tell(mid.salt,mid.key!,"K2c"); names.add("K2b",try await change(b))
        return (a,c)
    }
    await test("T-585 a change that a person makes after two lost ones stays: the device takes the key that won over the first, once, and none for a change from before it") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), b = try Phone("B",shelf)
        _ = try await lostTwice(names,shelf,b)
        await b.refresh()
        try expect(names.of(try b.state()!.password) == "K1a","B went to \(names.of(try b.state()!.password))")
        let k3 = try await change(b); names.add("K3b",k3)
        for _ in 0..<3 { await b.refresh() }
        note(try await names.say(b))
        try expect(try b.state()!.password == k3,"the change was undone: B is on \(names.of(try b.state()!.password))")
        try expect(await b.status().asks != "changed","B is asked for a key")
    }
    await test("T-585 a vault of an earlier version, with the mark of a change from before the key it has, keeps a later change") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), b = try Phone("B",shelf)
        try await start((b,"Juniper"))
        try tell(oldSalt,oldKey,"K1a"); try stranger(UUID(),"K1a",["Harbor"])
        // As 2.7.7 left it: K0 changed to K1b here, then K5 typed, and the mark stayed.
        for each in ["K1a","K1b","K5"] { names.add(each,words(each)); _ = shelf.view("A").shareChanged(made(each)) }
        try stranger(UUID(),"K5",["Cedar"])
        var state = try b.state()!
        let (mid,five) = (made("K1b"),made("K5"))
        state.earlier = [EarlierKey(password:oldPassword,salt:oldSalt,key:oldKey,changedHere:true),EarlierKey(password:mid.password,salt:mid.salt,key:mid.key!)]
        (state.password,state.salt,state.key) = (five.password,five.salt,five.key)
        var body = try b.saved(); body.sync = state
        try b.put(body); try await b.open()
        let k6 = try await change(b); names.add("K6",k6)
        for _ in 0..<3 { await b.refresh() }
        note(try await names.say(b))
        try expect(try b.state()!.password == k6,"B is on \(names.of(try b.state()!.password))")
    }
    await test("T-585 a key that is changed while a visit reads iCloud: every note is of an earlier key, none names its own, none is written over, and the other device follows") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf)
        try await start((a,"Harbor"),(b,"Juniper"))
        let slow = SlowCloud(a.cloud,.others)
        try await a.open(via:slow)
        let visit = Task { await a.refresh() }
        try await slow.waiting()
        let k1 = try await a.vault.changeKey(); names.add("K1",k1)
        slow.release(); await visit.value; await a.refresh()
        let first = try Data(contentsOf:Cloud.folder.note(oldSalt)), one = try a.state()!
        try expect(KeyNote.open(first,key:SymmetricKey(data:oldKey)) == one.salt && one.password == k1,"the note does not name the new key")
        let k2 = try await change(a); names.add("K2",k2)
        for each in [a,b,a,b] { await each.refresh() }
        try expect(try Data(contentsOf:Cloud.folder.note(oldSalt)) == first,"a note was written over")
        try expect(KeyNote.open(try Data(contentsOf:Cloud.folder.note(one.salt)),key:SymmetricKey(data:one.key!)) == (try a.state()!.salt),"the second note does not name the last key")
        let notes = try FileManager.default.contentsOfDirectory(atPath:Cloud.folder.keys.path).count
        try expect(notes == 2 && (try b.state()!.password) == k2,"\(notes) notes, and B is on \(names.of(try b.state()!.password))")
    }
    await test("T-586 a key that won is no reason to leave this device's key while no file here has it, nor while another device here goes on with this one's") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), lone = try Phone("Lone",shelf)
        names.add("K1a",words("K1a")); _ = shelf.view("A").shareChanged(made("K1a"))
        try await start((lone,"Juniper")); try tell(oldSalt,oldKey,"K1a")
        let own = try await change(lone); names.add("its own",own)
        for _ in 0..<2 { await lone.refresh() }
        let alone = await lone.status()
        try expect(try lone.state()!.password == own && alone.asks == nil,"nobody has K1a, and it is on \(names.of(try lone.state()!.password)), asked \(alone.asks ?? "nothing")")
        // The same beside a device that has K1a, and one that followed this one.
        _ = try fresh()
        let b = try Phone("B",shelf), follower = UUID(), winner = UUID()
        try await start((b,"Juniper")); try tell(oldSalt,oldKey,"K1a"); try stranger(winner,"K1a",["Harbor"])
        let k1b = try await change(b); names.add("K1b",k1b)
        try stranger(follower,try b.state()!,["Maple"])
        for _ in 0..<2 { await b.refresh() }
        let two = await b.status()
        note(try await names.say(b))
        try expect(try b.state()!.password == k1b,"B left the device that followed it, for \(names.of(try b.state()!.password))")
        try expect(two.strangers == 1 && [CloudText.otherKey,CloudWords.split].contains(two.problem),"nobody hears that there are two keys: \(two)")
        // That device turned iCloud off, so nobody else has K1b.
        try stranger(follower,try b.state()!,["Maple"],off:true)
        await b.refresh()
        try expect(names.of(try b.state()!.password) == "K1a","B stays on \(names.of(try b.state()!.password)), which nobody else has")
        try expect(await b.status().asks == "both","B does not say that its change was replaced")
        try expect(await b.sites() == ["Harbor","Juniper","Maple"],"B has \(await b.sites())")
    }

    // MARK: T-587 to T-589. Earlier keys only read, and when a change is settled.

    await test("T-587 a late file with a key that is over adds what is missing here, and deletes, changes and removes nothing") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf)
        try await start((a,"Harbor"))
        for each in ["Juniper","Trashed","Erased"] { try await a.add(each) }
        let all = await a.vault.accounts()
        func of(_ site: String) -> Account { all.first { $0.site == site }! }
        try await a.remove("Trashed"); try await a.remove("Erased")
        try await a.act { _ = try await a.vault.erase([of("Erased").id]); await a.vault.finishSending() }
        names.add("K1",try await change(a)); await a.refresh()
        let state = try a.state()!
        try expect(state.earlier == nil && state.knows(oldSalt) && !state.counts(oldSalt),"K0 is \(state.knows(oldSalt) ? "still in full use" : "forgotten")")
        // A device that was lost since before the change: its file comes only now. It edited, deleted and kept things.
        let late = Mark(count:900,device:UUID())
        var edited = of("Harbor"); edited.notes = "edited there"
        var twin = of("Harbor"); twin.id = UUID(); twin.username = "another name for the same key"
        let new = demoAccount("Cedar"), list = [edited,twin,of("Trashed"),of("Erased"),new]
        let body = SharedBody(accounts:list,marks:Dictionary(uniqueKeysWithValues:list.map { ($0.id,late) }),gone:[of("Juniper").id:late],
                              trash:[of("Juniper").id:Trashed(id:of("Juniper").id,mark:late,was:late,at:Trash.now,erased:true,account:nil)])
        let file = Cloud.folder.file(UUID())
        try Backup.sealShared(body,key:SymmetricKey(data:oldKey),salt:oldSalt).write(to:file)
        for _ in 0..<2 { await a.refresh() }
        note(try await names.say(a))
        let now = await a.vault.accounts(), trash = await a.vault.trash()
        try expect(now.map(\.site).sorted() == ["Cedar","Harbor","Juniper"],"the list is \(now.map(\.site).sorted())")
        try expect(now.first { $0.site == "Harbor" } == of("Harbor") && trash.map(\.account.site) == ["Trashed"],"the late file changed something: the Trash has \(trash.map(\.account.site))")
        try expect(try a.state()!.salt == state.salt && opens(a.own(),names.all[1].1) == ["Cedar","Harbor","Juniper"],"what came is not in A's own file")
        // An account that came this way is an ordinary one: it can be deleted, and stays deleted beside that file.
        try await a.remove("Cedar"); for _ in 0..<2 { await a.refresh() }
        try expect(await a.sites() == ["Harbor","Juniper"],"a deleted account came back from the late file")
    }
    await test("T-587 after a Start Over the keys before it only read, from the first visit on") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), x = try Phone("X",shelf)
        try await start((a,"Harbor")); try await a.add("Juniper")
        let gone = await a.vault.accounts().first { $0.site == "Juniper" }!
        let k3 = "NEWA2-NEWB3-NEWC4-NEWD5-NEWE6-NEWF7"; names.add("K3",k3)
        try Cloud.setAsideAll(); try await x.open(); try await x.add("Maple"); try await turnOn(x,k3)
        // A late file with K0 that deletes Juniper lies at the top when A connects.
        let mark = Mark(count:900,device:UUID())
        try Backup.sealShared(SharedBody(accounts:[],marks:[:],gone:[gone.id:mark]),key:SymmetricKey(data:oldKey),salt:oldSalt).write(to:Cloud.folder.file(UUID()))
        await a.refresh(); try await type(a,k3); await a.refresh()
        note(try await names.say(a))
        try expect(await a.sites() == ["Harbor","Juniper","Maple"],"a file with the key that was set aside deleted something: \(await a.sites())")
        try expect(try a.state()!.earlier == nil && a.state()!.knows(oldSalt),"K0 still counts in full, or is forgotten")
    }
    await test("T-588 a change of the key is settled beside a device that turned iCloud off, and not before iCloud's list is complete and every file that it names is here with the new key") {
        _ = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf), c = try Phone("C",shelf)
        try await start((a,"Harbor"),(b,"Juniper"),(c,"Cedar"))
        try await b.act { try await b.vault.disconnect() }           // its file says so, locked with K0
        shelf.freeze("C")
        _ = try await change(a)
        @MainActor func settled() throws -> Bool { try a.state()!.earlier == nil }
        await a.refresh(); try expect(try !settled(),"settled while C's file has the old key")
        shelf.thaw("C"); await c.refresh()
        a.lister.list([],complete:false); await a.refresh(); try expect(try !settled(),"settled before iCloud's list was complete")
        a.lister.list(["TouchOTP-1A2B3C4D.touchotp"]); await a.refresh(); try expect(try !settled(),"settled while a file that iCloud names is not here")
        a.lister.list([]); await a.refresh()
        try expect(try settled(),"a device that turned iCloud off holds the change up")
        try expect(try a.state()!.knows(oldSalt),"the old key is forgotten")
    }
    for landed in [false,true] {
        await test("T-589 a change is not settled over an old copy of a device file that says iCloud is off there, \(landed ? "when the newer copy lands while iCloud is asked" : "while iCloud has a newer one")") {
            defer { Cloud.noteFacts = nil }
            _ = try fresh()
            let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf)
            try await start((a,"Harbor"),(b,"Juniper"))
            // B turned iCloud off, came back with K0 and wrote again. A still has the copy that says "off".
            let on = try b.saved(), file = try b.own(), state = on.sync!
            try await b.act { try await b.vault.disconnect() }
            var more = on.shared!; more.accounts.append(demoAccount("Birch")); more.marks[more.accounts.last!.id] = Mark(count:50,device:state.device)
            let newest = try Backup.sealShared(more,key:SymmetricKey(data:oldKey),salt:oldSalt), path = file.standardizedFileURL.path
            let there = Landing(newest,at:file,lands:landed)
            Cloud.noteFacts = { url in url.standardizedFileURL.path == path ? there.asked() : (true,true) }
            _ = try await change(a)
            if !landed { await a.refresh() }
            try expect(there.count > 0,"iCloud was never asked about B's file")
            try expect(try a.state()!.earlier != nil,"settled: K0 is over, and what B wrote since only adds")
            // Once it is here, B's file says as much as any other.
            there.land(); await a.refresh()
            try expect(await a.sites() == ["Birch","Harbor","Juniper"],"A has \(await a.sites())")
        }
    }

    // A visit reads B's file, which says that iCloud is off there. Before the change is settled, B's file is another one.
    for how in ["it is on again there and edited","it was on again there, edited and turned off once more","iCloud names a newer one","it has gone missing"] {
        await test("T-589 a change is not settled over a device file that is not anymore the one that the visit read: \(how)") {
            defer { Cloud.noteFacts = nil }
            _ = try fresh()
            let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf)
            try await start((a,"Harbor"),(b,"Juniper"))
            let file = try b.own(), state = try b.state()!, there = try b.saved().shared!
            try await b.act { try await b.vault.disconnect() }
            await a.refresh()
            let slow = SlowCloud(a.cloud,.settled)
            try await a.open(via:slow); await a.refresh()
            // The same account, edited with the key from before the change.
            var more = there; more.accounts = more.accounts.map { var one = $0; if one.site == "Juniper" { one.notes = "words of B"; more.marks[one.id] = Mark(count:50,device:state.device) }; return one }
            more.off = how.contains("off once more")
            let newer = try Backup.sealShared(more,key:SymmetricKey(data:oldKey),salt:oldSalt), path = file.standardizedFileURL.path, named = Order()
            _ = try await a.act { try await a.vault.changeKey() }
            try await slow.waiting()
            switch how {
            case "it has gone missing": try FileManager.default.removeItem(at:file)
            case "iCloud names a newer one": Cloud.noteFacts = { url in if url.standardizedFileURL.path == path { named.add(path); return (false,true) }; return (true,true) }
            default: try newer.write(to:file)
            }
            slow.release(); await a.act { await a.vault.finishSending() }
            try expect(try a.state()!.earlier?.map(\.salt) == [oldSalt],"settled: K0 is over, and what B wrote since has no say")
            if how == "iCloud names a newer one" { try expect(!named.all.isEmpty,"iCloud was not asked, so this proves nothing"); Cloud.noteFacts = nil }
            // The next visit reads it in full, and decides anew.
            try newer.write(to:file); await a.refresh()
            let juniper = await a.vault.accounts().first { $0.site == "Juniper" }
            try expect(juniper?.notes == "words of B","B's edit has no say")
        }
    }

    await test("T-465 Delete the iCloud Copy does not believe a device file that says iCloud is off there while iCloud has a newer one, and does when the one here is the newest or iCloud says nothing") {
        defer { Cloud.noteFacts = nil }
        _ = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf)
        try await start((a,"Harbor"),(b,"Juniper"))
        let file = try b.own(), name = file.lastPathComponent, path = file.standardizedFileURL.path
        try await b.act { try await b.vault.disconnect() }
        Cloud.noteFacts = { url in url.standardizedFileURL.path == path ? (false,true) : (true,true) }
        let older = await a.act { await a.vault.eraseCheck() }
        try expect(!older.mayErase && older.devices == [CloudDevice(file:name,changed:nil)],"B may be on again, and nothing says so: \(older)")
        try await refuses("it erased the files of a device that may use iCloud again") { _ = try await a.act { try await a.vault.eraseCloud() } }
        try expect(FileManager.default.fileExists(atPath:file.path) && (try a.state()) != nil,"a refusal changed something")
        for (what,current) in [("the newest",true),("one that iCloud says nothing of",nil)] as [(String,Bool?)] {
            Cloud.noteFacts = { url in url.standardizedFileURL.path == path ? (current,true) : (true,true) }
            let check = await a.act { await a.vault.eraseCheck() }
            try expect(check.mayErase,"B turned iCloud off, its file is \(what), and it still counts: \(check)")
        }
    }

    for how in ["iCloud has a newer one","iCloud names it and has not brought it"] {
        await test("T-465 Delete the iCloud Copy is refused while this device has not read its own file: \(how)") {
            defer { Cloud.noteFacts = nil }
            _ = try fresh()
            let shelf = Shelf(), a = try Phone("A",shelf)
            try await start((a,"Harbor"))
            let own = try a.own(), away = try scratchFolder().appendingPathComponent("own"), path = own.standardizedFileURL.path
            if how == "iCloud has a newer one" { Cloud.noteFacts = { url in url.standardizedFileURL.path == path ? (false,true) : (true,true) } }
            else { try FileManager.default.moveItem(at:own,to:away); a.lister.list([own.lastPathComponent]) }
            let first = await a.act { await a.vault.eraseCheck() }
            try expect(!first.mayErase && first.problem == Cloud.waiting,"it may be erased unread: \(first)")
            await a.stays(130)
            let later = await a.act { await a.vault.eraseCheck() }
            try expect(!later.mayErase && later.problem == Cloud.ownNever,"it may be erased unread once two minutes are over: \(later)")
            try await refuses("it was erased unread") { _ = try await a.act { try await a.vault.eraseCloud() } }
            try expect(try a.state() != nil && !Cloud.folder.top().isEmpty && !shelf.keys.isEmpty,"a refusal changed something")
            if how == "iCloud has a newer one" { Cloud.noteFacts = nil } else { try FileManager.default.moveItem(at:away,to:own); a.lister.list([]) }
            let here = await a.act { await a.vault.eraseCheck() }
            try expect(here.mayErase,"it is here now, and Delete is still refused: \(here)")
        }
    }

    // MARK: T-590. Two keys in use.

    await test("T-590 two devices, each with the other one's key among those it had before, both say so, and one touch joins them") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf)
        // Two copies begun apart, and then a person gave each device the other one's key at the same time.
        for (phone,site,key) in [(a,"Harbor","Ka"),(b,"Juniper","Kb")] {
            names.add(key,words(key))
            try await phone.open(); try await phone.add(site); try await phone.connect(made(key)); await phone.act { await phone.cloud.shareChanged(made(key)) }
        }
        try await a.connect(made("Kb")); try await b.connect(made("Ka"))
        for each in [a,b] { await each.refresh() }
        note(try await names.say(a)); note(try await names.say(b))
        let first = try Cloud.lower(a.state()!.salt,b.state()!.salt) ? a : b, other = first === a ? b : a
        let (stays,moves) = (await first.status(),await other.status())
        try expect(stays.problem == CloudText.otherKey && stays.strangers == 1,"the one whose key stays says \(stays.problem ?? "nothing")")
        try expect(moves.problem == CloudWords.split && moves.strangers == 1,"the other one says \(moves.problem ?? "nothing")")
        // Reconnect is on the device that moves alone. The other one can still type a key, for when that device is lost.
        try expect(moves.reconnects && moves.keyRow?.title == "Reconnect","the device that moves offers \(moves.keyRow?.title ?? "nothing")")
        try expect(!stays.reconnects && stays.keyRow?.title == "Type Another Recovery Key","the device whose key stays offers \(stays.keyRow?.title ?? "nothing")")
        let typed = await join(first,try other.state()!.password)
        try expect(typed?.salt == (try other.state()!.salt),"the key of the other device, typed, gives \(names.of(typed?.password))")
        let touch = await join(first), joins = await join(other)
        try expect(touch == nil,"both would change places: \(names.of(touch?.password))")
        try expect(joins?.salt == (try first.state()!.salt),"one touch gives \(names.of(joins?.password))")
        try await other.connect(joins!)
        for each in [a,b,a,b] { await each.refresh() }
        for each in [a,b] {
            let status = await each.status(), sites = await each.sites()
            try expect(try each.state()!.salt == joins!.salt && status.problem == nil && status.strangers == 0 && sites == ["Harbor","Juniper"],"\(each.name): \(status), \(sites)")
        }
    }
    for lower in [true,false] {
        await test("T-590 a device that had the other one's key, and knows a newer one than that, says so too: the key that was changed gives way, though its salt is the \(lower ? "lower" : "higher") one") {
            _ = try fresh()
            let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf)
            let key = (0..<64).map { "K3-\($0)" }.first { Cloud.lower(oldSalt,made($0).salt) == lower }!
            names.add("K2",words("K2")); names.add("K3",words(key))
            try await start((a,"Harbor"),(b,"Juniper"))
            // K0 was changed to K2, which only A knows. A person gave A K2 and then K3. No note leads from K0 to K3.
            try tell(oldSalt,oldKey,"K2")
            for each in ["K2",key] { _ = shelf.view("A").shareChanged(made(each)) }
            shelf.freeze("B",to:[oldSalt,made(key).salt])
            try await a.connect(made("K2")); try await a.connect(made(key))
            for _ in 0..<2 { for each in [a,b] { await each.refresh(); await each.stays(125) } }
            note(try await names.say(a)); note(try await names.say(b))
            let (stays,moves) = (await a.status(),await b.status())
            try expect(stays.problem == CloudText.otherKey && stays.strangers == 1,"A says \(stays.problem ?? "nothing")")
            try expect(moves.problem == CloudWords.split && moves.strangers == 1,"B says \(moves.problem ?? "nothing")")
            let joins = await join(b)
            try expect(names.of(joins?.password) == "K3","one touch on B gives \(names.of(joins?.password))")
            try await b.connect(joins!)
            for each in [a,b,a,b] { await each.refresh() }
            for each in [a,b] { let (status,sites) = (await each.status(),await each.sites()); try expect(status.problem == nil && sites == ["Harbor","Juniper"],"\(each.name): \(status), \(sites)") }
        }
    }
    await test("T-590 while a note about the other key is on its way nothing is said for two minutes, counted over a lock, and then both devices say that there are two keys") {
        _ = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf)
        for (phone,site,key) in [(a,"Harbor","Ka"),(b,"Juniper","Kb")] {
            try await phone.open(); try await phone.add(site); try await phone.connect(made(key)); await phone.act { await phone.cloud.shareChanged(made(key)) }
        }
        let notes = Set(["Ka","Kb"].map { "Keys/"+SyncFolder.noteName(made($0).salt) })
        for each in [a,b] {
            each.lister.list(notes); await each.refresh()
            let early = await each.status()
            try expect(early.problem == nil && early.strangers == 0,"\(each.name) says it at once: \(early)")
            await each.stays(60)
            try await each.open()           // a lock, and the next visit
            await each.refresh()
            let half = await each.status(); try expect(half.strangers == 0,"\(each.name) says it after a minute")
            let visits = await each.stays(65), late = await each.status()
            try expect(visits > 0 && late.strangers == 1 && late.problem != nil,"\(each.name) says \(late.problem ?? "nothing") after two minutes, and went to iCloud \(visits) times")
            let more = await each.stays(60); try expect(more == 0,"\(each.name) goes to iCloud \(more) times for nothing new")
        }
    }

    await test("T-590 a file that a newer version of the app wrote with this device's key is no second key") {
        _ = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf)
        try await start((a,"Harbor"))
        let header = Backup.magic+oldSalt, odd = Data("{\"accounts\":7}".utf8)
        try (header+AES.GCM.seal(odd,using:SymmetricKey(data:oldKey),authenticating:header).combined!).write(to:Cloud.folder.file(UUID()))
        await a.refresh()
        let status = await a.status()
        try expect(status.strangers == 0 && status.problem == nil,"\(status)")
    }

    // MARK: T-591 to T-593. Waits that end.

    await test("T-591 a set-aside note that never comes is waited for two minutes, counted over a lock, and then the device goes on by itself; its own set-aside file is waited for as long as it takes") {
        for own in [false,true] {
            _ = try fresh()
            let shelf = Shelf(), a = try Phone("A",shelf)
            try await start((a,"Harbor"))
            a.lister.list(["Set Aside 2026-12-01 10.00.00/"+(own ? try a.own().lastPathComponent : "Keys/"+SyncFolder.noteName(oldSalt))])
            await a.refresh()
            let first = await a.status()
            try expect(first.problem == CloudText.asideWaits,"says \(first.problem ?? "nothing")")
            await a.stays(60); try await a.open(); await a.refresh()
            let half = await a.status(); try expect(half.problem == CloudText.asideWaits,"gave up after a minute")
            let visits = await a.stays(70), late = await a.status()
            try await a.add("Cedar")
            let sent = opens(try a.own(),oldPassword)?.contains("Cedar") == true
            if own { try expect(late.problem == CloudText.asideWaits && !sent,"it went on without its own file") }
            else { try expect(visits > 0 && late.problem == nil && sent,"after two minutes and \(visits) visits it says \(late.problem ?? "nothing"), sent \(sent)") }
        }
    }
    await test("T-591 a removed device beside files that never come goes on after two minutes") {
        _ = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf)
        try await start((a,"Harbor"))
        try FileManager.default.removeItem(at:a.own())
        a.lister.list(["TouchOTP-1A2B3C4D.touchotp"])
        await a.refresh()
        let first = await a.status(), written = FileManager.default.fileExists(atPath:try a.own().path)
        try expect(first.problem == CloudText.gathering && !written,"says \(first.problem ?? "nothing")")
        await a.stays(130)
        let late = await a.status()
        try expect(late.problem == nil && opens(try a.own(),oldPassword) == ["Harbor"],"says \(late.problem ?? "nothing")")
    }
    await test("T-591 a note that arrives alone, after all the files, starts a visit, and nothing does when nothing is new") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf), b = try Phone("B",shelf)
        try await start((a,"Harbor"),(b,"Juniper"))
        let k1 = try await change(a); names.add("K1",k1)
        let note = Cloud.folder.note(oldSalt), away = try scratchFolder().appendingPathComponent("note")
        try FileManager.default.moveItem(at:note,to:away)
        await b.refresh()
        let idle = await b.stays(30)
        try expect(idle == 0 && (try b.state()!.password) == oldPassword,"\(idle) visits without news, on \(names.of(try b.state()!.password))")
        try FileManager.default.moveItem(at:away,to:note)
        let visits = await b.stays(10)
        try expect(visits > 0 && (try b.state()!.password) == k1,"the note arrived, \(visits) visits, and B is on \(names.of(try b.state()!.password))")
        let after = await b.stays(60); try expect(after <= 1,"\(after) visits after that")
    }
    await test("T-591 another device's note that comes to the place just before this device writes its own starts a visit") {
        defer { Cloud.beforeNote = nil }
        _ = try fresh()
        let shelf = Shelf(), names = Names(), a = try Phone("A",shelf)
        try await start((a,"Harbor"))
        names.add("K1b",words("K1b")); _ = shelf.view("B").shareChanged(made("K1b")); try stranger(UUID(),"K1b",["Juniper"])
        await a.refresh()
        Cloud.beforeNote = { url in try? KeyNote.seal(next:made("K1b").salt,key:SymmetricKey(data:oldKey),salt:oldSalt).write(to:url) }
        _ = try await change(a); Cloud.beforeNote = nil
        let visits = await a.stays(10)
        try expect(visits > 0 && names.of(try a.state()!.password) == "K1b","\(visits) visits, and A is on \(names.of(try a.state()!.password))")
    }
    await test("T-591 a key in iCloud Keychain whose note never comes holds up another one for two minutes, and is never taken itself; a set-aside file that is missing holds up all") {
        _ = try fresh()
        let shelf = Shelf(), names = Names(), new = try Phone("New",shelf)
        for each in ["K1","K2"] { names.add(each,words(each)); _ = shelf.view("A").shareChanged(made(each)); try stranger(UUID(),each,[each]) }
        let note = "Keys/"+SyncFolder.noteName(made("K1").salt)
        new.lister.list([note])
        let early = await join(new); try expect(early == nil,"connected with \(names.of(early?.password)) while the note was on its way")
        await new.looks(125)
        let got = await join(new); try expect(names.of(got?.password) == "K2","one touch gives \(names.of(got?.password))")
        new.lister.list([note,"Set Aside 2026-12-01 10.00.00/TouchOTP-1A2B3C4D.touchotp"])
        await new.looks(125)
        let held = await join(new); try expect(held == nil,"connected with \(names.of(held?.password)) although a set-aside file is missing")
    }
    for before in [false,true] {
        await test("T-592 the newest key, typed, connects once two minutes are over although its only file never comes, \(before ? "also after an old one was typed" : "and not before")") {
            _ = try fresh()
            let shelf = Shelf(), names = Names(), new = try Phone("New",shelf)
            // K0 to K1 to K2. K1 is nowhere, an old file has K0, and iCloud only names the one with K2.
            for each in ["K1","K2"] { names.add(each,words(each)) }
            try tell(oldSalt,oldKey,"K1"); try tell(made("K1").salt,made("K1").key!,"K2")
            try Backup.sealShared(VaultBody(accounts:[demoAccount("Harbor")],sync:oldState()).shared!,key:SymmetricKey(data:oldKey),salt:oldSalt).write(to:Cloud.folder.file(UUID()))
            try stranger(UUID(),"K1",["Juniper"])
            for each in ["K2"] { _ = shelf.view("A").shareChanged(made(each)) }
            new.lister.list(["TouchOTP-1A2B3C4D.touchotp"])
            let early = await refusal(new,words("K2"))
            try expect(early == CloudWords.downloading,"before the time is up: \(early ?? "connected")")
            await new.looks(125)
            if before { for old in [oldPassword,words("K1")] { let got = await join(new,old); try expect(got == nil,"\(names.of(old)) connects") } }
            let got = await join(new,words("K2")), said = await refusal(new,words("K2"))
            try expect(got?.salt == made("K2").salt,"K2 is refused: \(said ?? "")")
        }
    }
    await test("T-593 Start Over finishes once a listed device file has had its two minutes, not before, and the question can say that it never came") {
        let folder = try fresh()
        let shelf = Shelf(), new = try Phone("New",shelf)
        try stranger(UUID(),"K1",["Harbor"])
        new.lister.list(["TouchOTP-1A2B3C4D.touchotp"])
        try await new.open(); try await new.add("Maple")
        await new.looks(5)
        let early = await new.act { await new.cloud.neverCame() }
        try await refuses("it did not wait for the file") { _ = try await new.act { try await new.cloud.startOver() } }
        try expect(!early && Cloud.folder.asideFolders().isEmpty,"something was moved, or the question says too early that it never came")
        await new.looks(125)
        let finding = await new.act { () -> CloudFinding? in for await each in new.cloud.search() { return each }; return nil }
        try expect(finding == .missing(2),"the page says \(String(describing:finding)), so Start Over is not offered")
        let missing = await new.act { await new.cloud.neverCame() }
        try expect(missing && CloudText.neverCame.contains("may hold accounts that are not here"),"the question does not say it")
        let state = try await new.act { try await new.cloud.startOver() }
        try await new.connect(state); await new.act { await new.cloud.shareChanged(state) }
        try expect(Cloud.folder.asideFolders().count == 1 && opens(try new.own(),state.password) == ["Maple"],"not started over")
        // The file comes after all, with the key that was set aside: it asks nobody and connects nobody.
        try stranger(Cloud.folder.url.appendingPathComponent("TouchOTP-1A2B3C4D.touchotp"),"K1",["Cedar"])
        new.lister.list([]); await new.refresh()
        let status = await new.status()
        try expect(status.strangers == 0 && status.asks == nil && (try new.state()!.salt) == state.salt,"\(status)")
        _ = folder
    }
    await test("T-593 a Start Over and a new iCloud copy that wait for iCloud end when their task is canceled, and nothing was moved or made") {
        _ = try fresh()
        let shelf = Shelf(), new = try Phone("New",shelf), slow = PhoneCloud(keys:new.keys,sight:new.lister.sight,pace:30)
        try stranger(UUID(),"K1",["Harbor"])
        new.lister.list(["TouchOTP-1A2B3C4D.touchotp"],complete:false)
        for (name,work) in [("Start Over",{ try await slow.startOver() }),("a new copy",{ try await slow.startNew(noOtherDevice:true) })] as [(String,@Sendable () async throws -> SyncState)] {
            if name == "a new copy" { for each in Cloud.folder.files() { try FileManager.default.removeItem(at:each) }; new.lister.list([],complete:false) }
            let task = Task { () -> (any Error)? in do { _ = try await work(); return nil } catch { return error } }
            for _ in 0..<20 { await Task.yield() }
            task.cancel()
            let error = await task.value
            try expect(error as? LockProblem == .canceled,"\(name): \(error.map { "\($0)" } ?? "it finished")")
            try expect(Cloud.folder.asideFolders().isEmpty && shelf.keys.isEmpty,"\(name) went on")
        }
    }

    // MARK: T-604. A lock while a step waits for its turn, or for iCloud, on the line where all file work runs.

    for what in ["Start Over","a new iCloud copy","taking a changed key"] {
        await test("T-604 a lock that comes after \(what) was handed to iCloud's own line, and before it began, ends it there: nothing is moved, made or noted") {
            let folder = try fresh()
            let shelf = Shelf(), a = try Phone("A",shelf), gate = Gate()
            var sight = a.lister.sight
            sight.signedIn = { gate.pass(); return true }
            // Each look is three seconds after the last one, so the fifth one makes the key of a new copy: ten seconds are over.
            let clock = Ticks(), cloud = PhoneCloud(keys:a.keys,sight:sight,clock:{ clock.next()*3 },pace:0.001,limit:0.3)
            var state = oldState()
            if what == "Start Over" { try stranger(UUID(),"K1",["Harbor"]) }
            if what == "taking a changed key" {
                // This device's change of K0 lost to K1a, which iCloud Keychain has: it would take that one, and say so.
                state = SyncState(password:words("K1b"),salt:made("K1b").salt,key:made("K1b").key)
                state.earlier = [EarlierKey(password:oldPassword,salt:oldSalt,key:oldKey,changedHere:true)]
                try tell(oldSalt,oldKey,"K1a"); try stranger(UUID(),"K1a",["Harbor"]); _ = shelf.view("B").shareChanged(made("K1a"))
                let goes = await cloud.taking(after:state)
                try expect(goes?.salt == made("K1a").salt && Cloud.asks == "both","it would not take that key, so this proves nothing")
                Cloud.note(asks:nil)
            }
            let before = try FileManager.default.subpathsOfDirectory(atPath:folder.path).sorted()
            gate.close(at:what == "a new iCloud copy" ? 6 : 1)          // the first look asks twice
            let given = state
            let task = Task { () -> String in
                do {
                    switch what {
                    case "Start Over": return "went on with \(try await cloud.startOver().password.count) characters"
                    case "a new iCloud copy": return "made one of \(try await cloud.startNew(noOtherDevice:true).password.count) characters"
                    default: return await cloud.taking(after:given) == nil ? "ended" : "took it"
                    }
                } catch { return error as? LockProblem == .canceled ? "ended" : error.localizedDescription }
            }
            try await gate.waiting()
            task.cancel()
            gate.open()
            let said = await task.value
            try expect(said == "ended","after the lock: \(said)")
            try expect(try FileManager.default.subpathsOfDirectory(atPath:folder.path).sorted() == before,"something was moved after the lock")
            try expect(Cloud.asks == nil,"Settings would say that a key was replaced, and the vault did not take it")
        }
    }

    // MARK: T-597, T-598. A Start Over that could not put a device's file back.

    await test("T-597 a device whose own file stayed in a Not Put Back folder writes its file again, and iCloud stays on") {
        let folder = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf), b = try Phone("B",shelf)
        try await start((a,"Harbor"),(b,"Juniper"))
        let left = folder.appendingPathComponent(SyncFolder.leftPrefix+"2026-12-22 10.00.00")
        try FileManager.default.createDirectory(at:left,withIntermediateDirectories:false)
        for each in Cloud.folder.files() { try FileManager.default.moveItem(at:each,to:left.appendingPathComponent(each.lastPathComponent)) }
        await a.refresh()
        let status = await a.status()
        try expect(status.on && !status.gone && status.problem == nil,"A turned iCloud off: \(status)")
        try expect(opens(try a.own(),oldPassword) == ["Harbor","Juniper"],"A did not write its file again")
        await b.refresh(); try await b.add("Cedar"); await a.refresh()
        try expect(await a.sites() == ["Cedar","Harbor","Juniper"],"not together: \(await a.sites())")
        try expect(try FileManager.default.contentsOfDirectory(atPath:left.path).count == 2,"something in that folder was touched")
    }
    await test("T-598 Delete the iCloud Copy takes the Not Put Back folder before any device file") {
        defer { Cloud.erasesNext = nil }
        let folder = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf)
        try await start((a,"Harbor"))
        let left = folder.appendingPathComponent(SyncFolder.leftPrefix+"2026-12-22 10.00.00")
        try FileManager.default.createDirectory(at:left,withIntermediateDirectories:false)
        try FileManager.default.copyItem(at:a.own(),to:left.appendingPathComponent(try a.own().lastPathComponent))
        let order = Order(); Cloud.erasesNext = { order.add($0) }
        let erased = try await a.act { try await a.vault.eraseCloud() }
        try expect(erased.finished && order.all.first == left.lastPathComponent && order.all.count > 2,"the order was \(order.all)")
    }
    await test("T-598 when the Not Put Back folder cannot go, Delete the iCloud Copy erases nothing more and says so, and Delete the Rest finishes it") {
        let folder = try fresh()
        let shelf = Shelf(), a = try Phone("A",shelf)
        try await start((a,"Harbor"))
        let left = folder.appendingPathComponent(SyncFolder.leftPrefix+"2026-12-22 10.00.00"), own = try a.own()
        try FileManager.default.createDirectory(at:left,withIntermediateDirectories:false)
        try FileManager.default.copyItem(at:own,to:left.appendingPathComponent(own.lastPathComponent))
        try FileManager.default.setAttributes([.posixPermissions:0o500],ofItemAtPath:left.path)
        let erased = try await a.act { try await a.vault.eraseCloud() }
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:left.path)
        try expect(erased.stopped && !erased.finished && erased.words.contains("Not Put Back"),"it does not say so: \(erased.words)")
        try expect(FileManager.default.fileExists(atPath:own.path) && FileManager.default.fileExists(atPath:Cloud.folder.history.path) && !shelf.keys.isEmpty,"it erased more")
        try expect(await a.sites() == ["Harbor"] && a.setting("cloudErasing") as? Bool == true,"Delete the Rest is not offered")
        let rest = try await a.act { try await a.vault.eraseRest() }
        try expect(rest.finished && Cloud.folder.top().isEmpty,"left: \(Cloud.folder.top())")
    }
} }


// Made-up keys by name, each always the same, for devices that a test only pretends to have.
private func words(_ name: String) -> String { "TEST-ONLY-NOT-A-REAL-KEY-"+name }
private let madeKeys = MadeKeys()
private func made(_ name: String) -> SyncState { madeKeys.of(name) }
private final class MadeKeys: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String:SyncState] = [:]
    func of(_ name: String) -> SyncState {
        lock.withLock {
            if let known = all[name] { return known }
            let salt = Data(SHA256.hash(data:Data(("replaced-key-tests "+name).utf8)))
            let state = SyncState(password:words(name),salt:salt,key:try! Backup.derive(words(name),salt:salt).withUnsafeBytes { Data($0) })
            all[name] = state
            return state
        }
    }
}
// The file of such a device.
private func stranger(_ url: URL,_ state: SyncState,_ sites: [String],off: Bool = false) throws {
    let accounts = sites.map { site -> Account in
        var account = demoAccount(site)
        account.id = UUID(uuidString:"00000000-0000-4000-8000-"+SHA256.hash(data:Data(site.utf8)).prefix(6).map { String(format:"%02X",$0) }.joined())!
        return account
    }
    var body = SharedBody(accounts:accounts,marks:Dictionary(uniqueKeysWithValues:accounts.map { ($0.id,Mark(count:1,device:state.device)) }),gone:[:])
    body.off = off
    try Backup.sealShared(body,key:SymmetricKey(data:state.key!),salt:state.salt).write(to:url)
}
private func stranger(_ device: UUID,_ state: SyncState,_ sites: [String],off: Bool = false) throws { try stranger(Cloud.folder.file(device),state,sites,off:off) }
private func stranger(_ device: UUID,_ key: String,_ sites: [String]) throws { try stranger(Cloud.folder.file(device),made(key),sites) }
private func stranger(_ url: URL,_ key: String,_ sites: [String]) throws { try stranger(url,made(key),sites) }
// Its note: this key was changed to that one.
private func tell(_ salt: Data,_ key: Data,_ next: String) throws {
    try FileManager.default.createDirectory(at:Cloud.folder.keys,withIntermediateDirectories:true)
    try KeyNote.seal(next:made(next).salt,key:SymmetricKey(data:key),salt:salt).write(to:Cloud.folder.note(salt))
}
// Holds iCloud's own line at one of the next questions that come, until the test opens it.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock(), turn = DispatchSemaphore(value:0)
    private var left = 0, held = false          // 0: open
    func close(at number: Int) { lock.withLock { left = number } }
    private func holds() -> Bool {
        lock.withLock {
            guard left > 0 else { return false }
            left -= 1
            if left == 0 { held = true }
            return left == 0
        }
    }
    func pass() { if holds() { turn.wait() } }
    func waiting() async throws { for _ in 0..<1000 { if lock.withLock({ held }) { return }; try await Task.sleep(for:.milliseconds(2)) }; throw Failed(message:"the step never came") }
    func open() { turn.signal() }
}
private final class Order: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []
    func add(_ name: String) { lock.withLock { names.append(name) } }
    var all: [String] { lock.withLock { names } }
}
// iCloud has a newer copy of one file. It lands when somebody asks about the one that is here, or only when the test says so.
private final class Landing: @unchecked Sendable {
    private let lock = NSLock(), data: Data, url: URL, lands: Bool
    private var here = false, times = 0
    init(_ data: Data,at url: URL,lands: Bool) { self.data = data; self.url = url; self.lands = lands }
    var count: Int { lock.withLock { times } }
    func land() { lock.withLock { put() } }
    private func put() { if !here { try! data.write(to:url,options:.atomic); here = true } }
    func asked() -> (current: Bool?,sent: Bool?) { lock.withLock { times += 1; if lands { put() }; return (here,true) } }
}
// The real iCloud of a test phone, whose first answer to one question waits until the test lets it go: about the other
// devices' files, or whether a change is settled.
private final class SlowCloud: CloudService, @unchecked Sendable {
    enum Question { case others, settled }
    private let inner: PhoneCloud, question: Question, lock = NSLock()
    private var held: CheckedContinuation<Void,Never>?, arrived = false, done = false
    init(_ inner: PhoneCloud,_ question: Question) { self.inner = inner; self.question = question }
    func waiting() async throws { for _ in 0..<400 { if lock.withLock({ arrived }) { return }; try await Task.sleep(for:.milliseconds(5)) }; throw Failed(message:"the visit never came to that question") }
    func release() { lock.withLock { done = true; held?.resume(); held = nil } }
    private func wait(_ asked: Question) async {
        if asked == question, !lock.withLock({ done }) { await withCheckedContinuation { go in lock.withLock { arrived = true; if done { go.resume() } else { held = go } } } }
    }
    func others(_ state: SyncState) async -> [SharedBody] { await wait(.others); return await inner.others(state) }
    func status() async -> CloudStatus { await inner.status() }
    func search() -> AsyncStream<CloudFinding> { inner.search() }
    func join(password: String?) async throws -> SyncState { try await inner.join(password:password) }
    func startNew(noOtherDevice: Bool) async throws -> SyncState { try await inner.startNew(noOtherDevice:noOtherDevice) }
    func settled(_ state: SyncState) async -> Bool { await wait(.settled); return await inner.settled(state) }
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
