import AppKit
import CoreImage
import SwiftUI
import UniformTypeIdentifiers

@MainActor func notice(_ title: String,_ detail: String = "") {
    // A vault visit whose screen went away ends without a word.
    if VisitLock.locked { return }
    let info = NSAlert()
    info.messageText = title
    info.informativeText = detail
    info.addButton(withTitle:"OK")
    info.runModal()
}

// A window with the shared header around plain AppKit fields, so Tab order and
// secure text entry stay standard. It never closes by itself: people switch to
// the browser and back while filling it in.
@MainActor final class Form {
    fileprivate let title: String, detail: String, submit: String
    fileprivate let body = NSView()
    // The account forms look like the vault: as wide, the account's row on top, the buttons below a line.
    var wide = false
    var heading: Account?
    var cancel = "Cancel"         // "Close" where nothing is left to undo, such as a key shown
    fileprivate var width: CGFloat { wide ? 596 : 492 }
    fileprivate var fields: [NSControl] = []
    private var titles: [String] = []
    private var built = false
    private var accepted = false
    init(_ title: String,_ detail: String,_ submit: String) {
        self.title = title
        self.detail = detail
        self.submit = submit
    }
    fileprivate func finish(_ ok: Bool) { accepted = ok; NSApp.stopModal() }
    func add(_ label: String,_ control: NSControl) {
        fields.append(control)
        titles.append(label)
    }
    func field(_ label: String, value: String = "", hint: String = "", secret: Bool = false) -> NSTextField {
        let control: NSTextField = secret ? NSSecureTextField(frame:.zero) : NSTextField(frame:.zero)
        control.placeholderString = hint
        control.stringValue = value
        control.usesSingleLineMode = true
        control.cell?.isScrollable = true
        add(label,control)
        return control
    }
    private func build() {
        guard !built else { return }
        built = true
        let height = CGFloat(fields.count)*34
        body.frame = NSRect(x:0,y:0,width:width,height:height)
        for (i,control) in fields.enumerated() {
            let y = height - CGFloat(i+1)*34
            let label = NSTextField(labelWithString:titles[i])
            label.frame = NSRect(x:0,y:y+5,width:142,height:20)
            control.frame = NSRect(x:144,y:y+2,width:width-144,height:26)
            body.addSubview(label)
            body.addSubview(control)
            if i > 0 { fields[i-1].nextKeyView = control }
        }
        fields.last?.nextKeyView = fields.first
    }
    // The window height is the sum of its parts, added one typed step at a time.
    private func windowSize(text: CGFloat) -> NSSize {
        let bodyHeight: CGFloat = body.frame.height
        if wide {
            let headingHeight: CGFloat = heading == nil ? 0 : 70
            var tall: CGFloat = 42
            tall += headingHeight
            tall += text
            tall += 14
            tall += bodyHeight
            tall += 28 + 1 + 14 + 32 + 20
            return NSSize(width:640,height:max(500,tall))
        }
        var tall: CGFloat = 44
        tall += text
        tall += 14
        tall += bodyHeight
        tall += 18 + 32 + 20
        return NSSize(width:540,height:tall)
    }
    func ask() -> Bool {
        build()
        accepted = false
        let text = (detail as NSString).boundingRect(with:NSSize(width:width-4,height:1000),options:.usesLineFragmentOrigin,
                                                     attributes:[.font:NSFont.systemFont(ofSize:13)]).height.rounded(.up) + 4
        let size = windowSize(text:text)
        runWindow(FormView(form:self,text:text,height:size.height),size,title:title,lifetime:.infinity,secret:false,resizable:false,first:fields.first) { event in
            // Let an input method finish a word before Return saves.
            if (event.window?.firstResponder as? NSTextView)?.hasMarkedText() == true { return event }
            switch event.keyCode {
            case 36,76: if !event.isARepeat { self.finish(true) }
            case 53: self.finish(false)
            default: return event
            }
            return nil
        }
        return accepted
    }
}

private struct FormFields: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView,context: Context) {}
}

@MainActor private struct FormView: View {
    let form: Form
    let text: CGFloat, height: CGFloat
    var body: some View {
        ShortScreen(height:height) { if form.wide { wide } else { compact } }
    }
    // The same margins, divider and button row as the account page.
    private var wide: some View {
        VStack(spacing:0) {
            WindowHeader(name:form.title,gear:false)
            VStack(alignment:.leading,spacing:14) {
                if let account = form.heading { AccountRow(account,chevron:false).padding(.horizontal,-12) }
                Text(form.detail).font(.system(size:13)).foregroundColor(.secondary)
                    .fixedSize(horizontal:false,vertical:true).frame(height:text,alignment:.top)
                FormFields(view:form.body).frame(width:form.width,height:form.body.frame.height)
                Spacer(minLength:0)
                Divider()
                HStack(spacing:12) {
                    Button(form.cancel) { form.finish(false) }
                    Spacer()
                    Button(form.submit) { form.finish(true) }.buttonStyle(.borderedProminent).tint(accent)
                }.controlSize(.large).frame(height:32)
            }.padding(EdgeInsets(top:10,leading:22,bottom:20,trailing:22))
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    private var compact: some View {
        VStack(spacing:0) {
            WindowHeader(name:form.title,gear:false)
            VStack(alignment:.leading,spacing:0) {
                Text(form.detail).font(.system(size:13)).foregroundColor(.secondary)
                    .fixedSize(horizontal:false,vertical:true).frame(height:text,alignment:.top)
                FormFields(view:form.body).frame(width:492,height:form.body.frame.height).padding(.top,14)
                HStack(spacing:12) {
                    Spacer()
                    Button(form.cancel) { form.finish(false) }
                    Button(form.submit) { form.finish(true) }.buttonStyle(.borderedProminent).tint(accent)
                }.controlSize(.large).frame(height:32).padding(.top,18)
            }.padding(EdgeInsets(top:12,leading:24,bottom:20,trailing:24))
        }
    }
}

// A file panel of the system. Tests answer for it.
@MainActor enum FilePanel {
    static var ask: @MainActor (NSSavePanel) -> URL? = { $0.runModal() == .OK ? $0.url : nil }
    // nil when nothing was chosen, or the screen went away while it was open: it closes then, and its answer counts
    // for nothing.
    static func choose(_ panel: NSSavePanel) -> URL? {
        var gone = false
        let watch = ScreenWatch { gone = true; panel.cancel(nil) }
        defer { watch.stop() }
        let url = ask(panel)
        return gone ? nil : url
    }
}

// Said once no window of the app is in the way, for what ends after its page has gone.
@MainActor func tellLater(_ title: String,_ detail: String) {
    RunLoop.main.perform(inModes:[.default]) {
        MainActor.assumeIsolated { NSApp.activate(ignoringOtherApps:true); notice(title,detail) }
    }
    CFRunLoopWakeUp(CFRunLoopGetMain())
}

// Quit waits for a file that is being copied, 10 seconds at most (SafeCopy.quitWait).
extension MenuController {
    @objc func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        SafeCopy.whenDone { app.reply(toApplicationShouldTerminate:true) } ? .terminateLater : .terminateNow
    }
}

@MainActor func scanFile() throws -> String? {
    if VisitLock.locked { return nil }
    let p = NSOpenPanel()
    p.title = "Choose one authenticator QR image"
    p.allowedContentTypes = [.png,.jpeg,.tiff,.heic]
    guard let file = FilePanel.choose(p) else { return nil }
    let data = try readLimited(file)
    guard let image = CIImage(data:data,options:[.applyOrientationProperty:true]) else {
        throw Problem("Cannot read this image. Use a setup key instead.")
    }
    return try QRCodec.detect(image)
}

// The sentence under the title of the account form, chosen step by step.
private func accountFormDetail(existing: Account?,qr: String?,enrollment: EnrollmentSite?,note: String?) -> String {
    let lead: String = note.map { $0 + " " } ?? ""
    let sentence: String
    if enrollment != nil {
        if qr != nil { sentence = "Check the issuer and username. The browser fills only the host." }
        else { sentence = "Enter a setup key or TOTP link. The browser fills only the host." }
    } else if qr != nil {
        sentence = "Check the issuer and username against the website. Enter its sign-in URL to enable browser matching."
    } else if existing == nil {
        sentence = "Use a setup key or standard TOTP link. Link settings override the defaults. Enter a URL for browser matching."
    } else {
        sentence = "Edit searchable details. To rotate the setup key, add a new entry and test it before deleting the old one."
    }
    return lead + sentence
}

@MainActor func accountForm(existing: Account?,qr: String? = nil,enrollment: EnrollmentSite? = nil,note: String? = nil) throws -> Account? {
    let title: String = existing == nil ? "Add account" : "Edit account"
    let detail = accountFormDetail(existing:existing,qr:qr,enrollment:enrollment,note:note)
    let form = Form(title,detail,"Save")
    form.wide = true
    form.heading = existing
    var prefill: (Token,String,String)?
    if let qr = qr { prefill = try Token.enroll(qr,algorithm:.SHA1,digits:6,period:30) }
    let site = form.field("Site name",value:existing?.site ?? prefill?.1 ?? "",hint:enrollment?.host ?? "GitHub")
    let username = form.field("Username",value:existing?.username ?? prefill?.2 ?? "",hint:"Email or account label")
    let url = form.field(enrollment == nil ? "Site URL" : "Host",value:existing?.url ?? enrollment?.host ?? "",hint:"github.com")
    let login = form.field("Custom Login URL",value:existing?.customLoginURL ?? "",hint:"Optional · login.example.com/team")
    login.toolTip = "Matching only. Enter a stable host and optional path. Queries and fragments are discarded. Never opened."
    let tags = form.field("Tags",value:existing?.tags ?? "",hint:"Work, engineering")
    let notes = form.field("Notes",value:existing?.notes ?? "",hint:"Optional search terms")
    let algorithm = NSPopUpButton(frame:.zero,pullsDown:false)
    algorithm.addItems(withTitles:Algorithm.allCases.map(\.rawValue))
    var key: NSTextField?, digits: NSTextField?, period: NSTextField?
    if existing == nil && qr == nil {
        key = form.field("Setup key",hint:"Base32 key or otpauth://totp/…",secret:true)
        form.add("Algorithm",algorithm)
        digits = form.field("Digits",value:"6")
        period = form.field("Seconds",value:"30")
    }
    defer { key?.stringValue = "" }
    while form.ask() {
        do {
            var name = site.stringValue.trimmed
            var user = username.stringValue.trimmed
            let token: Token
            if let old = existing { token = old.token }
            else if let info = prefill { token = info.0 }
            else {
                guard let algo = Algorithm(rawValue:algorithm.titleOfSelectedItem ?? ""),
                      let count = Int(digits?.stringValue ?? ""), let seconds = Int(period?.stringValue ?? "") else {
                    throw Problem("Check the algorithm, digit count and period.")
                }
                let result = try Token.enroll(key?.stringValue ?? "",algorithm:algo,digits:count,period:seconds)
                token = result.0
                if name.isEmpty { name = result.1 }
                if user.isEmpty { user = result.2 }
            }
            let address = try enrollment?.savedHost(url.stringValue) ?? url.stringValue.trimmed
            if name.isEmpty && enrollment != nil { name = address }
            let entry = Account(id:existing?.id ?? UUID(),site:name,username:user,url:address,
                                tags:tags.stringValue.trimmed,notes:notes.stringValue.trimmed,token:token,
                                customLoginURL:try LoginMatch.fromField(login.stringValue),icon:existing?.icon)
            try entry.validate()
            return entry
        } catch { notice("Check account details",error.localizedDescription) }
    }
    return nil
}

@MainActor func transferPassword(exporting: Bool) -> String? {
    let form = Form(exporting ? "Encrypt backup" : "Unlock backup",
        exporting ? "\(FileWords.advice) \(FileWords.keep)" :
                    "Enter the File Password you chose when you exported this file.",exporting ? "Export" : "Unlock")
    let password = form.field("File Password",secret:true)
    let again = exporting ? form.field("File Password again",secret:true) : nil
    defer { password.stringValue = ""; again?.stringValue = "" }
    while form.ask() {
        if exporting {
            guard password.stringValue == again?.stringValue else {
                notice("The File Passwords did not match")
                continue
            }
            do { try Backup.checkFilePassword(password.stringValue) }
            catch { notice("Check the File Password",error.localizedDescription); continue }
        }
        return password.stringValue
    }
    return nil
}

// An export: Touch ID, then every account in one file sealed with the File Password. Used by the menu and by Settings,
// which hands in the vault of its own fresh Touch ID check (SettingsStep.export).
@MainActor func sealBackup(_ password: String,in known: Session? = nil) throws -> (data: Data,count: Int) {
    let session = try known ?? Session(reason:"export your accounts")
    guard !session.accounts.isEmpty else { throw Problem("No accounts to export.") }
    return (try Backup.seal(session.accounts,password:password),session.accounts.count)
}
// Written as a new file only, whole or not at all, then read back.
func writeBackup(_ data: Data,to target: URL) throws {
    guard target.pathExtension.lowercased() == "touchotp" else { throw Problem("Choose a new filename ending in .touchotp.") }
    guard !FileManager.default.fileExists(atPath:target.path) else { throw Problem("Choose a new filename. Existing backups are preserved.") }
    try SafeCopy.disk.place(data,target,true)
    guard try readLimited(target) == data else { throw Problem("On-disk backup verification failed. Keep previous backups.") }
}
@MainActor func backupSavePanel() -> NSSavePanel {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "TouchOTP-\(Int(Date().timeIntervalSince1970)).touchotp"
    panel.title = "Create a new encrypted backup"
    return panel
}
@MainActor func backupOpenPanel() -> NSOpenPanel {
    let panel = NSOpenPanel()
    panel.title = "Choose a TouchOTP backup"
    if Cloud.enabled { panel.directoryURL = Cloud.folder.history }
    return panel
}
let importWords = "Accounts you already have are skipped. Nothing is replaced."

@MainActor func question(_ title: String,_ detail: String,_ yes: String,no: String = "Cancel") -> NSAlert {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    // macOS gives a Cancel button only Esc, and then Return does nothing.
    alert.addButton(withTitle:no).keyEquivalent = "\r"
    alert.addButton(withTitle:yes)
    return alert
}
// Return and Esc both cancel.
@MainActor func confirm(_ title: String,_ detail: String,_ yes: String,no: String = "Cancel") -> Bool {
    if VisitLock.locked { return false }
    let alert = question(title,detail,yes,no:no)
    let esc = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { event in
        let used = MainActor.assumeIsolated { cancelled(alert,event) }
        return used ? nil : event
    }
    defer { if let esc = esc { NSEvent.removeMonitor(esc) } }
    return alert.runModal() == .alertSecondButtonReturn
}
// A button has one key, and Cancel has Return. So Esc is handled here.
@MainActor func cancelled(_ alert: NSAlert,_ event: NSEvent) -> Bool {
    guard event.keyCode == 53 else { return false }
    alert.buttons[0].performClick(nil)
    return true
}

// The backup into its place. The Terminal command waits for it. The app copies beside the main thread, goes on, and
// says how it ended.
@MainActor private func export(_ sealed: (data: Data,count: Int),to target: URL) throws {
    let good = "\(sealed.count) accounts. Store the File Password separately."
    if !SettingsWindow.available {
        try writeBackup(sealed.data,to:target)
        notice("Backup verified",good)
        return
    }
    let data = sealed.data
    SafeCopy.start({ data },write:{ try writeBackup($0,to:target) }) { end,_ in
        if end == .saved { tellLater("Backup verified",good) }
        if case .failed(let why) = end { tellLater("TouchOTP",why) }
    }
}

// The vault as it is after adding, and the new account in it.
typealias Added = (session: Session,id: UUID)

// Touch ID comes before the form, so Save never asks. Inside a vault visit its unlock is used.
// nil: the form was canceled, and nothing was saved.
@MainActor func addAccount(from qr: String?,enrollment: EnrollmentSite? = nil,note: String? = nil,session known: Session? = nil) throws -> Added? {
    NSApp.activate(ignoringOtherApps:true)
    let session = try known ?? Session(create:true,reason:"add an account")
    guard var entry = try accountForm(existing:nil,qr:qr,enrollment:enrollment,note:note) else { return nil }
    let picture = SiteIcon.begin(for:entry)
    guard !session.accounts.contains(where: { $0.token.key == entry.token.key }) else {
        throw Problem("This secret already exists in TouchOTP. Edit the existing record instead.")
    }
    entry.icon = entry.icon ?? picture?.wait()
    return (try session.saving(session.accounts + [entry]),entry.id)
}

@MainActor func manage(_ action: Action,query: String = "") throws {
    NSApp.activate(ignoringOtherApps:true)
    switch action {
    case .add,.qr,.scan,.vault:
        throw Problem("Use the menu bar to launch this action.")
    case .edit,.remove,.showQR:
        let session = try Session(reason:action.touchIDReason)
        guard !session.accounts.isEmpty else { throw Problem("Add an account first.") }
        guard let selected = selectAccount(session.accounts,action:action,query:query) else { return }
        if action == .showQR {
            try revealSetup(selected)
            return
        }
        var entries = session.accounts
        guard let index = entries.firstIndex(where:{ $0.id == selected.id }) else { return }
        if action == .edit {
            guard var updated = try accountForm(existing:selected) else { return }
            updated.icon = updated.icon ?? SiteIcon.begin(for:updated)?.wait()
            entries[index] = updated
        } else if action == .remove {
            guard deleteConfirmed(selected,shared:session.sync != nil) else { return }
            entries.remove(at:index)
        } else { return }
        try session.save(entries)
    case .backup:
        // A lock ends it, also in Terminal: nothing is asked or written after it.
        VisitLock.enter()
        defer { VisitLock.leave() }
        let born = VisitLock.epoch
        guard let target = FilePanel.choose(backupSavePanel()) else { return }
        guard target.pathExtension.lowercased() == "touchotp" else { throw Problem("Choose a new filename ending in .touchotp.") }
        guard !FileManager.default.fileExists(atPath:target.path) else { throw Problem("Choose a new filename. Existing backups are preserved.") }
        guard let password = transferPassword(exporting:true), born == VisitLock.epoch else { return }
        let sealed = try sealBackup(password)
        guard born == VisitLock.epoch else { return }
        try export(sealed,to:target)
    case .restore:
        VisitLock.enter()
        defer { VisitLock.leave() }
        let born = VisitLock.epoch
        guard let file = FilePanel.choose(backupOpenPanel()) else { return }
        let data = try readLimited(file)
        // Copies from iCloud open with the password already in the vault.
        let early = Cloud.enabled ? try Session(create:true,reason:"import accounts") : nil
        guard born == VisitLock.epoch else { return }
        let incoming: [Account]
        if let known = early?.sync?.password, let list = try? Backup.open(data,password:known) { incoming = list }
        else {
            guard let password = transferPassword(exporting:false), born == VisitLock.epoch else { return }
            incoming = try Backup.open(data,password:password)
        }
        let session = try early ?? Session(create:true,reason:"import accounts")
        guard born == VisitLock.epoch else { return }
        let result = try merge(incoming,into:session.accounts)
        let count = result.count - session.accounts.count
        guard count > 0 else { notice("No new accounts"); return }
        guard confirm("Import \(count) accounts?",importWords,"Import"), born == VisitLock.epoch else { return }
        try session.save(result)
    }
}
