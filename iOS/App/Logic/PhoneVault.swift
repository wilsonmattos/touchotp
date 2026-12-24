import CryptoKit
import Foundation

// Reading, writing and deriving keys can take a second. On the main thread that
// would freeze the screen, so it is refused there instead of being slow.
func offMain() throws {
    if Thread.isMainThread { throw Problem("The vault was used from the wrong place. Nothing was changed.") }
}

// One unlocked visit to this phone's vault. Runs on its own queue, so waiting
// for a file or a key never holds up the screens or Swift's shared threads.
//
// Other calls run during every await. So nothing read before one is trusted
// after it, and there is none between reading the body and writing the file.
actor PhoneVault: VaultSession {
    private let queue = DispatchSerialQueue(label:"com.rapidcrush.touchotp.vault",qos:.userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    #if os(iOS)
    static let writing: Data.WritingOptions = [.atomic,.completeFileProtection]     // unreadable while the phone is locked
    #else
    static let writing: Data.WritingOptions = .atomic       // tests on a Mac, which refuses the other one
    #endif
    private let file: URL, envelope: DeviceFile, key: SymmetricKey, cloud: any CloudService
    private let iCloudHas: @Sendable (VaultBody) -> Bool
    private let clock: @Sendable () -> Int      // seconds since 1970. It decides about the trash and the deadline of a share
    private let share: ShareDevice?             // this device's sharing keys. nil: no sharing here
    private var body: VaultBody
    private var moved: [TrashItem] = []         // see taken()
    private var disk: Data?
    private var unsent = false, sending: Task<Void,Never>?
    private var earlier: Task<Void,Never>?      // what the visit before this one is still sending
    private var retired = false
    // Tests pass a random key and any envelope. The app passes what DeviceVault.open returned.
    init(file: URL,envelope: DeviceFile,key: SymmetricKey,disk: Data?,cloud: any CloudService,after earlier: Task<Void,Never>? = nil,
         clock: @escaping @Sendable () -> Int = { Trash.now },iCloudHas: @escaping @Sendable (VaultBody) -> Bool = { Cloud.holds($0) },share: ShareDevice? = ShareDevice.live) throws {
        try offMain()
        body = disk == nil ? VaultBody(accounts:[],sync:nil) : try DeviceVault.read(file,envelope:envelope,key:key)
        self.file = file; self.envelope = envelope; self.key = key; self.disk = disk; self.cloud = cloud
        self.earlier = earlier; self.clock = clock; self.iCloudHas = iCloudHas; self.share = share
    }

    // Sharing. The clock is the device's own: a share's deadline is judged by it, with the slack in ShareRules.
    func sharing<T: Sendable>(_ work: @escaping @Sendable (VaultBody,Int,Int,ShareDevice) throws -> (T,VaultBody)) async throws -> T {
        guard let share else { throw Problem(PeopleWords.unavailable) }
        try offMain()
        let (answer,next) = try work(body,clock(),2,share)
        _ = try put(next)
        return answer
    }

    func accounts() -> [Account] { body.accounts }
    private func time() -> TrashTime { DeviceVault.time(beside:file,clock(),options:Self.writing) }
    func trash() -> [TrashItem] { Sync.items(body,now:time().now) }
    func taken() -> [TrashItem] { defer { moved = [] }; return moved }
    func syncing() -> Bool { body.sync != nil }
    func backupPassword() -> String? { body.sync?.password }

    // Accounts
    func add(_ entry: Account) async throws -> [Account] {
        try entry.validate()
        guard !body.accounts.contains(where:{ $0.token.key == entry.token.key }) else {
            throw Problem("This account is already in TouchOTP. Open it to make changes.")
        }
        return try save(body.accounts+[entry])
    }
    func replace(_ old: Account,with new: Account) async throws -> [Account] {
        let i = try place(old), stored = body.accounts[i]
        var kept = new
        kept.id = stored.id
        kept.token = stored.token
        if new.icon == old.icon { kept.icon = stored.icon }     // it may have arrived while the form was open
        try kept.validate()
        var next = body.accounts
        next[i] = kept
        return try save(next)
    }
    func remove(_ account: Account) async throws -> [Account] {
        var next = body.accounts
        next.remove(at:try place(account))
        return try save(next)
    }
    // Neither asks whether the accounts changed, as a save does: the trash is a change too.
    func putBack(_ id: UUID) async throws -> [Account] { try put(Sync.putBack(id,in:body,now:time().now,from:2)) }
    func erase(_ ids: Set<UUID>) async throws -> [Account] { try put(Sync.erase(ids,in:body)) }
    func fillIcon(_ icon: Data,for id: UUID) async throws -> [Account] {
        guard !icon.isEmpty, icon.count <= Account.iconLimit,
              let i = body.accounts.firstIndex(where:{ $0.id == id && $0.icon == nil }) else { return body.accounts }
        var next = body.accounts
        next[i].icon = icon
        return try save(next)
    }
    func importAccounts(_ incoming: [Account]) async throws -> [Account] { try save(adding(incoming,to:body.accounts)) }
    // Get My Accounts: from the vault as it is now, and saved in the same step. A lock before the write adds nothing, and one
    // during it waits for its end, see StepPass.
    func getOldAccounts(_ old: OldKey,while pass: StepPass = StepPass()) async throws -> OldAccounts {
        guard !retired else { throw LockProblem.canceled }
        let (next,result) = try old.added(to:body)
        try pass.run { _ = try put(next) }
        return result
    }

    // Backup files
    func backup(password: String) async throws -> Data {
        try offMain()
        // A file that may be handed to somebody must not open everything in iCloud too.
        guard password != body.sync?.password else { throw Problem("This is your iCloud Recovery Key. Use a different one for this file.") }
        return try Backup.seal(body.accounts,password:password)
    }
    func openBackup(_ file: Data,password: String?) async throws -> [Account] {
        try openBackupFile(file,password:password ?? body.sync?.password)
    }

    // iCloud
    func refresh() async -> [Account] {
        let status = await cloud.status()
        guard !retired else { return body.accounts }
        guard let before = body.sync else {
            // Without iCloud only the 30 days can change something.
            let tidy = Sync.tidied(body,now:time().now)
            if tidy != body { try? store(tidy) }
            if status.on { await cloud.disconnected() }     // the app was closed halfway through turning it off
            return body.accounts
        }
        if !status.on { await cloud.connected(before) }     // or halfway through connecting
        // This device's sharing keys go into its own iCloud file once they exist, under the name it has now.
        if let share, !retired, let adopted = try? Sharing.adopt(body,me:share,create:false), adopted != body { try? store(adopted) }
        // The iCloud copy was deleted elsewhere. Every account and the Trash stay, nothing is written there,
        // and iCloud is turned off here, so that the person decides whether a new iCloud copy begins.
        if await cloud.copyGone(before) {
            guard !retired, body.sync != nil else { return body.accounts }
            try? store(Sync.alone(body))
            if body.sync == nil {
                await finishSending()
                await cloud.disconnected()
                Cloud.note(gone:true)
            }
            return body.accounts
        }
        // Started over elsewhere, or not ready to tell: nothing is read or sent until that is solved.
        // The 30 days end all the same, in the files of this device only. Nothing is sent.
        // First, the Recovery Key may have been changed on another device. From iCloud Keychain it is taken at once, for the same
        // faces, and the next send seals this phone's files again with it. Otherwise the person is asked. That also ends a wait
        // for a file of this phone that has the new key, or that was removed. Never the one after a Start Over.
        var stop = await cloud.held(before)
        if stop == nil || [CloudText.gathering,CloudText.foreign,CloudText.changed].contains(stop), let taken = await cloud.taking(after:before),
           !retired, let now = body.sync, now.salt == before.salt {
            var next = body
            next.sync = now.with(keysOf:taken)
            try? store(next)
            if let now = body.sync { stop = await cloud.held(now) }
        }
        if stop != nil {
            let tidy = Sync.tidied(body,now:time().now)
            if !retired, tidy != body { try? store(tidy) }
            return body.accounts
        }
        guard let before = body.sync else { return body.accounts }
        let others = await cloud.others(before)
        guard !retired, body.sync != nil else { return body.accounts }
        // Any problem leaves the accounts as they were, and the next refresh tries again.
        // The 30 days end all the same.
        let today = time(), old = body
        let merged = (try? Sync.merge(old,with:others,now:today.now,opened:today.opened)) ?? Sync.tidied(old,now:today.now)
        if merged != old, (try? store(merged,keepPrevious:true)) != nil {
            moved += Sync.moved(old,body,now:today.now)
            send()
            return body.accounts
        }
        // The last update never arrived, the app ended before it was sent, or somebody
        // deleted our file in iCloud. Comparing needs no note that could get lost too.
        if status.problem != nil || !iCloudHas(body) {
            send()
            await finishSending()       // so Settings can say whether it worked this time
        } else { await settle() }
        return body.accounts
    }
    func connect(_ state: SyncState) async throws -> [Account] {
        // After a Start Over the keys before this one only read, from the first file on.
        let first = joined(state)
        var over: Set<Data> = []
        if let kept = await cloud.taking(after:first), kept.salt == first.salt { over = first.earlierSalts.subtracting(kept.earlierSalts) }
        let others = await cloud.others(first.retiring(over))
        // From the vault as it is now: an account may have been saved during the wait.
        var mine = body
        mine.sync = joined(state).retiring(over)
        let now = time().now, old = body
        try store(Sync.merge(mine,with:others,now:now,joining:true),keepPrevious:true)
        moved += Sync.moved(old,body,now:now)
        if let now = body.sync { await cloud.connected(now) }
        send()
        return body.accounts
    }
    // Connecting again changes only the password. The device keeps its name in
    // iCloud and everything it knows about changes and removals.
    //
    // The first time, every account here starts without a mark, which counts as 0.
    // It may come from an old backup, and the Macs' accounts start at 1. So what
    // iCloud has wins, also when its file arrives only after connecting.
    // The key it had is kept until no file in iCloud needs it: this phone's daily copies are sealed again with
    // the new one first, see SyncState.earlier.
    private func joined(_ state: SyncState) -> SyncState {
        guard var now = body.sync else { return state }
        if let key = state.key { return now.taking(password:state.password,salt:state.salt,key:key,changedHere:false) }
        (now.password,now.salt,now.key) = (state.password,state.salt,state.key)
        return now
    }
    // This phone's file says, as its last word, that iCloud is off here, so that another device may delete the
    // iCloud copy. Without that word, for example offline, this phone still counts there.
    func disconnect() async throws {
        await finishSending()
        if body.sync != nil, !retired { await cloud.leave(body) }
        if body.sync != nil { try store(Sync.alone(body)) }      // the trash stays too
        await finishSending()           // a late one would note a new date after the note below
        await cloud.disconnected()
    }

    // Change Recovery Key. The vault takes the new key first and keeps the old one, so every file in iCloud stays
    // readable here at any moment. The send that follows writes the note for the other devices, then seals this
    // phone's daily copies and its own file again. The old key goes once no file in iCloud is locked with it.
    func changeKey() async throws -> String {
        guard let state = body.sync else { throw Problem(CloudWords.off) }
        if let stop = await cloud.held(state) { throw Problem(stop) }
        try offMain()
        // Only while this phone's own file is here and has everything, locked with the key it has now. Otherwise nothing could be
        // written there, no note would tell of the new key, and turning iCloud off would forget the change.
        // It is sent once more in any case: that says whether iCloud takes it now, see Cloud.push.
        send(); await finishSending()
        guard iCloudHas(body), Cloud.problem == nil else { throw Problem(CloudText.changeWaits) }
        let password = Sync.newPassword(), salt = Sync.newSalt()
        let key = try Backup.derive(password,salt:salt).withUnsafeBytes { Data($0) }
        guard let now = body.sync, now.salt == state.salt else { throw Problem("iCloud changed meanwhile. Nothing was changed. Try again.") }
        var next = body
        next.sync = now.taking(password:password,salt:salt,key:key,changedHere:true)
        try store(next)
        await cloud.shareChanged(next.sync!)
        send()
        return password
    }

    // Delete the iCloud Copy, see "Deleting the iCloud copy" in Design/SYNC.md. A whole visit to iCloud first,
    // so that every account another device sent is here.
    func eraseCheck() async -> EraseCheck {
        guard body.sync != nil else { return EraseCheck(problem:CloudWords.off) }
        _ = await refresh()
        await finishSending()
        guard let state = body.sync else { return EraseCheck(problem:CloudWords.off) }
        return await cloud.eraseCheck(state)
    }
    func removeDevice(_ device: CloudDevice) async throws {
        guard body.sync != nil else { throw Problem(CloudWords.off) }
        try await cloud.remove(device)
    }
    // Checks once more, leaves iCloud as Turn Off does, and only then erases. A refusal changes nothing. From then
    // on this vault is never touched, and an end at any moment leaves iCloud partly erased with the Recovery Key
    // still in iCloud Keychain. Settings then offers Delete the Rest, also after a restart.
    func eraseCloud() async throws -> Erased {
        let check = await eraseCheck()
        guard check.mayErase else { throw Problem(check.problem ?? CloudText.stillUsed) }
        guard body.sync != nil, !retired else { throw LockProblem.canceled }
        try store(Sync.alone(body))
        await finishSending()
        await cloud.disconnected()
        Cloud.note(erasing:true)
        return await cloud.eraseAll()
    }
    func eraseRest() async throws -> Erased {
        guard body.sync == nil, Cloud.erasing else { throw Problem("Nothing is left to delete in iCloud.") }
        guard !retired else { throw LockProblem.canceled }
        return await cloud.eraseAll()
    }

    // The Devices page: this phone first, with the name it sends, then every other device in iCloud.
    func devices() async -> [CloudDevice] {
        guard let state = body.sync else { return [] }
        let others = await cloud.devices(state)
        guard let now = body.sync else { return [] }
        let this = CloudDevice(file:SyncFolder.name(now.device),changed:nil,name:now.name ?? DeviceName.standard,isThis:true)
        return [this]+others
    }
    // The name goes into the vault, and with the next send into this phone's own file, where the other devices read it.
    func rename(_ typed: String) async throws -> [CloudDevice] {
        guard let name = DeviceName.tidy(typed) else { throw Problem(DeviceName.problem) }
        guard let state = body.sync else { throw Problem(CloudWords.off) }
        if state.name ?? DeviceName.standard != name {
            var next = body
            next.sync?.name = name
            _ = try put(next)
        }
        return await devices()
    }
    // The Daily Backups page. A day is opened with the Recovery Key this vault holds, or one it replaced.
    func copies() async -> [DailyCopy] {
        guard let state = body.sync else { return [] }
        return await cloud.copies(state)
    }
    func accounts(in copy: DailyCopy) async throws -> [Account] {
        guard let state = body.sync else { throw Problem(CloudWords.off) }
        return try await cloud.accounts(in:copy,state)
    }

    // Returns when the newest change has been handed over, or has failed.
    func finishSending() async { while let now = sending { await now.value } }
    // Always the newest body, so two quick saves cannot arrive in the wrong order.
    private func send() {
        unsent = body.sync != nil
        guard unsent, sending == nil else { return }
        sending = Task { await sendAll() }
    }
    private func sendAll() async {
        await earlier?.value
        earlier = nil
        // A change saved while settle waits is sent too, before this ends: nobody else sends it.
        repeat {
            while unsent, body.sync != nil {
                unsent = false
                await cloud.send(body)
            }
            await settle()
        } while unsent && body.sync != nil
        sending = nil
    }
    // The keys that ours replaced go once no file in iCloud is locked with them. The files are the same either way.
    private func settle() async {
        guard let state = body.sync, state.earlier != nil, await cloud.settled(state), !retired, let now = body.sync, now == state else { return }
        var next = body
        next.sync = now.settled
        try? store(next)
    }
    // Called before the next visit reads the file. From then on this one writes
    // nothing, or the next one could not save anymore. What it already wrote is
    // still sent, and the next visit waits for that before it sends its own.
    func retire() -> Task<Void,Never>? {
        retired = true
        return sending
    }

    // A picture that arrived meanwhile is not a change somebody made.
    private func place(_ account: Account) throws -> Int {
        guard let i = body.accounts.firstIndex(where:{ stored in
            var same = account
            same.icon = stored.icon
            return same == stored
        }) else { throw Problem("This account changed on another device. Nothing was saved. Open it again.") }
        return i
    }
    private func save(_ accounts: [Account]) throws -> [Account] {
        if accounts == body.accounts { return accounts }
        // A change made here is newer than what another device had when it connected.
        // Those start at 1, so the first change after our zeros has to skip it.
        return try put(Sync.change(body,to:accounts,now:time().now,from:2))
    }
    private func put(_ next: VaultBody) throws -> [Account] {
        if next != body {
            try store(next)
            send()
        }
        return body.accounts
    }
    // Memory follows the file, never the other way around.
    private func store(_ next: VaultBody,keepPrevious: Bool = false) throws {
        try offMain()
        guard !retired else { throw LockProblem.canceled }
        (disk,body) = try DeviceVault.write(next,over:body,to:file,envelope:envelope,key:key,expecting:disk,
                                            keepPrevious:keepPrevious,options:Self.writing)
    }
}

// What an import makes of the list. The setup key decides, as it does when adding
// by hand: an older version of an account that was edited since is not a second one.
func adding(_ incoming: [Account],to local: [Account]) throws -> [Account] {
    let here = Set(local.map(\.token.key))
    return try merge(incoming.filter { !here.contains($0.token.key) },into:local)
}

// Needs no vault, so a new iPhone can look into a backup before it saves anything.
func openBackupFile(_ file: Data,password: String?) throws -> [Account] {
    try offMain()
    guard let given = password else { throw Problem("Enter the File Password of this backup.") }
    do { return try Backup.open(file,password:given) } catch {
        // Copying a password often takes a space or a line break along.
        guard given.trimmed != given, !given.trimmed.isEmpty else { throw error }
        return try Backup.open(file,password:given.trimmed)
    }
}

// Only the start of the file. Whether a password opens it is another question.
func looksLikeBackup(_ file: Data) -> Bool { Backup.salt(of:file) != nil }
