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
    var id: Self { self }
    var isSecret: Bool { if case .setupQR = self { return true } else { return false } }
}

enum Look: String, CaseIterable, Sendable { case system = "Match System", light = "Light", dark = "Dark" }

struct Notice: Identifiable, Equatable, Sendable {
    let id = UUID()
    let title: String
    let text: String
    var wayOut: LockStep? = nil     // a second button that fixes it
    var opensTrash = false          // or one that opens the Trash
}

struct Banner: Equatable, Sendable {
    let id = UUID()
    let text: String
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
    private var expecting = false                   // connected to other devices, and nothing has come yet
    var path: [UUID] = []                           // account pages, by ID
    var sheet: Sheet? {
        didSet {
            if sheet == .trash { untold = [] }      // they are on the screen now
            if sheet == nil, let link = waitingLink { waitingLink = nil; openSoon(link) }
        }
    }
    var notice: Notice?
    var query = ""
    var look = Look.system {                        // saved, and applied to every window
        didSet { if Self.savedLook != look { UserDefaults.standard.set(look.rawValue,forKey:Self.lookKey) } }
    }
    var websiteIcons = true {                       // saved
        didSet { if Self.savedIcons != websiteIcons { UserDefaults.standard.set(websiteIcons,forKey:Self.iconsKey) } }
    }
    var hideCodes = false {                         // saved. The list shows no codes, the account pages do
        didSet { if Self.savedHiding != hideCodes { UserDefaults.standard.set(hideCodes,forKey:Self.hidingKey) } }
    }
    @ObservationIgnored let services: Services
    @ObservationIgnored var now: () -> Date = { Date() }    // tests set their own clock
    @ObservationIgnored private var policy = LockPolicy()
    @ObservationIgnored private var session: (any VaultSession)?
    @ObservationIgnored private var gate: (any VaultGate)?      // the enrolled faces changed, and the password is not here yet
    @ObservationIgnored private var visit = 0               // goes up at every lock
    @ObservationIgnored private var asksAtStart = false     // the app came to the front before start() ran
    @ObservationIgnored private var copies = 0
    @ObservationIgnored private var looking = false
    // Set by a page whose content would be gone if another sheet took its place.
    @ObservationIgnored var holdsWork = false
    @ObservationIgnored private var waitingLink: URL?
    @ObservationIgnored private var untold: [TrashItem] = []    // went to the trash by itself. Until the person has answered
    // The same name as in SiteIcon, so one switch decides for both.
    private static let iconsKey = "websiteIcons", lookKey = "look", hidingKey = "hideCodes", declinedKey = "cloudDeclined", expectingKey = "cloudExpecting", adviceKey = "passwordAdvice"
    private static let advice = "Keep your backup password"

    init(_ services: Services) {
        self.services = services
        if let saved = Self.savedLook { look = saved }
        if let saved = Self.savedIcons { websiteIcons = saved }
        hideCodes = Self.savedHiding
        expecting = UserDefaults.standard.bool(forKey:Self.expectingKey)
    }
    // Only a change is written. Reading must not save, or a launch argument would stay for good.
    private static var savedLook: Look? { UserDefaults.standard.string(forKey:lookKey).flatMap(Look.init) }
    private static var savedIcons: Bool? { UserDefaults.standard.object(forKey:iconsKey) as? Bool }
    private static var savedHiding: Bool { UserDefaults.standard.bool(forKey:hidingKey) }

    var isOpen: Bool { phase == .open }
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
        let step = policy.moved(to:scene,isOpen:isOpen,now:now())
        covered = policy.covered
        follow(step)
    }
    func touched() { policy.touched(now()) }
    func tick() {                                           // every few seconds while in front
        guard !covered else { return }
        follow(policy.check(now(),isOpen:isOpen))
        lookAgain()
    }
    func openLink(_ url: URL) {
        guard url.scheme?.lowercased() == "otpauth", sheet != .add(link:url.absoluteString) else { return }
        if sheet != nil && holdsWork {
            waitingLink = url
            notice = Notice(title:"Finish this page first",text:"TouchOTP opens the setup link after that.")
            return
        }
        notice = nil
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
            let opened = try await services.vault.open("Unlock your codes")
            let list = await opened.accounts(), deleted = await opened.trash(), syncs = await opened.syncing()
            guard turn == visit else { return }
            enter(opened,list,deleted,syncs)
        } catch {
            guard turn == visit else { return }
            if let changed = error as? FaceChanged { gate = changed.gate; phase = .locked(.newFace); return }
            if let problem = error as? LockProblem { phase = .locked(problem); return }
            phase = .locked(.canceled)      // the button alone; the notice says why
            explain(error,"TouchOTP could not open")
        }
    }
    // The backup password, after the enrolled faces changed. A wrong one throws, and the next try goes on.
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
        gate = nil
        asking = false
        refreshing = false
        syncing = false
        accounts = []
        trash = []
        copied = nil
        banner = nil
        if sheet?.isSecret == true { sheet = nil }
        // The lock screen asks, and has the button itself. The other one comes back after it.
        if notice?.wayOut != nil || notice?.opensTrash == true { notice = nil }
        let leaving = session
        session = nil
        switch phase {
        case .open, .unlocking: phase = .locked(nil)
        case .welcome: if services.vault.exists { phase = .locked(nil) }
        case .starting, .locked: break
        }
        // The newest change may still be on its way to iCloud.
        guard let leaving = leaving else { return }
        let done = services.phone.keepRunning("Sending to iCloud")
        Task { await leaving.finishSending(); done() }
    }
    // On the lock screen it unlocks right after. Anywhere else the page asks its own
    // question again. True when Face ID works again and the app is still in front.
    @discardableResult func clearLockout() async -> Bool {
        let locked = phase == .locked(.lockedOut), turn = visit
        guard locked || phase == .open || phase == .welcome, !asking else { return false }
        if locked { phase = .unlocking } else { asking = true }
        defer { if !locked && turn == visit { asking = false } }
        do {
            try await services.vault.clearLockout()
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
    func confirm(_ reason: String) async -> Bool {
        guard !asking else { return false }
        asking = true
        let turn = visit
        defer { if turn == visit { asking = false } }
        do { try await services.vault.confirm(reason) } catch {
            guard turn == visit else { return false }
            if error as? LockProblem == .newFace {      // enrolled since the last unlock: back to the start
                if isOpen { lock(); Task { await unlock() } }
            } else { explain(error,"\(unlockName) is needed") }
            return false
        }
        return turn == visit
    }
    private func enter(_ opened: any VaultSession,_ list: [Account],_ deleted: [TrashItem],_ syncs: Bool) {
        session = opened
        gate = nil
        syncing = syncs
        show(list,deleted)
        phase = .open
        policy.touched(now())
        advise()
        tell()
        Task { await refresh() }        // the accounts on this phone are already showing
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
        do { opened = try await services.vault.open(reason) } catch let changed as FaceChanged {
            // Only a vault that was there before has a gate. The lock screen takes over.
            if turn == visit { gate = changed.gate; phase = .locked(.newFace) }
            throw LockProblem.canceled
        }
        let list = await opened.accounts(), deleted = await opened.trash(), syncs = await opened.syncing()
        guard turn == visit else { throw LockProblem.canceled }
        enter(opened,list,deleted,syncs)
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
    func copy(_ text: String,saying banner: String) {       // passwords; same 30 seconds, this device only
        services.phone.copy(text,.thisDevice)
        services.phone.feel(.done)
        say(banner)
    }
    func add(_ entry: Account) async throws {
        let session = try await visitNow("Protect your accounts")
        try await change(session) { try await $0.add(entry) }
        say("Added \(entry.site)")
        fetchIcon(entry)
    }
    func replace(_ old: Account,with new: Account) async throws {
        try await change(openSession()) { try await $0.replace(old,with:new) }
        say("Saved \(new.site)")
        var kept = new
        kept.id = old.id
        fetchIcon(kept)
    }
    func remove(_ account: Account) async throws {
        try await change(openSession()) { try await $0.remove(account) }
        say("Moved \(account.site) to the Trash")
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
        let list = try await work(session), deleted = await session.trash()
        untold += await session.taken()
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
        Task {
            guard let icon = await services.phone.fetchIcon(entry), turn == visit, websiteIcons, let session = session,
                  let list = try? await session.fillIcon(icon,for:entry.id) else { return }
            let deleted = await session.trash()
            if turn == visit { show(list,deleted) }
        }
    }

    // iCloud
    func refresh() async {
        guard let session = session, !refreshing else { return }
        refreshing = true
        let turn = visit
        let list = await session.refresh(), deleted = await session.trash()
        untold += await session.taken()
        guard turn == visit else { return }     // the lock has already cleared everything
        show(list,deleted)
        tell()
        await refreshStatus()
        await updateOffer()
        if turn == visit { refreshing = false }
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
    func connect(password: String?) async throws {          // nil: the password from iCloud Keychain
        try await take(services.cloud.join(password:password),expects:true)
    }
    func startNewBackup() async throws {                    // only after "No other device"
        try await take(services.cloud.startNew(noOtherDevice:true),expects:false)
        UserDefaults.standard.set(true,forKey:Self.adviceKey)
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
            try? await Task.sleep(for:.seconds(0.8))        // iOS ends an app whose alert is on a page that closes
            guard turn == visit, isOpen, syncing, notice == nil else { return }
            notice = Notice(title:Self.advice,text:"TouchOTP made one for you, and asks for it if \(unlockName) on this \(Device.name) changes. Tap Settings, then Show Backup Password. Save it in a password manager that has its own password, not in Apple Passwords on this \(Device.name).")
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
            untold.removeAll { gone in !trash.contains { $0.id == gone.id } }       // put back in the meantime
            guard !untold.isEmpty else { return }
            let words = TrashWords.moved(untold)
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
    private func take(_ state: SyncState,expects: Bool) async throws {
        let session = try await visitNow("Protect your accounts")
        expect(expects)
        try await change(session) { try await $0.connect(state) }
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
        try await openSession().disconnect()
        UserDefaults.standard.removeObject(forKey:Self.adviceKey)
        declineCloud()                                      // that was a no, so do not ask again
        expect(false)
        await updateOffer()
        await refreshStatus()
    }
    func declineCloud() {
        UserDefaults.standard.set(true,forKey:Self.declinedKey)
        offersCloud = false
    }
    func backupPassword() async -> String? {                // asks for Face ID; nil when canceled
        guard isOpen, await confirm("Show the iCloud backup password"), let session = session else { return nil }
        let turn = visit
        let password = await session.backupPassword()
        return turn == visit ? password : nil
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
    func makeBackup(password: String) async throws -> Data { try await openSession().backup(password:password) }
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
    @discardableResult func importAccounts(_ incoming: [Account]) async throws -> Int {
        let session = try await visitNow("Protect your accounts")
        let added = newAccounts(in:incoming)
        try await change(session) { try await $0.importAccounts(incoming) }
        return added
    }

    func say(_ text: String) {              // a banner for a moment
        let next = Banner(text:text)
        banner = next
        Task {
            try? await Task.sleep(for:.seconds(2.5))
            if banner == next { banner = nil }
        }
    }
    // OK on an alert.
    func dismiss(_ shown: Notice) {
        if shown.title == Self.advice { UserDefaults.standard.removeObject(forKey:Self.adviceKey) }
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
