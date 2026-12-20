import AppKit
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
    struct CloudTools: Equatable { var asks: String?, gone = false, erasing = false, lockedOut = false }
    func refreshCloud() {
        cloudTools = CloudTools(asks:Cloud.enabled ? Cloud.asks : nil,gone:Cloud.gone,erasing:!Cloud.enabled && Cloud.erasing,lockedOut:Cloud.lockedOut)
        cloud = Cloud.enabled
        cloudNote = cloud ? (Cloud.problem.map { "The last iCloud update failed: " + $0 } ?? "") : ""
        cloudFound = Cloud.found
        guard cloud else {
            cloudText = cloudFound ? "Your accounts from another Mac are in iCloud. Connect to use them here."
                                   : "Backs up and shares your accounts with your other Macs, encrypted"
            return
        }
        let count = Cloud.folder.files().count
        let time = Cloud.updated.map { DateFormatter.localizedString(from:$0,dateStyle:.medium,timeStyle:.short) } ?? "not yet"
        cloudText = "On for \(count == 1 ? "1 Mac" : "\(count) Macs"). Updated \(time)"
    }
    func cloudAction(_ body: @escaping @MainActor () throws -> Void) {
        (NSApp.delegate as? MenuController)?.run(body) { self.refreshCloud(); SettingsWindow.show() }
    }
    // The Access PIN of this Mac. Read again whenever the window comes to the front.
    @Published private(set) var pin = PinSettings.state
    func refreshPin() { pin = PinSettings.state }
    func pinAction(_ body: @escaping @MainActor () throws -> Void) {
        (NSApp.delegate as? MenuController)?.run(body) { self.refreshPin(); SettingsWindow.show() }
    }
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
    private var monitor: Any?
    init() { refresh(); refreshCloud(); refreshUpdates() }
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
    private func row<C: View>(_ title: String,_ detail: String,@ViewBuilder _ control: () -> C) -> some View {
        HStack(alignment:.center,spacing:16) {
            VStack(alignment:.leading,spacing:3) {
                Text(title).font(.system(size:14,weight:.medium))
                Text(detail).font(.callout).foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Spacer()
            control()
        }
    }
    var body: some View {
        VStack(spacing:0) {
            WindowHeader(name:"Settings",gear:false)
            content
        }.frame(width:580)
    }
    private var content: some View {
        VStack(alignment:.leading,spacing:18) {
            row("Appearance","For all TouchOTP windows") {
                Picker("Appearance",selection:$model.look) {
                    ForEach(Look.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().controlSize(.large).fixedSize()
            }
            Divider()
            row("Keyboard shortcut",model.recording ? "Press the new shortcut. Esc cancels." : "Finds a code for the website in front") {
                HStack(spacing:10) {
                    if model.shortcut != .standard && !model.recording {
                        Button("Reset") { model.use(.standard) }.controlSize(.large)
                    }
                    Button { model.record() } label: {
                        Text(model.recording ? "Press keys…" : model.shortcut.text).font(.system(size:15,weight:.medium)).frame(minWidth:110)
                    }.controlSize(.large)
                }
            }
            if !model.shortcutNote.isEmpty { Label(model.shortcutNote,systemImage:"exclamationmark.triangle.fill") }
            Divider()
            row("Show icon in Dock","Click it to open the vault. The menu bar shield is always there.") {
                Toggle("Show icon in Dock",isOn:$model.dock).toggleStyle(.switch).labelsHidden().controlSize(.large)
            }
            Divider()
            row("Show website icons","When you add or edit an account, asks its website for an icon.") {
                Toggle("Show website icons",isOn:$model.icons).toggleStyle(.switch).labelsHidden().controlSize(.large)
            }
            Divider()
            row("iCloud Backup & Sync",model.cloudText) {
                if model.cloud {
                    HStack(spacing:8) {
                        Button("Show Recovery Key") { model.cloudAction(showCloudPassword) }
                        Button("Turn Off") { model.cloudAction(turnOffCloud) }
                    }.controlSize(.large)
                } else { Button(model.cloudFound ? "Connect" : "Turn On") { model.cloudAction(setUpCloud) }.controlSize(.large) }
            }
            if !model.cloudNote.isEmpty { Label(model.cloudNote,systemImage:"exclamationmark.triangle.fill").fixedSize(horizontal:false,vertical:true) }
            cloudTools
            if PinSettings.available {
                Divider()
                row("Access PIN",model.pin.isOn ? "On. Opens TouchOTP when Touch ID cannot." : "Off. A PIN you choose, for when Touch ID cannot open TouchOTP.") {
                    if model.pin.isOn {
                        HStack(spacing:8) {
                            Button("Change…") { model.pinAction(PinSettings.set) }
                            Button("Turn Off") { model.pinAction(PinSettings.turnOff) }
                        }.controlSize(.large)
                    } else { Button("Set Up…") { model.pinAction(PinSettings.set) }.controlSize(.large) }
                }
            }
            Divider()
            row("Start at login","Opens quietly, so the shortcut is ready. It doesn't unlock the vault.") {
                Toggle("Start at login",isOn:Binding(get:{ model.login },set:{ model.setLogin($0) }))
                    .toggleStyle(.switch).labelsHidden().controlSize(.large)
            }
            if !model.loginNote.isEmpty {
                HStack {
                    Label(model.loginNote,systemImage:"exclamationmark.triangle.fill")
                    Spacer()
                    Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }.controlSize(.large)
                }
            }
            if let updater = Updates.updater {
                Divider()
                row("Check for updates automatically","Once a day, from GitHub. Sends nothing about you or your accounts.") {
                    HStack(spacing:10) {
                        Button("Check Now") { updater.check() }.controlSize(.large)
                        Toggle("Check for updates automatically",isOn:Binding(get:{ model.checks },set:{ model.setUpdates(checks:$0) }))
                            .toggleStyle(.switch).labelsHidden().controlSize(.large)
                    }
                }
                Divider()
                row("Install updates automatically","Waits until you are away from your Mac. When off, TouchOTP asks first.") {
                    Toggle("Install updates automatically",isOn:Binding(get:{ model.installs },set:{ model.setUpdates(installs:$0) }))
                        .toggleStyle(.switch).labelsHidden().controlSize(.large).disabled(!model.checks)
                }
            }
            Divider()
            HStack {
                Text("Version \(appVersion)").textSelection(.enabled)
                Spacer()
                Text("© 2026 Rapid Crush, Inc.")
            }.font(.callout).foregroundColor(.secondary)
        }.padding(EdgeInsets(top:16,leading:24,bottom:18,trailing:24))
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in model.refresh(); model.refreshCloud(); model.refreshUpdates(); model.refreshPin() }
            .onReceive(NotificationCenter.default.publisher(for:NSWindow.didResignKeyNotification)) { _ in model.stopRecording() }
    }
}

// Change Recovery Key, Start Over in iCloud and Delete the Rest: quiet, below the iCloud row, and only when they apply.
extension SettingsView {
    @ViewBuilder var cloudTools: some View {
        let tools = model.cloudTools
        if model.cloud {
            if tools.asks == "both" {      // this key was replaced by one changed elsewhere at the same time
                Label(CloudText.both,systemImage:"key").fixedSize(horizontal:false,vertical:true)
            } else if let asks = tools.asks {
                HStack(spacing:12) {
                    Label(asks == "over" ? "TouchOTP was started over on another device, with a new Recovery Key. Your accounts here are kept."
                                         : "The Recovery Key was changed on another device. Your accounts here are kept.",systemImage:"key")
                        .fixedSize(horizontal:false,vertical:true)
                    Spacer()
                    Button("Enter New Recovery Key…") { model.cloudAction(enterNewRecoveryKey) }.controlSize(.large)
                }
            } else {
                HStack { Spacer(); Button("Change Recovery Key…") { model.cloudAction(changeRecoveryKey) }.buttonStyle(.link) }
            }
        } else {
            if tools.erasing {
                HStack(spacing:12) {
                    Label("Deleting the iCloud copy did not finish, and part of it is still in iCloud. Nothing on this Mac was changed.",systemImage:"exclamationmark.triangle.fill")
                        .fixedSize(horizontal:false,vertical:true)
                    Spacer()
                    Button("Delete the Rest") { model.cloudAction(deleteRestOfCloud) }.controlSize(.large)
                }
            } else if tools.gone {
                Label("The iCloud copy was deleted, on another device or in your iCloud settings, so iCloud was turned off here. Your accounts here are kept. Turn On begins a new iCloud copy with a new Recovery Key.",systemImage:"icloud.slash")
                    .fixedSize(horizontal:false,vertical:true)
            }
            if tools.lockedOut {
                HStack(spacing:6) {
                    Spacer()
                    Text("Lost your Recovery Key?").foregroundColor(.secondary)
                    Button("Start Over in iCloud…") { model.cloudAction(startOverInCloud) }.buttonStyle(.link)
                }
            }
        }
    }
}

@MainActor enum SettingsWindow {
    private(set) static var window: NSWindow?
    private(set) static var model: SettingsModel?
    // otp in Terminal has no settings of its own to open.
    static var available: Bool { !CommandLine.arguments.contains("--cli") }
    private static var wanted = false
    // The gear: finish the window in front, then open Settings.
    static func showNext() { wanted = true; NSApp.stopModal() }
    static func showIfWanted() -> Bool {
        guard wanted else { return false }
        wanted = false
        show()
        return true
    }
    static func show() {
        if window == nil {
            let settings = SettingsModel()
            model = settings
            let host = NSHostingController(rootView:SettingsView(model:settings).ignoresSafeArea())
            // Do not add the hidden title bar's height to the window.
            if #available(macOS 13.3, *) { host.safeAreaRegions = [] }
            host.sizingOptions = .preferredContentSize
            let created = NSWindow(contentViewController:host)
            created.title = screenTitle("Settings")
            created.titleVisibility = .hidden
            created.titlebarAppearsTransparent = true
            created.styleMask = [.titled,.closable,.fullSizeContentView]
            created.isReleasedWhenClosed = false
            created.center()
            window = created
        }
        NSApp.activate(ignoringOtherApps:true)
        window?.makeKeyAndOrderFront(nil)
    }
}
