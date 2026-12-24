import CommonCrypto
import CryptoKit
import Foundation

// Random runs about the Recovery Key: several pretend devices, each with a real vault folder and the app's own iCloud code
// (PhoneVault, PhoneCloud, Cloud), and between them a made-up iCloud. It brings files late, one by one and in any order, also
// those that a Start Over moved together; it names a file that is not here yet; it says of a file that a newer copy exists
// while the old one is still here; it makes doubles of notes; and its Keychain lags. Devices change the key, start over, turn
// iCloud off, get lost, and the app ends in the middle. In the end everything arrives, a person does what each page says, and
// then all devices must be together on one key that was never replaced, with every account.
//
// The judge is written once more and apart from the app's own rules, from Design/SYNC.md. It looks after every step.
// Making a run from its seed fixes what happens and in which order. The keys and the timing of threads are new each time.
//
// It never does, so it cannot see: Delete the iCloud Copy, an app that is killed between two moves of files (a move that fails
// and does not go back stands for it), another Apple Account, full storage, a wrong clock, and People.

// Making a key takes 1,200,000 rounds on purpose. That proves nothing here, so this stands in front of the system's function, as
// UserDefaults in Support.swift does, and makes keys in one round while these runs play. Every other test gets the real one.
func CCKeyDerivationPBKDF(_ algorithm: CCPBKDFAlgorithm,_ password: UnsafePointer<CChar>?,_ passwordLength: Int,_ salt: UnsafePointer<UInt8>?,_ saltLength: Int,
                          _ prf: CCPseudoRandomAlgorithm,_ rounds: UInt32,_ key: UnsafeMutablePointer<UInt8>?,_ keyLength: Int) -> Int32 {
    CommonCrypto.CCKeyDerivationPBKDF(algorithm,password,passwordLength,salt,saltLength,prf,KeyRuns.quick ? 1 : rounds,key,keyLength)
}

struct RunFault: Error { let check: String, message: String }

// Numbers that follow from the seed.
private struct Dice {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 ^ 0x5851_F42D_4C95_7F2D }
    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z: UInt64 = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
    mutating func pick<T>(_ all: [T]) -> T? { all.isEmpty ? nil : all[below(all.count)] }
    mutating func uuid() -> UUID {
        var bytes: [UInt8] = []
        for _ in 0..<2 { let word: UInt64 = next(); for n in 0..<8 { bytes.append(UInt8(truncatingIfNeeded:word >> UInt64(n*8))) } }
        return NSUUID(uuidBytes:bytes) as UUID
    }
}

private func lastPart(_ path: String) -> String { (path as NSString).lastPathComponent }
private func folderOf(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
private func placeholder(_ path: String) -> String { (folderOf(path) as NSString).appendingPathComponent("."+lastPart(path)+".icloud") }

// MARK: What one device sees. Each of these is asked on the app's own queues, so each has a lock.

// Whether iCloud answers. Only the device whose turn it is reaches it, so nothing that is late in the app looks into the folder
// of another device. `end(after:)`: the app ends, so iCloud gets nothing more after that many looks.
private final class Stage: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false, left: Int?
    func open() { lock.withLock { on = true } }
    func close() { lock.withLock { on = false } }
    func end(after looks: Int?) { lock.withLock { left = looks } }
    var isOpen: Bool { lock.withLock { on } }
    func reaches() -> Bool {
        lock.withLock {
            guard on, left != 0 else { return false }
            if let now = left { left = now-1 }
            return true
        }
    }
}
// The app's clock. Each look at it is three seconds later, so two minutes pass in 40 looks.
private final class Ticks: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> TimeInterval { lock.withLock { n += 1; return TimeInterval(n*3) } }
    var now: Int { lock.withLock { n } }
}
// The Keychain of one device, as the app's CloudKey uses it.
private final class Shelf: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String:Data] = [:]
    var all: [String:Data] { lock.withLock { items } }
    func put(_ place: String,_ data: Data?) { lock.withLock { items[place] = data } }
    var keys: [CloudKey] { all.sorted { $0.key < $1.key }.compactMap { try? JSONDecoder().decode(CloudKey.self,from:$0.value) } }
    func has(_ salt: Data) -> Bool { keys.contains { $0.salt == salt } }
    static func entry(_ salt: Data) -> String { CloudKey.service+"|"+CloudKey.changedPrefix+String(SyncFolder.noteName(salt).prefix(16)) }
    var view: KeyShelf {
        KeyShelf(read:{ service,account in self.lock.withLock { self.items[service+"|"+account] } },add:{ service,account,_,data in
            self.lock.withLock { if self.items[service+"|"+account] != nil { return false }; self.items[service+"|"+account] = data; return true }
        },delete:{ service,account in self.lock.withLock { self.items[service+"|"+account] = nil } },accounts:{ service in
            self.lock.withLock { self.items.keys.filter { $0.hasPrefix(service+"|") }.map { String($0.dropFirst(service.count+1)) } }
        })
    }
}
private final class Faces: @unchecked Sendable {
    private let lock = NSLock()
    private var enrolled = Data("the first face".utf8), kept: FaceRecord?
    func change(to face: Data) { lock.withLock { enrolled = face } }
    // The person opened the vault another way, with the Access PIN or after the hour. That trusts the face for this vault only.
    func trustForVault() { lock.withLock { kept?.vault = enrolled; kept?.wait = nil } }
    var store: FaceStore {
        FaceStore(enrolled:{ self.lock.withLock { self.enrolled } },load:{ self.lock.withLock { self.kept } },save:{ record in self.lock.withLock { self.kept = record; return true } })
    }
}
// What iCloud's own list says on this device, and what it says of each copy that is here.
private final class Eye: @unchecked Sendable {
    private let lock = NSLock(), home: String
    private var names: Set<String> = [], old: Set<String> = [], sent: [String:Data] = [:], whole = true
    private var queue: DispatchQueue?, listener: (@Sendable (Set<String>,Bool) -> Void)?
    init(_ sky: URL) { home = sky.lastPathComponent }
    func see(names: Set<String>,old: Set<String>,sent: [String:Data]) { lock.withLock { (self.names,self.old,self.sent) = (names,old,sent) } }
    func complete(_ now: Bool) { lock.withLock { whole = now } }
    func report() {
        let (queue,listener,names,whole) = lock.withLock { (self.queue,self.listener,self.names,self.whole) }
        if let listener { queue?.sync { listener(names,whole) } }
    }
    private func path(_ url: URL) -> String {
        let parts: [String] = url.pathComponents
        return parts.lastIndex(of:home).map { parts[($0+1)...].joined(separator:"/") } ?? url.path
    }
    // For every file, device files too: whether this copy is iCloud's newest, and whether it has left this device.
    func facts(_ url: URL) -> (current: Bool?,sent: Bool?) {
        let path = path(url), here = try? Data(contentsOf:url)
        return lock.withLock { sent[path] == here ? (!old.contains(path),true) : (true,false) }
    }
    func sight(_ stage: Stage,_ looked: @escaping @Sendable () -> Void) -> CloudSight {
        CloudSight(signedIn:{ let now = stage.reaches(); if stage.isOpen { looked() }; return now },watch:{ queue,report in
            let (names,whole) = self.lock.withLock { () -> (Set<String>,Bool) in self.queue = queue; self.listener = report; return (self.names,self.whole) }
            report(names,whole)
            return { self.lock.withLock { self.listener = nil } }
        },copy:{ url in
            guard FileManager.default.fileExists(atPath:url.path) else { return .missing }
            return self.facts(url).current == false ? .older : .newest
        },fetch:{ _ in })
    }
}
// The keys that a vault ever had, in their order, also one that it had for a moment only: it is read again at every look of the
// app at iCloud. nil: iCloud was off.
private final class Trail: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Data?] = [], before: Data?
    func look(_ file: URL,_ read: () -> VaultBody?) {
        let bytes = try? Data(contentsOf:file)
        lock.withLock {
            guard bytes != before else { return }
            before = bytes
            let salt: Data? = read()?.sync?.salt
            if all.last != .some(salt) { all.append(salt) }
        }
    }
    func take() -> [Data?] { lock.withLock { defer { all = Array(all.suffix(1)) }; return all } }
    func forget() { lock.withLock { (all,before) = ([],nil) } }
}
private final class Latest: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: CloudFinding?
    var value: CloudFinding? { get { lock.withLock { kept } } set { lock.withLock { kept = newValue } } }
}
// The first answer of two: the work, or its time limit.
private final class Race<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: Result<T,Error>??, waiting: CheckedContinuation<Result<T,Error>?,Never>?
    func end(_ result: Result<T,Error>?) {
        let next: CheckedContinuation<Result<T,Error>?,Never>? = lock.withLock {
            guard answer == nil else { return nil }
            answer = .some(result)
            defer { waiting = nil }
            return waiting
        }
        next?.resume(returning:result)
    }
    func value() async -> Result<T,Error>? {
        await withCheckedContinuation { next in
            let now: Result<T,Error>?? = lock.withLock { if answer == nil { waiting = next }; return answer }
            if let now { next.resume(returning:now) }
        }
    }
}

final class KeySimulation: @unchecked Sendable {
    // MARK: The parts

    // iCloud itself. A file stays the same one when it is moved or changed.
    private struct File { var path: String, data: Data }
    // What a device has of it. `data`: nil while it is only named, by a placeholder in the folder or by iCloud's list alone.
    // `old`: iCloud has said that a newer copy exists.
    private struct Seen { var path: String, data: Data?, old = false, hidden = true }
    private struct Held { var data: Data? }
    private struct Secret: Equatable { var password: String, salt: Data, key: Data }
    private struct Saved { var files: [String:Data], settings: [String:Any], used: Data?, run: [Data] }

    private final class Device: @unchecked Sendable {
        let number: Int, keychain: Bool, sky: URL, home: URL, key = SymmetricKey(size:.bits256)
        let shelf = Shelf(), faces = Faces(), stage = Stage(), ticks = Ticks(), trail = Trail(), eye: Eye
        var settings: [String:Any] = [:], known: [Int:Seen] = [:], alive = true, waited = false
        var cloud: PhoneCloud!, service: DeviceVaultService!, visit: (any VaultSession)!, before: [PhoneCloud] = []
        // What happens in the middle of a change of the key: the vault has the new one, iCloud Keychain gets it, and nothing about it
        // is in iCloud Drive yet. Not before the change: the app first sends its own file, and refuses when that does not work.
        var midway: (() -> Void)?
        // The judge's own notes: the key it had last, the one that a person just chose, the unbroken row of changes that a person
        // made here up to the key it has now, what each of those replaced, and its accounts after the last step.
        var used: Data?, picked: Data?, run: [Data] = [], changed: [Data:Data] = [:], had: [UUID:String] = [:]
        init(_ number: Int,keychain: Bool) throws {
            (self.number,self.keychain) = (number,keychain)
            sky = try scratchFolder()
            home = try scratchFolder().appendingPathComponent("TouchOTP",isDirectory:true)
            eye = Eye(sky)
        }
        var file: URL { home.appendingPathComponent("vault.v1") }
        func saved() -> VaultBody? {
            guard let raw = try? readLimited(file), let envelope = try? JSONDecoder().decode(DeviceFile.self,from:raw) else { return nil }
            return try? DeviceVault.read(file,envelope:envelope,key:key)
        }
        var salt: Data? { saved()?.sync?.salt }
        var own: String? { (saved()?.sync?.device).map(SyncFolder.name) }
        func look() { trail.look(file) { saved() } }
        // The app starts: nothing that was only in memory is left.
        func start() {
            stage.end(after:nil)
            if let cloud { before.append(cloud) }
            let faces = FaceGuard(self.faces.store), key = key
            let keys = CloudKeys(load:{ CloudKey.load() },share:{ CloudKey.share($0) },all:{ CloudKey.all() },shareChanged:{ [weak self] state in defer { self?.midway?() }; return CloudKey.shareChanged(state) },forgetAll:{ CloudKey.forgetAll() })
            cloud = PhoneCloud(keys:keys,sight:eye.sight(stage,{ [weak self] in self?.look() }),clock:{ [ticks] in ticks.next() },pace:0.001,limit:5,faces:faces)
            service = DeviceVaultService(cloud:cloud,folder:home,check:DeviceCheck(name:{ "Face ID" },face:{ _ in { file in
                guard FileManager.default.fileExists(atPath:file.path) else { return (nil,DeviceFile(version:1,wrapped:Data("not a real key".utf8),peer:Data(repeating:4,count:65),box:Data()),key) }
                let raw = try readLimited(file)
                return (raw,try JSONDecoder().decode(DeviceFile.self,from:raw),key)
            } },passcode:{ _ in }),faces:faces,pins:nil,share:nil)
        }
    }

    // What a run begins with when its number says so.
    private enum Opening: UInt64, CaseIterable {
        case hops = 11, drawer, never, late, restored, typedNewest, twice = 18, missed, ownAway, removed, swapped, off, noteNever, asideAlone, setAside = 26, noteLate = 28, noteAlone, newest, oldCopy
        case bothLost = 7
        static func of(_ seed: UInt64) -> Opening? { seed % 10 == 7 ? .bothLost : Opening(rawValue:seed % 50) }
        var words: String {
            switch self {
            case .hops: return "a note in between away after a new start"
            case .drawer: return "a device from a drawer whose change came first"
            case .never: return "a listed file that never arrives"
            case .late: return "a late file with a key that is over"
            case .restored: return "a vault restored from an older copy"
            case .typedNewest: return "the newest key typed on a device whose own change lost"
            case .twice: return "a key changed while a device was off"
            case .missed: return "a connected device missed two changes"
            case .ownAway: return "a key changed while the device's own file was away"
            case .removed: return "a device removed before the key was changed"
            case .swapped: return "two devices that took each other's key"
            case .off: return "a late file beside a device that is off"
            case .noteNever: return "a note that was set aside and never arrives"
            case .asideAlone: return "a Start Over whose new key nobody kept, after a change that ended"
            case .setAside: return "a Start Over after two changes at once"
            case .noteLate: return "an old key typed before its note is here"
            case .noteAlone: return "a note that arrives alone"
            case .oldCopy: return "a key changed over an older copy of a file"
            case .newest: return "the newest key typed when its file never comes"
            case .bothLost: return "both changes of one device lost"
            }
        }
    }

    private var files: [Int:File] = [:], made = 0
    private var ring: [String:Data] = [:]           // iCloud Keychain of the account
    private var never: Set<String> = []             // names of files that iCloud lists and brings to no device
    private var firstStays = false                  // which of two notes about one key iCloud keeps: always the first, or any
    private var dice: Dice, devices: [Device] = [], secrets: [Secret] = [], words = 0
    private var written: [Secret] = []              // the keys that some device showed, so a person can have written them down
    private var gone: Set<UUID> = []                // the accounts that a person deleted somewhere
    private var acting: Device?
    private let opening: Opening?
    private(set) var log: [String] = [], counts: [String:Int] = [:], passed: [RunFault] = []
    private init(_ seed: UInt64) { dice = Dice(seed); opening = Opening.of(seed) }

    static func run(_ seed: UInt64) async -> (wrong: RunFault?,passed: [RunFault],log: [String],counts: [String:Int]) {
        let run = KeySimulation(seed)
        var wrong: RunFault?
        do { try await run.all() } catch let found as RunFault { wrong = found } catch { wrong = RunFault(check:"the runs",message:error.localizedDescription) }
        if wrong != nil || !run.passed.isEmpty { run.tell() }
        if !KeyRuns.stuck { for d in run.devices { run.release(d); for url in [d.sky,d.home.deletingLastPathComponent()] { try? FileManager.default.removeItem(at:url) } } }
        return (wrong,run.passed,run.log,run.counts)
    }
    private func say(_ d: Device?,_ text: String) { log.append((d.map { "device \($0.number): " } ?? "")+text) }
    private func count(_ what: String) { counts[what,default:0] += 1 }
    private func name(_ salt: Data?) -> String { salt.flatMap { salt in secrets.firstIndex { $0.salt == salt } }.map { "K\($0)" } ?? "no key" }
    // PAST=<name of a check>;<another one> looks past those faults, to see what else a run finds.
    private func fault(_ check: String,_ d: Device?,_ message: String) throws {
        let found = RunFault(check:check,message:(d.map { "device \($0.number), " } ?? "")+message)
        guard KeyRuns.past.contains(check) else { throw found }
        passed.append(found); say(d,"  FAULT \(check): \(message)")
    }
    private func broken(_ message: String) -> RunFault { RunFault(check:"the runs",message:message) }

    private func short(_ path: String) -> String {
        guard isNote(path) else { return path }
        let last = lastPart(path), key = secrets.first { last.hasPrefix(SyncFolder.noteName($0.salt)) }
        return folderOf(path)+"/note of "+name(key?.salt)+String(last.dropFirst(64))
    }
    // For whoever reads a failing run: what iCloud holds, with the key of each file, and which key each device has.
    private func tell() {
        for file in files.values.sorted(by:{ $0.path < $1.path }) where !file.path.contains("History/") {
            var has = name(Backup.salt(of:file.data))
            if file.path.contains("Keys/") { for key in secrets { if let next = KeyNote.open(file.data,key:SymmetricKey(data:key.key)) { has = name(key.salt)+" -> "+name(next) } } }
            say(nil,"  iCloud: \(short(file.path)) \(has)\(opened(file.data)?.off == true ? ", off" : "")")
        }
        say(nil,"  Keychain: \(ring.values.compactMap { try? JSONDecoder().decode(CloudKey.self,from:$0) }.map { name($0.salt) }.sorted())")
        for d in devices {
            let state = d.saved()?.sync, before = (state?.earlier ?? []).map { name($0.salt)+($0.changedHere == true ? " (changed here)" : "") }
            say(d,"  \(d.alive ? "" : "lost, ")\(d.own ?? "iCloud off") has \(name(state?.salt)), before \(before), its Keychain \(d.shelf.keys.map { name($0.salt) }), says \(d.settings["cloudTrouble"] ?? "nothing")")
            // What iCloud shows on this device, where it is not what iCloud holds.
            for (id,seen) in d.known.sorted(by:{ $0.value.path < $1.value.path }) where !seen.path.contains("History/") && (seen.data != files[id]?.data || seen.path != files[id]?.path) {
                say(d,"    sees \(short(seen.path)) \(seen.data.map { isNote(seen.path) ? "a note" : name(Backup.salt(of:$0)) } ?? "listed, not here")\(seen.old ? ", and that a newer copy exists" : "")")
            }
            for (id,file) in files.sorted(by:{ $0.value.path < $1.value.path }) where d.known[id] == nil && !file.path.contains("History/") { say(d,"    knows nothing of \(short(file.path))") }
        }
    }

    // MARK: iCloud between the devices

    private func url(_ d: Device,_ path: String) -> URL { d.sky.appendingPathComponent(path) }
    // The files in a device's folder by their plain names, a placeholder without data.
    private func disk(_ d: Device) throws -> [String:Held] {
        var all: [String:Held] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath:d.sky.path).sorted() {
            var folder: ObjCBool = false
            guard FileManager.default.fileExists(atPath:url(d,path).path,isDirectory:&folder), !folder.boolValue else { continue }
            let last = lastPart(path)
            if last.hasPrefix(".") {
                guard last.hasSuffix(".icloud") else { continue }
                let plain = (folderOf(path) as NSString).appendingPathComponent(String(last.dropFirst().dropLast(7)))
                if all[plain] == nil { all[plain] = Held(data:nil) }
            } else { all[path] = Held(data:try Data(contentsOf:url(d,path))) }
        }
        return all
    }
    private func isDevice(_ path: String) -> Bool { SyncFolder.deviceFile(path) == path }           // at the top
    private func isNote(_ path: String) -> Bool { folderOf(path).hasSuffix("Keys") }
    private func free(_ path: String) -> String { var n = 2; while files.values.contains(where:{ $0.path == path+" \(n)" }) { n += 1 }; return path+" \(n)" }
    private func opened(_ data: Data) -> SharedBody? {
        guard let salt = Backup.salt(of:data), let secret = secrets.first(where:{ $0.salt == salt }) else { return nil }
        return try? Backup.openShared(data,key:SymmetricKey(data:secret.key))
    }
    // The last word of the one device that writes a file. It may not take away the only copy of an account.
    private func write(_ id: Int,_ data: Data,by d: Device) throws {
        if isDevice(files[id]!.path), let before = opened(files[id]!.data), let after = opened(data) {
            var missing: [UUID:String] = [:]
            for each in before.accounts where !gone.contains(each.id) { missing[each.id] = each.site }
            for each in after.accounts { missing[each.id] = nil }
            if !missing.isEmpty { for other in devices where other.alive { for each in other.saved()?.accounts ?? [] { missing[each.id] = nil } } }
            if !missing.isEmpty { try fault("the only copy of an account is written over",d,"\(missing.values.sorted()) in its file with \(name(Backup.salt(of:files[id]!.data))), now with \(name(Backup.salt(of:data)))") }
        }
        files[id]!.data = data
    }
    private func add(_ path: String,_ data: Data,by d: Device) throws -> Int {
        if let there = files.sorted(by:{ $0.key < $1.key }).first(where:{ $0.value.path == path }) {
            if there.value.data == data { return there.key }
            guard isNote(path) else { try write(there.key,data,by:d); return there.key }
            // Two devices wrote a note about one key. One stays in the place, and the other one becomes its double.
            count("a double of a note")
            made += 1
            if firstStays || dice.chance(65) { files[made] = File(path:free(path),data:data); return made }
            files[made] = File(path:free(path),data:there.value.data); files[there.key]!.data = data
            return there.key
        }
        made += 1; files[made] = File(path:path,data:data); return made
    }
    // What this device did in its folder reaches iCloud.
    private func send(_ d: Device) throws {
        var now = try disk(d), next: [Int:Seen] = [:]
        let taken = Set(d.known.values.map(\.path))
        for (id,old) in d.known.sorted(by:{ $0.key < $1.key }) {
            if let there = now[old.path] {
                now[old.path] = nil
                guard let data = there.data, data != old.data else { next[id] = old; continue }
                // It was moved elsewhere meanwhile: the change goes with it, or stays at the old place.
                if files[id]?.path == old.path || files[id] != nil && dice.chance(50) { try write(id,data,by:d); next[id] = Seen(path:old.path,data:data) }
                else { next[try add(old.path,data,by:d)] = Seen(path:old.path,data:data) }
            } else if old.data == nil, !old.hidden { next[id] = old }
            else if let to = now.keys.sorted().first(where:{ !taken.contains($0) && now[$0]!.data == old.data && lastPart($0) == lastPart(old.path) }) {
                now[to] = nil
                if files[id] == nil { if let data = old.data { next[try add(to,data,by:d)] = Seen(path:to,data:data) }; continue }
                if let there = files.first(where:{ $0.key != id && $0.value.path == to }) {
                    if there.value.data == files[id]!.data { files[id] = nil; next[there.key] = Seen(path:to,data:old.data,old:old.old); continue }
                    files[id]!.path = free(to)
                } else { files[id]!.path = to }
                next[id] = Seen(path:to,data:old.data,old:old.old)
            } else { files[id] = nil }
        }
        for path in now.keys.sorted() { if let data = now[path]!.data { let id = try add(path,data,by:d); if next[id] == nil { next[id] = Seen(path:path,data:data) } } }
        d.known = next
        if d.keychain { for (place,data) in d.shelf.all where ring[place] == nil { ring[place] = data } }
        try list(d)
    }
    private func clear(_ d: Device,_ path: String) {
        for each in [path,placeholder(path)] { try? FileManager.default.removeItem(at:url(d,each)) }
        var folder = folderOf(path)
        while !folder.isEmpty, rmdir(url(d,folder).path) == 0 { folder = folderOf(folder) }
    }
    private func put(_ d: Device,_ id: Int,_ seen: Seen) throws {
        // The place can still be taken by one that is to be moved away, and that news has not arrived.
        if let other = d.known.first(where:{ $0.key != id && $0.value.path == seen.path }) { d.known[other.key] = nil }
        clear(d,seen.path)
        d.known[id] = seen
        guard seen.data != nil || seen.hidden else { return }
        try FileManager.default.createDirectory(at:url(d,folderOf(seen.path)),withIntermediateDirectories:true)
        if let data = seen.data { try data.write(to:url(d,seen.path)) } else { try Data("later".utf8).write(to:url(d,placeholder(seen.path))) }
    }
    // Some of what is new arrives, each file for itself, or all of it.
    private func bring(_ d: Device,all: Bool,only: ((String) -> Bool)? = nil) throws {
        var changes: [(Int,Seen)] = []
        let places = Set(d.known.values.map(\.path).filter(isNote))
        for id in Set(files.keys).union(d.known.keys).sorted() {
            let old: Seen? = d.known[id]
            if let only, !only(files[id]?.path ?? old!.path) { continue }
            guard let file = files[id] else {
                if all || dice.chance(60) { clear(d,old!.path); d.known[id] = nil }
                continue
            }
            if never.contains(lastPart(file.path)) {
                if let old, old.data == nil, old.path == file.path { continue }
                if let old { clear(d,old.path); d.known[id] = nil }
                changes.append((id,Seen(path:file.path,data:nil,hidden:file.path.contains("/") || dice.chance(50))))
            } else if let old, old.path == file.path, old.data == file.data { d.known[id]!.old = false }
            else if all || dice.chance(60) {
                if let old { clear(d,old.path); d.known[id] = nil }
                changes.append((id,Seen(path:file.path,data:file.data)))
            } else if let old { if old.data != nil, old.data != file.data, dice.chance(50) { d.known[id]!.old = true; count("an older copy of a file here") } }
            else if dice.chance(40) { changes.append((id,Seen(path:file.path,data:nil,hidden:file.path.contains("/") || dice.chance(60)))); count("a file that is listed and not here") }
        }
        for (id,seen) in changes { try put(d,id,seen) }
        // A note that was here leaves its place only because another one has it, so iCloud names that one at least.
        for (id,file) in files.sorted(by:{ $0.key < $1.key }) where d.known[id] == nil && places.contains(file.path) && !d.known.values.contains(where:{ $0.path == file.path }) {
            try put(d,id,Seen(path:file.path,data:nil))
        }
        try list(d)
    }
    // iCloud's own list on this device. Daily copies are never in it.
    private func list(_ d: Device) throws {
        let here = try disk(d)
        var names = Set(here.keys), old: Set<String> = [], sent: [String:Data] = [:]
        for seen in d.known.values {
            if seen.data == nil, !seen.hidden { names.insert(seen.path) }
            if seen.old { old.insert(seen.path) }
            sent[seen.path] = seen.data
        }
        d.eye.see(names:names.filter { !$0.contains("History/") },old:old,sent:sent)
        if acting == nil { d.eye.report() }
    }
    private func carry(_ d: Device,all: Bool = false,only: ((String) -> Bool)? = nil) throws {
        try send(d)
        try bring(d,all:all,only:only)
        d.eye.complete(all || dice.chance(85))
        d.eye.report()
        guard d.keychain else { return }
        for place in ring.keys.sorted() where d.shelf.all[place] != ring[place] && (all || dice.chance(50)) { d.shelf.put(place,ring[place]) }
    }
    // A file is not here anymore, and iCloud names it or not.
    private func hide(_ d: Device,_ path: String,named: Bool) throws {
        guard let id = d.known.first(where:{ $0.value.path == path })?.key else { throw broken("nothing to hide: \(path)") }
        clear(d,path); d.known[id] = nil
        if named { try put(d,id,Seen(path:path,data:nil)) }
        try list(d)
    }
    // Two devices wrote a note about this key, and iCloud keeps the one that names `next` in the place.
    private func keepNote(_ key: Secret,naming next: Secret) throws {
        let place = "Keys/"+SyncFolder.noteName(key.salt), notes = files.filter { $0.value.path == place || $0.value.path.hasPrefix(place+" ") }
        guard let there = notes.first(where:{ $0.value.path == place }), let wanted = notes.first(where:{ KeyNote.open($0.value.data,key:SymmetricKey(data:key.key)) == next.salt }) else {
            throw broken("\(notes.count) notes about \(name(key.salt)), none names \(name(next.salt))")
        }
        (files[there.key]!.data,files[wanted.key]!.data) = (wanted.value.data,there.value.data)
    }

    // MARK: One step on one device, with its own settings, Keychain and folder

    private func act<T>(_ d: Device,_ what: String,_ work: @escaping () async throws -> T) async throws -> T {
        if acting === d { return try await work() }
        guard acting == nil else { throw broken("two devices at once: \(what)") }
        acting = d
        Cloud.scratch = d.sky; CloudKey.shelf = d.shelf.view; Cloud.noteFacts = { d.eye.facts($0) }
        _ = UserDefaults.standard.exchange(d.settings)
        d.stage.open()
        let race = Race<T>()
        let task = Task {
            var result: Result<T,Error>
            do { result = .success(try await work()) } catch { result = .failure(error) }
            await d.visit?.finishSending()
            d.stage.close()
            for each in d.before+(d.cloud.map { [$0] } ?? []) { _ = await each.status() }       // a look that is still going on ends before the next device begins
            d.before = []
            race.end(result)
        }
        let limit = Task { try await Task.sleep(for:.seconds(30)); race.end(nil) }
        let result: Result<T,Error>? = await race.value()
        limit.cancel()
        guard let result else {
            task.cancel()
            KeyRuns.stuck = true                // it may still be at work, so nothing else can play in this process
            throw RunFault(check:"a visit never ends",message:"device \(d.number), \(what), keys \(d.trail.take().suffix(12).map { name($0) })")
        }
        d.settings = UserDefaults.standard.exchange([:]); Cloud.noteFacts = nil
        acting = nil
        try list(d)
        if case .failure(let found as RunFault) = result { throw found }
        try judge(d,what)
        return try result.get()
    }

    // MARK: The judge

    // What a device can see right now: files that are listed and not here count for nothing but `late`.
    private struct Sight {
        var tops: [(name: String,salt: Data,off: Bool)] = []
        var aside: Set<Data> = [], exist: Set<Data> = [], place: [Data:Data] = [:], notes: [Data:[Data]] = [:]
        var pending: Set<Data> = []         // keys whose note is listed and not here
        var missing = 0, late = false       // device files at the top that are not here, and whether anything is
    }
    private func sight(_ d: Device) throws -> Sight {
        var all: [String:Held] = try disk(d), found = Sight()
        for seen in d.known.values where seen.data == nil && !seen.hidden { all[seen.path] = Held(data:nil) }
        found.exist = Set(d.shelf.keys.map(\.salt))
        for (path,held) in all.sorted(by:{ $0.key < $1.key }) where !path.contains("History/") {
            let set = path.hasPrefix(SyncFolder.asidePrefix), left = path.hasPrefix(SyncFolder.leftPrefix)
            if SyncFolder.deviceFile(lastPart(path)) != nil {
                guard let data = held.data else { found.late = true; if isDevice(path) { found.missing += 1 }; continue }
                guard let salt = Backup.salt(of:data) else { continue }
                found.exist.insert(salt)
                if set { found.aside.insert(salt) }
                if !set, !left { found.tops.append((path,salt,opened(data)?.off == true)) }
            } else if isNote(path), let key = secrets.first(where:{ SyncFolder.noteName($0.salt) == lastPart(path) }) {
                guard let data = held.data else { found.late = true; found.pending.insert(key.salt); continue }
                guard let next = KeyNote.open(data,key:SymmetricKey(data:key.key)) else { continue }
                found.notes[key.salt,default:[]].append(next)
                if !set { found.place[key.salt] = found.place[key.salt] ?? next }
            }
        }
        return found
    }
    // Every key that came after this one, along the notes whose keys are in `reads`. nil: all of them.
    private func after(_ salt: Data,_ sight: Sight,reads: Set<Data>? = nil) -> Set<Data> {
        var been: Set<Data> = [salt], open: [Data] = [salt]
        while let now = open.popLast() {
            if let reads, !reads.contains(now) { continue }
            for next in sight.notes[now] ?? [] where been.insert(next).inserted { open.append(next) }
        }
        return been.subtracting([salt])
    }
    // Replaced for certain: a Start Over set it aside, or the notes lead from it to a key that is known to exist. Probably: they
    // lead to a key that is nowhere itself and was changed again, and a device file at the top has a key that none of them names.
    private func replaced(_ salt: Data,_ d: Device,_ sight: Sight) -> (certain: Bool,probably: Bool) {
        let state = d.saved()?.sync
        var reads = Set(d.shelf.keys.map(\.salt)).union(state?.earlierSalts ?? []).union([salt])
        if let own = state?.salt { reads.insert(own) }
        let line = after(salt,sight,reads:reads)
        if sight.aside.contains(salt) || !line.isDisjoint(with:sight.exist) { return (true,true) }
        let ends = line.filter { !reads.contains($0) && (sight.notes[$0] != nil || sight.pending.contains($0)) }
        let strange = Set(sight.tops.map(\.salt)).subtracting(line).subtracting([salt]).subtracting(sight.aside)
        return (false,!ends.isEmpty && !strange.isEmpty)
    }
    // Why a device may leave its key by itself. Forward: a note says that this key was changed. Back: of the row of changes that a
    // person made here, the earliest that lost decides: the note in its place names another device's key. Then only when a
    // device file that is here has that key or one after it, and no other device here still has this device's key.
    private func mayGo(_ d: Device,from: Data,to: Data,_ sight: Sight) -> Bool {
        if after(from,sight).contains(to) { return true }
        guard d.run.last == from else { return false }
        for (old,own) in zip(d.run,d.run.dropFirst()) {
            guard let won = sight.place[old], won != own else { continue }
            let line = after(won,sight).union([won]), others = sight.tops.filter { $0.name != d.own }
            return line.contains(to) && others.contains { line.contains($0.salt) } && !others.contains { $0.salt == from && !$0.off }
        }
        return false
    }
    // After every step: each key that the vault took since the last look, also one that it left again, and every account.
    private func judge(_ d: Device,_ what: String) throws {
        d.look()
        if let state = d.saved()?.sync { _ = note(state) }
        for salt in d.trail.take() where salt != d.used {
            let from = d.used
            d.used = salt
            guard let salt else { d.run = []; continue }
            guard secrets.contains(where:{ $0.salt == salt }) else { try fault("a key from nowhere",d,what); continue }
            if salt == d.picked { continue }            // a person's choice was judged when it was made
            let sight = try sight(d), now = replaced(salt,d,sight), step = "\(what): \(name(from)) to \(name(salt))"
            if now.certain || now.probably { try fault("a replaced key is taken by itself",d,step) }
            else if let from, !mayGo(d,from:from,to:salt,sight) { try fault("a device leaves its key without a reason",d,step) }
            d.run = []
        }
        d.picked = nil
        let now = Dictionary((d.saved()?.accounts ?? []).map { ($0.id,$0.site) },uniquingKeysWith:{ a,_ in a })
        let missing = d.had.filter { now[$0.key] == nil && !gone.contains($0.key) }.values.sorted()
        d.had = now
        if !missing.isEmpty { try fault("an account is gone that nobody deleted",d,"\(what): \(missing)") }
    }
    private func note(_ state: SyncState) -> Secret {
        if let known = secrets.first(where:{ $0.salt == state.salt }) { return known }
        let key = state.key ?? (try! Backup.derive(state.password,salt:state.salt)).withUnsafeBytes { Data($0) }
        secrets.append(Secret(password:state.password,salt:state.salt,key:key))
        return secrets.last!
    }
    private func key(_ d: Device) -> Secret? { d.saved()?.sync.map(note) }
    private func has(_ d: Device,_ key: Secret?,_ check: String) throws {
        let now = self.key(d)
        if now != key { try fault(check,d,"has \(name(now?.salt)), not \(name(key?.salt))") }
    }
    // A connected device may not wait for good. Everything has arrived but `never`, and the two minutes are over. The one exception
    // is its own file in a folder of a Start Over.
    private func judgeWait(_ d: Device,_ status: CloudStatus) throws {
        let waits = [CloudText.gathering,CloudText.asideWaits,CloudText.downloading,CloudWords.downloading,Cloud.waiting,Cloud.ownNever]
        guard let problem = status.problem, waits.contains(problem), let own = d.own, !never.contains(own) else { return }
        try fault("a connected device waits for good",d,problem)
    }

    // MARK: What a person does on one device

    private func open(_ d: Device) async throws {
        do { d.visit = try await d.service.open("Open TouchOTP") } catch let changed as FaceChanged {
            // The Recovery Key at the door, or another way in.
            if dice.chance(50), let own = key(d) { d.visit = try await changed.gate.enter(own.password) } else { d.faces.trustForVault(); d.visit = try await d.service.open("Open TouchOTP") }
        } catch LockProblem.newFaceWaits { d.faces.trustForVault(); d.visit = try await d.service.open("Open TouchOTP") }
    }
    private func start(_ d: Device) async throws {
        release(d)
        try await act(d,"a start of the app") { d.start(); try await self.open(d) }
    }
    @discardableResult private func sync(_ d: Device,lock: Bool = false) async throws -> CloudStatus {
        let status = try await act(d,"a visit to iCloud") { () -> CloudStatus in
            if lock { try await self.open(d) }
            _ = await d.visit.refresh()
            await d.visit.finishSending()
            return await d.cloud.status()
        }
        say(d,"visit: \(name(d.salt))\(status.problem.map { ", "+$0.prefix(60) } ?? "")\(status.asks.map { ", asks "+$0 } ?? "")\(status.strangers > 0 ? ", strangers \(status.strangers)" : "")")
        return status
    }
    private func goes(_ d: Device) async throws { try await sync(d); try send(d) }
    private func comes(_ d: Device) async throws { try carry(d,all:true); try await goes(d) }
    // The app stays open for more than two minutes. It looks at iCloud every few seconds, and reads it only when there is news.
    private func stay(_ d: Device) async throws -> CloudStatus {
        let from = d.ticks.now
        let status = try await act(d,"the app stays open") { () -> CloudStatus in
            var status = await d.cloud.status()
            for _ in 0..<45 {
                if status.news { _ = await d.visit.refresh(); await d.visit.finishSending() }
                _ = d.ticks.next()
                status = await d.cloud.status()
            }
            return status
        }
        say(d,"stays open for \((d.ticks.now-from)*3) s: \(name(d.salt))\(status.problem.map { ", "+$0.prefix(60) } ?? "")")
        return status
    }
    private func save(_ d: Device) async throws {
        words += 1
        let site = "Site \(words)"
        _ = try await act(d,"an account added") { try await d.visit.add(demoAccount(site)) }
        say(d,"adds \(site)"); count("an account added")
    }
    private func edit(_ d: Device) async throws {
        guard let old = dice.pick((d.saved()?.accounts ?? []).sorted { $0.site < $1.site }) else { return }
        words += 1
        var new = old
        new.notes = "words \(words)"
        let changed = new
        _ = try await act(d,"an account edited") { try await d.visit.replace(old,with:changed) }
        say(d,"edits \(old.site)"); count("an account edited")
    }
    @discardableResult private func delete(_ d: Device) async throws -> Account? {
        guard let account = dice.pick((d.saved()?.accounts ?? []).sorted { $0.site < $1.site }) else { return nil }
        gone.insert(account.id)
        let good = dice.chance(40)
        try await act(d,"an account deleted") {
            _ = try await d.visit.remove(account)
            if good { _ = try await d.visit.erase([account.id]) }
        }
        say(d,"deletes \(account.site)\(good ? " for good" : "")"); count("an account deleted")
        return account
    }
    private func turnOff(_ d: Device) async throws {
        try await act(d,"turning iCloud off") { try await d.visit.disconnect() }
        say(d,"turns iCloud off"); count("iCloud turned off")
    }
    // Settings offers it on a connected device that is not asked for a key. nil: it was refused.
    @discardableResult private func change(_ d: Device,ends: Bool = false,how given: Int? = nil) async throws -> Secret? {
        guard let old = d.salt else { return nil }
        let how = given ?? (ends ? dice.below(3) : -1), looks = dice.below(4), own = d.own!
        let device = d.saved()!.sync!.device
        let refused: String? = try await act(d,"a change of the key") {
            if await d.cloud.status().asks == "both" { Cloud.note(asks:nil) }          // the person looks at the key first
            guard await d.cloud.status().asks == nil else { return "the page asks for a key" }
            d.midway = {
                if how == 0 { d.stage.end(after:looks) }
                if how == 1 { self.hold(d,[own]) }                                      // the note is written, and this file is not
                if how == 2 { self.hold(d,Cloud.folderOf(d.sky).copies(device).map { "History/"+$0.lastPathComponent }) }
            }
            defer { d.midway = nil }
            do { _ = try await d.visit.changeKey() } catch { return error.localizedDescription }
            guard let new = d.salt else { return "nothing" }
            (d.run,d.picked) = ((d.run.last == old ? d.run : [old])+[new],new)
            d.changed[old] = new
            return nil
        }
        if let refused { say(d,"may not change the key: \(refused.prefix(60))"); count("a change of the key refused"); release(d); d.stage.end(after:nil); return nil }
        let new = key(d)!
        written.append(new)
        say(d,"changes the key to \(name(new.salt))"); count("a key changed")
        if ends {
            // In the middle only when its own file still has the key before.
            let half = Cloud.salt(url(d,own)) == old
            say(d,half ? "  and the app ends in the middle" : "  and the app ends right after it"); count(half ? "the app ended while the key changed" : "the app ended after a change of the key")
            try await start(d)
        }
        return new
    }
    // Files that cannot be moved or written over, until `release`.
    private func hold(_ d: Device,_ paths: [String]) {
        for path in paths { try? FileManager.default.setAttributes([.immutable:true],ofItemAtPath:url(d,path).path) }
    }
    private func release(_ d: Device) {
        for path in (try? FileManager.default.subpathsOfDirectory(atPath:d.sky.path)) ?? [] { try? FileManager.default.setAttributes([.immutable:false],ofItemAtPath:url(d,path).path) }
    }

    // The page that connects. It stays open while the person acts. `patient`: more than two minutes pass before that.
    private func page(_ d: Device,patient: Bool,_ body: @escaping (CloudFinding) async throws -> Void) async throws {
        d.eye.complete(true); d.eye.report()
        let from = d.ticks.now, latest = Latest(), search = d.cloud.search()
        let reader = Task { for await each in search { latest.value = each } }
        defer { reader.cancel() }
        while d.ticks.now <= from+46 {
            if !patient, let now = latest.value, !now.waits { break }
            try await Task.sleep(for:.milliseconds(1))
        }
        d.waited = d.ticks.now > from+46
        let finding = latest.value ?? .looking
        say(d,"page says \(finding)\(d.waited ? " after two minutes" : "")")
        if d.waited, finding.waits { try fault("the page waits for good",d,"it says \(finding.title)") }
        try await body(finding)
    }
    // Get My Accounts: a key that was replaced and opens a device file at the top gives its accounts and connects nothing. This is
    // the one place that asks for it, with what join threw, as the page does behind its question. False: there is no way on.
    private func getMyAccounts(_ d: Device,_ refusal: Error) async throws -> Bool {
        guard let old = refusal as? OldKey else { return false }
        _ = try await d.visit.getOldAccounts(old,while:StepPass())
        return true
    }
    // What it has to bring, worked out here apart from the app: the accounts in all of these files that none of them has deleted
    // since, without those that are in the list or in the Trash here, by ID and by setup key.
    private func missing(_ files: [SharedBody],_ d: Device) -> [Account] {
        guard let mine = d.saved() else { return files.flatMap(\.accounts) }
        var newest: [UUID:(Account,Mark)] = [:], removed: [UUID:Mark] = [:]
        for file in files {
            for each in file.accounts { let mark = file.marks[each.id] ?? Mark(count:0,device:UUID()); if newest[each.id].map({ $0.1 < mark }) ?? true { newest[each.id] = (each,mark) } }
            for (id,mark) in file.gone { removed[id] = max(removed[id] ?? mark,mark) }
        }
        let here: [Account] = mine.accounts+mine.trash.values.compactMap(\.account), ids = Set(here.map(\.id)).union(mine.trash.keys), keys = Set(here.map(\.token.key))
        return newest.values.filter { each,mark in removed[each.id].map { $0 < mark } ?? true }.map(\.0).filter { !ids.contains($0.id) && !keys.contains($0.token.key) }
    }

    // nil: one touch, with the key from iCloud Keychain. True: connected.
    private func connect(_ d: Device,_ typed: Secret?,again: Bool = false) async throws -> Bool {
        let how = typed == nil ? "by one touch" : "typed", mine = d.salt
        var state: SyncState
        do { state = try await d.cloud.join(password:typed?.password) } catch {
            say(d,"  \(typed.map { name($0.salt) } ?? "one touch"): \(error.localizedDescription.prefix(70))")
            // "Try again in a minute": a note about a key gets its two minutes from when that key is typed. The page stays open.
            if typed != nil, d.waited, !again, error.localizedDescription == CloudWords.downloading {
                let from = d.ticks.now
                while d.ticks.now <= from+46 { try await Task.sleep(for:.milliseconds(1)) }
                count("typed again after two more minutes")
                return try await connect(d,typed,again:true)
            }
            if let typed { try await judgeRefusal(d,typed,error) }
            return false
        }
        let secret = note(state), sight = try sight(d), now = replaced(secret.salt,d,sight)
        if secret.salt != mine {
            if now.certain || now.probably { try fault("a replaced key connects",d,"\(name(secret.salt)), \(how), replaced \(now.certain ? "for certain" : "probably")") }
            if sight.pending.contains(secret.salt) { try fault("a key connects while its note is on its way",d,"\(name(secret.salt)), \(how)") }
            if typed == nil, let new = d.changed[secret.salt], sight.notes[secret.salt] == nil { try fault("a change of the key is forgotten",d,"\(name(secret.salt)) connects by one touch after it was changed here to \(name(new))") }
            (d.picked,d.run) = (secret.salt,[])
        }
        if mine == nil { state.device = dice.uuid() }
        _ = try await d.visit.connect(state)
        written.append(secret)
        say(d,"connects with \(name(secret.salt)), \(how)"); count(typed == nil ? "connected with one touch" : "connected with a typed key")
        return true
    }
    private func judgeRefusal(_ d: Device,_ typed: Secret,_ refusal: Error) async throws {
        let sight = try sight(d), own = d.own, now = replaced(typed.salt,d,sight), old = now.certain || now.probably
        let opens = sight.tops.filter { $0.salt == typed.salt && $0.name != own }
        if sight.late, !d.waited { return }             // something is on its way, and the two minutes are not over
        let said = "\(name(typed.salt)), typed: \(refusal.localizedDescription.prefix(90))"
        if own == nil, !opens.isEmpty {
            let wanted = missing(try opens.compactMap { opened(try Data(contentsOf:url(d,$0.name))) },d), before = d.saved()?.accounts ?? []
            guard try await getMyAccounts(d,refusal) else {
                try fault("a key that opens a file is refused",d,"\(said) It opens \(opens.count) files, and \(wanted.map(\.site).sorted()) of them are missing here")
                return
            }
            count("Get My Accounts"); if !wanted.isEmpty { count("Get My Accounts brought something") }
            let after = d.saved()?.accounts ?? []
            say(d,"gets \(after.count-before.count) accounts with \(name(typed.salt)), which was replaced")
            if d.salt != nil || Set(after) != Set(before+wanted) || after.count != before.count+wanted.count {
                try fault("Get My Accounts brings the wrong accounts",d,"iCloud is \(d.salt == nil ? "off" : "on"), had \(before.map(\.site).sorted()), has \(after.map(\.site).sorted()), should have brought \(wanted.map(\.site).sorted())")
            }
        } else if own != nil, typed.salt != d.salt, !opens.isEmpty, !old, !sight.pending.contains(typed.salt) { try fault("a key that opens a file is refused",d,"on a connected device, \(said)") }
        // The newest key, whose only file never comes: every file at the top is missing or has a key that was changed.
        if d.waited, sight.missing > 0, d.shelf.has(typed.salt), typed.salt != d.salt, !old, !sight.pending.contains(typed.salt), sight.tops.allSatisfy({ replaced($0.salt,d,sight).certain }) {
            try fault("the newest key is refused",d,said)
        }
    }
    // The page says that something is to be done on another device, not here.
    private func elsewhere(_ status: CloudStatus) -> Bool { status.problem?.contains("Open TouchOTP there") == true }
    // What the other connected devices show in Settings, those first that ask for nothing.
    private func shown(_ d: Device) async throws -> [Secret] {
        var calm: [Secret] = [], asking: [Secret] = []
        for other in devices where other !== d && other.alive {
            guard let key = key(other) else { continue }
            let status = try await act(other,"a look at its key") { await other.cloud.status() }
            if status.asks != nil, status.asks != "both" { asking.append(key) } else if status.problem == nil || elsewhere(status) { calm.insert(key,at:0) } else { calm.append(key) }
        }
        return (calm+asking).reduce(into:[]) { all,key in if !all.contains(key) { all.append(key) } }
    }
    // Settings and the page that connects, as a person reads them. `wise`: somebody who does what the pages say and has every key
    // that was ever shown. `typing`: these keys first. `touch`: only the one touch.
    private func answer(_ d: Device,wise: Bool,typing: [Secret] = [],touch: Bool = false) async throws {
        let status = try await act(d,"a look at Settings") { await d.cloud.status() }, on = d.salt != nil
        let asks = status.asks != nil && status.asks != "both", reconnect = status.strangers > 0 || status.problem == CloudWords.split
        if status.asks == "both" { try await act(d,"its key is shown") { Cloud.note(asks:nil) } }
        guard !on || asks || reconnect || !typing.isEmpty else { if wise, status.stillOld > 0 { try await removeLost(d) }; return }
        if wise, on, !asks, typing.isEmpty, elsewhere(status), devices.contains(where:{ $0.alive && $0.salt != nil && $0.salt != d.salt }) { return }
        // Every device in use shows this key already, so the other files are from devices that nobody uses.
        if wise, on, !asks, typing.isEmpty, devices.allSatisfy({ !$0.alive || $0.salt == nil || $0.salt == d.salt }) { try await removeLost(d); return }
        var keys = typing
        if !touch {
            if typing.isEmpty, !wise, dice.chance(on ? 30 : 60), let old = dice.pick(written) { keys.append(old) }
            for key in try await shown(d)+(wise ? written.reversed() : []) where !keys.contains(key) { keys.append(key) }
        }
        let list = keys, first = typing.isEmpty ? nil : typing.first, patient = wise || dice.chance(30), alone = !devices.contains { $0 !== d && $0.alive && $0.salt != nil }
        let begins = wise ? alone || on == false : dice.chance(40)
        var done = false
        try await act(d,"the page that connects") {
            try await self.page(d,patient:patient) { finding in
                switch finding {
                case .ready:
                    if first != nil { for key in list { if try await self.connect(d,key) { done = true; return } } }
                    done = try await self.connect(d,nil)
                case .needsPassword, .missing, .unproven, .asksPassword:
                    for key in list where key.salt != d.salt || !on { if try await self.connect(d,key) { done = true; return } }
                    if !on, begins, !touch { done = try await self.startOver(d) }
                case .nothing:
                    guard !on, wise || begins else { return }
                    let made = try await d.cloud.startNew(noOtherDevice:true)
                    done = try await self.begin(d,made)
                    self.say(d,"begins a new iCloud copy with \(self.name(made.salt))"); self.count("a new copy begun")
                case .looking, .downloading, .off: break
                }
            }
        }
        guard on, !done, wise || dice.chance(20) else { return }
        if reconnect || status.stillOld > 0 { try await removeLost(d) }
        if asks, wise || dice.chance(50) { try await turnOff(d) }           // nobody has the key that it asks for
    }
    // As AppModel does it: the vault takes the new key, then iCloud Keychain gets it.
    private func begin(_ d: Device,_ made: SyncState) async throws -> Bool {
        let secret = note(made)
        var state = made
        if d.salt == nil { state.device = dice.uuid() }
        (d.picked,d.run) = (secret.salt,[])
        _ = try await d.visit.connect(state)
        await d.cloud.shareChanged(state)
        written.append(secret)
        return true
    }
    private func removeLost(_ d: Device) async throws {
        let living = Set(devices.filter(\.alive).compactMap(\.own))
        let old = try await act(d,"the Devices page") { () -> Int in
            let lost = await d.visit.devices().filter { !$0.isThis && !living.contains($0.file) }
            for each in lost { try await d.visit.removeDevice(each) }
            return lost.count
        }
        if old > 0 { say(d,"removes \(old) devices that nobody uses"); count("a lost device removed") }
    }
    // Start Over in iCloud, on the page that asks for a key. A move can fail, and then everything goes back, or some of it stays,
    // or the folder keeps its name. The app can end before the new key is kept, and the vault can refuse it.
    private func startOver(_ d: Device) async throws -> Bool {
        let how = dice.below(10), at = dice.below(3), stays = Set((0..<8).filter { _ in dice.chance(50) }), keeps = dice.chance(20)
        let order = (try disk(d).keys.filter(isDevice).sorted())+["History","Keys"]
        nonisolated(unsafe) var moved = 0
        if how < 5 {
            if at == 0 { hold(d,order) }
            Cloud.movedAside = { _ in
                moved += 1
                guard moved == at else { return }
                self.hold(d,Array(order.dropFirst(moved)))
                guard how > 2, let folder = Cloud.folder.asideFolders().last?.lastPathComponent else { return }
                if keeps { self.hold(d,[folder]) } else { self.hold(d,order.prefix(moved).enumerated().filter { stays.contains($0.offset) }.map { folder+"/"+$0.element }) }
            }
        }
        defer { Cloud.movedAside = nil; release(d) }
        do {
            let made = try await d.cloud.startOver(), secret = note(made)
            if how == 5 { say(d,"starts over, and the app ends before \(name(secret.salt)) is kept"); count("the app ended in a Start Over"); d.start(); try await open(d); return false }
            if how == 6 { _ = await d.cloud.undoStartOver(); say(d,"a Start Over is taken back"); count("a Start Over that did not finish"); return false }
            _ = try await begin(d,made)
            say(d,"starts over with \(name(secret.salt))"); count("a Start Over")
            return true
        } catch {
            say(d,"a Start Over fails: \(error.localizedDescription.prefix(70))"); count("a Start Over that did not finish")
            if how >= 5, d.waited, error.localizedDescription == CloudText.downloading { try fault("Start Over waits for good",d,"after two minutes: \(error.localizedDescription)") }
            if !Cloud.folder.leftFolders().isEmpty { count("a Not Put Back folder") }
            return false
        }
    }

    // MARK: What a run can begin with. Left to chance each of these comes together once in hundreds of runs.

    private func theChanged(_ d: Device) async throws -> Secret {
        guard let new = try await change(d) else { throw broken("device \(d.number) may not change the key") }
        return new
    }
    private func begin(with opening: Opening,_ first: Secret) async throws {
        let (a,b) = (devices[0],devices[1]), c = devices.count > 2 ? devices[2] : devices[1]
        count(opening.words)
        switch opening {
        // B's change lost to A's, which was changed twice more, and B followed. Then a note in between is away after a new start.
        case .hops:
            _ = try await theChanged(b)
            let k1 = try await theChanged(a); try await goes(a)
            try await comes(c); try has(c,k1,"the newest key is not taken")
            for _ in 0..<2 { _ = try await theChanged(a); try await goes(a); try await comes(b); try has(b,key(a),"the newest key is not taken") }
            let k3 = key(b)
            // Nor is A's file here, so nobody else shows that B's key is the right one.
            try hide(b,"Keys/"+SyncFolder.noteName(k1.salt),named:false); try hide(b,a.own!,named:true)
            for _ in 0..<3 { try await start(b); try await sync(b); try has(b,k3,"a device goes back") }
        // A made its change first and was in a drawer. B changed the key three times, and C followed.
        case .drawer:
            let k1 = try await theChanged(a)
            for _ in 0..<3 { _ = try await theChanged(b); try await goes(b); try await comes(c); try has(c,key(b),"the newest key is not taken") }
            let last = key(b)
            try await goes(a); try keepNote(first,naming:k1)
            for _ in 0..<3 { try await comes(b); try has(b,last,"a device leaves those that followed it") }
        // C is lost, its file is listed and never arrives. Then the key is typed on a new device, or nobody has it.
        case .never:
            try await save(c); try await comes(c); for d in [a,b] { try await comes(d) }
            c.alive = false; never = [c.own!]; say(c,"is lost, and its file does not arrive anymore")
            let new = try await newDevice()
            try carry(new,all:true)
            if dice.chance(50) { try await answer(new,wise:true,typing:[first]) } else { a.alive = false; written = []; say(nil,"nobody has the key"); try await turnOff(b); try await answer(new,wise:true) }
            try send(new)
        // C took B's key, which lost to A's, and is lost. Its file comes when that key is over.
        case .late:
            _ = try await theChanged(b); try await goes(b); try await comes(c); try has(c,key(b),"the newest key is not taken")
            let own = c.own!; files = files.filter { $0.value.path != own }
            let won = try await theChanged(a); try await goes(a); try keepNote(first,naming:won)
            for _ in 0..<3 { try await comes(b); try await comes(a) }
            try has(b,won,"the newest key is not taken")
            try await lateFile(c,to:b)
        // The key was changed after A's vault was copied, and an account that only A's file in iCloud has came after that.
        case .restored:
            let copy = try copy(a), new = try await theChanged(a)
            try await goes(a); try await save(a); try send(a)
            try await restore(a,copy)
            if dice.chance(70) { a.shelf.put(Shelf.entry(new.salt),nil) }       // iCloud Keychain has not brought it back yet
            count("a restored vault whose new key is \(a.shelf.has(new.salt) ? "" : "not ")in iCloud Keychain")
            try await goes(a)
        // B's change lost to A's, A changed again, and a person types that key on B. Then iCloud Keychain brings the one in between.
        case .typedNewest:
            let k1 = try await theChanged(a); _ = try await theChanged(b); try await goes(a); try await goes(b)
            let k2 = try await theChanged(a); try await goes(a)
            try await comes(b); try await answer(b,wise:false,typing:[k2]); try has(b,k2,"the newest key is not taken")
            b.shelf.put(Shelf.entry(k1.salt),try JSONEncoder().encode(CloudKey(password:k1.password,salt:k1.salt)))
            for _ in 0..<3 { try await comes(b); try has(b,k2,"a person's choice of a key is undone") }
        // No iCloud Keychain. B turned iCloud off, A changes the key two times, or once, and the old one is typed on B or a new device.
        case .twice:
            try await turnOff(b); try send(b)
            if dice.chance(50) { try await edit(c); try await save(c); try await comes(c) }
            for _ in 0..<(dice.chance(60) ? 2 : 1) { _ = try await theChanged(a); try await goes(a) }
            let who = dice.chance(40) ? try await newDevice() : b
            if who === b, dice.chance(70) { try await delete(b); count("an account deleted before an old key is typed") }
            try carry(who,all:true); try await answer(who,wise:false,typing:[first]); try send(who)
        // The same with iCloud Keychain, on a device that stays connected and is not opened meanwhile.
        case .missed:
            for _ in 0..<2 { _ = try await theChanged(a); try await goes(a) }
            try await comes(b); try has(b,key(a),"the newest key is not taken")
        // The key is changed while A's own file is away, so no note tells of it. Then iCloud is turned off there and on again.
        case .ownAway:
            try hide(a,a.own!,named:true)
            guard try await change(a) != nil else { return }        // refused until the file is here: that is one way to be right
            try await sync(a); try await turnOff(a)
            try carry(a,all:true); try await answer(a,wise:false,touch:true); try send(a)
        // B's file was removed on A, and then the key was changed there. iCloud Keychain does not bring it to B.
        case .removed:
            let own = b.own!
            try await act(a,"a device removed") { for each in await a.visit.devices() where each.file == own { try await a.visit.removeDevice(each) } }
            try send(a); _ = try await theChanged(a); try await goes(a)
            for _ in 0..<2 { try await comes(b) }
            try judgeWait(b,try await stay(b))
        // Two devices each began a copy of their own, and then each took the other's key at the same moment. C turned iCloud off with
        // the first one, so its file keeps that key alive.
        case .swapped:
            try await turnOff(c); try send(c)
            for d in [a,b] { let own = key(d)!; d.shelf.put(Shelf.entry(own.salt),try JSONEncoder().encode(CloudKey(password:own.password,salt:own.salt))) }       // each entry has a name of its own
            for _ in 0..<2 { for d in [a,b] { try await comes(d) } }
            for d in [a,b] { try await answer(d,wise:false,touch:true) }
            for d in [a,b] { try send(d) }
            for _ in 0..<2 { for d in [a,b] { try await comes(d) } }
            for d in [a,b] where a.salt != b.salt {
                let status = try await stay(d)
                if status.problem == nil, status.asks == nil, status.strangers == 0 { try fault("two keys are in use and nothing is said",d,"\(name(a.salt)) and \(name(b.salt))") }
            }
        // C turned iCloud off with the old key. A changed it and B followed, so the old key is over. A device whose file was away all
        // the time sends one with the old key.
        case .off:
            let drawer = devices[3], own = drawer.own!
            files = files.filter { $0.value.path != own }
            try await turnOff(c); try send(c)
            _ = try await theChanged(a); try await goes(a)
            for _ in 0..<3 { try await comes(b); try await comes(a) }
            try has(b,key(a),"the newest key is not taken")
            try await lateFile(drawer,to:a)
        // B took A's new key, and its own file with it did not reach iCloud. A changed it again, and C started over. The note about B's
        // key is in that folder and never arrives.
        case .noteNever:
            try await turnOff(c); try send(c)
            let k1 = try await theChanged(a); try await goes(a)
            try carry(b,all:true); try await sync(b); try has(b,k1,"the newest key is not taken")
            for (path,held) in try disk(b) { if let id = b.known.first(where:{ $0.value.path == path })?.key { b.known[id]!.data = held.data } }
            _ = try await theChanged(a); try await goes(a)
            try carry(c,all:true)
            let made = try await act(c,"a Start Over") { () -> Bool in try await self.begin(c,try await c.cloud.startOver()) }
            guard made else { throw broken("no Start Over") }
            try send(c); say(c,"starts over with \(name(c.salt))"); count("a Start Over")
            never = [SyncFolder.noteName(k1.salt)]
            for _ in 0..<2 { try await comes(b) }
            try judgeWait(b,try await stay(b))
        // A changes the key, and the app ends before its own file is written with it. B, which turned iCloud off, starts over, the
        // app ends before the new key is kept, and B is not opened again. A's file is set aside with the old key, and nothing is at the top.
        case .asideAlone:
            try await turnOff(b); try send(b)
            guard let new = try await change(a,ends:true,how:1) else { throw broken("the key was not changed") }
            try send(a)
            let note = files.values.first { $0.path == "Keys/"+SyncFolder.noteName(first.salt) }, file = files.values.first { $0.path == a.own }
            guard let note, KeyNote.open(note.data,key:SymmetricKey(data:first.key)) == new.salt, let file, Backup.salt(of:file.data) == first.salt else { throw broken("the change is not half done") }
            try carry(b,all:true)
            _ = try await act(b,"a Start Over that ends") { try await b.cloud.startOver() }
            try send(b); b.alive = false; say(b,"starts over, the app ends before the new key is kept, and it is lost"); count("the app ended in a Start Over")
            for _ in 0..<2 { try await comes(a) }
            try judgeWait(a,try await stay(a))
        // A and B changed the key at the same moment and A's note counts. B has not seen it. C starts over, and the app ends before
        // the notes are moved, so they stay at the top.
        case .setAside:
            try await turnOff(c); try send(c)
            _ = try await theChanged(a); _ = try await theChanged(b); try await goes(a); try await goes(b)
            try carry(c,all:true)
            try await act(c,"a Start Over that ends") {
                guard let folder = try Cloud.setAsideAll() else { throw self.broken("nothing to set aside") }
                try FileManager.default.moveItem(at:self.url(c,folder+"/Keys"),to:self.url(c,"Keys"))
            }
            try send(c); try await start(c); count("the app ended in a Start Over")
            try carry(c,all:true); try await answer(c,wise:true); try send(c)
            guard let new = key(c) else { return }
            try await comes(b); try await answer(b,wise:false,typing:[new]); try send(b); try has(b,new,"the newest key is not taken")
            for _ in 0..<3 { try await comes(b); try has(b,new,"a person's choice of a key is undone") }
        // The old key is typed on a device whose iCloud names the note about it and has not brought it.
        case .noteLate:
            try await turnOff(c); try send(c)
            _ = try await theChanged(a); try await goes(a)
            never = [SyncFolder.noteName(first.salt)]
            try carry(c,all:true); try await answer(c,wise:false,typing:[first]); try send(c)
        // Only the note arrives, and the app is open on B.
        case .noteAlone:
            try await comes(b)
            let new = try await theChanged(a); try await goes(a)
            for (place,data) in ring { b.shelf.put(place,data) }
            try carry(b,all:true,only:{ $0.hasPrefix("Keys/") })
            _ = try await stay(b); try has(b,new,"a note that arrives alone starts no visit")
        // A changed the key, and its file does not arrive on C. There a person types the old key, and then the newest.
        case .newest:
            try await turnOff(c); try send(c); b.alive = false; say(b,"is lost")
            let new = try await theChanged(a); try await goes(a); try send(a)
            never = [a.own!]
            try carry(c,all:true)
            c.shelf.put(Shelf.entry(new.salt),try JSONEncoder().encode(CloudKey(password:new.password,salt:new.salt)))
            try await answer(c,wise:true,typing:dice.chance(50) ? [first,new] : [new]); try send(c)
        // B turned iCloud off, and then its vault came back from a copy older than that. It is on again with the old key and edits. A
        // still has B's file that says off, knows that a newer copy exists, and changes the key. That is not settled yet, so what B
        // did counts when its file arrives.
        case .oldCopy:
            let copy = try copy(b)
            try await turnOff(b); try send(b); try await comes(a)
            try await restore(b,copy); try carry(b,all:true); try await goes(b)
            guard let old = b.saved()?.accounts.first(where:{ !gone.contains($0.id) }) else { throw broken("no account") }
            try await act(b,"an account edited") { var new = old; new.notes = "after the copy"; _ = try await b.visit.replace(old,with:new) }
            try send(b); say(b,"edits \(old.site)")
            guard let file = a.known.first(where:{ $0.value.path == b.own })?.key, a.known[file]!.data != files[file]?.data else { throw broken("no newer copy") }
            a.known[file]!.old = true; try list(a)
            _ = try await theChanged(a); for _ in 0..<3 { try await goes(a) }
            try await comes(a)
            if a.saved()?.accounts.first(where:{ $0.id == old.id })?.notes != "after the copy" { try fault("an edit made with the old key is not taken",a,"\(old.site), and nobody else has the new key") }
        // Both changes of one device lost, each to one that was changed again. B changes K0 and its new key once more, A changes K0
        // two times, and C, which had taken B's first, changes that two times. iCloud keeps the notes of A and C.
        case .bothLost:
            let m = try await theChanged(b); try await goes(b); try await comes(c); try has(c,m,"the newest key is not taken")
            _ = try await theChanged(b)                                         // iCloud hears of it later
            var won: [Int:Secret] = [:]
            for each in dice.chance(50) ? [a,c] : [c,a] { for n in 0..<2 { let new = try await theChanged(each); if n == 0 { won[each.number] = new }; try await goes(each) } }
            try keepNote(first,naming:won[a.number]!)
            for _ in 0..<2 { try await comes(b) }
            // Another change on B before the others have come together. It stays, also after a new start.
            guard dice.chance(50) else { return }
            let new = try await theChanged(b)
            count("changed again after both were lost")
            for n in 0..<3 { if n == 1 { try await start(b) }; try await comes(b); try has(b,new,"a change of the key is undone") }
        }
    }
    // What a device did while nobody heard of it arrives with a key that is over: a new account and a deletion. It may only add.
    private func lateFile(_ from: Device,to d: Device) async throws {
        let old = try await delete(from)
        try await save(from)
        let new = "Site \(words)"
        try await goes(from)
        from.alive = false; say(from,"is lost, and its file comes late")
        try await comes(d)
        let sites = (d.saved()?.accounts ?? []).map(\.site)
        if !sites.contains(new) { try fault("a late file adds nothing",d,"\(sites.sorted()), without \(new)") }
        if let old, !sites.contains(old.site) { try fault("a late file with a key that is over deletes",d,"\(sites.sorted()), without \(old.site)") }
    }
    private func copy(_ d: Device) throws -> Saved {
        var all: [String:Data] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath:d.home.path) { all[name] = try Data(contentsOf:d.home.appendingPathComponent(name)) }
        return Saved(files:all,settings:d.settings,used:d.used,run:d.run)
    }
    private func restore(_ d: Device,_ copy: Saved) async throws {
        for name in try FileManager.default.contentsOfDirectory(atPath:d.home.path) { try FileManager.default.removeItem(at:d.home.appendingPathComponent(name)) }
        for (name,data) in copy.files { try data.write(to:d.home.appendingPathComponent(name)) }
        if dice.chance(50) { d.settings = copy.settings }
        (d.used,d.run,d.had) = (copy.used,copy.run,[:])
        d.trail.forget(); say(d,"gets its vault back from an older copy, with \(name(copy.used))")
        try await start(d)
    }
    private func newDevice() async throws -> Device {
        let new = try Device(devices.count,keychain:dice.chance(60) && opening == nil)
        devices.append(new); say(new,"is new"); count("a new device")
        try await start(new); try await save(new)
        return new
    }

    // MARK: The run

    private func all() async throws {
        let ringless: Set<Opening> = [.never,.typedNewest,.twice,.removed,.asideAlone,.noteLate,.newest,.oldCopy], none = opening == nil && dice.chance(35)
        let count: Int = opening == .off ? 4 : opening.map { [Opening.removed,.asideAlone,.oldCopy].contains($0) } == true ? 2 : opening != nil ? 3 : 2+dice.below(2)
        firstStays = opening != nil
        func state(_ secret: Secret) -> SyncState { SyncState(password:secret.password,salt:secret.salt,key:secret.key) }
        func made() -> Secret { note(SyncState(password:Sync.newPassword(),salt:Sync.newSalt())) }
        let first = made(), second = opening == .swapped ? made() : first
        written = [first]
        for n in 0..<count {
            let rings: Bool = opening.map { !ringless.contains($0) && !([Opening.noteNever,.setAside].contains($0) && n == 2) } ?? (!none && dice.chance(70))
            let d = try Device(n,keychain:rings)
            devices.append(d); try await start(d); try await save(d)
            let own = n == 1 ? second : first
            try await act(d,"the first connection") { _ = try await self.begin(d,state(own)) }
            if opening != .swapped { try send(d) }
        }
        if opening != .swapped { for _ in 0..<3 { for d in devices { try await comes(d) } } }
        if let opening { try await begin(with:opening,first) }
        firstStays = false
        for _ in 0..<(10+dice.below(14)) { try await step() }
        try await meet()
        if dice.chance(30) {
            var last: Set<UUID> = []
            for d in devices where d.alive { if let old = try await delete(d) { last.insert(old.id) } }
            try await meet()
            for d in devices where d.alive { for each in d.saved()?.accounts ?? [] where last.contains(each.id) { try fault("a deletion is lost",d,each.site) } }
        }
        self.count("runs that ended on one key")
    }
    private func step() async throws {
        let living = devices.filter(\.alive), d = dice.pick(living)!
        switch dice.below(100) {
        case 0..<32: try carry(d); try await sync(d,lock:dice.chance(50)); try send(d)
        case 32..<50: try carry(d); try await answer(d,wise:false); try await goes(d)
        case 50..<54: try carry(d); _ = try await stay(d); try send(d)
        case 54..<58: try await save(d)
        case 58..<61: try await edit(d)
        case 61..<63: try await delete(d)
        case 63..<74: try await change(d,ends:dice.chance(40))
        case 74..<79: if d.salt != nil { try await turnOff(d) }
        case 79..<87:
            // Somebody who lost the key. With iCloud Keychain the page would offer it, so a device without it comes first.
            let d = dice.pick(living.filter { !$0.keychain }) ?? d
            try carry(d)
            if d.salt != nil { try await turnOff(d) }
            let patient = dice.chance(50)
            try await act(d,"the page that connects") {
                try await self.page(d,patient:patient) { finding in
                    switch finding { case .needsPassword, .missing, .unproven, .asksPassword: _ = try await self.startOver(d); default: break }
                }
            }
            try send(d)
        case 87..<91: if living.count < 4 { _ = try await newDevice() }
        case 91..<94: if living.count > 2 { d.alive = false; say(d,"is lost"); count("a device lost") }
        case 94..<97: d.faces.change(to:Data("face \(dice.next())".utf8)); say(d,"has another face"); count("a changed face")
        default: try await start(d); say(d,"starts again")
        }
    }
    // Everything arrives, and a person does what each page says.
    private func meet() async throws {
        say(nil,"everything arrives")
        let living = devices.filter(\.alive), names = Set(living.compactMap(\.own))
        never = never.filter { SyncFolder.deviceFile($0) != nil && !names.contains($0) }        // only what a lost device had never arrives
        var wanted: [UUID:String] = [:]
        for d in living { for each in d.saved()?.accounts ?? [] { wanted[each.id] = each.site } }
        func round() async throws { for d in living { try await comes(d) } }
        var together = false, said: [Int:String] = [:]
        for _ in 0..<12 where !together {
            said = [:]
            for _ in 0..<3 { try await round() }
            together = true
            for d in living {
                let status = try await stay(d)
                try send(d); try judgeWait(d,status)
                guard !status.on || status.problem != nil || status.asks != nil || status.strangers > 0 else { continue }
                together = false; said[d.number] = "device \(d.number), \(name(d.salt)), says \(status.problem?.prefix(90) ?? "")\(status.asks.map { ", asks "+$0 } ?? "")\(status.on ? ", \(status.strangers) files with another key" : "iCloud is off")"
                // One device after the other, as a person does it.
                try await answer(d,wise:true); try send(d); try await round()
            }
            let keys = Set(living.map(\.salt))
            if together, keys.count > 1 { try fault("two keys are in use and nothing is said",nil,keys.map { name($0) }.sorted().joined(separator:" and ")); return }
        }
        if !together { try fault("they never come together",nil,said.sorted { $0.key < $1.key }.map(\.value).joined(separator:"; ")); return }
        for _ in 0..<2 { try await round() }
        try judgeEnd(living,wanted)
    }
    private func judgeEnd(_ living: [Device],_ wanted: [UUID:String]) throws {
        let one = living[0].salt, server = Set(files.values.filter { SyncFolder.deviceFile(lastPart($0.path)) != nil }.compactMap { Backup.salt(of:$0.data) })
            .union(ring.values.compactMap { try? JSONDecoder().decode(CloudKey.self,from:$0).salt })
        for d in living where d.salt != one { try fault("not on one key",d,"has \(name(d.salt)), device \(living[0].number) \(name(one))") }
        // Never one that was replaced, by what iCloud itself holds.
        var after: [Data:[Data]] = [:]
        for file in files.values {
            if file.path.hasPrefix(SyncFolder.asidePrefix), SyncFolder.deviceFile(lastPart(file.path)) != nil, Backup.salt(of:file.data) == one { try fault("a replaced key is in use",nil,"\(name(one)) was set aside") }
            if isNote(file.path), let key = secrets.first(where:{ SyncFolder.noteName($0.salt) == lastPart(file.path) }), let next = KeyNote.open(file.data,key:SymmetricKey(data:key.key)) { after[key.salt,default:[]].append(next) }
        }
        for next in one.flatMap({ after[$0] }) ?? [] where next != one && server.contains(next) { try fault("a replaced key is in use",nil,"\(name(one)) was changed to \(name(next))") }
        // Every account, also those in a file at the top whose key leads to this one, and the same ones everywhere.
        var all = wanted
        for file in files.values where isDevice(file.path) && !never.contains(file.path) {
            guard let salt = Backup.salt(of:file.data), let body = opened(file.data) else { continue }
            var been: Set<Data> = [salt], open: [Data] = [salt]
            while let now = open.popLast() { for next in after[now] ?? [] where been.insert(next).inserted { open.append(next) } }
            if let one, been.contains(one) { for each in body.accounts { all[each.id] = each.site } }
        }
        let first = Dictionary((living[0].saved()?.accounts ?? []).map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
        for d in living {
            let list = d.saved()?.accounts ?? [], here = Dictionary(list.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
            let lost = all.filter { here[$0.key] == nil && !gone.contains($0.key) }.values.sorted()
            if !lost.isEmpty { try fault("an account is not on every device",d,"without \(lost)") }
            if Set(list.map(\.token.key)).count != list.count { try fault("an account came twice",d,"\(list.map(\.site).sorted())") }
            if here != first { try fault("the devices have different accounts",d,"\(list.map { $0.site+" "+$0.notes }.sorted()), device \(living[0].number) \(first.values.map { $0.site+" "+$0.notes }.sorted())") }
        }
    }
}
private extension Cloud { static func folderOf(_ sky: URL) -> SyncFolder { SyncFolder(url:sky) } }

enum KeyRuns {
    nonisolated(unsafe) static var quick = false        // keys in one round, see CCKeyDerivationPBKDF above
    nonisolated(unsafe) static var stuck = false        // a visit did not end
    static let settings = ProcessInfo.processInfo.environment
    static let past = Set((settings["PAST"] ?? "").split(separator:";").map(String.init))
    struct Report { var counts: [String:Int] = [:], log: [String] = [] }      // the log of the last run
    // What the usual list has to contain, beside its openings.
    static let mustHappen = ["a key changed","a Start Over","connected with one touch","connected with a typed key","iCloud turned off","a device lost","an account deleted","an account edited",
                             "a double of a note","an older copy of a file here","a file that is listed and not here","the app ended while the key changed","runs that ended on one key"]
    // One after the other, in this process. It ends early only when a visit did not end.
    static func play(_ seeds: [UInt64],each done: @MainActor (UInt64,[String],String) -> Void) async -> Report {
        quick = true
        defer { quick = false }
        var report = Report()
        for seed in seeds where !stuck {
            let start = ContinuousClock.now, one = await KeySimulation.run(seed)
            let took: Double = (ContinuousClock.now-start)/Duration.seconds(1), faults: [RunFault] = one.passed+(one.wrong.map { [$0] } ?? [])
            report.counts.merge(one.counts,uniquingKeysWith:+)
            report.log = one.log
            if !faults.isEmpty, let folder = settings["LOGS"] { try? one.log.joined(separator:"\n").write(toFile:folder+"/\(seed)-\(UUID().uuidString.prefix(4)).txt",atomically:true,encoding:.utf8) }
            await done(seed,faults.map { $0.check+": "+$0.message },String(format:"%.1f",took))
        }
        return report
    }
}
