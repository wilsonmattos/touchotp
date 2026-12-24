import CryptoKit
import Foundation

// The Recovery Key in iCloud Keychain. Passed in, because a test program
// cannot use the real Keychain and must not.
struct CloudKeys: Sendable {
    var load: @Sendable () -> CloudKey?
    var share: @Sendable (SyncState) -> Bool
    // After Change Recovery Key or Start Over there can be several, each with an entry of its own.
    var all: @Sendable () -> [CloudKey] = { [] }
    var shareChanged: @Sendable (SyncState) -> Bool = { _ in false }
    var forgetAll: @Sendable () -> (removed: Int,left: Int) = { (0,0) }
    #if TESTING
    static let live = CloudKeys(load:{ nil },share:{ _ in false })
    #else
    static let live = CloudKeys(load:{ CloudKey.load() },share:{ CloudKey.share($0) },all:{ CloudKey.all() },shareChanged:{ CloudKey.shareChanged($0) },forgetAll:{ CloudKey.forgetAll() })
    #endif
}

// How this phone sees iCloud's folder. Tests pretend to be a slow iCloud.
struct CloudSight: Sendable {
    enum Copy: Sendable { case missing, older, newest }
    var signedIn: @Sendable () -> Bool
    // Keeps reporting the device files iCloud knows of, on the given queue, and
    // whether its first list is complete. The result stops it.
    var watch: @Sendable (DispatchQueue,@escaping @Sendable (Set<String>,Bool) -> Void) -> @Sendable () -> Void
    var copy: @Sendable (URL) -> Copy = CloudSight.here
    static let here: @Sendable (URL) -> Copy = { url in
        guard FileManager.default.fileExists(atPath:url.path) else { return .missing }
        var fresh = url
        fresh.removeAllCachedResourceValues()
        switch try? fresh.resourceValues(forKeys:[.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus {
        case .some(.notDownloaded): return .missing
        case .some(.downloaded): return .older
        default: return .newest
        }
    }
    var fetch: @Sendable (URL) -> Void = { try? FileManager.default.startDownloadingUbiquitousItem(at:$0) }
    #if TESTING
    // Only the scratch folder, which is listed anyway. Never this Mac's iCloud.
    static let live = CloudSight(signedIn:{ true },watch:{ _,report in report([],true); return {} })
    #else
    static let live = CloudSight(signedIn:{ FileManager.default.ubiquityIdentityToken != nil },watch:{ queue,report in
        let query = CloudQuery(queue,report)
        return { query.stop() }
    })
    #endif
}

// iCloud for the phone. All file work, key derivation and the container lookup
// run on one queue of their own, never on the main thread. Everything below
// that is not async runs on that queue.
final class PhoneCloud: CloudService, @unchecked Sendable {
    private let queue = DispatchQueue(label:"com.rapidcrush.touchotp.icloud",qos:.userInitiated)
    private let keys: CloudKeys, sight: CloudSight, faces: FaceGuard
    private let clock: @Sendable () -> TimeInterval, pace: TimeInterval, limit: TimeInterval
    // Looking
    private var readers = 0, round = 0, stop: (() -> Void)?
    private var listed: Set<String> = [], gathered = false       // the device files that iCloud's own list names at the top
    private var looked: TimeInterval = 0, last: TimeInterval?
    // For how long the app has looked at iCloud since it started, also over a lock. What iCloud names and never brings is
    // waited for by this, see Arrivals.
    private var total: TimeInterval = 0, ticked: TimeInterval?
    private lazy var arrivals = Arrivals(complete:false,whenEmpty:Arrivals.longest,clock:{ [unowned self] in self.total },isHere:{ [sight] in sight.copy($0) != .missing },fetch:{ [sight] in sight.fetch($0) })
    // What the last visit learned. File names only, never a password or a key.
    private var mine: String?
    private var strangers: Set<String> = []
    private var split = false, heard = 0
    private typealias Stamp = Arrivals.Stamp
    private var read: [String:Stamp] {          // the files as they were when others() last read them
        get { arrivals.read }
        set { arrivals.read = newValue }
    }
    // Password and file pairs that were tried, so a wrong one costs its second only once.
    private var tried: [Data:Bool] = [:]
    // Change Recovery Key and Start Over, see Design/SYNC.md. Salts only, never a password.
    private var own: Cloud.Own?                 // this phone's key among the others in iCloud, as of the last visit
    private var first = false                   // two keys are in use, and this phone's is the one that stays
    private var marked = Marks()                // what tells of keys, as the last visit saw it
    private var startedOver: String?            // the folder of this phone's own Start Over
    private var next: Data?                     // the key another device changed ours to, while it is not here
    private var holding: String?                // why this phone does not read or write in iCloud now
    private var stillOld = 0                    // files of devices that still use a key that was replaced

    init(keys: CloudKeys = .live,sight: CloudSight = .live,clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         pace: TimeInterval = 1,limit: TimeInterval = 5,faces: FaceGuard = .live) {
        self.faces = faces
        self.keys = keys; self.sight = sight; self.clock = clock; self.pace = pace; self.limit = limit
    }
    private func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in queue.async { done.resume(with:Result(catching:work)) } }
    }
    // For a step that begins something new. It waits for its turn on the queue, which knows nothing of the task that asked, so
    // a lock in the meantime reaches it only this way: `pass` ends with the task, and is looked at right before anything is
    // written. What belongs to a change that the vault has already taken goes through run, and is finished also after a lock.
    private func step<T: Sendable>(_ work: @escaping @Sendable (StepPass) throws -> T) async throws -> T {
        let pass = StepPass()
        return try await withTaskCancellationHandler { try await run { try Self.go(pass); return try work(pass) } } onCancel: { pass.end() }
    }
    private static func go(_ pass: StepPass) throws { if !pass.holds { throw LockProblem.canceled } }
    private func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in queue.async { done.resume(returning:work()) } }
    }
    // Only for what reads and writes nothing. When it is canceled, as at a lock, whoever waits goes on at once, and what comes
    // late is dropped. A read that has begun keeps its own copy of the Recovery Key until it ends, and nothing else of the vault.
    private func reading<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let answer = Answer<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                answer.expect(done)
                queue.async { if answer.isWanted { answer.give(Result(catching:work)) } }
            }
        } onCancel: { answer.give(.failure(CancellationError())) }
    }
    // The first answer counts, also one that comes before anybody waits for it.
    private final class Answer<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var given: Result<T,Error>?, waiting: CheckedContinuation<T,Error>?
        var isWanted: Bool { lock.withLock { given == nil } }
        func expect(_ next: CheckedContinuation<T,Error>) {
            let early = lock.withLock { () -> Result<T,Error>? in if given == nil { waiting = next }; return given }
            if let early { next.resume(with:early) }
        }
        func give(_ answer: Result<T,Error>) {
            let next = lock.withLock { () -> CheckedContinuation<T,Error>? in
                guard given == nil else { return nil }
                given = answer
                defer { waiting = nil }
                return waiting
            }
            next?.resume(with:answer)
        }
    }

    // MARK: What is there

    private var reachable: Bool { sight.signedIn() && Cloud.available }
    private func url(_ name: String) -> URL { Cloud.folder.url.appendingPathComponent(name) }
    private func name(_ state: SyncState) -> String { Cloud.folder.file(state.device).lastPathComponent }
    // iOS may not show a file that has not been downloaded, so iCloud's own list
    // counts as much as the folder. The folder is read raw, with hidden names.
    private func everyone() -> Set<String> {
        let here = (try? FileManager.default.contentsOfDirectory(atPath:Cloud.folder.url.path)) ?? []
        return listed.union(here.compactMap(deviceFileName))
    }
    private func shared() -> [CloudKey] {
        let all = keys.all()
        return all.isEmpty ? keys.load().map { [$0] } ?? [] : all
    }
    // Time while iOS had paused the app does not count.
    @discardableResult private func tick() -> TimeInterval {
        let now = clock()
        if let ticked { total += min(max(now-ticked,0),10) }
        ticked = now
        return now
    }
    private func past(_ state: SyncState? = nil) -> Cloud.Past { Cloud.past(shared(),state,arrivals) }
    // The device files that count here, and the Recovery Key in iCloud Keychain that connects this phone to them.
    private func choose() -> Cloud.Choice { Cloud.choose(shared(),own:own,past()) }
    // The notes and the set-aside files, the other device files, and the keys in iCloud Keychain. What changes there after a
    // visit is news: a note can come alone, after all files.
    private struct Marks: Equatable { var notes: [String:Stamp] = [:], files: [String:Stamp] = [:], keys: Set<Data> = [] }
    private func marks() -> Marks {
        var now = Marks(files:Dictionary(uniqueKeysWithValues:everyone().filter { $0 != mine }.map { ($0,stamp($0)) }),keys:Set(shared().map(\.salt)))
        var names = arrivals.listed.filter { $0.contains("/") }
        for part in ["Keys"]+(Cloud.folder.asideFolders()+Cloud.folder.leftFolders()).flatMap({ [$0.lastPathComponent,$0.lastPathComponent+"/Keys"] }) {
            for each in (try? FileManager.default.contentsOfDirectory(atPath:url(part).path)) ?? [] { names.insert(part+"/"+SyncFolder.plain(each)) }
        }
        for each in names { now.notes[each] = stamp(each) }
        return now
    }
    private func watch() {
        guard stop == nil, reachable else { return }
        round += 1
        let now = round
        stop = sight.watch(queue) { [weak self] names,done in
            guard let self = self, self.round == now else { return }
            self.listed = names.filter { !$0.contains("/") }
            self.gathered = done
            self.arrivals.list(names,complete:done)
            if self.mine != nil { self.ask(names.filter { $0 != self.mine }) }      // here before the next unlock
        }
    }
    private func rest() {
        guard readers == 0, mine == nil, let stop = stop else { return }
        stop()
        self.stop = nil
        round += 1
        (listed,gathered,looked,last) = ([],false,0,nil)
        arrivals.list([],complete:false)
    }
    private func ask(_ names: some Sequence<String>) {
        for url in names.map(url) where sight.copy(url) != .newest { sight.fetch(url) }
    }
    private func look() -> CloudFinding {
        guard reachable else { return cloudFinding(CloudKnown(reachable:false)) }
        watch()
        // Time while iOS had paused the app does not count as looking.
        let now = tick()
        if let last = last { looked += min(max(now-last,0),3) }
        last = now
        let past = past(), found = Cloud.choose(shared(),own:own,past), files = found.files
        ask(files)
        let late = files.filter { past.tops[$0]?.coming != .here }
        var known = CloudKnown(files:files.count,waiting:late.count,gathered:gathered,looked:looked)
        known.neverCame = !late.contains { past.tops[$0]?.coming == .late }
        known.aside = arrivals.listed.contains { $0.hasPrefix(SyncFolder.asidePrefix) || $0.hasPrefix(SyncFolder.leftPrefix) } || !Cloud.folder.asideFolders().isEmpty
        // A set-aside file or a note is on its way: it may show that a key was replaced. After two minutes the page asks for the
        // key, and never takes one by itself because the time is up.
        if found.choice == .wait { return !gathered ? .looking : found.waits ? .downloading(max(known.waiting,1)) : .missing(max(files.count,1)) }
        known.unsure = found.choice == .ask
        if case .take(let shared) = found.choice {
            known.password = true
            known.opens = files.contains { opens($0,shared.password) }
            // When Face ID cannot be asked, Connect says why. That is another problem.
            known.sameFace = (try? faces.mayTake(shared.password)) ?? true
        }
        // Only files whose key was replaced, and no new key: the app ended in the middle of a Start Over. The page that
        // asks for the key offers it again, and doing it again finishes it.
        let finding = cloudFinding(known), left = finding == .nothing ? everyone().count : 0
        return left > 0 ? .needsPassword(left) : finding
    }
    // iCloud named device files, or what tells of the keys, and has not brought them in all the time they get. Start Over
    // says so before it goes on without them.
    func neverCame() async -> Bool {
        await run { [self] in
            guard reachable else { return false }
            watch()
            defer { rest() }
            return past().tops.values.contains { $0.coming == .never }
        }
    }
    func search() -> AsyncStream<CloudFinding> {
        AsyncStream(bufferingPolicy:.bufferingNewest(1)) { out in
            let task = Task {
                await run { self.readers += 1 }
                var before: CloudFinding?
                // Nothing announces the Keychain item or a finished download, so ask again.
                while !Task.isCancelled {
                    let now = await run { self.look() }
                    if now != before { out.yield(now); before = now }
                    try? await Task.sleep(for:.seconds(pace))
                }
                await run { self.readers -= 1; self.rest() }
            }
            out.onTermination = { _ in task.cancel() }
        }
    }

    private func stamp(_ name: String) -> Stamp { Arrivals.stamp(url(name)) }

    // MARK: Opening files

    private func mark(_ password: String,_ file: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for:file,using:SymmetricKey(data:Data(password.utf8))))
    }
    private func opens(_ name: String,_ password: String) -> Bool {
        if let data = try? readLimited(url(name)), let known = tried[mark(password,data)] { return known }
        return !open([name],password).bodies.isEmpty
    }
    private struct Opened {
        var bodies: [SharedBody] = [], closed: Set<String> = [], salts: [Data] = []      // the salt of each body's file
        var salt: Data?, key: Data?         // of the first file that opened
    }
    // `earlier`: keys that ours replaced. A file still locked with one of them is ours too, see SyncState.earlier.
    private func open(_ names: [String],_ password: String,salt: Data? = nil,key: Data? = nil,earlier: [EarlierKey] = []) -> Opened {
        var found = Opened(), derived: [Data:SymmetricKey] = [:]
        for old in earlier { derived[old.salt] = SymmetricKey(data:old.key) }
        if let salt = salt, let key = key { derived[salt] = SymmetricKey(data:key) }
        for name in names where sight.copy(url(name)) != .missing {
            guard let data = try? readLimited(url(name)), let salt = Backup.salt(of:data) else { continue }
            let pair = mark(password,data)
            if tried[pair] == false { found.closed.insert(name); continue }
            guard let key = derived[salt] ?? (try? Backup.derive(password,salt:salt)) else { found.closed.insert(name); continue }
            derived[salt] = key
            do {
                found.bodies.append(try Backup.openShared(data,key:key))
                found.salts.append(salt)
                tried[pair] = true
                if found.salt == nil { (found.salt,found.key) = (salt,key.withUnsafeBytes { Data($0) }) }
            } catch is CryptoKitError {
                tried[pair] = false
                found.closed.insert(name)
            } catch {}      // the password fits, but a newer app wrote it: not a stranger
        }
        return found
    }

    // MARK: Connecting

    // Throws an OldKey for a typed key that opens files and was replaced, when this phone is not connected.
    func join(password: String?) async throws -> SyncState {
        try await run { [self] in
            guard reachable else { throw Problem(CloudWords.off) }
            watch()
            tick()
            defer { rest() }
            guard let typed = password?.trimmed else { return try untyped() }
            guard gathered else { throw Problem(everyone().contains { sight.copy(url($0)) == .missing } ? CloudWords.downloading : CloudWords.slow) }
            let words = [typed]+(madePassword(typed).flatMap { $0 == typed ? nil : [$0] } ?? [])
            switch try Cloud.answer(words,own:own,shared(),arrivals,trusts:{ (try? self.faces.mayTake($0.password)) == true }) {
            case .opens(let state,_): faces.typed(state.password); return state
            case .old(let old): throw old
            case .replaced: throw Problem(CloudText.replaced)
            case .perhaps: throw Problem(CloudText.maybeReplaced)
            case .late: throw Problem(CloudWords.downloading)
            case .wrong: throw Problem(CloudWords.wrong)
            case .unproven: throw Problem(CloudText.unproven)
            case .nothing: throw Problem(CloudWords.nothing)
            }
        }
    }
    // The Recovery Key from iCloud Keychain, never before iCloud's whole list.
    private func untyped() throws -> SyncState {
        let past = past(), found = Cloud.choose(shared(),own:own,past)
        ask(found.files)
        if found.choice == .wait || own == nil && past.topsLate { throw Problem(CloudWords.downloading) }
        guard case .take(let key) = found.choice else { throw Problem(CloudWords.late) }
        guard gathered else { throw Problem(CloudWords.slow) }
        try untyped(key.password)
        let its = found.files.filter { past.tops[$0]?.salt == key.salt }
        guard its.isEmpty || its.contains(where:{ opens($0,key.password) }) else { throw Problem(CloudWords.late) }
        return SyncState(password:key.password,salt:key.salt,key:try derive(key.password,key.salt))
    }
    // Nobody typed it. That is only for the faces that were enrolled when it was trusted.
    private func untyped(_ password: String) throws {
        let may: Bool
        do { may = try faces.mayTake(password) } catch { throw LockProblem(error) ?? .faceUnread }
        if !may { throw LockProblem.newFace }
    }
    private func derive(_ password: String,_ salt: Data) throws -> Data {
        try Backup.derive(password,salt:salt).withUnsafeBytes { Data($0) }
    }
    // The only place that makes a Recovery Key.
    func startNew(noOtherDevice: Bool) async throws -> SyncState {
        guard noOtherDevice else { throw Problem(CloudWords.ask) }
        await run { self.readers += 1 }
        defer { queue.async { self.readers -= 1; self.rest() } }
        for _ in 0..<30 {
            try going()
            // Look and make in one step, so nothing can arrive in between.
            let made = try await step { [self] pass -> SyncState? in
                let finding = look()
                if finding == .off { throw Problem(CloudWords.off) }
                guard everyone().isEmpty, [.none,.replaced].contains(choose().choice) else { throw Problem(CloudWords.taken) }
                guard finding == .nothing else { return nil }
                try Self.go(pass)
                let password = Sync.newPassword(), salt = Sync.newSalt()
                return SyncState(password:password,salt:salt,key:try derive(password,salt))
            }
            if let made = made { return made }
            await pause()
        }
        throw Problem(CloudWords.slow)
    }
    // A lock cancels what waits here. Nothing is begun after it.
    private func going() throws { if Task.isCancelled { throw LockProblem.canceled } }
    private func pause() async { try? await Task.sleep(for:.seconds(pace)) }
    func connected(_ state: SyncState) async {
        await run { [self] in
            Cloud.note(enabled:true)
            mine = name(state)
            share(state)
            watch()
            own = Cloud.Own(state,past(state))
        }
    }
    func disconnected() async {
        await run { [self] in
            Cloud.note(enabled:false)
            (mine,strangers,split,heard,read) = (nil,[],false,0,[:])
            (own,first,next,holding,stillOld,marked) = (nil,false,nil,nil,0,Marks())
            tried = [:]
            rest()
        }
    }
    // A different password in the Keychain, and no device that uses ours, means
    // that the other devices' files are only late.
    private func share(_ state: SyncState) {
        split = !keys.share(state) && heard == 0 && !keys.all().contains { $0.password == state.password } && keys.load().map { key in key.password != state.password && ![.certain,.probably].contains(Cloud.fate(key.salt,past(state))) } ?? false
    }

    // MARK: Syncing

    func others(_ state: SyncState) async -> [SharedBody] {
        let end = clock()+limit
        // Give a late file a few seconds. The accounts on this phone are already showing. A lock waits for none.
        while await !run({ self.upToDate(state) }) && clock() < end && !Task.isCancelled { try? await Task.sleep(for:.seconds(min(pace,0.2))) }
        return await run { [self] in
            guard reachable else {
                if Cloud.enabled { Cloud.note(problem:CloudWords.off) }
                return []
            }
            mine = name(state)
            let files = everyone().filter { $0 != mine }.sorted().filter { sight.copy(url($0)) != .missing }
            read = Dictionary(uniqueKeysWithValues:files.map { ($0,stamp($0)) })       // before reading: a newer one must show
            let found = open(files,state.password,salt:state.salt,key:state.key,earlier:state.before)
            // Which files have another key that counts, and which one that was replaced, see Cloud.apart. A late file of a device
            // whose key was replaced is no other password to reconnect with.
            let past = past(state), apart = Cloud.apart(state,past)
            (strangers,stillOld,first) = (apart.others,apart.old.count,apart.first)
            own = Cloud.Own(state,past)
            heard = found.bodies.count
            if Cloud.enabled { share(state) }       // tried again at each visit, as on the Mac
            marked = marks()
            // And our own, which is newer than the vault when the trash beside it cannot be read. It is no
            // other device, so it counts for nothing above.
            let ours = open([name(state)],state.password,salt:state.salt,key:state.key,earlier:state.before)
            return zip(found.bodies+ours.bodies,found.salts+ours.salts).map { body,salt in
                var body = body
                body.late = !state.counts(salt)
                return body
            }
        }
    }
    private func upToDate(_ state: SyncState) -> Bool {
        guard reachable else { return true }
        watch()
        let files = everyone()
        ask(files)
        return gathered && files.allSatisfy { sight.copy(url($0)) == .newest }
    }
    func send(_ body: VaultBody) async {
        guard let state = body.sync else { return }
        await run { [self] in
            // Only a synced vault sends, so the switch is wrong if it says otherwise.
            if !Cloud.enabled { Cloud.note(enabled:true) }
            guard reachable else { Cloud.note(problem:CloudWords.off); return }
            mine = name(state)
            Cloud.push(body,shared(),arrivals)
            // The notes that this phone wrote itself are no news. One of another device in the same place is.
            for old in state.run {
                let name = "Keys/"+SyncFolder.noteName(old.salt)
                if let data = try? readLimited(url(name)), KeyNote.open(data,key:SymmetricKey(data:old.key)) == state.salt { marked.notes[name] = stamp(name) }
            }
        }
    }

    // Canceled, it still says whether iCloud is on: a visit that ends must not take it for off.
    func status() async -> CloudStatus {
        (try? await reading { [self] () -> CloudStatus in
            guard Cloud.enabled else { return CloudStatus(gone:Cloud.gone,erasing:Cloud.erasing) }
            tick()
            // What tells of keys is not what the last visit saw, or something that it waited for came, or had its time.
            let now = marks(), tells = arrivals.turned || now.notes != marked.notes
            if let held = holding {
                return CloudStatus(on:true,devices:1,updated:Cloud.updated,problem:held,news:reachable && (tells || now != marked),
                                   asks:[CloudText.startedOver:"over",CloudText.foreign:"foreign",CloudText.changed:"changed"][held])
            }
            var all = everyone()
            // Before others() has run, nobody knows which file is ours.
            let theirs: Set<String> = mine == nil || !reachable ? [] : all.filter { $0 != mine }
            let late: Set<String> = theirs.filter { sight.copy(url($0)) == .missing }
            ask(theirs)         // a download that failed is not announced
            // Our own file was away, or not the newest, when something had to be sent. Once it is here, that can go on.
            let owed = [Cloud.waiting,Cloud.ownNever].contains(Cloud.problem) ? mine : nil
            if let owed = owed { ask([owed]) }
            if let mine = mine { all.insert(mine) }
            let closed = all.intersection(strangers).count
            var status = CloudStatus(on:true,devices:max(all.count-closed,1),updated:Cloud.updated,
                               problem:!reachable ? CloudWords.off : Cloud.problem ?? notLeaving() ?? (split ? CloudWords.split : nil),
                               strangers:closed,waiting:late.count,news:theirs.subtracting(late).contains { read[$0] != stamp($0) } || owed.map { reachable && arrivals.look($0,newest:true) == .here && Cloud.isReadable(url($0)) } ?? false)
            // The Recovery Key was changed on another device, and the new one is not here: the page asks for it.
            if next != nil { (status.asks,status.problem) = ("changed",status.problem ?? CloudText.changed) }
            else if Cloud.asks == "both" { status.asks = "both" }
            if reachable, mine != nil, tells || next != nil && now.keys != marked.keys { status.news = true }       // the new key arrived, or a note did
            status.keyStays = closed > 0 && first
            if closed > 0 { status.problem = status.problem ?? (first ? CloudText.otherKey : CloudWords.split) }
            if stillOld > 0 { (status.stillOld,status.problem) = (stillOld,status.problem ?? CloudText.stillOld) }
            return status
        }) ?? CloudStatus(on:Cloud.enabled)
    }
    // iCloud takes a file first and uploads it later. A full iCloud shows only then.
    private func notLeaving() -> String? {
        guard let mine = mine, let error = try? url(mine).resourceValues(forKeys:[.ubiquitousItemUploadingErrorKey]).ubiquitousItemUploadingError
            else { return nil }
        return error.code == NSUbiquitousFileNotUploadedDueToQuotaError ? CloudWords.full : error.localizedDescription
    }
}

// Change Recovery Key, Start Over in iCloud and Delete the iCloud Copy. The file work is the Macs' own, in
// Cloud.swift. What only a phone adds is iCloud's list, which also names files that are not here yet.
extension PhoneCloud {
    func held(_ state: SyncState) async -> String? {
        await run { [self] in
            guard reachable else { return nil }
            watch()
            tick()
            arrivals.begin()
            let past = past(state)
            holding = Cloud.held(state,past)
            mine = name(state)
            (own,marked) = (Cloud.Own(state,past),marks())
            return holding
        }
    }
    func copyGone(_ state: SyncState) async -> Bool {
        // Only after iCloud's whole list, which may still name files that were just erased.
        let end = clock()+limit
        while await !run({ self.reachable && self.listedOnce() }) && clock() < end && !Task.isCancelled { try? await Task.sleep(for:.seconds(min(pace,0.2))) }
        return await run { [self] in reachable && Cloud.copyGone(state,listed:arrivals.listed,complete:gathered) }
    }
    private func listedOnce() -> Bool { watch(); return gathered }
    // The keys that this phone goes on with: the one that took the place of its own, and none that a Start Over set aside in
    // full anymore. nil: nothing changes.
    func taking(after state: SyncState) async -> SyncState? {
        // After a lock the vault takes nothing anymore, so nothing is noted either. The next visit looks again.
        try? await step { [self] pass -> SyncState? in
            guard reachable else { next = nil; return nil }
            watch()
            // Also when this phone changed it at the same time as another device, whose note came first. Only for the faces that
            // were trusted for the old key, as when connecting without typing.
            let past = past(state), way = Cloud.going(state,shared(),past,may:{ (try? self.faces.mayTake(state.password)) == true })
            try Self.go(pass)
            // It takes the doubles of its own key's note away.
            if let key = try? Cloud.key(state,state.salt) { _ = Cloud.note(state.salt,key:key,notes:arrivals.listed.filter { $0.hasPrefix("Keys/") }) }
            next = way.asks
            guard way.state != state else { return nil }
            if way.state.salt != state.salt {
                faces.typed(way.state.password)
                // What did not open with the key before may open now: nothing that was learned with it counts anymore.
                (strangers,tried,read,stillOld,holding) = ([],[:],[:],0,nil)
                if way.lost { Cloud.note(asks:"both") }
            }
            return way.state
        }
    }
    func shareChanged(_ state: SyncState) async {
        await run { [self] in
            _ = keys.shareChanged(state)
            faces.typed(state.password)         // made here, right after Face ID: this face may take it
            (next,holding) = (nil,nil)
        }
    }
    func settled(_ state: SyncState) async -> Bool { await run { [self] in reachable && gathered && Cloud.settled(state,shared(),arrivals) } }
    func leave(_ body: VaultBody) async {
        guard let state = body.sync else { return }
        await run { [self] in
            guard reachable, Cloud.held(state,shared(),arrivals) == nil, !(everyone().contains(name(state)) && sight.copy(url(name(state))) == .missing) else { return }
            Cloud.push(body,leaving:true,shared(),arrivals)
        }
    }
    func eraseCheck(_ state: SyncState) async -> EraseCheck {
        let end = clock()+limit
        while await !run({ self.upToDate(state) }) && clock() < end && !Task.isCancelled { try? await Task.sleep(for:.seconds(min(pace,0.2))) }
        return await run { [self] in
            guard reachable else { return EraseCheck(problem:CloudText.unreachable) }
            guard gathered else { return EraseCheck(problem:CloudWords.slow) }
            return Cloud.eraseCheck(state,listed:listed,shared(),arrivals)
        }
    }
    func remove(_ device: CloudDevice) async throws { try await run { try Cloud.remove(device) } }
    func eraseAll() async -> Erased {
        await run { [self] in
            guard reachable else { return Erased(left:1) }
            let erased = Cloud.eraseAll(forget:keys.forgetAll)
            if erased.left == 0 { listed = []; arrivals.list([],complete:gathered) }
            return erased
        }
    }
    // Only after iCloud gave its whole list and every device file is here, or had all the time it gets: this is the way out then.
    func startOver() async throws -> SyncState {
        await run { self.readers += 1 }
        defer { queue.async { self.readers -= 1; self.rest() } }
        for _ in 0..<30 {
            try going()
            let made = try await step { [self] pass -> SyncState? in
                guard reachable else { throw Problem(CloudWords.off) }
                watch()
                let files = everyone()
                ask(files)
                tick()
                guard gathered, !files.contains(where:{ arrivals.look($0) == .late }) else { return nil }
                let password = Sync.newPassword(), salt = Sync.newSalt(), key = try derive(password,salt)
                startedOver = nil
                // The app can end before the vault has the new key. That is meant to need no repair and loses no account: every
                // device keeps its own, the others say what to do, also when no device has a new key, and doing Start Over again
                // here finishes it. A key that was shared before the files moved would be one that no file proves, which no device
                // takes. See "When TouchOTP ends in the middle" in Design/SYNC.md.
                startedOver = try Cloud.setAsideAll(arrivals) { try Self.go(pass) }
                (listed,strangers,tried) = ([],[],[:])
                // What iCloud listed at the top a moment ago is in the folder now.
                arrivals.list(arrivals.listed.filter { $0.hasPrefix(SyncFolder.asidePrefix) || $0.hasPrefix(SyncFolder.leftPrefix) },complete:true)
                return SyncState(password:password,salt:salt,key:key)
            }
            if let made = made { return made }
            await pause()
        }
        throw Problem(CloudText.downloading)
    }
    func undoStartOver() async -> String? {
        await run { [self] in
            defer { startedOver = nil }
            return startedOver.flatMap(Cloud.putBack)
        }
    }
}

// The Devices and Daily Backups pages. The file work is the Macs' own, in Cloud.swift; a phone adds iCloud's list, which
// also names device files that are not here yet.
extension PhoneCloud {
    func devices(_ state: SyncState) async -> [CloudDevice] {
        (try? await reading { [self] () -> [CloudDevice] in
            guard reachable else { return [] }
            watch()
            return Cloud.devices(state,listed:listed)
        }) ?? []
    }
    func copies(_ state: SyncState) async -> [DailyCopy] { (try? await reading { [self] in reachable ? Cloud.copies(state) : [] }) ?? [] }
    func accounts(in copy: DailyCopy,_ state: SyncState) async throws -> [Account] {
        try await reading { [self] in
            guard reachable else { throw Problem(CloudWords.off) }
            return try Cloud.accounts(in:copy,state)
        }
    }
}

#if !TESTING
// iCloud's own list of files, which also names those that are not here yet.
private final class CloudQuery: @unchecked Sendable {
    private let query = NSMetadataQuery(), line = OperationQueue()
    private var listeners: [NSObjectProtocol] = []
    private var done = false
    init(_ queue: DispatchQueue,_ report: @escaping @Sendable (Set<String>,Bool) -> Void) {
        line.underlyingQueue = queue
        line.maxConcurrentOperationCount = 1
        query.operationQueue = line
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        // Device files, and the key notes in Keys with any doubles that iCloud made of them.
        query.predicate = NSPredicate(format:"%K LIKE %@ OR %K LIKE %@ OR %K CONTAINS %@",NSMetadataItemFSNameKey,"TouchOTP-*",NSMetadataItemFSNameKey,".TouchOTP-*",NSMetadataItemPathKey,"/Keys/")
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering,.NSMetadataQueryDidUpdate,.NSMetadataQueryGatheringProgress] {
            listeners.append(NotificationCenter.default.addObserver(forName:name,object:query,queue:nil) { [weak self] note in
                guard let self = self else { return }
                if note.name == .NSMetadataQueryDidFinishGathering { self.done = true }
                report(self.names(),self.done)
            })
        }
        line.addOperation { [self] in query.start() }
    }
    private func names() -> Set<String> {
        var found: Set<String> = []
        query.enumerateResults { item,_,_ in
            // The search goes into History too, which has no device files.
            guard let url = (item as? NSMetadataItem)?.value(forAttribute:NSMetadataItemURLKey) as? URL else { return }
            let parent = url.deletingLastPathComponent()
            // A folder of a Start Over, by its name in front of what is in it.
            func from(_ folder: URL) -> String? {
                let name = folder.lastPathComponent
                return name == "Documents" ? "" : name.hasPrefix(SyncFolder.asidePrefix) || name.hasPrefix(SyncFolder.leftPrefix) ? name+"/" : nil
            }
            if parent.lastPathComponent == "Keys", let place = from(parent.deletingLastPathComponent()) {
                var name = url.lastPathComponent[...]
                if name.hasPrefix("."), name.hasSuffix(".icloud") { name = name.dropFirst().dropLast(7) }
                if !name.hasPrefix(".") { found.insert(place+"Keys/"+name) }
                return
            }
            guard let place = from(parent), let name = deviceFileName(url.lastPathComponent) else { return }
            found.insert(place+name)
        }
        return found
    }
    func stop() {
        listeners.forEach(NotificationCenter.default.removeObserver)
        listeners = []
        line.addOperation { [self] in query.stop() }
    }
}
#endif
