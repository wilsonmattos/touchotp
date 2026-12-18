import AppKit

// What the shield menu and Settings need to know about updates. Only released copies have an
// updater. A build from source leaves it out, together with the framework it uses, because an
// update is signed for the released app.
@MainActor protocol Updater: AnyObject {
    var found: String? { get }          // a version that waits for the person
    var checks: Bool { get set }
    var installs: Bool { get set }
    func check()
}

@MainActor enum Updates {
    static var updater: Updater?
    // Called by the menu bar app and by nothing else: never by otp, never by the clipboard helper.
    static func start(for app: MenuController) {
        #if UPDATER
        let made = SparkleUpdater(app)
        updater = made
        made.start()
        #endif
    }
}

#if UPDATER
import Darwin
import Sparkle

// Other processes of this same app: an otp command that has a window or a list open, or the helper
// that clears a copied code. The installer asks every copy of the app to quit, so it has to wait.
enum OtherCopies {
    static func running() -> Bool {
        guard let mine = path(getpid()) else { return false }
        var ids = [pid_t](repeating:0,count:Int(proc_listallpids(nil,0))+64)
        let count = Int(proc_listallpids(&ids,Int32(ids.count*MemoryLayout<pid_t>.stride)))
        return ids.prefix(max(0,count)).contains { $0 > 0 && $0 != getpid() && path($0) == mine }
    }
    private static func path(_ id: pid_t) -> String? {
        var buffer = [CChar](repeating:0,count:4*Int(MAXPATHLEN))
        return proc_pidpath(id,&buffer,UInt32(buffer.count)) > 0 ? String(cString:buffer) : nil
    }
}

// An update found by the daily check shows only as a line in the shield menu and a filled shield.
// Whatever opens a window or replaces the app waits for the right moment.
@MainActor final class SparkleUpdater: NSObject, Updater, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    private unowned let app: MenuController
    private var sparkle: SPUUpdater!
    private var problem: Error?
    private var waiting: [(ready: () -> Bool,run: () -> Void)] = []
    private var timer: Timer?
    // Downloaded by itself, and waiting until nobody is at the Mac.
    private var install: (() -> Void)?
    private(set) var found: String? { didSet { app.updateFound(found) } }
    // Seconds without a key or the mouse before an update installs by itself.
    var away: () -> Bool = { CGEventSource.secondsSinceLastEventType(.combinedSessionState,eventType:CGEventType(rawValue:~0)!) >= 120 }

    init(_ app: MenuController) {
        self.app = app
        super.init()
        let windows = PatientDriver(hostBundle:.main,delegate:self)
        windows.updater = self
        sparkle = SPUUpdater(hostBundle:.main,applicationBundle:.main,userDriver:windows,delegate:self)
    }
    func start() {
        // GitHub sees the request and the address it comes from. Nothing else: no version, no
        // language, and no cookie that would tie one day's request to the next.
        HTTPCookieStorage.shared.cookieAcceptPolicy = .never
        sparkle.userAgentString = "TouchOTP"
        sparkle.httpHeaders = ["Accept-Language":"en"]
        do { try sparkle.start() } catch { problem = error }
    }

    // Off means that the app asks for nothing by itself, so it cannot install by itself either.
    // That switch goes off too, and stays off until somebody turns it on again.
    var checks: Bool {
        get { sparkle.automaticallyChecksForUpdates }
        set {
            if !newValue { installs = false }
            sparkle.automaticallyChecksForUpdates = newValue
        }
    }
    var installs: Bool {
        get { checks && sparkle.automaticallyDownloadsUpdates }
        set { sparkle.automaticallyDownloadsUpdates = newValue }
    }
    // Asked for by the person, so it always ends in an answer, also when a check or a download is
    // already under way.
    func check() {
        if let problem = problem { when(free) { notice("TouchOTP cannot check for updates",problem.localizedDescription) }; return }
        when({ self.free() && (self.install != nil || self.sparkle.canCheckForUpdates) }) {
            guard let install = self.install, let version = self.found else { self.sparkle.checkForUpdates(); return }
            guard confirm("Install TouchOTP \(version) now?","It is already downloaded. TouchOTP closes and opens again. Your accounts and settings stay.","Install",no:"Later") else { return }
            self.when(self.calm,install)
        }
    }

    // MARK: The right moment

    // No vault, form, setup QR or question of this app is open.
    func free() -> Bool { !app.busy && NSApp.modalWindow == nil }
    // And no otp command or clipboard helper is running.
    func calm() -> Bool { free() && !OtherCopies.running() }
    // Runs it from the run loop, as every modal window here needs, and never inside an open one.
    func when(_ ready: @escaping () -> Bool,_ run: @escaping () -> Void) {
        waiting.append((ready,run))
        guard timer == nil else { return }
        let next = Timer(timeInterval:0.5,repeats:true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        next.tolerance = 0.2
        timer = next
        RunLoop.main.add(next,forMode:.default)
    }
    private func look() {
        guard let index = waiting.firstIndex(where:{ $0.ready() }) else { return }
        let next = waiting.remove(at:index)
        if waiting.isEmpty { timer?.invalidate(); timer = nil }
        next.run()
    }
    // From here until the app quits, nothing new opens. If it is still here after that, the update
    // did not go through.
    private var held = false
    private func hold() {
        held = true
        app.busy = true
        DispatchQueue.main.asyncAfter(deadline:.now()+30) { [weak self] in self?.release() }
    }
    fileprivate func release() {
        if held { app.busy = false }
        held = false
    }

    // MARK: Installing

    // The last question before the app is asked to quit, whoever started the update.
    func updater(_ updater: SPUUpdater,shouldPostponeRelaunchForUpdate item: SUAppcastItem,untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        if calm() { hold(); return false }
        when(calm) { self.hold(); installHandler() }
        return true
    }
    // Installing automatically is on, and the update is downloaded and checked. It would wait until
    // the app quits, which a menu bar app seldom does.
    func updater(_ updater: SPUUpdater,willInstallUpdateOnQuit item: SUAppcastItem,immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        install = immediateInstallHandler
        found = item.displayVersionString
        when({ self.installs && self.away() && SettingsWindow.window?.isVisible != true && self.calm() },immediateInstallHandler)
        return true
    }
    func updater(_ updater: SPUUpdater,didAbortWithError error: Error) {
        install = nil
        found = nil
        release()
    }

    // MARK: Found by the daily check

    var supportsGentleScheduledUpdateReminders: Bool { true }
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,andInImmediateFocus immediateFocus: Bool) -> Bool { false }
    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,forUpdate update: SUAppcastItem,state: SPUUserUpdateState) {
        if !handleShowingUpdate { found = update.displayVersionString }
    }
    func standardUserDriverWillFinishUpdateSession() { found = nil }
}

// Sparkle's own windows, except that an answer never opens over a vault visit, and the last
// question comes only when Install would work at once.
@MainActor private final class PatientDriver: SPUStandardUserDriver {
    weak var updater: SparkleUpdater?
    // Goes up when Sparkle gives up on an update, so an answer that was still waiting is dropped.
    private var round = 0
    private func show(_ ready: @escaping (SparkleUpdater) -> Bool,_ body: @escaping () -> Void) {
        let now = round
        updater?.when({ [weak self] in self?.updater.map(ready) ?? false }) { [weak self] in if self?.round == now { body() } }
    }
    override func showUpdateFound(with appcastItem: SUAppcastItem,state: SPUUserUpdateState,reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard state.userInitiated else { super.showUpdateFound(with:appcastItem,state:state,reply:reply); return }
        show({ $0.free() }) { super.showUpdateFound(with:appcastItem,state:state,reply:reply) }
    }
    override func showUpdateNotFoundWithError(_ error: Error,acknowledgement: @escaping () -> Void) {
        show({ $0.free() }) { super.showUpdateNotFoundWithError(error,acknowledgement:acknowledgement) }
    }
    override func showUpdaterError(_ error: Error,acknowledgement: @escaping () -> Void) {
        round += 1
        updater?.release()
        show({ $0.free() }) { super.showUpdaterError(error,acknowledgement:acknowledgement) }
    }
    override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        show({ $0.calm() }) { super.showReady(toInstallAndRelaunch:reply) }
    }
    override func dismissUpdateInstallation() {
        round += 1
        super.dismissUpdateInstallation()
    }
}
#endif
