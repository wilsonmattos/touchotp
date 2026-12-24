import Foundation
import Observation

enum Sheet: Identifiable, Hashable, Sendable {
    case add(link: String?)     // an otpauth link that another app opened, if any
    case edit(UUID)
    case setupQR(UUID)          // only through showSetupQR
    case connect
    case settings
    case restore                // a backup file, before there is a vault
    case trash                  // from the codes list. Settings has the same page
    case pin                    // the Access PIN, offered once when the vault is made. Settings has the same page
    case newKey                 // the Recovery Key that Start Over in iCloud just made, see AppModel.newKey
    case share(UUID)            // Share on an account's page: choose a person, then the share sheet
    case card                   // a card that came as a file, and its 6 words
    case received               // a share that came as a file, before it is added
    var id: Self { self }
    var isSecret: Bool { switch self { case .setupQR, .newKey, .share, .card, .received: return true; default: return false } }
    // Covers the whole screen, as in TouchSafe. The others are sheets.
    var isFull: Bool { switch self { case .settings, .connect, .pin, .newKey, .share, .card, .received: return true; default: return false } }
}

enum Look: String, CaseIterable, Sendable { case system = "Match System", light = "Light", dark = "Dark" }

struct Notice: Identifiable, Equatable, Sendable {
    let id = UUID()
    let title: String
    let text: String
    var wayOut: LockStep? = nil     // a second button that fixes it
    var opensTrash = false          // or one that opens the Trash
    var names = false               // it names accounts, so a lock takes it away
}

struct Banner: Equatable, Sendable {
    let id = UUID()
    let text: String
}

// One panel of the system: for choosing a file or a photo, or a place for a file. It is not the app's own, so it can answer after
// a lock, even in the next opening. An answer counts only in the opening its panel was asked for in, see iOS/App/SystemPanels.swift.
struct SystemPanel {
    var open = false
    private(set) var number = 0     // goes up with every panel, so an answer never speaks for a newer one
    private var visit: Int?
    @MainActor mutating func show(_ model: AppModel) {
        visit = model.pagesInFront ? model.visit : nil
        open = visit != nil
        if open { number += 1 }
    }
    @MainActor @discardableResult func answer(_ model: AppModel,_ use: () -> Void) -> Bool {
        guard let visit, visit == model.visit else { return false }
        use()
        return true
    }
}

// What a page that stays through a lock reads from outside the app. One at a time, and the newest counts. A lock ends it, and
// the page says so.
@MainActor @Observable final class LateRead {
    enum Kind: Sendable {
        case photo, copy, file
        var dropped: String {
            switch self {
            case .photo: return "The photo was not used, because TouchOTP locked. Choose it again."
            case .copy: return "What you copied was not used, because TouchOTP locked. Paste it again."
            case .file: return "The file was not opened, because TouchOTP locked. Choose it again."
            }
        }
    }
    private(set) var now: Kind?
    @ObservationIgnored private var turn = 0
    // `use` gets the answer, unless the app locked or something newer took its place.
    @discardableResult func read<T>(_ kind: Kind,_ model: AppModel,_ work: @escaping () async throws -> T,then use: @escaping (Result<T,Error>) -> Void) -> Task<Void,Never> {
        turn += 1
        now = kind
        let mine = turn, visit = model.visit
        return Task {
            let found: Result<T,Error>
            do { found = .success(try await work()) } catch { found = .failure(error) }
            guard mine == turn, visit == model.visit else { return }
            now = nil
            use(found)
        }
    }
    func stop() { turn += 1; now = nil }
    // For the page, at every lock: what to say about what was on its way.
    func locked() -> String? { defer { stop() }; return now?.dropped }
}

// What the screens show and do. Every wait here can be crossed by a lock, so
// each one remembers its visit and drops what arrives for an older one.
@MainActor @Observable final class AppModel {
    enum Phase: Equatable { case starting, welcome, locked(LockProblem?), unlocking, open }
    private(set) var phase = Phase.starting
    private(set) var covered = true
    private(set) var accounts: [Account] = []       // empty unless open
    private(set) var trash: [TrashItem] = []        // deleted accounts that can be put back. Empty unless open
    private(set) var cloud = CloudStatus()
    private(set) var refreshing = false
    private(set) var banner: Banner?
    private(set) var copied: UUID?                  // shows a check mark on that account for a moment
    private(set) var syncing = false                // this vault shares its accounts through iCloud
    private(set) var offersCloud = false            // accounts here, iCloud off, not yet declined
    private(set) var asking = false                 // our own Face ID question is on screen
    var newKey: String?                             // a Recovery Key that was just made, until its page closes. Emptied at every lock
    var typedKey = ""                               // a Recovery Key that is being typed on the Connect page. Emptied at every lock, too
    private var expecting = false                   // connected to other devices, and nothing has come yet
    var path: [UUID] = []                           // account pages, by ID
    var sheet: Sheet? {
        didSet {
            if sheet == .trash { untold = [] }      // they are on the screen now
            if sheet != .settings {
                (settingsPage,settingsBackup) = (nil,nil)
                if data.page != nil { data.clear() }        // Devices and Daily Backups go with Settings too
            }
            if sheet == nil, let link = waitingLink { waitingLink = nil; openSoon(link) }
            // A card or a share that waited for a form: its 24 hours are running.
            else if sheet == nil, !inbox.isEmpty { Task { try? await Task.sleep(for:.seconds(0.6)); await takeIncoming() } }
            settleOpening()
        }
    }
    var settingsPage: SettingsPage?                 // a page over Settings, see SettingsDesk.swift
    var settingsBackup: SettingsBackup?             // Export or Import, in place of Settings' contents
    var question: Question?                         // over the page in front. Gone at every lock
    // A Recovery Key was made on this device and nobody said it was saved. Its page offers Later and Saved meanwhile,
    // and the reminder comes at every unlock.
    private(set) var keyUnsaved = false
    var notice: Notice?
    var noticeInFront: Notice? { opensFile ? nil : notice }     // an alert over the plain screen would be in the way of the file's page, so it waits for that
    var query = ""
    var look = Look.system {                        // saved, and applied to every window
        didSet { if Self.savedLook != look { UserDefaults.standard.set(look.rawValue,forKey:Self.lookKey) } }
    }
    var websiteIcons = true {                       // saved
        didSet { if Self.savedIcons != websiteIcons { UserDefaults.standard.set(websiteIcons,forKey:Self.iconsKey) } }
    }
    let pin = PinDesk()                             // the Access PIN, see PinModel.swift
    let data = DataDesk()                           // the Devices and Daily Backups pages, see the end of this file
    let people = PeopleDesk()                       // People, Share and a share that came in, see the end of this file
    @ObservationIgnored var inbox: [Data] = []      // cards and share files another app handed over, in order, until the vault is open
    @ObservationIgnored var handling = false        // one file is being taken: no other is, see takeIncoming
    @ObservationIgnored var reading = 0             // files still being read from where another app left them
    @ObservationIgnored private var clearing: Task<Void,Never>? // a page that gave way to a file is still moving away, see giveWay
    @ObservationIgnored var readWait = 12.0         // seconds a read may take before it is given up; tests set a shorter one
    @ObservationIgnored var readFile: @Sendable (URL) throws -> Data = { try AppModel.readInPlace($0) }       // tests bring a read that never ends
    private(set) var opensFile = false              // a file is being read or opened: a plain screen is in front of the codes, see settleOpening
    @ObservationIgnored var shareTurn = 0           // which sealed file here the 5 minutes belong to
    @ObservationIgnored var shareLife = Double(ShareRules.copyKept) // seconds a sealed file or the owner's card file stays here; tests set a shorter one
    var hideCodes = false {                         // saved. The list shows no codes, the account pages do
        didSet { if Self.savedHiding != hideCodes { UserDefaults.standard.set(hideCodes,forKey:Self.hidingKey) } }
    }
    @ObservationIgnored let services: Services
    @ObservationIgnored var now: () -> Date = { Date() }    // tests set their own clock
    @ObservationIgnored private var policy = LockPolicy()
    @ObservationIgnored private var session: (any VaultSession)?
    @ObservationIgnored private var gate: (any VaultGate)?      // the enrolled faces changed, and the password is not here yet
    private(set) var visit = 0                              // goes up at every lock
    @ObservationIgnored private var pinPass = StepPass()    // of the step of the Access PIN that runs now, see endPinStep
    @ObservationIgnored private var oldPass = StepPass()    // of Get My Accounts in this opening
    // Looks into iCloud and questions that a lock ends early, so that the opened vault goes with it, see look and untilLock.
    @ObservationIgnored private var looks: [UUID:(stop: @Sendable () -> Void,over: @Sendable () async -> Void)] = [:]
    @ObservationIgnored private var asksAtStart = false     // the app came to the front before start() ran
    @ObservationIgnored private var copies = 0
    @ObservationIgnored private var looking = false
    // Set by a page whose content would be gone if another sheet took its place.
    @ObservationIgnored var holdsWork = false
    @ObservationIgnored private var waitingLink: URL?
    @ObservationIgnored private var untold: Set<UUID> = []  // went to the trash by itself. Until the person has answered. No names: a locked app keeps this
    // The same name as in SiteIcon, so one switch decides for both.
    private static let iconsKey = "websiteIcons", lookKey = "look", hidingKey = "hideCodes", declinedKey = "cloudDeclined", expectingKey = "cloudExpecting", adviceKey = "passwordAdvice"
    private static let advice = "Keep your Recovery Key"

    init(_ services: Services) {
        self.services = services
        Self.sweepOutbox()          // a sealed share or a card that a stopped app left behind
        if let saved = Self.savedLook { look = saved }
        if let saved = Self.savedIcons { websiteIcons = saved }
        hideCodes = Self.savedHiding
        expecting = UserDefaults.standard.bool(forKey:Self.expectingKey)
        keyUnsaved = UserDefaults.standard.bool(forKey:Self.adviceKey)
    }
    // Only a change is written. Reading must not save, or a launch argument would stay for good.
    private static var savedLook: Look? { UserDefaults.standard.string(forKey:lookKey).flatMap(Look.init) }
    private static var savedIcons: Bool? { UserDefaults.standard.object(forKey:iconsKey) as? Bool }
    private static var savedHiding: Bool { UserDefaults.standard.bool(forKey:hidingKey) }

    var isOpen: Bool { phase == .open }
    var pagesInFront: Bool { isOpen || phase == .welcome }      // and not the lock screen
    var unlockName: String { services.vault.unlockName }
    var results: [Account] { matches(accounts,query:query) }
    // How many deleted accounts the same search finds, when it finds nothing else.
    var foundInTrash: Int { results.isEmpty ? matches(trash.map(\.account),query:query).count : 0 }
    func account(_ id: UUID) -> Account? { accounts.first { $0.id == id } }
    // Nothing to show, but there is more to come. Once another device's file has
    // been read and is empty too, that is no longer true.
    var awaitsAccounts: Bool { isOpen && syncing && accounts.isEmpty && (cloud.waiting > 0 || cloud.news || expecting && cloud.devices < 2) }

    // App life. Called by TouchOTPApp only.
    func start() async {
        guard phase == .starting else { return }
        phase = services.vault.exists ? .locked(nil) : .welcome
        if asksAtStart { asksAtStart = false; await unlock() }
    }
    func moved(to scene: AppScene) {
        let step = policy.moved(to:scene,isOpen:isOpen || waitsForKey,now:now())
        covered = policy.covered
        follow(step)
        if !covered { takeWaitingFile() }
    }
    // The cover has cleared (the scene is active again after Face ID): a card or share that waited is taken now, so its page
    // or the reading screen is the first thing in front. Safe to call at any time: it does nothing when no file waits, when
    // one is being taken, or when a page is up (that page's closing takes the next file).
    func takeWaitingFile() {
        guard isOpen, !covered, !handling, sheet == nil, !inbox.isEmpty else { return }
        Task { await takeIncoming() }
    }
    func touched() { policy.touched(now()) }
    func tick() {                                           // every few seconds while in front
        guard !covered else { return }
        follow(policy.check(now(),isOpen:isOpen || waitsForKey))
        lookAgain()
    }
    func openLink(_ url: URL) {
        if url.isFileURL { receive(url); return }
        guard url.scheme?.lowercased() == "otpauth", sheet != .add(link:url.absoluteString) else { return }
        if sheet != nil && holdsWork {
            waitingLink = url
            notice = Notice(title:"Finish this page first",text:"TouchOTP opens the setup link after that.")
            return
        }
        notice = nil
        question = nil
        // A sheet cannot come while a full page is still going away, so it waits for that.
        if sheet?.isFull == true { waitingLink = url; sheet = nil; return }
        sheet = .add(link:url.absoluteString)
    }
    // The sheet in front is still moving away.
    private func openSoon(_ link: URL) {
        Task {
            try? await Task.sleep(for:.seconds(0.6))
            openLink(link)
        }
    }
    private func follow(_ step: LockPolicy.Step) {
        switch step {
        case .nothing: break
        case .lock: asksAtStart = false; lock()
        case .unlock:
            if phase == .starting { asksAtStart = true } else { Task { await unlock() } }
        }
    }

    // Lock
    func unlock() async {
        guard case .locked = phase else { return }
        phase = .unlocking
        let turn = visit
        do {
            let vault = services.vault, opened = try await untilLock { try await vault.open("Unlock your codes") }
            let list = await opened.accounts(), deleted = await opened.trash(), syncs = await opened.syncing()
            guard turn == visit else { return }
            enter(opened,list,deleted,syncs)
        } catch {
            await refreshPin()      // what the lock screen offers besides its button
            guard turn == visit else { return }
            if let changed = error as? FaceChanged { wait(behind:changed); return }
            if let problem = error as? LockProblem { phase = .locked(problem); return }
            phase = .locked(.canceled)      // the button alone; the notice says why
            explain(error,"TouchOTP could not open")
        }
    }
    // The vault is open behind the page for the Recovery Key. Not for longer than three minutes without use, as when it is open.
    private func wait(behind changed: FaceChanged) { gate = changed.gate; phase = .locked(.newFace); policy.touched(now()) }
    private var waitsForKey: Bool { phase == .locked(.newFace) && gate != nil }
    // The Recovery Key, after the enrolled faces changed. A wrong one throws, and the next try goes on.
    func prove(_ password: String) async throws {
        guard phase == .locked(.newFace) else { return }
        guard let gate = gate else { phase = .locked(nil); await unlock(); return }
        let turn = visit
        let opened = try await gate.enter(password)
        let list = await opened.accounts(), deleted = await opened.trash(), syncs = await opened.syncing()
        guard turn == visit, phase == .locked(.newFace) else { return }
        enter(opened,list,deleted,syncs)
    }
    func lock() {
        visit += 1
        endPinStep()
        oldPass.end(); oldPass = StepPass()
        opensFile = false
        gate = nil
        asking = false
        refreshing = false
        syncing = false
        accounts = []
        trash = []
        copied = nil
        banner = nil
        pin.lock()
        data.clear()
        endSharing()            // the sealed file and the owner's card file are erased, and the pages forget what they showed
        people.clear()
        if sheet?.isSecret == true { sheet = nil }
        newKey = nil
        typedKey = ""
        question = nil
        // The lock screen asks, and has the button itself. The other one comes back after it.
        if notice?.wayOut != nil || notice?.opensTrash == true || notice?.names == true { notice = nil }
        let leaving = session, late = Array(looks.values)
        session = nil
        looks = [:]
        late.forEach { $0.stop() }
        switch phase {
        case .open, .unlocking, .locked(.newFace?): phase = .locked(nil)
        case .welcome: if services.vault.exists { phase = .locked(nil) }
        case .starting, .locked: break
        }
        giveWay()               // a file that came before the lock
        // The newest change may still be on its way to iCloud. A look into iCloud lets go of the vault first, or iOS could
        // pause the app with it still open.
        guard let leaving = leaving else { return }
        let done = services.phone.keepRunning("Sending to iCloud")
        Task { for look in late { await look.over() }; await leaving.finishSending(); done() }
    }
    // On the lock screen it unlocks right after. Anywhere else the page asks its own
    // question again. True when Face ID works again and the app is still in front.
    @discardableResult func clearLockout() async -> Bool {
        let locked = phase == .locked(.lockedOut), turn = visit
        guard locked || phase == .open || phase == .welcome, !asking else { return false }
        if locked { phase = .unlocking } else { asking = true }
        defer { if !locked && turn == visit { asking = false } }
        do {
            let vault = services.vault
            try await untilLock { try await vault.clearLockout() }
            guard turn == visit else { return false }
            if locked { phase = .locked(nil); await unlock() }
            return true
        } catch {
            guard turn == visit else { return false }
            if locked { phase = .locked(.lockedOut) }       // still true, and the button is still the way out
            if error as? LockProblem != .lockedOut { explain(error,"The passcode was not accepted") }
            return false
        }
    }
    // The button beside a Face ID problem. True when the same question can be asked again.
    func solve(_ step: LockStep) async -> Bool {
        switch step {
        case .settings: openSettings(); return false        // the person comes back alone
        case .passcode: return await clearLockout()
        default: return false
        }
    }
    // The same button in an alert, which is gone by the time it is solved.
    func solve(_ shown: Notice) async {
        if notice == shown { notice = nil }
        if let step = shown.wayOut, await solve(step) { say("\(unlockName) works again. Try once more.") }
    }
    func startAgain() async {
        guard case .locked(let problem?) = phase, problem.mayStartAgain else { return }
        phase = .unlocking
        gate = nil
        let turn = visit
        do {
            try await services.vault.setAside()
            path = []
            untold = []
            if case .add = sheet {} else { sheet = nil }    // the others belong to the old accounts
            phase = services.vault.exists ? .locked(nil) : .welcome
        } catch {
            guard turn == visit else { return }
            phase = .locked(problem)
            explain(error,"TouchOTP could not start again")
        }
    }
    // False when the person canceled. Any other problem becomes a notice.
    // When Face ID last said yes. On a real iPhone the cover of its sheet can come just after the answer, and that
    // cover is no leaving: a secret shown right after the yes stays (the cover still hides the screen). See SecretScreen.
    @ObservationIgnored private var yesAt: Date?
    var justConfirmed: Bool { yesAt.map { now().timeIntervalSince($0) < 1.5 } ?? false }
    func confirm(_ reason: String) async -> Bool {
        guard !asking else { return false }
        asking = true
        let turn = visit
        defer { if turn == visit { asking = false } }
        let vault = services.vault
        do { try await untilLock { try await vault.confirm(reason) } } catch {
            guard turn == visit else { return false }
            if error as? LockProblem == .newFace {      // enrolled since the last unlock: back to the start
                if isOpen { lock(); Task { await unlock() } }
            } else { explain(error,"\(unlockName) is needed") }
            return false
        }
        guard turn == visit else { return false }
        yesAt = now()
        touched()           // somebody is there, also when the answer took longer than three minutes
        return true
    }
    private func enter(_ opened: any VaultSession,_ list: [Account],_ deleted: [TrashItem],_ syncs: Bool) {
        session = opened
        gate = nil
        syncing = syncs
        show(list,deleted)
        pin.opened()
        phase = .open
        settleOpening()         // in the same update as the unlock: the codes never show before the page of a file that is coming
        policy.touched(now())
        advise()
        tell()
        Task { await refresh() }        // the accounts on this phone are already showing
        if !inbox.isEmpty { Task { await takeIncoming() } }
    }
    // Without a vault, the first save, import or connection makes one. The form stays in
    // front meanwhile, so the phase does not change before the answer.
    private func visitNow(_ reason: String) async throws -> any VaultSession {
        if let session = session { return session }
        guard phase == .welcome, !asking else { throw LockProblem.canceled }
        asking = true
        let turn = visit
        defer { if turn == visit { asking = false } }
        let opened: any VaultSession
        let vault = services.vault
        do { opened = try await untilLock { try await vault.open(reason) } } catch let changed as FaceChanged {
            // Only a vault that was there before has a gate. The lock screen takes over.
            if turn == visit { wait(behind:changed) }
            throw LockProblem.canceled
        }
        let list = await opened.accounts(), deleted = await opened.trash(), syncs = await opened.syncing()
        guard turn == visit else { throw LockProblem.canceled }
        enter(opened,list,deleted,syncs)
        if services.vault.hasPin { offerPinSoon() }
        return opened
    }
    // The trash first: the page of an account that just went says where it is.
    private func show(_ list: [Account],_ deleted: [TrashItem]) {
        trash = deleted
        accounts = list
    }
    private func openSession() throws -> any VaultSession {
        guard let session = session else { throw LockProblem.canceled }
        return session
    }

    // Accounts
    // A touch on a row. `beside`: the window has room for the account next to the list.
    func choose(_ account: Account,beside: Bool) {
        guard isOpen else { return }
        if !hideCodes { copyCode(account) }
        if hideCodes || beside { path = [account.id] }
    }
    func copyCode(_ account: Account) {
        guard isOpen else { return }
        services.phone.copy(account.token.current(now().timeIntervalSince1970).code,.nearbyDevices)
        services.phone.feel(.done)
        say("Copied the code for \(account.site)")
        copied = account.id
        copies += 1
        let copy = copies
        Task {
            try? await Task.sleep(for:.seconds(2))
            if copy == copies { copied = nil }
        }
    }
    // The Recovery Key is offered to nearby devices like a code, because a Mac of the same person needs it,
    // and is gone after the same 30 seconds.
    func copyRecoveryKey(_ key: String) {
        services.phone.copy(key,.nearbyDevices)
        services.phone.feel(.done)
        say("Copied for 30 seconds")
    }
    func add(_ entry: Account) async throws {
        let session = try await visitNow("Protect your accounts")
        try await change(session) { try await $0.add(entry) }
        guard isOpen else { return }        // a locked app names no account
        say("Added \(entry.site)")
        fetchIcon(entry)
    }
    func replace(_ old: Account,with new: Account) async throws {
        try await change(openSession()) { try await $0.replace(old,with:new) }
        guard isOpen else { return }
        say("Saved \(new.site)")
        var kept = new
        kept.id = old.id
        fetchIcon(kept)
    }
    func remove(_ account: Account) async throws {
        try await change(openSession()) { try await $0.remove(account) }
        if isOpen { say("Moved \(account.site) to the Trash") }
    }
    func putBack(_ item: TrashItem) async throws {
        try await change(openSession()) { try await $0.putBack(item.id) }
        if isOpen { say(TrashWords.back(item.account)) }
    }
    // Exactly what the question showed, not what came in since.
    func erase(_ items: [TrashItem]) async throws {
        try await change(openSession()) { try await $0.erase(Set(items.map(\.id))) }
        guard isOpen, let first = items.first else { return }
        say(items.count == 1 ? "Deleted \(first.account.site) for good" : trash.isEmpty ? "Trash is empty" : "Deleted \(items.count) accounts for good")
    }
    func showSetupQR(_ account: Account) async {            // asks for Face ID, then opens the sheet
        guard isOpen, await confirm("Show the setup QR for \(account.site)"), isOpen, self.account(account.id) != nil else { return }
        sheet = .setupQR(account.id)
    }
    // The local write must finish even when the person leaves right after the tap.
    private func change(_ session: any VaultSession,_ work: (any VaultSession) async throws -> [Account]) async throws {
        let turn = visit
        let done = services.phone.keepRunning("Saving")
        defer { done() }
        let list: [Account]
        do { list = try await work(session) } catch {
            // The page that asked would say why with the name of the account, over the lock screen.
            guard turn != visit, !isCancellation(error), error as? LockProblem != .canceled else { throw error }
            notice = Notice(title:"Your last change was not saved",text:"TouchOTP locked before it was saved. Open TouchOTP and try again.")
            throw LockProblem.canceled
        }
        let deleted = await session.trash()
        untold.formUnion(await session.taken().map(\.id))
        guard turn == visit else {
            await session.finishSending()       // the lock did not know about this one
            return
        }
        show(list,deleted)
        tell()
        await updateOffer()
    }
    // After the save, never before it. The icon slides in when the website answers.
    private func fetchIcon(_ entry: Account) {
        guard websiteIcons, entry.icon == nil, entry.host != nil, isOpen else { return }
        let turn = visit
        // The website can take long, also after a lock, so the setup key does not wait with it.
        let plain: Account = { var copy = entry; copy.token = Token(key:Data()); return copy }()
        Task {
            guard let icon = await services.phone.fetchIcon(plain), turn == visit, websiteIcons, let session = session,
                  let list = try? await session.fillIcon(icon,for:plain.id) else { return }
            let deleted = await session.trash()
            if turn == visit { show(list,deleted) }
        }
    }

    // iCloud
    func refresh() async {
        guard session != nil, !refreshing else { return }
        refreshing = true
        let turn = visit
        guard let (list,deleted,gone) = await look(with:{ (await $0.refresh(),await $0.trash(),await $0.taken().map(\.id)) }) else { return }
        untold.formUnion(gone)
        guard turn == visit else { return }     // the lock has already cleared everything
        show(list,deleted)
        tell()
        await refreshStatus()
        await updateOffer()
        if turn == visit { refreshing = false }
    }
    // Reading iCloud can take seconds, and all that time it holds the opened vault. A lock ends it (Task.isCancelled in
    // PhoneCloud) and waits for it. What it has saved by then stays, and the next visit looks again.
    private func look<T: Sendable>(_ work: @escaping @Sendable () async -> T) async -> T {
        let id = UUID(), task = Task { await work() }
        looks[id] = ({ task.cancel() },{ _ = await task.value })
        defer { looks[id] = nil }
        return await task.value
    }
    // The same with the opened vault, which the step that asked does not hold on to, whatever it waits for next. nil: locked.
    private func look<T: Sendable>(with work: @escaping @Sendable (any VaultSession) async -> T) async -> T? {
        guard let session = session else { return nil }
        return await look { await work(session) }
    }
    // The same for a wait that changes nothing: a question of Face ID or Touch ID, or iCloud before anything is written there.
    // What changes something is never in here, or is past every wait by then.
    private func untilLock<T: Sendable>(_ wait: @escaping @Sendable () async throws -> T) async throws -> T {
        let answer: Result<T,Error> = await look { do { return .success(try await wait()) } catch { return .failure(error) } }
        do { return try answer.get() } catch is CancellationError { throw LockProblem.canceled }
    }
    // For a page that reads what was copied: an answer that comes after a lock counts for nothing.
    func unlessLocked<T>(_ read: () async throws -> T) async throws -> T {
        let turn = visit, found: Result<T,Error>
        do { found = .success(try await read()) } catch { found = .failure(error) }
        guard turn == visit, pagesInFront else { throw LockProblem.canceled }
        return try found.get()
    }
    func refreshStatus() async {
        let now = await services.cloud.status()
        if now != cloud { cloud = now }         // asked for every few seconds, and rarely new
    }
    // Files from other devices arrive whenever iCloud likes, and nothing here hears
    // of it. So the open app looks at their dates, and reads them when one is new.
    private func lookAgain() {
        guard isOpen, syncing, !refreshing, !looking else { return }
        looking = true
        let turn = visit
        Task {
            await refreshStatus()
            looking = false
            if turn == visit, cloud.news { await refresh() }
        }
    }
    // What iCloud holds, until the reader stops listening.
    func searchCloud() -> AsyncStream<CloudFinding> { services.cloud.search() }
    // For the question before Start Over.
    func cloudFilesNeverCame() async -> Bool { await (services.cloud as? PhoneCloud)?.neverCame() ?? false }
    func connect(password: String?) async throws {          // nil: the password from iCloud Keychain
        let turn = visit, cloud = services.cloud
        try await take(unlessLocked { try await cloud.join(password:password) },expects:true,in:turn)
    }
    // A Recovery Key that was replaced and still opens files, see Sources/OldAccounts.swift. The question and the step hold it, and
    // nothing else does: Cancel, a lock and the end of the step forget it.
    func ask(_ old: OldKey,go: @escaping @MainActor () -> Void) {
        guard pagesInFront else { return }
        typedKey = ""
        question = Question(old.title,old.text(Device.name,now:now()),stay:OldKey.stay,.init(title:old.go,act:go))
    }
    // Get My Accounts. Face ID or Touch ID first, as for an import; without a vault the accounts begin one. It connects nothing,
    // and after a lock it adds nothing.
    @discardableResult func getOldAccounts(_ old: OldKey) async throws -> OldAccounts {
        let turn = visit, pass = oldPass
        if session != nil { guard await confirm("Get your accounts") else { throw LockProblem.canceled } }
        var found = OldAccounts()
        if phase == .welcome { found = try old.added(to:VaultBody(accounts:[],sync:nil)).result }
        if phase != .welcome || !found.accounts.isEmpty {       // nothing came: that begins no vault
            let session = try await visitNow("Protect your accounts")
            try await change(session) {
                found = try await $0.getOldAccounts(old,while:pass)
                return await $0.accounts()
            }
        }
        guard turn == visit else { throw LockProblem.canceled }
        notice = Notice(title:found.title,text:found.words(Device.name),names:true)
        services.phone.feel(.done)
        return found
    }
    func startNewBackup() async throws {                    // only after "No other device"
        let turn = visit, cloud = services.cloud
        let state = try await untilLock { try await cloud.startNew(noOtherDevice:true) }
        try await take(state,expects:false,in:turn)
        await services.cloud.shareChanged(state)            // beside one that was replaced, which iCloud Keychain keeps
        markKey(saved:false)
        advise()
    }
    // Nobody has seen the new password yet, and without it a changed Face ID locks
    // the person out of this vault. So this comes back at every unlock until it is answered.
    // Apple Passwords opens with every enrolled face and with the passcode, so a copy
    // there would be the way around the question.
    private func advise() {
        guard UserDefaults.standard.bool(forKey:Self.adviceKey) else { return }
        let turn = visit
        Task {
            // Not while a page closes: iOS ends an app whose alert is on it. Another message goes first, and this one waits.
            repeat { try? await Task.sleep(for:.seconds(0.8)) } while turn == visit && notice != nil
            guard turn == visit, isOpen, syncing, keyUnsaved else { return }
            notice = Notice(title:Self.advice,text:"TouchOTP made one for you, and asks for it if \(unlockName) on this \(Device.name) changes. In Settings, tap Recovery Key, then Show Recovery Key. Save it in a password manager that has its own password, not in Apple Passwords on this \(Device.name).")
        }
    }
    // Accounts that left the list because iCloud was turned on. Nobody would look for them in
    // the Trash, where they are for 30 days only. So this comes back until it is answered.
    private func tell() {
        guard !untold.isEmpty else { return }
        let turn = visit
        Task {
            // Not while a page closes, over another message, or over a form that a tap would close.
            repeat { try? await Task.sleep(for:.seconds(0.8)) } while turn == visit && (notice != nil || sheet != nil && holdsWork)
            guard turn == visit, isOpen else { return }
            let gone = trash.filter { untold.contains($0.id) }
            untold = Set(gone.map(\.id))           // the others were put back in the meantime
            guard !gone.isEmpty else { return }
            let words = TrashWords.moved(gone)
            notice = Notice(title:words.title,text:words.text,opensTrash:true)
        }
    }
    // The button of that message. The alert is still moving away.
    func openTrash(_ shown: Notice) {
        dismiss(shown)
        let turn = visit
        Task {
            try? await Task.sleep(for:.seconds(0.6))
            if turn == visit, isOpen { sheet = .trash }
        }
    }
    // Only in the opening it was asked for in: never into the vault of the next one.
    private func take(_ state: SyncState,expects: Bool,in turn: Int) async throws {
        guard turn == visit else { throw LockProblem.canceled }
        do {        // the vault is let go before the status is asked for
            let session = try await visitNow("Protect your accounts")
            expect(expects)
            try await change(session) { try await $0.connect(state) }
        }
        await refreshStatus()
    }
    // Kept, because the app may well be closed during the wait.
    private func expect(_ more: Bool) {
        guard expecting != more else { return }
        expecting = more
        UserDefaults.standard.set(more,forKey:Self.expectingKey)
    }
    func turnOffCloud() async throws {                      // asks for Face ID
        // confirm has already said what went wrong, so a "no" is a cancel here.
        guard await confirm("Turn off iCloud on this \(Device.name)") else { throw LockProblem.canceled }
        let done = services.phone.keepRunning("Turning off iCloud")
        defer { done() }
        try await openSession().disconnect()
        markKey(saved:true)
        declineCloud()                                      // that was a no, so do not ask again
        expect(false)
        await updateOffer()
        await refreshStatus()
    }
    func declineCloud() {
        UserDefaults.standard.set(true,forKey:Self.declinedKey)
        offersCloud = false
    }
    // Change Recovery Key, after its warning. Face ID first; the new key comes back to be shown at once, and
    // the message to keep it comes at every unlock until it is answered, as for the first one.
    // A lock during any await ends the visit: the key is kept and marked not saved yet, and only the next visit shows it.
    func changeRecoveryKey() async throws -> String {
        let turn = visit
        guard await confirm("Change the Recovery Key"), turn == visit, isOpen else { throw LockProblem.canceled }
        let done = services.phone.keepRunning("Changing the Recovery Key")
        defer { done() }
        let password = try await openSession().changeKey()
        markKey(saved:false)
        guard turn == visit, isOpen else { throw LockProblem.canceled }
        newKey = password
        await refreshStatus()
        return password
    }
    // For somebody who lost the Recovery Key, after its warning: what is in iCloud is set aside, never erased,
    // and this device begins a new iCloud copy with a new key, shown at once.
    func startOverInCloud() async throws -> String {
        let turn = visit
        // On the welcome there is no vault yet: making it asks for Face ID. Otherwise one more check.
        if phase == .welcome { _ = try await visitNow("Protect your accounts") }
        else { guard isOpen, await confirm("Start over in iCloud") else { throw LockProblem.canceled } }
        guard turn == visit, isOpen else { throw LockProblem.canceled }
        // iOS gives it time to finish, or to put everything back, when the person leaves now.
        let done = services.phone.keepRunning("Starting over in iCloud")
        defer { done() }
        let cloud = services.cloud, state = try await untilLock { try await cloud.startOver() }
        // Without a new copy in its place, what was set aside goes back: no device may wait for a key that nobody has.
        do { try await take(state,expects:false,in:turn) } catch { throw Cloud.undone(error,left:await services.cloud.undoStartOver()) }
        await services.cloud.shareChanged(state)
        // Shown at once, "Not saved yet", as after Change Recovery Key. The reminder comes at later unlocks until it is answered.
        markKey(saved:false)
        await updateOffer()
        // A lock during any await above ended the visit: the key stays marked, and only the next visit shows it.
        guard turn == visit, isOpen else { throw LockProblem.canceled }
        newKey = state.password
        // From Settings on the Recovery Key page over it; elsewhere on a page of its own.
        if sheet == .settings { settingsPage = .recoveryKey } else { sheet = .newKey }
        return state.password
    }
    // Delete the iCloud Copy. Nothing here asks for Face ID except the erase itself.
    func eraseCheck() async -> EraseCheck {
        guard let session = session else { return EraseCheck(problem:CloudWords.off) }
        return await look { await session.eraseCheck() }
    }
    // The removal is finished also after a lock. Only the look after it ends with the visit.
    func removeDevice(_ device: CloudDevice) async throws -> EraseCheck {
        let session = try openSession()
        let done = services.phone.keepRunning("Removing a device from iCloud")
        defer { done() }
        try await session.removeDevice(device)
        return await look { await session.eraseCheck() }
    }
    func eraseCloud(rest: Bool) async throws -> Erased {
        guard await confirm("Delete the iCloud copy") else { throw LockProblem.canceled }
        let done = services.phone.keepRunning("Deleting the iCloud copy")
        defer { done() }
        let erased = rest ? try await openSession().eraseRest() : try await openSession().eraseCloud()
        markKey(saved:true)
        expect(false)
        await updateOffer()
        await refreshStatus()
        return erased
    }
    func backupPassword() async -> String? {                // asks for Face ID; nil when canceled
        guard isOpen, await confirm("Show your Recovery Key") else { return nil }
        let turn = visit
        let password = await session?.backupPassword()
        if password != nil, Cloud.asks == "both" { Cloud.note(asks:nil); await refreshStatus() }     // seen, so it can be saved
        return turn == visit ? password : nil
    }
    // "Saved" on the Recovery Key page. Also what OK on the reminder means.
    func recoveryKeyIsSaved() {
        markKey(saved:true)
        if notice?.title == Self.advice { notice = nil }
    }
    #if DEBUG
    // For the picture of a key that was just made.
    func showMadeKey(_ key: String) { newKey = key; markKey(saved:false); settingsPage = .recoveryKey }
    #endif
    private func markKey(saved: Bool) {
        if saved { UserDefaults.standard.removeObject(forKey:Self.adviceKey) } else { UserDefaults.standard.set(true,forKey:Self.adviceKey) }
        keyUnsaved = !saved
    }
    private func updateOffer() async {
        guard let session = session else { return }
        let turn = visit
        let syncs = await session.syncing()
        guard turn == visit else { return }
        syncing = syncs
        if !accounts.isEmpty { expect(false) }
        offersCloud = !syncing && !accounts.isEmpty && !UserDefaults.standard.bool(forKey:Self.declinedKey)
    }

    // Backups
    // Export, with a File Password the person chose and typed twice. The two must match and say something; there is no
    // strength rule, only the advice in FileWords. Then Face ID or Touch ID, then every account sealed and read back.
    func exportBackup(_ password: String,_ again: String) async throws -> Data {
        guard password == again else { throw Problem("The File Passwords do not match.") }
        try Backup.checkFilePassword(password)
        guard isOpen, await confirm("Export your accounts") else { throw LockProblem.canceled }
        let turn = visit
        let data = try await openSession().backup(password:password)
        guard turn == visit else { throw LockProblem.canceled }
        return data
    }
    func readBackup(_ file: Data,password: String?) async throws -> [Account] {
        let turn = visit
        let found: [Account]
        if session == nil, phase == .welcome {      // nothing is saved yet, so there is nothing to ask for
            found = try await Task.detached(priority:.userInitiated) { try openBackupFile(file,password:password) }.value
        } else { found = try await openSession().openBackup(file,password:password) }
        guard turn == visit else { throw LockProblem.canceled }
        return found
    }
    // How many the import would add, before anything is saved.
    func newAccounts(in incoming: [Account]) -> Int {
        // Too many to combine: say all of them, so the import runs and gives the reason.
        guard let combined = try? adding(incoming,to:accounts) else { return incoming.count }
        return combined.count-accounts.count
    }
    // An open vault asks Face ID or Touch ID once more, so whoever finds the app open cannot add accounts of their own.
    @discardableResult func importAccounts(_ incoming: [Account]) async throws -> Int {
        if session != nil { guard await confirm("Import accounts") else { throw LockProblem.canceled } }
        let session = try await visitNow("Protect your accounts")
        let added = newAccounts(in:incoming)
        try await change(session) { try await $0.importAccounts(incoming) }
        return added
    }

    // A banner for a moment, never over the lock screen. A page whose step can end after a lock names the visit it began in.
    func say(_ text: String,from turn: Int? = nil) {
        guard pagesInFront, turn == nil || turn == visit else { return }
        let next = Banner(text:text)
        banner = next
        Task {
            try? await Task.sleep(for:.seconds(2.5))
            if banner == next { banner = nil }
        }
    }
    // OK on an alert.
    func dismiss(_ shown: Notice) {
        if shown.title == Self.advice { markKey(saved:true) }
        if shown.opensTrash { untold = [] }
        if notice == shown { notice = nil }
    }
    func feel(_ haptic: Haptic) { services.phone.feel(haptic) }
    func openSettings() { services.phone.openSettings() }
    func openPage(_ url: URL) { services.phone.openPage(url) }
    // For a page that shows its errors itself. nil for a cancel.
    func reason(_ error: Error) -> String? {
        if isCancellation(error) { return nil }
        if let problem = error as? LockProblem { return problem.words(unlockName).map { "\($0.title). \($0.text)" } }
        return error.localizedDescription
    }
    // The button that belongs beside that reason, if one helps.
    func wayOut(_ error: Error) -> LockStep? { (error as? LockProblem)?.wayOut(with:unlockName) }
    // An alert over whatever is in front. Nothing at all for a cancel.
    func explain(_ error: Error,_ title: String) {
        if isCancellation(error) { return }
        if let problem = error as? LockProblem {
            guard let words = problem.words(unlockName) else { return }
            notice = Notice(title:words.title,text:words.text,wayOut:problem.wayOut(with:unlockName))
        } else { notice = Notice(title:title,text:error.localizedDescription) }
        services.phone.feel(.warning)
    }
}

// The Access PIN, see Sources/AccessPin.swift. Here, because it opens the vault as unlock and prove do.
extension AppModel {
    // Only after Face ID or Touch ID said no or could not ask, and after the faces changed, beside the Recovery Key.
    // Never before Face ID was asked: it stays the first way in. Not while a vault without iCloud waits its hour
    // after the faces changed: the PIN waits the same hour.
    var offersPin: Bool {
        guard case .locked(let problem?) = phase, [.canceled,.failed,.lockedOut,.turnedOff,.notEnrolled,.newFace].contains(problem) else { return false }
        return pin.state.isOn
    }
    var entersPin: Bool { offersPin && pin.entry }
    var hasPin: Bool { services.vault.hasPin }          // this device can have one
    // What the lock screen says about the PIN before anybody types, such as how long to wait.
    var pinWords: String? { pin.state.words(unlockName) }
    func refreshPin() async {
        let now = await services.vault.pinState()
        if pin.state != now { pin.state = now }
        if !now.isOn { pin.entry = false }
    }
    func usePin() { if offersPin { (pin.entry,pin.problem) = (true,nil) } }
    func leavePin() { (pin.entry,pin.problem) = (false,nil) }

    // On the lock screen. A right PIN after the faces changed opens as the Recovery Key does, with iCloud on.
    func open(pin typed: String) async {
        guard offersPin, !pin.busy else { return }
        let turn = visit
        (pin.busy,pin.problem) = (true,nil)
        defer { if turn == visit { pin.busy = false } }
        do {
            let opened = try await services.vault.open(pin:typed)
            let list = await opened.accounts(), deleted = await opened.trash(), syncs = await opened.syncing()
            guard turn == visit else { return }
            enter(opened,list,deleted,syncs)
        } catch let changed as FaceChanged {
            if turn == visit { pin.entry = false; wait(behind:changed) }
        } catch LockProblem.newFaceWaits(let minutes) {
            if turn == visit { pin.entry = false; phase = .locked(.newFaceWaits(minutes)) }
        } catch {
            guard turn == visit else { return }
            await refreshPin()
            guard turn == visit else { return }
            pin.problem = (error as? PinProblem)?.words(unlockName) ?? reason(error) ?? "Your accounts did not open. Nothing was changed. Try again."
            services.phone.feel(.warning)
        }
    }

    // Settings. The two must be the same, and Face ID or Touch ID is asked once more before the PIN is kept.
    func setPin(_ first: String,_ again: String) async -> Bool {
        guard isOpen, let session, !pin.busy, !asking else { return false }
        if let problem = PinGuard.problem(first) { pin.problem = problem; services.phone.feel(.warning); return false }
        guard first == again else { pin.problem = "The two PINs are not the same."; services.phone.feel(.warning); return false }
        let turn = visit, pass = pinPass
        (pin.busy,pin.problem,asking) = (true,nil,true)
        defer { if turn == visit { (pin.busy,asking) = (false,false) } }
        do {
            // A lock takes the question away. A write that has begun is finished, see pinPass.
            let vault = services.vault
            try await untilLock { try await vault.setPin(first,for:session,while:pass) }
            guard turn == visit else { return false }
            touched()
            await refreshPin()
            services.phone.feel(.done)
            say("Your Access PIN is set")
            return true
        } catch {
            guard turn == visit else { return false }
            if error as? LockProblem == .newFace {      // enrolled since the last unlock: back to the start
                if isOpen { lock(); Task { await unlock() } }
                return false
            }
            guard let words = reason(error) else { return false }      // canceled
            pin.problem = words
            services.phone.feel(.warning)
            return false
        }
    }
    func turnOffPin() async {
        let pass = pinPass
        guard isOpen, await confirm("Turn off the Access PIN"), isOpen else { return }
        let turn = visit
        do { try await services.vault.turnOffPin(while:pass) } catch {
            if turn == visit { pin.problem = reason(error) }
            return
        }
        guard turn == visit else { return }
        await refreshPin()
        say("The Access PIN is turned off")
    }
    // At a lock, and when the Access PIN page closes or goes back: a yes that comes later changes nothing. A write that has
    // begun is waited for, so the PIN has changed before this or does not change at all.
    func endPinStep() { pinPass.end(); pinPass = StepPass() }
    func closePinOffer() {
        pin.offering = false
        pin.problem = nil
        if sheet == .pin { sheet = nil }
    }
    // Once, when the vault was just made: after the page that made it has gone, and after any message.
    // A lock first, and it is not offered again: Settings has it.
    private func offerPinSoon() {
        let turn = visit
        Task {
            repeat { try? await Task.sleep(for:.seconds(1)) } while turn == visit && (sheet != nil || notice != nil)
            guard turn == visit, isOpen, await services.vault.pinState() == .off, turn == visit, sheet == nil, notice == nil else { return }
            (pin.offering,pin.problem) = (true,nil)
            sheet = .pin
        }
    }
}

// The Devices and Daily Backups pages, see DataPages.swift. Settings opens them with openDevices and openDailyBackups;
// each covers Settings until its Done. A lock closes them and forgets what they showed.
extension AppModel {
    func openDevices() { openData(.devices) }
    func openDailyBackups() { openData(.dailyBackups) }
    func closeData() { data.clear() }
    private func openData(_ page: DataPage) {
        guard isOpen, syncing, session != nil else { return }
        data.clear()
        data.page = page
        Task { await reloadData() }
    }
    // Reads iCloud again for the page in front.
    func reloadData() async {
        guard session != nil, let page = data.page else { return }
        let turn = visit
        data.loading = true
        switch page {
        case .devices:
            if let list = await look(with:{ await $0.devices() }), turn == visit, data.page == page { data.devices = list }
        case .dailyBackups:
            if let list = await look(with:{ await $0.copies() }), turn == visit, data.page == page { data.copies = list }
        }
        if turn == visit { data.loading = false }
    }
    // One step of a page at a time. A problem is shown on the page; a cancel says nothing. What a step reads goes through look or
    // untilLock, so that a lock ends it; what it writes is finished.
    private func dataWork(_ work: (any VaultSession,Int) async throws -> Void) async {
        guard isOpen, let session = session, !data.working else { return }
        let turn = visit
        (data.working,data.problem) = (true,nil)
        do { try await work(session,turn) } catch {
            if turn == visit, let words = reason(error) { data.problem = words; services.phone.feel(.warning) }
        }
        if turn == visit { data.working = false }
    }

    // Devices. The name of this device goes into its own iCloud file, where the others read it. It shows and opens nothing,
    // so it asks nothing. True when it was kept.
    @discardableResult func renameDevice(_ typed: String) async -> Bool {
        var kept = false
        await dataWork { session,turn in
            let list = try await untilLock { try await session.rename(typed) }      // the name is kept first, and then the list is read
            guard turn == visit else { return }
            data.devices = list
            kept = true
        }
        return kept
    }
    // Remove: Face ID or Touch ID first, then the question that says what happens. This device is never offered: it turns
    // iCloud off instead. A no changes nothing.
    func askRemove(_ device: CloudDevice) async {
        guard isOpen, !device.isThis, !data.working, data.page == .devices else { return }
        let turn = visit
        guard await confirm("Remove a device from iCloud"), turn == visit, isOpen, data.page == .devices else { return }
        data.removing = device
    }
    func keepDevice() { data.removing = nil }
    // The answer Remove. The same removal as on the Delete the iCloud Copy page: its file and its daily copies go from
    // iCloud, and the Trash and sync rules for a removed device stay as they are (see Cloud.remove).
    func removeChosen(_ device: CloudDevice) async {
        guard data.removing == device else { return }
        data.removing = nil
        guard !device.isThis else { return }
        let done = services.phone.keepRunning("Removing a device from iCloud")
        defer { done() }
        await dataWork { session,turn in
            try await session.removeDevice(device)
            let (list,accounts,deleted,gone) = await look {
                _ = await session.eraseCheck()
                return (await session.devices(),await session.accounts(),await session.trash(),await session.taken().map(\.id))
            }
            untold.formUnion(gone)
            guard turn == visit else { return }
            show(accounts,deleted)
            data.devices = list
            say("Removed \(device.shownName)")
        }
    }

    // Daily Backups. A day opens with the Recovery Key in the vault, and shows by name what it has and the list does not.
    func openDay(_ copy: DailyCopy) async {
        await dataWork { session,turn in
            let all = try await untilLock { try await session.accounts(in:copy) }
            guard turn == visit, data.page == .dailyBackups else { return }
            (data.day,data.missing) = (copy,DailyCopy.missing(all,from:accounts))
        }
    }
    func closeDay() { (data.day,data.missing,data.problem) = (nil,[],nil) }
    // Added as an import adds an account: with its key, never twice, and out of the Trash if it was there.
    // Face ID or Touch ID first, each time, as for an import into an open vault: whoever finds the app open must not
    // add accounts. A no adds nothing and says nothing.
    func takeBack(_ shown: Account) async {
        guard let copy = data.day, !data.working else { return }
        let turn = visit
        guard await confirm("Bring back \(shown.site)"), turn == visit, isOpen, data.day == copy else { return }
        await dataWork { session,turn in
            let all = try await untilLock { try await session.accounts(in:copy) }
            guard turn == visit else { return }         // locked meanwhile: nothing is brought back
            guard let account = all.first(where:{ $0.id == shown.id }) else { throw Problem("This account is not in this backup anymore. Nothing was changed.") }
            let before = Set(accounts.map(\.token.key))
            try await change(session) { try await $0.importAccounts([account]) }
            guard turn == visit else { return }
            data.missing = DailyCopy.missing(all,from:accounts)
            say(before.contains(account.token.key) ? "\(account.site) is already in your list" : "\(account.site) is back in your list")
        }
    }
}

// Sharing, see Sources/Sharing.swift and People.swift. People is a page over Settings; Share, a card's 6 words and a share
// that came in are pages of their own. A lock erases every file that was made here and forgets what the pages showed.
extension AppModel {
    var canShare: Bool { services.vault.canShare }
    private func shareStep<T: Sendable>(_ work: @escaping @Sendable (VaultBody,Int,Int,ShareDevice) throws -> (T,VaultBody)) async throws -> T {
        let session = try openSession(), turn = visit
        let answer = try await session.sharing(work)
        guard turn == visit else { throw LockProblem.canceled }
        return answer
    }
    // One step at a time. A problem is shown on the page; a cancel says nothing.
    private func peopleWork(_ work: (Int) async throws -> Void) async {
        guard isOpen, !people.working else { return }
        let turn = visit
        (people.working,people.problem) = (true,nil)
        do { try await work(turn) } catch {
            if turn == visit, let words = reason(error) { people.problem = words; services.phone.feel(.warning) }
        }
        if turn == visit { people.working = false }
    }
    func loadPeople() async {
        guard isOpen, let book = try? await shareStep({ body,_,_,_ in (body.sharing,body) }) else { return }
        people.book = book
    }
    // The words of a card are slow on purpose, so they are found away from the screen.
    nonisolated static func words(_ card: Card) async throws -> [String] { try await Task.detached(priority:.userInitiated) { try card.words }.value }
    // For a card from a distance, as SharingBook.words(for:): from both cards when it answers one of the owner's own, from the card
    // alone otherwise. `answered`: the digest of that own card. A lock can come meanwhile, so nothing else of People goes along.
    nonisolated static func words(for card: Card,answered: Data?) async throws -> [String] {
        try await Task.detached(priority:.userInitiated) { try answered.map { try CardWords.of(answered:$0,reply:card) } ?? card.words }.value
    }
    // For the owner's reply to a card: from both cards.
    nonisolated static func words(of reply: Card,answering original: Card) async throws -> [String] {
        try await Task.detached(priority:.userInitiated) { try reply.words(answering:original) }.value
    }

    // People, from Settings
    func openPeople() {
        guard isOpen, canShare else { return }
        people.clear()
        settingsPage = .people
        Task { await loadPeople() }
    }
    func go(_ step: PeopleStep) {
        endCardFile()
        people.problem = nil
        // Without the owner's name there is no card: that comes first.
        if [.add,.showCode,.sendCard].contains(step), people.book.me == nil { (people.step,people.then) = (.name,step); return }
        people.step = step
        if step == .showCode || step == .sendCard { Task { await makeCard(file:step == .sendCard) } }
    }
    func closePeople() { endCardFile(); people.clear(); if settingsPage == .people { settingsPage = nil } }
    @discardableResult func saveMyName(_ typed: String) async -> Bool {
        var kept = false
        await peopleWork { turn in
            let book = try await shareStep { body,_,_,_ in let next = try Sharing.name(typed,in:body); return (next.sharing,next) }
            guard turn == visit else { return }
            (people.book,kept) = (book,true)
            let next = people.then ?? .list
            people.then = nil
            go(next)
        }
        return kept
    }
    private func makeCard(file: Bool) async {
        await peopleWork { turn in
            let card = try await shareStep { body,now,_,me in try Sharing.myCard(body,me:me,now:now) }
            let words = try await Self.words(card)
            guard turn == visit, people.step == (file ? .sendCard : .showCode) else { return }
            (people.card,people.cardWords) = (card,words)
            if file { try sendOut(card) }
        }
    }
    // The owner's card as a file for the share sheet, for 5 minutes at most. The page stays, and Send Again makes a new file.
    // Each file has a folder of its own, so its time ends that very file, also one no page knows anymore, and never a newer one.
    private func sendOut(_ card: Card) throws {
        people.cardSent = false
        let file = try Self.keep(card.file,named:"\(card.name).\(ShareRules.cardExtension)")
        people.cardFile = file
        Task {
            try? await Task.sleep(for:.seconds(shareLife))
            if people.cardFile == file { endCardFile() } else { Self.erase(file) }
        }
    }
    // What the share sheet said about the card file, as in shareSheetReported. `activity`: the way that was chosen.
    // A card saved to Files still has to be sent.
    func cardSheetReported(activity: String?,completed: Bool) {
        guard completed || activity == nil else { return }
        people.cardSent = completed && activity != Self.saveToFiles
        endCardFile()
    }
    private static let saveToFiles = "com.apple.DocumentManagerUICore.SaveToFiles"      // iOS has no public name for it
    // The card file has left through the share sheet, its time is over, or the page has gone.
    func endCardFile() {
        if let file = people.cardFile { Self.erase(file) }
        people.cardFile = nil
    }
    // Scan Their Code: the person is there, which is the proof. Saved at once, then their page.
    func scanned(_ text: String) async {
        await peopleWork { turn in
            let card = try Card(text:text)
            let (id,book,already) = try await shareStep { body,now,_,_ in
                let known = body.sharing.check(card,now:now)
                let (next,id) = try Sharing.add(card,proven:true,in:body,now:now)
                if case .same = known { return ((id,next.sharing,true),next) }
                return ((id,next.sharing,false),next)
            }
            guard turn == visit else { return }
            people.renameFirst = !already          // a new person's page opens on their name, prefilled from the card
            (people.book,people.step) = (book,.person(id))
            services.phone.feel(.done)
            say(already ? "\(book.people[id]?.name ?? card.name) is already in People" : "Added \(book.people[id]?.name ?? card.name)")
        }
    }
    @discardableResult func renamePerson(_ id: UUID,_ typed: String) async -> Bool {
        var kept = false
        await peopleWork { turn in
            let book = try await shareStep { body,_,_,_ in let next = try Sharing.rename(id,to:typed,in:body); return (next.sharing,next) }
            guard turn == visit else { return }
            (people.book,kept) = (book,true)
        }
        return kept
    }
    func askRemovePerson(_ person: Person) { if !people.working { people.removing = person } }
    func keepPerson() { people.removing = nil }
    func removePerson(_ person: Person) async {
        guard people.removing == person else { return }
        people.removing = nil
        await peopleWork { turn in
            let book = try await shareStep { body,_,_,_ in let next = Sharing.remove(person.id,in:body); return (next.sharing,next) }
            guard turn == visit else { return }
            (people.book,people.step) = (book,.list)
            say("Removed \(person.name)")
        }
    }

    // A card that came as a file. One signed by a key already trusted for that person updates them at once; any other
    // card waits for the 6 words, read on a call.
    private func cardArrived(_ card: Card) async {
        do {
            let (check,book) = try await shareStep { body,now,_,_ in ((body.sharing.check(card,now:now),body.sharing),body) }
            switch check {
            case .same(let id): say("\(book.people[id]?.name ?? card.name) is already in People")
            case .update(let id):
                let next = try await shareStep { body,now,_,_ in let next = try Sharing.add(card,proven:false,in:body,now:now).body; return (next.sharing,next) }
                people.book = next
                say(PeopleWords.updated(next.people[id]?.name ?? card.name))
            case .words(nil):
                // Keys of somebody in People that are not their own signed update: never offered for the 6 words.
                throw Problem(PeopleShareWords.overlap(book.overlapping(card).map(\.name).sorted().joined(separator:", ")))
            case .new, .words(.some):
                if card.devices.contains(where:{ d in book.mine.contains { $0.agree == d.agree } }) { throw Problem(PeopleWords.ownCard) }
                people.clear()
                people.book = book
                people.checking = card
                // A reply to one of the owner's cards shows words from both cards; any other card may be answered.
                people.isReply = book.answered(card) != nil
                people.canReply = book.canAnswer(card)
                sheet = .card
                let mine = people.startWords()
                let words = try await Self.words(for:card,answered:book.answered(card))
                guard people.wordsTurn == mine, people.checking == card else { return }
                people.checkWords = words
            }
        } catch { explain(error,"This card was not added") }
    }
    // The answer on the 6-word page.
    // `name`: the owner's label, prefilled from the card on the page and editable there.
    func cardWordsMatch(_ match: Bool,name: String? = nil) async {
        guard let card = people.checking else { return }
        guard match else {
            endCardFile()
            sheet = nil
            people.clear()
            // After the page has gone: an alert over a page that is closing is never shown.
            let turn = visit
            try? await Task.sleep(for:.seconds(0.6))
            guard turn == visit else { return }
            notice = Notice(title:"Not added",text:"\(card.name) was not added. If the words differ, the card may not be theirs. Ask them to send it again.")
            return
        }
        await peopleWork { turn in
            let (book,id) = try await shareStep { body,now,_,_ in let (next,id) = try Sharing.add(card,proven:true,name:name,in:body,now:now); return ((next.sharing,id),next) }
            guard turn == visit else { return }
            endCardFile()
            sheet = nil
            people.clear()
            say("Added \(book.people[id]?.name ?? card.name)")
        }
    }
    // "Send Your Card Back": the owner's card that answers the one on the page, handed to the share sheet as a file. From then on
    // the page shows the 6 words of both cards (reply.words(answering:)); confirming them adds the person.
    func sendCardBack() async {
        guard let original = people.checking, people.canReply, people.replyCard == nil else { return }
        await peopleWork { turn in
            let reply = try await shareStep { body,now,_,me in try Sharing.reply(to:original,in:body,me:me,now:now) }
            let mine = people.startWords()
            let words = try await Self.words(of:reply,answering:original)
            guard turn == visit, people.checking == original, people.wordsTurn == mine else { return }
            people.replyCard = reply
            people.checkWords = words
            people.canReply = false
            try sendOut(reply)
        }
    }
    // The same reply card once more, for the share sheet (no new card, so the words stay).
    func sendReplyAgain() {
        guard let reply = people.replyCard, !people.working else { return }
        endCardFile()
        do { try sendOut(reply) }
        catch { people.problem = "Your card could not be made again. Nothing was changed." }
    }

    // Share, from an account's page.
    func startShare(_ account: Account) {
        guard isOpen, canShare, self.account(account.id) != nil else { return }
        people.clear()
        sheet = .share(account.id)
        Task { await loadPeople() }
    }
    // Sealed for every device of that person, then handed to the share sheet. The file here is erased once it is sent or the sheet closes,
    // after 5 minutes, and at the lock, whichever comes first.
    func share(_ account: UUID,with person: Person) async {
        await peopleWork { turn in
            let file = try await shareStep { body,now,_,me in try Sharing.seal(account,for:person.id,in:body,me:me,now:now) }
            guard turn == visit, sheet == .share(account) else { return }
            endSharing()
            people.outgoing = try Self.keep(file,named:ShareRules.shareFileName)
            people.sharingFor = person.name
            shareTurn += 1
            let mine = shareTurn
            Task {
                try? await Task.sleep(for:.seconds(shareLife))
                if mine == shareTurn, people.outgoing != nil { endSharing(); if case .share = sheet { sheet = nil } }
            }
        }
    }
    // What the share sheet said. Over only when it was sent (completed) or closed (no activity). An activity that came
    // back while the sheet is still up ends nothing.
    // `activity`: the way that was chosen. A share saved to Files still has to be sent.
    func shareSheetReported(activity: String?,completed: Bool) {
        guard completed || activity == nil else { return }
        let to = people.sharingFor
        endSharing()
        if completed { sheet = nil; if let to { say(activity == Self.saveToFiles ? "Saved a file for \(to)" : "Shared with \(to)") } }
    }
    func endSharing() {
        shareTurn += 1
        if let file = people.outgoing { Self.erase(file) }
        people.outgoing = nil
        people.sharingFor = nil
        endCardFile()
    }

    // A file from another app: read at once, its copy in the app's inbox erased, and opened once the vault is open.
    // A file tapped in Files (where iOS puts what arrives by AirDrop) is opened where it is, so it is read there through
    // a file coordinator, off the main thread because one in iCloud Drive may still have to download, and left in place.
    func receive(_ url: URL) {
        guard !Self.ours(url) else {
            let read = try? Self.readShare(url)
            Self.erase(url)
            take(read)
            return
        }
        // Read at once, while Face ID runs, and the bytes are kept for the unlock. A read that never ends (a file in iCloud Drive
        // that cannot download, no network) gives up after `readWait` seconds, so the reading screen never stays for good.
        reading += 1
        giveWay()
        settleOpening()
        let settled = Once(), reader = readFile, wait = readWait
        Task {
            let read = try? await Task.detached(priority:.userInitiated) { try reader(url) }.value
            guard settled.first() else { return }
            reading -= 1
            take(read)
        }
        Task {
            try? await Task.sleep(for:.seconds(wait))
            guard settled.first() else { return }
            reading -= 1
            take(nil)
        }
    }
    // Whichever of the read and its time limit comes first.
    @MainActor private final class Once {
        private var done = false
        func first() -> Bool { if done { return false }; done = true; return true }
    }
    // A plain screen ("Opening the file securely") stands in front of the codes from the unlock until the page of a file
    // that is being read or opened is up, so the list never sits there waiting. Nothing about the file shows before the unlock.
    func settleOpening() {
        // A page (also one that holds typed work) is a sheet, so it is never hidden; a build without sharing keys opens nothing.
        let now = isOpen && sheet == nil && services.vault.canShare && (reading > 0 || handling || !inbox.isEmpty)
        if now != opensFile { opensFile = now }
    }
    // A page that a lock kept, such as Settings, would be in front between the unlock and the page of a file. So it goes behind
    // the lock screen, with what lies over it. One that holds typed work stays, and the file waits for it (takeIncoming).
    private func giveWay() {
        guard !isOpen, phase != .welcome, sheet != nil, !holdsWork, canShare, reading > 0 || !inbox.isEmpty else { return }
        sheet = nil
        clearing = Task { try? await Task.sleep(for:.seconds(0.6)) }
    }
    nonisolated private static func readInPlace(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // Too large is known from the size, so a big file in iCloud Drive is refused before it is downloaded.
        _ = try shareSize(url)
        // A file on this phone (where AirDrop puts it) is read as it is. Only one in iCloud Drive, which may have to download
        // first, goes through a file coordinator, which can wait for the file provider.
        if (try? url.resourceValues(forKeys:[.isUbiquitousItemKey]).isUbiquitousItem) != true, let bytes = try? readShare(url) { return bytes }
        var coordination: NSError?, result: Result<Data,Error> = .failure(Problem("This file could not be read."))
        NSFileCoordinator(filePresenter:nil).coordinate(readingItemAt:url,options:.withoutChanges,error:&coordination) { at in
            result = Result { try readShare(at) }
        }
        if let coordination { throw coordination }
        return try result.get()
    }
    // A card or a share is a few kilobytes: ShareRules.fileLimit, not the 48 MiB of a backup.
    nonisolated private static func shareSize(_ url: URL) throws -> Int {
        let values = try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= ShareRules.fileLimit else { throw Problem("This file is not a card or a share.") }
        return size
    }
    nonisolated static func readShare(_ url: URL) throws -> Data {
        _ = try shareSize(url)
        let f = try FileHandle(forReadingFrom:url)
        defer { try? f.close() }
        let bytes = try f.read(upToCount:ShareRules.fileLimit+1) ?? Data()
        guard !bytes.isEmpty, bytes.count <= ShareRules.fileLimit else { throw Problem("This file is not a card or a share.") }
        return bytes
    }
    // A second file that arrives while one waits goes behind it, never over it (at most 4 wait).
    private func take(_ read: Data?) {
        defer { settleOpening() }
        guard let read, read.count <= ShareRules.fileLimit else {
            notice = Notice(title:"This file could not be opened",text:"TouchOTP could not read it. Nothing was changed.")
            return
        }
        guard inbox.count < 4 else {
            notice = Notice(title:"Too many files at once",text:"Open the files that are waiting first, then send this one again.")
            return
        }
        inbox.append(read)
        giveWay()
        if isOpen { Task { await takeIncoming() } }
    }
    // One file at a time: `handling` is held from taking a file until its page (or banner or notice) is up, and a page of an
    // earlier file that is still in front keeps the next one waiting in the inbox. It is taken when that page closes
    // (sheet.didSet) or the work ends (openNext), so no file is dropped and none replaces another.
    func takeIncoming() async {
        guard isOpen, !handling, !inbox.isEmpty else { return }
        if sheet == .received || sheet == .card { return }
        handling = true
        settleOpening()
        defer { handling = false; settleOpening(); openNext() }
        // The next page cannot come while one is still moving away, after a very quick unlock.
        if let clearing { await clearing.value; self.clearing = nil }
        guard isOpen, !inbox.isEmpty else { return }
        let file = inbox.removeFirst()
        // A page that would lose what was typed stays; the file waits for it.
        if sheet != nil {
            if holdsWork { inbox.insert(file,at:0); notice = Notice(title:"Finish this page first",text:"TouchOTP opens the file after that."); return }
            sheet = nil
            try? await Task.sleep(for:.seconds(0.6))
            guard isOpen else { inbox.insert(file,at:0); return }
        }
        if ShareFile.isCard(file) {
            do { await cardArrived(try Card(file:file)) } catch { explain(error,"This card was not added") }
        } else {
            await shareArrived(file)
        }
    }
    // A file that left no page behind does not hold the ones after it.
    private func openNext() {
        if sheet == nil, !inbox.isEmpty { Task { try? await Task.sleep(for:.seconds(0.6)); await takeIncoming() } }
    }
    // A share: opened with the vault, so a card signed by a key already trusted for that person updates them at once, with the
    // owner's label kept (Sharing.open). Any other card only offers "Add <name> to People", through the 6 words.
    private func shareArrived(_ file: Data) async {
        do {
            let received = try await shareStep { body,now,_,me in
                let (got,next) = try Sharing.open(file,in:body,me:me,now:now)
                return (got,next)
            }
            people.clear()
            people.received = received
            sheet = .received
        } catch let refusal as ShareRefusal {
            let words = refusal.words()
            notice = Notice(title:words.title,text:words.text)
            services.phone.feel(.warning)
        } catch { explain(error,"This share did not open") }
    }
    func addReceived() async {
        guard let received = people.received else { return }
        await peopleWork { turn in
            let session = try openSession()
            try await change(session) { s in
                try await s.sharing { body,now,first,_ in let next = try Sharing.take(received,into:body,now:now,from:first); return (next.accounts,next) }
            }
            guard turn == visit else { return }
            say("Added \(received.account.site)")
            fetchIcon(received.account)
            sheet = nil
            people.clear()
        }
    }
    func closeReceived() { sheet = nil; people.clear() }
    // This app's own temporary folder. The tests run on a Mac, where it would be the one of the Mac app, so they set their own.
    nonisolated(unsafe) static var temporary = URL.temporaryDirectory
    // Files made here for the share sheet: in this app's own temporary folder, readable only while the device is unlocked.
    static var outbox: URL { temporary.appendingPathComponent("Sharing",isDirectory:true) }
    static func keep(_ data: Data,named name: String) throws -> URL {
        let plain = name.replacingOccurrences(of:"/",with:"-").replacingOccurrences(of:":",with:"-")
        let folder = outbox.appendingPathComponent(UUID().uuidString,isDirectory:true), url = folder.appendingPathComponent(plain)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        #if os(iOS)
        try data.write(to:url,options:[.atomic,.completeFileProtection])
        #else
        try data.write(to:url,options:.atomic)
        #endif
        return url
    }
    static func sweepOutbox() { try? FileManager.default.removeItem(at:outbox) }
    static func erase(_ url: URL) {
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.removeItem(at:folder.deletingLastPathComponent() == outbox ? folder : url)
    }
    // A copy that iOS made for this app (its inbox or temporary folder), never a file of another app or of Files.
    private static func ours(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return [URL.documentsDirectory.appendingPathComponent("Inbox"),temporary].contains { path.hasPrefix($0.standardizedFileURL.resolvingSymlinksInPath().path+"/") }
    }
}
