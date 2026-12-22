import AppKit
import Darwin

let appVersion = AppVersion.shown            // "2.5.0 (2026122001)", see Sources/AppVersion.swift
let usage = """
TouchOTP \(appVersion)
  otp [words ...]       Search all fields and choose an account
  otp list              Browse all accounts
  otp search [words]    Search even when a name is also a command
  otp vault             See every account, then open, edit or delete one
  otp trash             See deleted accounts and put one back
  otp add | qr          Add by setup key, TOTP link, or QR image
  otp scan              Drag around a website's setup QR (macOS 14+)
  otp show-qr [words]   Pick an account to display its reusable setup QR
  otp edit | remove     Choose an account, then edit its details or delete it
  otp export | import   Transfer an encrypted .touchotp backup
  otp menu              Start the menu bar app and its keyboard shortcut
  otp doctor            Test Touch ID and device encryption with disposable data

In the picker use arrows and Return to view. Only Return on the live code
copies it. Esc closes. Never enter setup secrets or passwords as arguments.
"""

@MainActor func editMenu() {
    let bar = NSMenu()
    let root = NSMenuItem()
    bar.addItem(root)
    let app = NSMenu()
    app.addItem(withTitle:"Quit TouchOTP",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
    root.submenu = app
    app.insertItem(withTitle:"Close Window",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w",at:0)
    let item = NSMenuItem()
    bar.addItem(item)
    let menu = NSMenu(title:"Edit")
    menu.addItem(withTitle:"Cut",action:#selector(NSText.cut(_:)),keyEquivalent:"x")
    menu.addItem(withTitle:"Copy",action:#selector(NSText.copy(_:)),keyEquivalent:"c")
    menu.addItem(withTitle:"Paste",action:#selector(NSText.paste(_:)),keyEquivalent:"v")
    menu.addItem(withTitle:"Select All",action:#selector(NSText.selectAll(_:)),keyEquivalent:"a")
    item.submenu = menu
    NSApp.mainMenu = bar
}

@MainActor final class MenuController: NSObject, NSApplicationDelegate {
    var status: NSStatusItem?
    var updateItem: NSMenuItem?
    var busy = false
    // Clicking the Dock icon opens the vault.
    // A .touchotp-card or .touchotp-share file, opened in Finder, Mail or Messages. Read at once; the file itself is left
    // where it is. It opens in Settings after one Touch ID check (SettingsModel.receive).
    func application(_ application: NSApplication,open urls: [URL]) {
        guard let url = urls.first else { return }
        WindowPlace.ask(typed:false)
        let read = try? readLimited(url)
        SettingsWindow.show()
        guard let file = read, file.count <= ShareRules.fileLimit else {
            SettingsWindow.model?.question = .message(title:"This file could not be opened",text:MacPeopleWords.unreadableFile)
            return
        }
        SettingsWindow.model?.receive(file)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication,hasVisibleWindows: Bool) -> Bool {
        if DockIcon.shown { DispatchQueue.main.async { self.performAction(.vault,detect:false) } }
        return false
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        DockIcon.apply()
        let item = NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        status = item
        Updates.start(for:self)
        let menu = shieldMenu()
        item.menu = menu
        updateFound(Updates.updater?.found)
        let label = menu.insertItem(withTitle:"",action:nil,keyEquivalent:"",at:0)
        HotKey.pressed = { [weak self] in self?.hotkey() }
        HotKey.changed = {
            let text = Shortcut.saved.text
            label.title = HotKey.working ? "Shortcut   \(text)" : "Shortcut \(text) unavailable"
            item.button?.toolTip = HotKey.working ? "TouchOTP • \(text)" : "TouchOTP"
        }
        Cloud.keepReady()
        if !HotKey.start() { notice("\(Shortcut.saved.text) is unavailable","Choose another shortcut in Settings. Menu commands still work.") }
    }
    func shieldMenu() -> NSMenu {
        let menu = NSMenu()
        // These act on one account, so they live on its page in the vault window. The Trash is reached from the vault.
        for (index,action) in Action.allCases.enumerated() where ![.showQR,.edit,.remove].contains(action) {
            if action == .add || action == .backup { menu.addItem(.separator()) }
            let option = menu.addItem(withTitle:action.rawValue,action:#selector(clicked(_:)),keyEquivalent:"")
            option.tag = index
            option.target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle:"Settings…",action:#selector(openSettings),keyEquivalent:",").target = self
        if Updates.updater != nil {
            updateItem = menu.addItem(withTitle:"Check for Updates…",action:#selector(checkForUpdates),keyEquivalent:"")
            updateItem?.target = self
        }
        menu.addItem(withTitle:"Quit TouchOTP",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        menu.addItem(.separator())
        menu.addItem(withTitle:"Version \(appVersion)",action:nil,keyEquivalent:"")
        return menu
    }
    // Quiet on purpose: a filled shield and a line in its menu.
    func updateFound(_ version: String?) {
        updateItem?.title = version.map { "Update to \($0)…" } ?? "Check for Updates…"
        status?.button?.image = NSImage(systemSymbolName:version == nil ? "lock.shield" : "lock.shield.fill",
                                        accessibilityDescription:version == nil ? "TouchOTP" : "TouchOTP, update available")
        DockIcon.badge()
    }
    // With a window open, the answer comes once that is closed.
    @objc func checkForUpdates() {
        if busy { NSApp.modalWindow?.makeKeyAndOrderFront(nil) }
        Updates.updater?.check()
    }
    @objc func openSettings() {
        // A code or vault window is modal, so finish with that first.
        if busy { NSApp.modalWindow?.makeKeyAndOrderFront(nil); return }
        WindowPlace.ask(typed:false)
        SettingsWindow.open()
    }
    @objc func clicked(_ sender: NSMenuItem) {
        let choice = Action.allCases[sender.tag]
        DispatchQueue.main.async { self.performAction(choice,detect:false) }
    }
    // For windows that are not part of an action, such as Settings.
    func run(_ body: @escaping @MainActor () throws -> Void,then done: @escaping @MainActor () -> Void) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            do { try await onRunLoop(body) }
            catch {
                let detail = error.localizedDescription
                if !isCancellation(error) { try? await onRunLoop { notice("TouchOTP",detail) } }
            }
            busy = false
            done()
            SettingsWindow.model?.takeWaiting()
        }
    }
    // The vault, showing the accounts for the website in front.
    func hotkey() { performAction(.vault,detect:true) }
    // Bring back a window left behind another app instead of ignoring the request.
    private func reopened() -> Bool {
        guard busy else { return false }
        if let open = NSApp.modalWindow {
            NSApp.activate(ignoringOtherApps:true)
            open.makeKeyAndOrderFront(nil)
        }
        return true
    }
    func performAction(_ choice: Action,detect: Bool) {
        guard !reopened() else { return }
        // Snapshot the browser before activating TouchOTP. No re-read during enrollment.
        performAction(choice,context:detect ? SiteContext.capture() : nil)
    }
    // context: the front browser tab, when the shortcut was pressed.
    func performAction(_ choice: Action,context: SiteContext?) {
        guard !reopened() else { return }
        busy = true
        WindowPlace.visit(typed:context != nil)     // only the shortcut looks at the browser
        let previous = NSWorkspace.shared.frontmostApplication, born = VisitLock.epoch
        Task { @MainActor in
            defer {
                self.busy = false
                // A card or share file that came while this window was in front opens now.
                DispatchQueue.main.async { SettingsWindow.model?.takeWaiting() }
                if !SettingsWindow.showIfWanted() && context != nil && NSApp.isActive { previous?.activate(options:[]) }
            }
            do {
                switch choice {
                case .scan: try await showVault(adding:.screen)
                case .qr: try await showVault(adding:.file)
                case .add: try await showVault(adding:.key)
                case .vault: try await showVault(context:context)
                // Import and Export: a lock closes their windows and drops the vault they opened.
                default: try await onRunLoop {
                    VisitLock.enter()
                    defer { VisitLock.leave() }
                    do { try manage(choice) } catch { if !VisitLock.locked { throw error } }
                }
                }
                // Never over a lock screen: the names wait for the next visit.
                if born != VisitLock.epoch { return }
                if let visit = try await onRunLoop({ try tellMoved() }) { try await showVault(visit:visit) }
            } catch {
                if isCancellation(error) { return }
                let detail = error.localizedDescription
                try? await onRunLoop { notice("TouchOTP",detail) }
            }
        }
    }
}

func openMenuApp() throws {
    guard let url = Bundle.main.executableURL?.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() else {
        throw Problem("Could not locate TouchOTP.app.")
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath:"/usr/bin/open")
    process.arguments = [url.path]
    try process.run()
    process.waitUntilExit()
    if process.terminationStatus != 0 { throw Problem("Unable to open the menu app.") }
}

@MainActor func execute() throws {
    _ = umask(0o077)
    let args = Array(CommandLine.arguments.dropFirst())
    if args.first == "--clear-if-unchanged" {
        guard args.count == 3, let count = Int(args[1]), let delay = UInt32(args[2]), delay <= 30 else { return }
        sleep(delay)
        let pb = NSPasteboard.general
        if pb.changeCount == count && pb.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) == true {
            pb.clearContents()
        }
        return
    }
    if ["-h","--help","help"].contains(args.first ?? "") { print(usage); return }
    let isCLI = args.first == "--cli"
    // Before NSApplication.shared: once this process registers as TouchOTP,
    // "open" hands off to it instead of starting the menu app, and fails.
    if isCLI && args.dropFirst().elementsEqual(["menu"]) { try openMenuApp(); return }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Look.saved.apply()
    editMenu()
    if !isCLI {
        let delegate = MenuController()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        return
    }
    let words = Array(args.dropFirst())
    let cmd = words.first ?? "list"
    let commands: [String:Action] = ["edit":.edit,"remove":.remove,"import":.restore,"export":.backup]
    if ["--help","help","-h"].contains(cmd) { print(usage); return }
    let adding: [String:EnrollmentMethod] = ["add":.key,"qr":.file,"scan":.screen]
    guard words.count < 2 || (commands[cmd] == nil && adding[cmd] == nil && !["doctor","menu","list","vault","trash"].contains(cmd)) else {
        throw Problem("This command accepts no arguments. Use otp search to search for a reserved word.")
    }
    if adding[cmd] != nil || ["vault","trash"].contains(cmd) {
        Task { @MainActor in
            do {
                switch cmd {
                case "trash": try await showTrash()
                default: try await showVault(adding:adding[cmd])
                }
                exit(0)
            }
            catch {
                FileHandle.standardError.write(Data(("TouchOTP: " + error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        app.run()
        return
    }
    app.finishLaunching()
    if cmd == "show-qr" {
        try manage(.showQR,query:words.dropFirst().joined(separator:" "))
        return
    }
    if cmd == "doctor" {
        try deviceCheck()
        print("Secure Enclave test passed. Confirm that Touch ID was required on each unlock.")
    } else if let action = commands[cmd] {
        try manage(action)
    } else {
        guard isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1 else {
            throw Problem("Open an interactive terminal. No pipe or redirection is supported.")
        }
        let query = cmd == "list" ? "" : (cmd == "search" ? Array(words.dropFirst()) : words).joined(separator:" ")
        let session = try Session()
        let copied = try terminalPicker(matches(session.accounts,query:query)) { code,_ in try Paste.put(code,.nearbyDevices) }
        if copied { print("Code copied.") }
    }
}
do { try MainActor.assumeIsolated { try execute() } }
catch {
    FileHandle.standardError.write(Data(("TouchOTP: " + error.localizedDescription + "\n").utf8))
    exit(1)
}
