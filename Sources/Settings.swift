import AppKit
import LocalAuthentication
import ServiceManagement
import SwiftUI

// Saved in the app's own preferences. The look also applies to otp windows.
enum Look: String, CaseIterable {
    case system = "Match System", light = "Light", dark = "Dark"
    private static let key = "appearance"
    static var saved: Look {
        get { UserDefaults.standard.string(forKey:key).flatMap(Look.init) ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue,forKey:key) }
    }
    var symbol: String {
        switch self { case .system: return "circle.lefthalf.filled"; case .light: return "sun.max"; case .dark: return "moon" }
    }
    @MainActor func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named:.aqua)
        case .dark: NSApp.appearance = NSAppearance(named:.darkAqua)
        }
    }
}

// Shown by default. Applies to the menu app, never to otp in Terminal.
@MainActor enum DockIcon {
    private static let key = "showInDock"
    static var shown: Bool {
        get { UserDefaults.standard.object(forKey:key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue,forKey:key) }
    }
    static func apply() { NSApp.setActivationPolicy(shown ? .regular : .accessory); badge() }
    // A "1" on the Dock icon while an update waits, as in the shield menu. Nothing while the icon is hidden.
    static func badge() { NSApp.dockTile.badgeLabel = shown && Updates.updater?.found != nil ? "1" : nil }
}

// Whether the Recovery Key of this Mac was saved. Only a key made here, or one that replaced it, can be unsaved:
// nothing stored means saved, so a Mac that had iCloud on before this version is not told otherwise.
enum KeySaved {
    private static let key = "recoveryKeySaved"
    static var saved: Bool { UserDefaults.standard.object(forKey:key) as? Bool ?? true }
    static func note(_ saved: Bool) { UserDefaults.standard.set(saved ? nil : false,forKey:key) }
}

// The pages that open inside the Settings window, in place of the list.
enum SettingsPageKind: Equatable {
    case pin                                    // the Access PIN is on: change it or turn it off
    case setPin(changing: Bool)
    case recoveryKey(new: Bool)                 // new: just made here, shown at once
    case connect                                // turn iCloud on, or connect to the copy that is there
    case newKey                                 // the key was changed or started over on another device
    case erase                                  // Delete the iCloud Copy
    case export
    case importFile
    case devices                                // DataWindows.swift
    case dailyBackups
    case people                                 // PeopleWindows.swift, with its own steps
}

// The questions over a page, with the dimmed page below them.
enum SettingsQuestion: Equatable {
    case turnOffCloud, turnOffPin, changeKey, startOver, deleteRest, eraseNow
    case removeDevice(CloudDevice)
    case removeDevicePage(CloudDevice)          // Remove on the Devices page
    case removePerson(UUID,String)              // Remove on a person's page, with their name
    case oldKey(OldKey)                         // a replaced Recovery Key was typed: Get My Accounts
    case message(title: String,text: String)
}

@MainActor final class SettingsModel: ObservableObject {
    @Published var look = Look.saved { didSet { Look.saved = look; look.apply() } }
    @Published var dock = DockIcon.shown {
        didSet {
            DockIcon.shown = dock
            DockIcon.apply()
            // Hiding the Dock icon makes macOS deactivate the app. Keep this window in front.
            DispatchQueue.main.async { SettingsWindow.show() }
        }
    }
    // Where Settings is, and what it asks.
    @Published var page: SettingsPageKind? { didSet { if page != oldValue { pageChanged(from:oldValue) } } }
    @Published var question: SettingsQuestion?
    @Published var problem: String?
    @Published var note: String?                // a quiet line on the page in front, such as "Copied."
    @Published private(set) var working = false
    // Counts the moments that end what Settings shows: the screen going away (screenGone) and the window closing (closed).
    // A step that asked Touch ID publishes its result only if no such moment came in between (act).
    private(set) var visit = 0
    // macOS owns this setting, so always read it back instead of storing a copy.
    @Published private(set) var login = false
    @Published private(set) var loginNote = ""
    @Published private(set) var shortcut = Shortcut.saved
    @Published private(set) var recording = false
    @Published private(set) var shortcutNote = ""
    @Published private(set) var cloud = Cloud.enabled
    @Published private(set) var cloudFound = false
    @Published private(set) var cloudText = ""
    @Published private(set) var cloudNote = ""
    @Published private(set) var cloudTools = CloudTools()
    @Published private(set) var keySaved = KeySaved.saved
    struct CloudTools: Equatable { var asks: String?, gone = false, erasing = false, lockedOut = false, join = false, stays = false }
    // Two Recovery Keys are in use, this Mac is to take the other one, and iCloud Keychain has it. Only an open vault can
    // tell, and what it said holds until the two keys are no longer noted.
    private var canJoin: Bool {
        guard Cloud.enabled, Cloud.asks == "split" || Cloud.problem == CloudText.twoKeysHere else { return false }
        guard let state = unlock.held?.sync else { return cloudTools.join }
        return Cloud.canJoin(state)
    }
    func refreshCloud() {
        // Two keys in use, and the one of this Mac stays: the other device is the one to connect (Store.swift).
        let stays = Cloud.enabled && Cloud.asks == nil && Cloud.problem == CloudText.otherKey
        cloudTools = CloudTools(asks:Cloud.enabled ? Cloud.asks : nil,gone:Cloud.gone,erasing:!Cloud.enabled && Cloud.erasing,lockedOut:Cloud.lockedOut,join:canJoin,stays:stays)
        cloud = Cloud.enabled
        keySaved = KeySaved.saved
        // Some of these only say what to do: nothing failed there.
        let toDo = CloudText.twoKeys+[CloudText.foreign,CloudText.changed,CloudText.startedOver,CloudText.changeWaits]
        cloudNote = cloud ? (Cloud.problem.map { toDo.contains($0) ? $0 : "The last iCloud update failed: " + $0 } ?? "") : ""
        cloudFound = Cloud.found
        guard cloud else {
            cloudText = cloudFound ? "Your accounts from another Mac are in iCloud. Connect to use them here."
                                   : "Your accounts are only on this Mac. iCloud backs them up and shares them with your other Macs, encrypted."
            return
        }
        let count = Cloud.folder.files().count
        let time = Cloud.updated.map { DateFormatter.localizedString(from:$0,dateStyle:.medium,timeStyle:.short) } ?? "not yet"
        cloudText = "On for \(count == 1 ? "1 Mac" : "\(count) Macs"). Updated \(time)"
    }
    // The Access PIN of this Mac. Read again whenever the window comes to the front.
    @Published private(set) var pin = PinSettings.state
    func refreshPin() { pin = PinSettings.state }
    @Published var icons = SiteIcon.enabled { didSet { SiteIcon.enabled = icons } }
    // The update window has a checkbox of its own for installs, so both are read back.
    @Published private(set) var checks = false
    @Published private(set) var installs = false
    func setUpdates(checks: Bool? = nil,installs: Bool? = nil) {
        if let checks = checks { Updates.updater?.checks = checks }
        if let installs = installs { Updates.updater?.installs = installs }
        refreshUpdates()
    }
    func refreshUpdates() {
        checks = Updates.updater?.checks ?? false
        installs = Updates.updater?.installs ?? false
    }

    // What the pages hold while they are open. Secrets go when their page goes, and when the screen does.
    @Published var pinOne = ""
    @Published var pinTwo = ""
    @Published var shownKey: String?            // the Recovery Key, uncovered after Touch ID
    @Published var typedKey = ""                // a Recovery Key typed to connect
    @Published var anotherKey = false           // one is typed beside the key that connects by itself
    @Published var finding = CloudFinding.looking   // what Connect found in iCloud
    var lookingSince = Date()
    @Published var fileOne = ""                 // a File Password, and again
    @Published var fileTwo = ""
    @Published var fileShown = false
    @Published var exportStep = ExportStep.password
    @Published var importStep = ImportStep.choose
    @Published private(set) var erase: EraseModel?
    @Published var devicesPage: DevicesModel?
    @Published var backupsPage: BackupsModel?
    @Published var peoplePage: PeopleModel?
    var waiting: Data?                          // a card or share file that came while another window was in front
    // A day of Daily Backups shows account names, so the page goes as the Trash window does: after two minutes,
    // when another app comes to the front, or when the screen goes away.
    static let backupsLifetime: TimeInterval = 120
    private var backupsTimer: Timer?
    var sealed: Data?                           // an export, encrypted, waiting to be saved
    var importData: Data?
    var importSession: Session?
    var importMerged: [Account]?
    var importSkipped = 0                       // of the file, the accounts that are here already
    @Published var saving = false               // the export is being copied to its place
    var lookTimer: Timer?

    private var monitor: Any?
    private var watch: ScreenWatch?
    init() {
        refresh(); refreshCloud(); refreshUpdates()
        watch = ScreenWatch { [weak self] in self?.screenGone() }
    }

    // The vault, open for this visit of Settings (SettingsUnlock.swift): one Touch ID check, or the vault window's own
    // unlock from its gear, covers every page. Dropped when Settings closes, the screen goes away or another app comes
    // to the front. The steps that show or change a secret ask again all the same.
    private let unlock = SettingsUnlock<Session>()
    var holdsVault: Bool { unlock.holds }
    func vault(for step: SettingsStep) throws -> Session {
        let session = try unlock.vault(for:step,reopen:{ try $0.reopened() },open:{ try Self.touchID(step) })
        try stillHere()
        return session
    }
    // For a step that waited, for Touch ID, the Access PIN or a file panel. Settings closed or the screen went away since
    // it began: it ends here as if it was canceled, before it changes, saves, sends or erases anything.
    func stillHere() throws { if visit != began { throw LAError(.userCancel) } }
    private var began = 0                       // the visit in which the step at work began (act)
    func adopt(_ session: Session) { unlock.handed(session) }
    nonisolated static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    // Touch ID, and as in the vault window the Access PIN when Touch ID said no or cannot be used. Never the PIN for a
    // step that shows or changes a secret.
    private static func touchID(_ step: SettingsStep) throws -> Session {
        do { return try Session(create:step.creates,reason:step.reason) } catch {
            guard !step.asksAgain, touchIDSaidNo(error) else { throw error }
            switch try openWithPin() {
            case .opened(let session): return session
            case .canceled: throw LAError(.userCancel)
            case .notOffered: throw error
            }
        }
    }
    // Opened from the shield menu: the one check, now, while there is a vault to open.
    func unlockOnOpen() {
        guard Session.exists, !unlock.holds else { return }
        act { _ = try self.vault(for:.open) }
    }

    // Each step that needs Touch ID or a file runs from the run loop, one at a time with the menu's actions.
    // A problem is said on the page in front. Canceling Touch ID says nothing.
    func act(_ body: @escaping @MainActor () throws -> Void) {
        let menu = NSApp.delegate as? MenuController
        guard !working, menu?.busy != true else { return }
        working = true
        menu?.busy = true
        problem = nil
        note = nil
        let mine = visit
        began = mine
        Task { @MainActor in
            do {
                try await onRunLoop {
                    // The screen went away or Settings closed while this step waited for Touch ID or a file: whatever
                    // it would show or hold (a key, a page holding an open vault, a share, the vault it opened) goes
                    // before it is ever drawn, also when the step failed after it.
                    defer { if self.visit != mine { self.dropAfterEnd() } }
                    try self.stillHere()
                    try body()
                }
            }
            catch { if !isCancellation(error) && visit == mine { problem = error.localizedDescription } }
            working = false
            menu?.busy = false
            refreshCloud(); refreshPin()
            if SettingsWindow.window?.isVisible == true { SettingsWindow.show() }
        }
    }

    // Escape: the question first, then the page, then Settings. Nothing while a step works.
    func back() {
        if recording { stopRecording(); return }
        guard !working else { return }
        if let asked = question {
            if case .oldKey = asked { dropOldKey(); return }
            question = nil
            if case .message(SafeCopy.cutTitle,_) = asked { SafeCopy.cutSaid() }
            if case .message = asked, page == .erase, erase?.erased != nil { page = nil }
            return
        }
        switch page {
        case .setPin(let changing)?: page = changing ? .pin : nil
        case .devices? where devicesPage?.renaming == true: devicesPage?.cancelRename()
        case .dailyBackups? where backupsPage?.day != nil: backupsPage?.back()
        case .people? where peoplePage?.back() == true: break
        case .some: page = nil
        case nil: SettingsWindow.window?.close()
        }
    }
    // Leaving a page forgets what it held.
    private func pageChanged(from old: SettingsPageKind?) {
        problem = nil
        note = nil
        pinOne = ""; pinTwo = ""
        shownKey = nil
        typedKey = ""; anotherKey = false
        fileOne = ""; fileTwo = ""; fileShown = false
        exportStep = .password; sealed = nil; saving = false
        importStep = .choose; importData = nil; importSession = nil; importMerged = nil
        if case .oldKey? = question { question = nil }
        if page != .erase { erase = nil }
        if page != .devices { devicesPage = nil }
        if page != .dailyBackups { backupsPage = nil }
        if page != .people { peoplePage?.leave(keepingSend:keepingSend); peoplePage = nil }
        backupsTimer?.invalidate(); backupsTimer = nil
        if page == .dailyBackups {
            let timer = Timer(timeInterval:Self.backupsLifetime,repeats:false) { [weak self] _ in
                MainActor.assumeIsolated { if self?.page == .dailyBackups { self?.question = nil; self?.page = nil } }
            }
            RunLoop.main.add(timer,forMode:.common)
            backupsTimer = timer
        }
        lookTimer?.invalidate(); lookTimer = nil
        if page == .connect { lookInCloud() }
    }
    func closed() {
        visit += 1
        stopRecording()
        forgetAll()
    }
    // Sleep, the screen lock or the screen saver: Settings closes, as the vault does, with what its pages held (a shown
    // Recovery Key, a typed File Password, PIN or Recovery Key, an export waiting to be saved, an import, and each page's
    // own open vault) and the vault it holds. Opening it again asks for Touch ID.
    private func screenGone() {
        visit += 1
        forgetAll()
        SettingsWindow.window?.close()
    }
    // The question and the page close (pageChanged forgets what the page held), and what a page could still have held
    // goes as well, also when no page was open.
    // keepingSend: only another app in front. A card the share menu is still sending then stays for Mail or Messages;
    // closing Settings and the screen going away erase it.
    private var keepingSend = false
    private func forgetAll(keepingSend: Bool = false) {
        self.keepingSend = keepingSend
        defer { self.keepingSend = false }
        if !keepingSend { Outbox.dropKeptUntilSent() }
        unlock.end()
        question = nil
        page = nil
        shownKey = nil
        pinOne = ""; pinTwo = ""; typedKey = ""; fileOne = ""; fileTwo = ""; fileShown = false
        exportStep = .password; sealed = nil
        importStep = .choose; importData = nil; importSession = nil; importMerged = nil
        erase = nil; devicesPage = nil; backupsPage = nil
        peoplePage?.leave(keepingSend:keepingSend); peoplePage = nil
    }
    // A .touchotp-card or .touchotp-share file opened in Finder, Mail or Messages. One Touch ID check, then the 4 words
    // of a card, or what a share holds before it is added. Another window in front: it waits for that one to close.
    func receive(_ file: Data) {
        guard (NSApp.delegate as? MenuController)?.busy != true, !working else { waiting = file; return }
        waiting = nil
        let card = ShareFile.isCard(file)
        act {
            let read: Card?
            do { read = card ? try Card(file:file) : nil } catch {
                self.question = .message(title:"This card was not added",text:error.localizedDescription)
                return
            }
            guard card || ShareFile.isShare(file) else {
                let words = ShareRefusal.notShare.words()
                self.question = .message(title:words.title,text:words.text)
                return
            }
            let model = PeopleModel(try self.vault(for:card ? .addPerson : .openShare),settings:self)
            self.page = .people
            self.peoplePage = model
            if let read = read {
                model.arrived(read)
                if let problem = model.problem { self.page = nil; self.question = .message(title:"This card was not added",text:problem) }
            } else if !model.open(file) { self.page = nil }
        }
    }
    // What a step finished after the screen went away or the window closed: covered, closed and forgotten, as screenGone()
    // and closed() leave things: no page stays open.
    private func dropAfterEnd() { forgetAll() }
    func takeWaiting() { if let file = waiting { receive(file) } }
    // Another app came to the front: the account names of Daily Backups go, as the Trash window's do.
    func leaveBackups() {
        if page == .dailyBackups { question = nil; page = nil }
    }
    // TouchOTP stopped being the app in front. The page and what it held go, and the vault Settings holds, as the vault
    // window closes then; the list stays. The Touch ID window can take the front for a moment, so only TouchOTP still in
    // the background a second later, with no step at work, counts.
    func appLeft() {
        leaveBackups()
        leftCheck?.invalidate()
        let timer = Timer(timeInterval:1,repeats:false) { [weak self] _ in MainActor.assumeIsolated { self?.checkLeft() } }
        RunLoop.main.add(timer,forMode:.common)
        leftCheck = timer
    }
    private var leftCheck: Timer?
    private func checkLeft() {
        leftCheck = nil
        if working { appLeft(); return }
        if !NSApp.isActive { forgetAll(keepingSend:true) }
    }
    func setErase(_ model: EraseModel?) { erase = model }

    func record() {
        guard !recording else { stopRecording(); return }
        recording = true
        shortcutNote = ""
        HotKey.pause()
        monitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.typed(event) }
            return nil
        }
    }
    private func typed(_ event: NSEvent) {
        if event.isARepeat { return }
        if event.keyCode == 53 { stopRecording(); return }
        do { use(try Shortcut.from(event)) }
        catch { shortcutNote = error.localizedDescription }
    }
    private func endMonitor() {
        if let monitor = monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
    }
    // Also called when the window closes or loses focus.
    func stopRecording() {
        guard recording else { return }
        endMonitor()
        HotKey.start()
    }
    func use(_ new: Shortcut) {
        endMonitor()
        shortcutNote = HotKey.change(to:new) ? "" : "\(new.text) is not available. Still using \(Shortcut.saved.text)."
        shortcut = Shortcut.saved
    }
    func refresh() {
        let status = SMAppService.mainApp.status
        login = status == .enabled || status == .requiresApproval
        loginNote = status == .requiresApproval ? "Turn on TouchOTP under Login Items to finish." : ""
    }
    func setLogin(_ on: Bool) {
        var problem = ""
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { problem = "macOS could not change this: " + error.localizedDescription }
        refresh()
        if loginNote.isEmpty && login != on { loginNote = problem }
    }
}

@MainActor struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        ZStack {
            Paper.ground
            VStack(spacing:0) {
                Color.clear.frame(height:30)        // the window buttons sit here
                if let page = model.page { SettingsPageView(model:model,page:page).id(page.id) } else { list }
            }
            // Under a question the page takes no clicks and no typing, and its words are not read out.
            .disabled(model.question != nil).accessibilityHidden(model.question != nil)
            if let question = model.question { QuestionView(model:model,question:question) }
        }
        // Lower only on a screen too short for it: every page scrolls above its buttons.
        .frame(width:SettingsWindow.size.width).frame(maxHeight:SettingsWindow.size.height)
        .tint(accent)
        .disabled(model.working)
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in model.refresh(); model.refreshCloud(); model.refreshUpdates(); model.refreshPin() }
        .onReceive(NotificationCenter.default.publisher(for:NSWindow.didResignKeyNotification)) { _ in model.stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didResignActiveNotification)) { _ in model.appLeft() }
    }
    private var list: some View {
        VStack(spacing:0) {
            ScrollView {
                VStack(alignment:.leading,spacing:0) {
                    Text("Settings").font(.system(size:28,weight:.bold)).foregroundColor(Paper.ink).accessibilityAddTraits(.isHeader).padding(.top,8)
                    // What went wrong on the way to a page, such as Touch ID or a vault that is still empty.
                    if let problem = model.problem { ProblemLabel(problem).padding(.top,12) }
                    lookGroup
                    if PinSettings.available { unlockGroup }
                    cloudGroup
                    backupGroup
                    if ShareDevice.live != nil { sharingGroup }
                    macGroup
                    if let updater = Updates.updater { updatesGroup(updater) }
                    aboutGroup
                }
                .padding(.horizontal,Paper.gap).padding(.bottom,Paper.gap)
            }
            BottomBar { BigButton("Done") { SettingsWindow.window?.close() }.keyboardShortcut(.defaultAction) }
        }
    }

    // Look
    private var lookGroup: some View {
        Group {
            SectionTitle("Look")
            VStack(spacing:0) {
                ForEach(Look.allCases,id:\.self) { look in
                    if look != Look.allCases.first { Hairline().padding(.leading,58) }
                    Button { model.look = look } label: {
                        HStack(spacing:14) {
                            Image(systemName:look.symbol).font(.system(size:17,weight:.medium)).foregroundColor(Paper.green).frame(width:28)
                            Text(look.rawValue).font(.system(size:17)).foregroundColor(Paper.ink).frame(maxWidth:.infinity,alignment:.leading)
                            if model.look == look { Image(systemName:"checkmark").font(.system(size:17,weight:.semibold)).foregroundColor(Paper.green) }
                        }.padding(.horizontal,16).padding(.vertical,10).frame(minHeight:Paper.button)
                    }
                    .buttonStyle(RowStyle())
                    .target(look.rawValue)
                    .accessibilityLabel(look.rawValue)
                    .accessibilityAddTraits(model.look == look ? .isSelected : [])
                }
            }.slab()
        }
    }

    // Unlock
    private var unlockGroup: some View {
        Group {
            SectionTitle("Unlock")
            PageRow(symbol:"circle.grid.3x3",title:"Access PIN",detail:model.pin.isOn ? "On" : "Off") {
                model.page = model.pin.isOn ? .pin : .setPin(changing:false)
            }.slab()
        }
    }

    // iCloud
    private var cloudGroup: some View {
        let tools = model.cloudTools
        return Group {
            SectionTitle("iCloud")
            VStack(alignment:.leading,spacing:0) {
                if model.cloud {
                    VStack(alignment:.leading,spacing:4) {
                        Text(model.cloudNote.isEmpty ? "iCloud is on" : "iCloud needs a moment").font(.system(size:17,weight:.semibold)).foregroundColor(Paper.ink)
                        Text(model.cloudText).font(.system(size:15)).foregroundColor(Paper.soft)
                        if !model.cloudNote.isEmpty { ProblemLabel(model.cloudNote).padding(.top,4) }
                        if tools.asks == "both" { ProblemLabel(CloudText.both).padding(.top,4) }
                    }
                    .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading).padding(16)
                    .accessibilityElement(children:.combine)
                    if tools.join {
                        line("Reconnect","Connect with the Recovery Key of your other devices") { model.reconnect() }
                    } else if let asks = tools.asks, asks != "both" {
                        let row = askRow(asks)
                        line(row.title,row.detail) { model.page = .newKey }
                    } else if tools.stays {
                        // Its problem says to connect the other device. That one may be lost, and typing its key here still works.
                        line("Type Another Recovery Key","Only if you cannot connect the other device") { model.page = .newKey }
                    }
                    line("Recovery Key",model.keySaved ? nil : "Not saved yet") { model.page = .recoveryKey(new:false) }
                    line("Devices",nil) { showDevices() }               // DataWindows.swift
                    line("Daily Backups",nil) { showDailyBackups() }
                    line("Turn Off iCloud",nil) { model.question = .turnOffCloud }
                } else {
                    Text(offText(tools)).font(.system(size:15)).foregroundColor(tools.gone || tools.erasing ? Paper.ink : Paper.soft)
                        .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading).padding(16)
                    if tools.erasing { BigButton("Delete the Rest",kind:.plain) { model.question = .deleteRest }.padding([.horizontal,.bottom],16) }
                    BigButton(model.cloudFound ? "Connect" : "Turn On",symbol:"icloud") { model.page = .connect }.padding([.horizontal,.bottom],16)
                }
            }.slab()
        }
    }
    // The row that leads to typing a key, by what this Mac asks for.
    private func askRow(_ asks: String) -> (title: String,detail: String) {
        switch asks {
        case "over": return ("Connect with the New Recovery Key","TouchOTP was started over on another device")
        case "foreign": return ("Type the Other Recovery Key","iCloud has another Recovery Key")
        case "split": return ("Type the Other Recovery Key","Another device uses a different Recovery Key")
        default: return ("Type the New Recovery Key","It was changed on another device")
        }
    }
    private func offText(_ tools: SettingsModel.CloudTools) -> String {
        if tools.erasing { return "Deleting the iCloud copy did not finish, and part of it is still in iCloud. Nothing on this Mac was changed." }
        // Once another device has begun a new copy, the button says Connect, and so does the text above it.
        if tools.gone && !model.cloudFound { return "The iCloud copy was deleted, on another device or in your iCloud settings, so iCloud was turned off here. Your accounts here are kept. Turn On begins a new iCloud copy with a new Recovery Key." }
        return model.cloudText
    }
    @ViewBuilder private func line(_ title: String,_ detail: String?,_ action: @escaping () -> Void) -> some View {
        Hairline().padding(.leading,16)
        PageRow(title:title,detail:detail,action:action)
    }

    // Backup
    // Sharing, as on the iPhone
    private var sharingGroup: some View {
        Group {
            SectionTitle("Sharing")
            PageRow(symbol:"person.2",title:"People",detail:"Share an account with someone") { showPeople() }.slab()
        }
    }

    private var backupGroup: some View {
        Group {
            SectionTitle("Backup")
            VStack(spacing:0) {
                PageRow(symbol:"square.and.arrow.up",title:"Export",detail:"One encrypted file with every account") { model.page = .export }
                Hairline().padding(.leading,58)
                PageRow(symbol:"square.and.arrow.down",title:"Import",detail:"From a file you exported") { model.page = .importFile }
            }.slab()
        }
    }

    // Mac: what only TouchOTP on the Mac has
    private func switchRow(_ symbol: String,_ title: String,_ detail: String,_ on: Binding<Bool>,enabled: Bool = true) -> some View {
        HStack(spacing:14) {
            Image(systemName:symbol).font(.system(size:17,weight:.medium)).foregroundColor(Paper.green).frame(width:28).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:2) {
                Text(title).font(.system(size:17)).foregroundColor(Paper.ink)
                Text(detail).font(.system(size:15)).foregroundColor(Paper.soft).fixedSize(horizontal:false,vertical:true)
            }.frame(maxWidth:.infinity,alignment:.leading)
            Toggle(title,isOn:on).toggleStyle(GreenSwitch()).labelsHidden()
        }
        .padding(.horizontal,16).padding(.vertical,10).frame(minHeight:Paper.button+6)
        .disabled(!enabled)
    }
    private var macGroup: some View {
        Group {
            SectionTitle("Mac")
            VStack(alignment:.leading,spacing:0) {
                HStack(spacing:14) {
                    Image(systemName:"keyboard").font(.system(size:17,weight:.medium)).foregroundColor(Paper.green).frame(width:28).accessibilityHidden(true)
                    VStack(alignment:.leading,spacing:2) {
                        Text("Keyboard shortcut").font(.system(size:17)).foregroundColor(Paper.ink)
                        Text(model.recording ? "Press the new shortcut. Esc cancels." : "Finds a code for the website in front").font(.system(size:15)).foregroundColor(Paper.soft)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    if model.shortcut != .standard && !model.recording {
                        Button("Reset") { model.use(.standard) }.font(.system(size:15,weight:.semibold)).buttonStyle(BigStyle(kind:.plain,fill:false)).target("Reset")
                    }
                    Button { model.record() } label: {
                        Text(model.recording ? "Press keys…" : model.shortcut.text).font(.system(size:17,weight:.semibold)).frame(minWidth:96)
                    }.buttonStyle(BigStyle(kind:.plain,fill:false)).target("Keyboard shortcut")
                }
                .padding(.horizontal,16).padding(.vertical,10).frame(minHeight:Paper.button+6)
                if !model.shortcutNote.isEmpty { ProblemLabel(model.shortcutNote).padding([.horizontal,.bottom],16) }
                Hairline().padding(.leading,58)
                switchRow("dock.rectangle","Show icon in Dock","Click it to open the vault. The menu bar shield is always there.",$model.dock)
                Hairline().padding(.leading,58)
                switchRow("globe","Show website icons","When you add or edit an account, asks its website for an icon.",$model.icons)
                Hairline().padding(.leading,58)
                switchRow("power","Start at login","Opens quietly, so the shortcut is ready. It doesn't unlock the vault.",Binding(get:{ model.login },set:{ model.setLogin($0) }))
                if !model.loginNote.isEmpty {
                    VStack(alignment:.leading,spacing:10) {
                        ProblemLabel(model.loginNote)
                        BigButton("Open Login Items",kind:.plain) { SMAppService.openSystemSettingsLoginItems() }
                    }.padding([.horizontal,.bottom],16)
                }
            }.slab()
        }
    }

    // Updates, only in a copy that can update itself
    private func updatesGroup(_ updater: Updater) -> some View {
        Group {
            SectionTitle("Updates")
            VStack(spacing:0) {
                switchRow("arrow.triangle.2.circlepath","Check for updates automatically","Once a day, from GitHub. Sends nothing about you or your accounts.",
                          Binding(get:{ model.checks },set:{ model.setUpdates(checks:$0) }))
                Hairline().padding(.leading,58)
                switchRow("arrow.down.circle","Install updates automatically","Waits until you are away from your Mac. When off, TouchOTP asks first.",
                          Binding(get:{ model.installs },set:{ model.setUpdates(installs:$0) }),enabled:model.checks)
                Hairline().padding(.leading,58)
                Button { updater.check() } label: {
                    HStack(spacing:14) {
                        Image(systemName:"arrow.clockwise").font(.system(size:17,weight:.medium)).frame(width:28).accessibilityHidden(true)
                        Text("Check Now").font(.system(size:17)).frame(maxWidth:.infinity,alignment:.leading)
                    }
                    .foregroundColor(Paper.green).padding(.horizontal,16).padding(.vertical,10).frame(minHeight:Paper.button)
                }.buttonStyle(RowStyle()).target("Check Now").accessibilityLabel("Check Now")
            }.slab()
        }
    }

    // About
    private var aboutGroup: some View {
        Group {
            SectionTitle("About")
            HStack(spacing:14) {
                Image(nsImage:NSApp.applicationIconImage).resizable().interpolation(.high).frame(width:52,height:52).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:2) {
                    Text("TouchOTP").font(.system(size:17,weight:.semibold)).foregroundColor(Paper.ink)
                    Text("Version \(appVersion)").font(.system(size:15)).foregroundColor(Paper.soft).textSelection(.enabled)
                    Text("© 2026 Rapid Crush, Inc.").font(.system(size:13)).foregroundColor(Paper.soft)
                }
                Spacer(minLength:0)
            }
            .padding(16).slab()
            .accessibilityElement(children:.combine)
        }
    }
}

@MainActor enum SettingsWindow {
    private(set) static var window: NSWindow?
    private(set) static var model: SettingsModel?
    static let size = NSSize(width:560,height:720)
    // otp in Terminal has no settings of its own to open.
    static var available: Bool { !CommandLine.arguments.contains("--cli") }
    private static var wanted = false
    private static var escape: Any?
    private static var closing: NSObjectProtocol?
    private static var placed: Placed?
    // From show() until it is closed, also while the app is hidden.
    private static var isOpen = false
    // The gear: finish the window in front, then open Settings.
    static func showNext() { wanted = true; WindowPlace.ask(from:NSApp.modalWindow); NSApp.stopModal() }
    // The vault visit that the gear ended hands its unlock over here, so Settings opens without asking again. Only while
    // Settings is wanted, and only if the screen did not go away since the visit began.
    private static var handed: (session: Session,born: Int,at: TimeInterval)?
    static func handOver(_ visit: Visit) {
        guard wanted, !VisitLock.locked, visit.born == VisitLock.epoch, let session = visit.session else { return }
        handed = (session,visit.born,SettingsModel.uptime)
    }
    // `now` is for the windows test.
    static func showIfWanted(now: TimeInterval = SettingsModel.uptime) -> Bool {
        let given = handed
        handed = nil
        guard wanted else { return false }
        wanted = false
        open(handing:given.flatMap { $0.born == VisitLock.epoch && SettingsUnlock<Session>.handOverFresh(givenAt:$0.at,now:now) ? $0.session : nil })
        return true
    }
    // From the shield menu or the gear. With a vault, Settings asks for Touch ID once here, unless it holds the vault
    // open already or the vault window handed over its own unlock. Canceled, Settings opens all the same, and the first
    // page that needs the vault asks.
    static func open(handing session: Session? = nil) {
        show()
        guard let model = model else { return }
        if let session = session { model.adopt(session) } else { model.unlockOnOpen() }
        // The app ended while it was writing a file. Said until it was answered with OK.
        if SafeCopy.cut { model.question = .message(title:SafeCopy.cutTitle,text:SafeCopy.cutText) }
    }
    // Three minutes without use close Settings (SettingsIdle). A var only for the windows test.
    static var idleLimit = SettingsIdle.limit
    private static var lastUse: TimeInterval = 0
    private static var idleWatch: Timer?
    private static var use: Any?
    private static func idleTick() {
        guard let shown = window, shown.isVisible else { return }
        if model?.working == true || model?.saving == true || FileSave.choosing || SendOut.isOpen { lastUse = SettingsModel.uptime; return }
        if SettingsIdle.closes(lastUse:lastUse,now:SettingsModel.uptime,working:false,limit:idleLimit) { shown.close() }
    }
    static func show() {
        lastUse = SettingsModel.uptime
        FileSave.failedLate = { tellLater("The file was not saved",$0) }
        if idleWatch == nil {
            let timer = Timer(timeInterval:min(1,idleLimit/4),repeats:true) { _ in MainActor.assumeIsolated { idleTick() } }
            RunLoop.main.add(timer,forMode:.common)
            idleWatch = timer
        }
        if window == nil {
            let settings = SettingsModel()
            model = settings
            let host = NSHostingController(rootView:SettingsView(model:settings).ignoresSafeArea())
            // Do not add the hidden title bar's height to the window.
            if #available(macOS 13.3, *) { host.safeAreaRegions = [] }
            // The window has its size before it is placed. Sized by its page, it was still 1 point wide when it was
            // centered, and then grew to the right and down, off the screen.
            host.sizingOptions = []
            let created = NSWindow(contentViewController:host)
            created.title = screenTitle("Settings")
            created.titleVisibility = .hidden
            created.titlebarAppearsTransparent = true
            created.styleMask = [.titled,.closable,.fullSizeContentView]
            created.isReleasedWhenClosed = false
            // A page can show the Recovery Key, so the window is kept out of screen recordings, as every other one.
            created.sharingType = .none
            window = created
            // A click, a key or a scroll in Settings is use.
            use = NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown,.otherMouseDown,.keyDown,.scrollWheel]) { event in
                MainActor.assumeIsolated { if event.window === window { lastUse = SettingsModel.uptime } }
                return event
            }
            // Escape goes one step back: the question, the page, then Settings itself.
            escape = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { event in
                MainActor.assumeIsolated {
                    guard event.keyCode == 53, event.window === window, let model = model else { return event }
                    model.back()
                    return nil
                }
            }
            closing = NotificationCenter.default.addObserver(forName:NSWindow.willCloseNotification,object:created,queue:.main) { _ in
                MainActor.assumeIsolated { isOpen = false; placed?.end(); placed = nil; model?.closed() }
            }
        }
        // One that is open stays where the person has it.
        if !isOpen, let window = window {
            let full = WindowPlace.open(window,size,next:false)
            placed?.end()
            placed = Placed(window,full,least:size)
        }
        isOpen = true
        NSApp.activate(ignoringOtherApps:true)
        window?.makeKeyAndOrderFront(nil)
    }
}
