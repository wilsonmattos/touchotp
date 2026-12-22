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
    private var listed: Set<String> = [], gathered = false
    private var notes: Set<String> = []          // what iCloud's list names in Keys: key notes, and doubles of them
    private var past: Set<String> = []           // and the same, with the device files, in the folders of a Start Over
    private var looked: TimeInterval = 0, last: TimeInterval?
    // What the last visit learned. File names only, never a password or a key.
    private var mine: String?
    private var strangers: Set<String> = []
    private var split = false, heard = 0
    private var read: [String:Stamp] = [:]      // the files as they were when others() last read them
    private struct Stamp: Equatable { var date: Date?, size: Int? }
    // Password and file pairs that were tried, so a wrong one costs its second only once.
    private var tried: [Data:Bool] = [:]
    // Change Recovery Key and Start Over, see Design/SYNC.md. Salts only, never a password.
    private var aside: Set<Data> = []           // keys that were replaced: set aside by a Start Over, or changed
    private var startedOver: String?            // the folder of this phone's own Start Over
    private var next: Data?                     // the key another device changed ours to, while it is not here
    private var holding: String?                // why this phone does not read or write in iCloud now
    private var stillOld = 0                    // files of devices that still use a key that was set aside

    init(keys: CloudKeys = .live,sight: CloudSight = .live,clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         pace: TimeInterval = 1,limit: TimeInterval = 5,faces: FaceGuard = .live) {
        self.faces = faces
        self.keys = keys; self.sight = sight; self.clock = clock; self.pace = pace; self.limit = limit
    }
    private func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in queue.async { done.resume(with:Result(catching:work)) } }
    }
    private func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in queue.async { done.resume(returning:work()) } }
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
    // The files a password has to open. Our own proves nothing, and once some
    // refuse our password, only those matter: the others are connected already.
    // A late file with a key that was replaced is never one to connect to.
    private func wanted() -> [String] {
        aside = replaced()
        let all = everyone().filter { name in Cloud.salt(url(name)).map { !aside.contains($0) } ?? true }, closed = all.intersection(strangers)
        return (closed.isEmpty ? all.filter { $0 != mine } : closed).sorted()
    }
    private func shared() -> [CloudKey] {
        let all = keys.all()
        return all.isEmpty ? keys.load().map { [$0] } ?? [] : all
    }
    // The keys that were replaced, as far as this phone can tell: those a Start Over set aside, and those that a note says so of.
    private func replaced() -> Set<Data> {
        let shared = shared(), good = Set(Cloud.choose(shared,top:[],listed:past.union(notes)).good.map(\.salt))
        return Cloud.setAside().salts.union(shared.map(\.salt).filter { !good.contains($0) })
    }
    // The Recovery Key in iCloud Keychain that connects this phone to these files, see Cloud.choose.
    private func choose(_ files: [String]) -> (choice: Cloud.KeyChoice,good: [CloudKey]) { Cloud.choose(shared(),top:files.map(url),listed:past.union(notes)) }
    private func watch() {
        guard stop == nil, reachable else { return }
        round += 1
        let now = round
        stop = sight.watch(queue) { [weak self] names,done in
            guard let self = self, self.round == now else { return }
            self.past = names.filter { $0.hasPrefix(SyncFolder.asidePrefix) || $0.hasPrefix(SyncFolder.leftPrefix) }
            self.listed = names.filter { !$0.contains("/") }
            self.notes = names.filter { $0.hasPrefix("Keys/") }
            self.gathered = done
            if self.mine != nil { self.ask(names.filter { $0 != self.mine }) }      // here before the next unlock
        }
    }
    private func rest() {
        guard readers == 0, mine == nil, let stop = stop else { return }
        stop()
        self.stop = nil
        round += 1
        (listed,notes,past,gathered,looked,last) = ([],[],[],false,0,nil)
    }
    private func ask(_ names: some Sequence<String>) {
        for url in names.map(url) where sight.copy(url) != .newest { sight.fetch(url) }
    }
    private func look() -> CloudFinding {
        guard reachable else { return cloudFinding(CloudKnown(reachable:false)) }
        watch()
        // Time while iOS had paused the app does not count as looking.
        let now = clock()
        if let last = last { looked += min(max(now-last,0),3) }
        last = now
        let files = wanted()
        ask(files)
        var known = CloudKnown(files:files.count,waiting:files.filter { sight.copy(url($0)) == .missing }.count,gathered:gathered,looked:looked)
        known.aside = !past.isEmpty || !Cloud.folder.asideFolders().isEmpty
        let key = choose(files).choice
        // A set-aside file or a note is on its way: it may show that a key was replaced. After two minutes the page asks for the
        // key, and never takes one by itself because the time is up.
        if key == .wait { return !gathered ? .looking : looked < 120 ? .downloading(max(known.waiting,1)) : .needsPassword(max(files.count,1)) }
        known.unsure = key == .ask
        if case .take(let shared) = key {
            known.password = true
            known.opens = known.waiting == 0 && files.contains { opens($0,shared.password) }
            // When Face ID cannot be asked, Connect says why. That is another problem.
            known.sameFace = (try? faces.mayTake(shared.password)) ?? true
        }
        // Only files whose key was replaced, and no new key: the app ended in the middle of a Start Over. The page that
        // asks for the key offers it again, and doing it again finishes it.
        let finding = cloudFinding(known), left = finding == .nothing ? everyone().count : 0
        return left > 0 ? .needsPassword(left) : finding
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

    private func stamp(_ name: String) -> Stamp {
        let facts = try? FileManager.default.attributesOfItem(atPath:url(name).path)
        return Stamp(date:facts?[.modificationDate] as? Date,size:facts?[.size] as? Int)
    }

    // MARK: Opening files

    private func mark(_ password: String,_ file: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for:file,using:SymmetricKey(data:Data(password.utf8))))
    }
    private func opens(_ name: String,_ password: String) -> Bool {
        if let data = try? readLimited(url(name)), let known = tried[mark(password,data)] { return known }
        return !open([name],password).bodies.isEmpty
    }
    private struct Opened {
        var bodies: [SharedBody] = [], closed: Set<String> = []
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

    func join(password: String?) async throws -> SyncState {
        try await run { [self] in
            guard reachable else { throw Problem(CloudWords.off) }
            watch()
            defer { rest() }
            let files = wanted(), (choice,good) = choose(files), typed = password?.trimmed
            var shared: CloudKey?
            if case .take(let key) = choice { shared = key }
            // A typed one is the person's word for a key that no file proves yet, but never for one that was replaced.
            if let typed { shared = good.first { samePassword(typed,$0.password) } ?? shared }
            else if choice == .wait { throw Problem(CloudWords.downloading) }
            else if shared != nil, files.isEmpty, !gathered { throw Problem(CloudWords.slow) }
            guard let secret = typed ?? shared?.password else { throw Problem(CloudWords.late) }
            if typed == nil { try untyped(secret) }
            func old(_ password: String) throws -> Bool { try Cloud.wasReplaced(password,Cloud.past(self.shared(),listed:past.union(notes))) }
            guard !files.isEmpty else {
                if let typed, !good.contains(where:{ samePassword(typed,$0.password) }), try old(madePassword(typed) ?? typed) { throw Problem(CloudText.replaced) }
                // Before the files, only the password the other devices use is safe.
                guard let shared = shared else { throw Problem(CloudWords.nothing) }
                guard samePassword(secret,shared.password) else { throw Problem(CloudWords.wrong) }
                let key = try derive(shared.password,shared.salt)
                if typed != nil { faces.typed(shared.password) }
                return SyncState(password:shared.password,salt:shared.salt,key:key)
            }
            var found = open(files,secret), opened = secret
            if found.salt == nil, let typed = typed, let made = madePassword(typed), made != typed { (found,opened) = (open(files,made),made) }
            guard let salt = found.salt, let key = found.key else {
                ask(files)
                if files.contains(where:{ sight.copy(url($0)) == .missing }) { throw Problem(CloudWords.downloading) }
                if let typed, try old(madePassword(typed) ?? typed) { throw Problem(CloudText.replaced) }
                throw Problem(typed == nil ? CloudWords.late : CloudWords.wrong)
            }
            // A key that iCloud Keychain does not have, so only the file and its note tell.
            if Cloud.replaced(salt,Cloud.past(self.shared(),listed:past.union(notes)),key:{ SymmetricKey(data:key) }) == true { throw Problem(CloudText.replaced) }
            if typed != nil { faces.typed(opened) }
            return SyncState(password:opened,salt:salt,key:key)
        }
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
            // Look and make in one step, so nothing can arrive in between.
            let made = try await run { [self] () -> SyncState? in
                let finding = look()
                if finding == .off { throw Problem(CloudWords.off) }
                guard everyone().isEmpty, [.none,.replaced].contains(choose([]).choice) else { throw Problem(CloudWords.taken) }
                guard finding == .nothing else { return nil }
                let password = Sync.newPassword(), salt = Sync.newSalt()
                return SyncState(password:password,salt:salt,key:try derive(password,salt))
            }
            if let made = made { return made }
            try await Task.sleep(for:.seconds(pace))
        }
        throw Problem(CloudWords.slow)
    }
    func connected(_ state: SyncState) async {
        await run { [self] in
            Cloud.note(enabled:true)
            mine = name(state)
            share(state)
            watch()
        }
    }
    func disconnected() async {
        await run { [self] in
            Cloud.note(enabled:false)
            (mine,strangers,split,heard,read) = (nil,[],false,0,[:])
            (aside,next,holding,stillOld) = ([],nil,nil,0)
            tried = [:]
            rest()
        }
    }
    // A different password in the Keychain, and no device that uses ours, means
    // that the other devices' files are only late.
    private func share(_ state: SyncState) {
        split = !keys.share(state) && heard == 0 && !keys.all().contains { $0.password == state.password } && keys.load().map { $0.password != state.password && !aside.contains($0.salt) } ?? false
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
            let found = open(files,state.password,salt:state.salt,key:state.key,earlier:state.earlier ?? [])
            // A late file of a device whose key was replaced is no other password to reconnect with. The note of a key that
            // this phone does not have cannot be opened, but its name tells.
            aside = replaced()
            let noted = Set((Cloud.folder.asideFolders()+[Cloud.folder.url]).flatMap { (try? FileManager.default.contentsOfDirectory(atPath:$0.appendingPathComponent("Keys").path)) ?? [] })
            let old = found.closed.filter { Cloud.salt(url($0)).map { aside.contains($0) || noted.contains(SyncFolder.noteName($0)) } ?? false }
            (strangers,stillOld) = (found.closed.subtracting(old),old.count)
            heard = found.bodies.count
            if Cloud.enabled { share(state) }       // tried again at each visit, as on the Mac
            // And our own, which is newer than the vault when the trash beside it cannot be read. It is no
            // other device, so it counts for nothing above.
            return found.bodies+open([name(state)],state.password,salt:state.salt,key:state.key,earlier:state.earlier ?? []).bodies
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
            let own = name(state)
            mine = own
            // iOS may name a file only in iCloud's own list. Not here is not the same as not there.
            if everyone().contains(own), sight.copy(url(own)) == .missing { ask([own]); Cloud.note(problem:Cloud.waiting); return }
            Cloud.push(body)
        }
    }

    func status() async -> CloudStatus {
        await run { [self] in
            guard Cloud.enabled else { return CloudStatus(gone:Cloud.gone,erasing:Cloud.erasing) }
            if let held = holding {
                return CloudStatus(on:true,devices:1,updated:Cloud.updated,problem:held,asks:held == CloudText.startedOver ? "over" : nil)
            }
            var all = everyone()
            // Before others() has run, nobody knows which file is ours.
            let theirs: Set<String> = mine == nil || !reachable ? [] : all.filter { $0 != mine }
            let late: Set<String> = theirs.filter { sight.copy(url($0)) == .missing }
            ask(theirs)         // a download that failed is not announced
            // Our own file was away when something had to be sent. Once it is here, that can go on.
            let owed = Cloud.problem == Cloud.waiting ? mine : nil
            if let owed = owed { ask([owed]) }
            if let mine = mine { all.insert(mine) }
            let closed = all.intersection(strangers).count
            var status = CloudStatus(on:true,devices:max(all.count-closed,1),updated:Cloud.updated,
                               problem:!reachable ? CloudWords.off : Cloud.problem ?? notLeaving() ?? (split ? CloudWords.split : nil),
                               strangers:closed,waiting:late.count,news:theirs.subtracting(late).contains { read[$0] != stamp($0) } || owed.map { reachable && sight.copy(url($0)) != .missing } ?? false)
            // The Recovery Key was changed on another device, and the new one is not here: the page asks for it.
            if next != nil { (status.asks,status.problem) = ("changed",status.problem ?? CloudText.changed) }
            else if Cloud.asks == "both" { status.asks = "both" }
            if next != nil, keys.all().contains(where:{ $0.salt == next }) { status.news = true }       // it arrived
            if stillOld > 0 { (status.stillOld,status.problem) = (stillOld,status.problem ?? CloudText.stillOld) }
            return status
        }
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
            holding = Cloud.held(state)
            // iOS may name our own file only in iCloud's list. Not here is not the same as not there.
            if holding == CloudText.gathering, listed.contains(name(state)) { holding = nil }
            return holding
        }
    }
    func copyGone(_ state: SyncState) async -> Bool {
        // Only after iCloud's whole list, which may still name files that were just erased.
        let end = clock()+limit
        while await !run({ self.reachable && self.listedOnce() }) && clock() < end && !Task.isCancelled { try? await Task.sleep(for:.seconds(min(pace,0.2))) }
        return await run { [self] in reachable && Cloud.copyGone(listed:listed,complete:gathered) }
    }
    private func listedOnce() -> Bool { watch(); return gathered }
    func taking(after state: SyncState) async -> SyncState? {
        await run { [self] in
            // Also when this phone changed it at the same time as another device, whose note came first.
            let lost = Cloud.next(state,notes:notes) == nil ? Cloud.lost(state,notes:notes) : nil
            guard reachable, let after = Cloud.next(state,notes:notes) ?? lost else { next = nil; return nil }
            // Only for the faces that were trusted for the old key, as when connecting without typing.
            if let found = keys.all().first(where:{ $0.salt == after }) ?? keys.load().flatMap({ $0.salt == after ? $0 : nil }),
               (try? faces.mayTake(state.password)) == true, let key = try? derive(found.password,found.salt) {
                faces.typed(found.password)
                next = nil
                // What did not open with the key before may open now: nothing that was learned with it counts anymore.
                (strangers,tried,read,stillOld) = ([],[:],[:],0)
                if lost != nil { Cloud.note(asks:"both") }
                return state.taking(password:found.password,salt:found.salt,key:key,changedHere:false)
            }
            next = after
            return nil
        }
    }
    func shareChanged(_ state: SyncState) async {
        await run { [self] in
            _ = keys.shareChanged(state)
            faces.typed(state.password)         // made here, right after Face ID: this face may take it
            (next,holding) = (nil,nil)
        }
    }
    func settled(_ state: SyncState) async -> Bool { await run { [self] in reachable && gathered && Cloud.settled(state,listed:listed,notes:notes) } }
    func leave(_ body: VaultBody) async {
        guard let state = body.sync else { return }
        await run { [self] in
            guard reachable, Cloud.held(state) == nil, !(everyone().contains(name(state)) && sight.copy(url(name(state))) == .missing) else { return }
            Cloud.push(body,leaving:true)
        }
    }
    func eraseCheck(_ state: SyncState) async -> EraseCheck {
        let end = clock()+limit
        while await !run({ self.upToDate(state) }) && clock() < end && !Task.isCancelled { try? await Task.sleep(for:.seconds(min(pace,0.2))) }
        return await run { [self] in
            guard reachable else { return EraseCheck(problem:CloudText.unreachable) }
            guard gathered else { return EraseCheck(problem:CloudWords.slow) }
            return Cloud.eraseCheck(state,listed:listed)
        }
    }
    func remove(_ device: CloudDevice) async throws { try await run { try Cloud.remove(device) } }
    func eraseAll() async -> Erased {
        await run { [self] in
            guard reachable else { return Erased(left:1) }
            let erased = Cloud.eraseAll(forget:keys.forgetAll)
            if erased.left == 0 { listed = [] }
            return erased
        }
    }
    // Only after iCloud gave its whole list and every device file is here: one that came later would stay outside.
    func startOver() async throws -> SyncState {
        await run { self.readers += 1 }
        defer { queue.async { self.readers -= 1; self.rest() } }
        for _ in 0..<30 {
            let made = try await run { [self] () -> SyncState? in
                guard reachable else { throw Problem(CloudWords.off) }
                watch()
                let files = everyone()
                ask(files)
                guard gathered, files.allSatisfy({ sight.copy(url($0)) != .missing }) else { return nil }
                let password = Sync.newPassword(), salt = Sync.newSalt(), key = try derive(password,salt)
                startedOver = try Cloud.setAsideAll()
                (listed,strangers,tried) = ([],[],[:])
                return SyncState(password:password,salt:salt,key:key)
            }
            if let made = made { return made }
            try await Task.sleep(for:.seconds(pace))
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
        await run { [self] in
            guard reachable else { return [] }
            watch()
            return Cloud.devices(state,listed:listed)
        }
    }
    func copies(_ state: SyncState) async -> [DailyCopy] { await run { [self] in reachable ? Cloud.copies(state) : [] } }
    func accounts(in copy: DailyCopy,_ state: SyncState) async throws -> [Account] {
        try await run { [self] in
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
