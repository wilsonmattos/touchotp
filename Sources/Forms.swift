import AppKit
import CoreImage
import SwiftUI
import UniformTypeIdentifiers

@MainActor func notice(_ title: String,_ detail: String = "") {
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
        body.frame = NSRect(x:0,y:0,width:492,height:height)
        for (i,control) in fields.enumerated() {
            let y = height - CGFloat(i+1)*34
            let label = NSTextField(labelWithString:titles[i])
            label.frame = NSRect(x:0,y:y+5,width:142,height:20)
            control.frame = NSRect(x:144,y:y+2,width:348,height:26)
            body.addSubview(label)
            body.addSubview(control)
            if i > 0 { fields[i-1].nextKeyView = control }
        }
        fields.last?.nextKeyView = fields.first
    }
    func ask() -> Bool {
        build()
        accepted = false
        let text = (detail as NSString).boundingRect(with:NSSize(width:488,height:1000),options:.usesLineFragmentOrigin,
                                                     attributes:[.font:NSFont.systemFont(ofSize:13)]).height.rounded(.up) + 4
        let size = NSSize(width:540,height:32+12+text+14+body.frame.height+18+32+20)
        runWindow(FormView(form:self,text:text),size,title:title,lifetime:.infinity,secret:false,resizable:false,first:fields.first) { event in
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
    let text: CGFloat
    var body: some View {
        VStack(spacing:0) {
            WindowHeader(name:form.title,gear:false)
            VStack(alignment:.leading,spacing:0) {
                Text(form.detail).font(.system(size:13)).foregroundColor(.secondary)
                    .fixedSize(horizontal:false,vertical:true).frame(height:text,alignment:.top)
                FormFields(view:form.body).frame(width:492,height:form.body.frame.height).padding(.top,14)
                HStack(spacing:12) {
                    Spacer()
                    Button("Cancel") { form.finish(false) }
                    Button(form.submit) { form.finish(true) }.buttonStyle(.borderedProminent).tint(accent)
                }.controlSize(.large).frame(height:32).padding(.top,18)
            }.padding(EdgeInsets(top:12,leading:24,bottom:20,trailing:24))
        }
    }
}

@MainActor func scanFile() throws -> String? {
    let p = NSOpenPanel()
    p.title = "Choose one authenticator QR image"
    p.allowedContentTypes = [.png,.jpeg,.tiff,.heic]
    guard p.runModal() == .OK, let file = p.url else { return nil }
    let data = try readLimited(file)
    guard let image = CIImage(data:data,options:[.applyOrientationProperty:true]) else {
        throw Problem("Cannot read this image. Use a setup key instead.")
    }
    return try QRCodec.detect(image)
}

@MainActor func accountForm(existing: Account?,qr: String? = nil,enrollment: EnrollmentSite? = nil) throws -> Account? {
    let form = Form(existing == nil ? "Add account" : "Edit account",
        enrollment != nil ? (qr != nil ? "Check the issuer and username. The browser fills only the host." :
                             "Enter a setup key or TOTP link. The browser fills only the host.") :
        qr != nil ? "Check the issuer and username against the website. Enter its sign-in URL to enable browser matching." :
        existing == nil ? "Use a setup key or standard TOTP link. Link settings override the defaults. Enter a URL for browser matching." :
        "Edit searchable details. To rotate the setup key, add a new entry and test it before deleting the old one.", "Save")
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
        exporting ? "Use a password manager to generate 32 random characters. Minimum 24 characters, including 10 distinct characters. Save it separately. There is no password reset." :
                    "Use the password you set on the exporting Mac.",exporting ? "Encrypt" : "Unlock")
    let password = form.field("Password",secret:true)
    let again = exporting ? form.field("Repeat",secret:true) : nil
    defer { password.stringValue = ""; again?.stringValue = "" }
    while form.ask() {
        if exporting {
            guard password.stringValue == again?.stringValue else {
                notice("Passwords did not match")
                continue
            }
            do { try Backup.checkPassword(password.stringValue) }
            catch { notice("Choose a stronger password",error.localizedDescription); continue }
        }
        return password.stringValue
    }
    return nil
}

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

@MainActor func addAccount(from qr: String?,enrollment: EnrollmentSite? = nil) throws {
    NSApp.activate(ignoringOtherApps:true)
    guard var entry = try accountForm(existing:nil,qr:qr,enrollment:enrollment) else { return }
    let picture = SiteIcon.begin(for:entry)
    let session = try Session(create:true,reason:"Save a TouchOTP account")
    guard !session.accounts.contains(where: { $0.token.key == entry.token.key }) else {
        throw Problem("This secret already exists in TouchOTP. Edit the existing record instead.")
    }
    entry.icon = entry.icon ?? picture?.wait()
    try session.save(session.accounts + [entry])
}
 
@MainActor func manage(_ action: Action,context: SiteContext = .all, query: String = "") throws {
    NSApp.activate(ignoringOtherApps:true)
    switch action {
    case .add,.qr:
        let qr: String?
        if action == .qr { guard let link = try scanFile() else { return }; qr = link }
        else { qr = nil }
        try addAccount(from:qr)
    case .scan,.browse,.vault,.trash:
        throw Problem("Use the menu bar to launch this action.")
    case .edit,.remove,.showQR:
        let session = try Session(reason:action.rawValue)
        guard !session.accounts.isEmpty else { throw Problem("Add an account first.") }
        guard case let .account(selected)? = selectAccount(session.accounts,context:context,action:action,query:query) else { return }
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
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "TouchOTP-\(Int(Date().timeIntervalSince1970)).touchotp"
        panel.title = "Create a new encrypted backup"
        guard panel.runModal() == .OK, let target = panel.url else { return }
        guard target.pathExtension.lowercased() == "touchotp" else { throw Problem("Choose a new filename ending in .touchotp.") }
        guard !FileManager.default.fileExists(atPath:target.path) else { throw Problem("Choose a new filename. Existing backups are preserved.") }
        guard let password = transferPassword(exporting:true) else { return }
        let session = try Session(reason:"Export all TouchOTP accounts")
        guard !session.accounts.isEmpty else { throw Problem("No accounts to export.") }
        let data = try Backup.seal(session.accounts,password:password)
        try data.write(to:target,options:.withoutOverwriting)
        guard try readLimited(target) == data else { throw Problem("On-disk backup verification failed. Keep previous backups.") }
        notice("Backup verified","\(session.accounts.count) accounts. Store the password separately.")
    case .restore:
        let panel = NSOpenPanel()
        panel.title = "Choose a TouchOTP backup"
        if Cloud.enabled { panel.directoryURL = Cloud.folder.history }
        guard panel.runModal() == .OK, let file = panel.url else { return }
        let data = try readLimited(file)
        // Copies from iCloud open with the password already in the vault.
        let early = Cloud.enabled ? try Session(create:true,reason:"Import TouchOTP accounts on this Mac") : nil
        let incoming: [Account]
        if let known = early?.sync?.password, let list = try? Backup.open(data,password:known) { incoming = list }
        else {
            guard let password = transferPassword(exporting:false) else { return }
            incoming = try Backup.open(data,password:password)
        }
        let session = try early ?? Session(create:true,reason:"Import TouchOTP accounts on this Mac")
        let result = try merge(incoming,into:session.accounts)
        let count = result.count - session.accounts.count
        guard count > 0 else { notice("No new accounts"); return }
        guard confirm("Import \(count) accounts?","Identical entries are skipped. Different versions are kept separately. No existing entries will be replaced.","Import") else { return }
        try session.save(result)
    }
}

// From the code page. The vault opens again only to save, after the form.
@MainActor func editAccount(_ selected: Account) throws {
    guard var updated = try accountForm(existing:selected), updated != selected else { return }
    let picture = SiteIcon.begin(for:updated)
    let session = try Session(reason:"Save changes to \(selected.site)")
    var entries = session.accounts
    guard let index = entries.firstIndex(where:{ $0.id == selected.id }), entries[index] == selected else {
        throw Problem("This account changed while you were editing. Nothing was saved. Open it again.")
    }
    updated.icon = updated.icon ?? picture?.wait()
    entries[index] = updated
    try session.save(entries)
}

// The menu and the browser shortcut share a picker. Release decrypted search
// results before showing the scanner or form. Saving always reopens the vault.
@MainActor private func browseChoice(_ context: SiteContext) throws -> PickerResult? {
    NSApp.activate(ignoringOtherApps:true)
    // Without a vault there is nothing to unlock, and the first account can be added from here.
    // The window gets the two lists. The session with the vault's key ends before it opens.
    func lists() throws -> (live: [Account],deleted: [Account]) {
        guard Session.exists else { return ([],[]) }
        let session = try Session(reason:"Find a code")
        return (session.accounts,session.trash.map(\.account))
    }
    let (live,deleted) = try lists()
    return selectAccount(live,context:context,action:.browse,deleted:deleted)
}

@MainActor func browse(_ context: SiteContext) async throws {
    guard let choice = try await onRunLoop({ try browseChoice(context) }) else { return }
    switch choice {
    case .account(let selected): try await onRunLoop { try revealSetup(selected) }
    case .edit(let selected): try await onRunLoop { try editAccount(selected) }
    case .trash: try await showTrash()
    case .add(let method,let site):
        switch method {
        case .screen: try await scanFromScreen(enrollment:site)
        case .file:
            try await onRunLoop {
                guard let link = try scanFile() else { return }
                try addAccount(from:link,enrollment:site)
            }
        case .key: try await onRunLoop { try addAccount(from:nil,enrollment:site) }
        }
    }
}
