import AppKit
import SwiftUI

// The whole vault in one window, opened from the menu, the Dock or the shortcut. One Touch ID
// check starts a visit: the unlocked vault stays in memory, in showVault, until the last window
// of the visit closes. The list window itself gets names only. Only the account page gets the
// one account with its key. Show setup QR still asks for a fresh check of its own.
enum EntryChoice { case back, copied, edit, showQR, remove }

func withoutKeys(_ accounts: [Account]) -> [Account] {
    accounts.map { var copy = $0; copy.token = Token(key:Data()); return copy }
}

// One visit of the vault and the Trash. nil when this Mac has no vault yet.
// born: a visit handed from one window to the next ends if the screen went away in between.
@MainActor struct Visit { var session: Session?; let born = VisitLock.epoch }

// What the list window may know. The keys are dropped here, before it opens.
struct VaultList {
    let names: [Account], deleted: [Account]     // the second from TouchOTP's Trash, also without keys
    init(_ session: Session?) { names = withoutKeys(session?.accounts ?? []); deleted = session?.trash.map(\.account) ?? [] }
}

enum VaultResult { case open(UUID), trash, add(EnrollmentMethod,EnrollmentSite) }
enum EnrollmentMethod { case screen, file, key }

// What the list keeps between two looks in one visit.
struct VaultFilter { var query = "", scoped = false }

@MainActor final class VaultModel: ObservableObject {
    let all: [Account], deleted: [Account]
    // The front browser tab when the shortcut was pressed. nil when opened another way.
    let context: SiteContext?
    let site: EnrollmentSite
    @Published var query: String { didSet { index = 0 } }
    @Published var scoped: Bool { didSet { index = 0 } }
    @Published var index = 0
    @Published var adding = false
    var result: VaultResult?
    init(_ list: VaultList,context: SiteContext?,filter: VaultFilter) {
        all = list.names
        deleted = list.deleted
        self.context = context
        site = EnrollmentSite(host:context?.host,accounts:list.names,path:context?.path ?? "")
        query = filter.query
        scoped = filter.scoped && context?.host != nil
    }
    var canClear: Bool { !query.isEmpty || (scoped && context?.host != nil) }
    func clear() { query = ""; scoped = false }
    var filter: VaultFilter { VaultFilter(query:query,scoped:scoped) }
    private func found(_ list: [Account]) -> [Account] {
        matches(list,query:query,host:scoped ? context?.host : nil,path:scoped ? context?.path ?? "" : "")
    }
    var rows: [Account] { found(all) }
    // Only a number. A deleted account is never in this list, and has no code here.
    var inTrash: Int { rows.isEmpty ? found(deleted).count : 0 }
    private func finish(_ chosen: VaultResult) { result = chosen; NSApp.stopModal() }
    func open(_ id: UUID) { finish(.open(id)) }
    func openTrash() { finish(.trash) }
    func start(_ method: EnrollmentMethod) { if adding { finish(.add(method,site)) } }
    func key(_ event: NSEvent) -> NSEvent? {
        let list = rows, command = event.modifierFlags.contains(.command)
        if event.keyCode == 53 {
            if adding { adding = false } else { NSApp.stopModal() }
            return nil
        }
        if adding {
            switch event.charactersIgnoringModifiers {
            case "1": if #available(macOS 14.0, *) { start(.screen) }
            case "2": start(.file)
            case "3": start(.key)
            default: return event
            }
            return nil
        }
        if command && event.charactersIgnoringModifiers?.lowercased() == "n" { adding = true; return nil }
        // Delete on an empty filter takes the site tag off, like the cross on it.
        if [51,117].contains(event.keyCode) && !command && query.isEmpty && scoped && context?.host != nil { scoped = false; return nil }
        switch event.keyCode {
        case 125: index = min(index+1,max(0,list.count-1))
        case 126: index = max(0,index-1)
        case 36,76:
            guard !event.isARepeat, !command else { return nil }
            if list.indices.contains(index) { open(list[index].id) } else { adding = true }
        default: return event
        }
        return nil
    }
}

@MainActor struct VaultView: View {
    @ObservedObject var model: VaultModel
    @FocusState private var typing: Bool
    var body: some View {
        VStack(spacing:0) {
            if model.adding { WindowHeader(name:model.site.title) }
            else { WindowHeader(name:"Vault",detail:model.all.count == 1 ? "1 account" : "\(model.all.count) accounts") }
            Group {
                if model.adding {
                    AddCodeOptions(site:model.site,start:{ model.start($0) },back:{ model.adding = false })
                } else { content }
            }.padding(EdgeInsets(top:10,leading:22,bottom:20,trailing:22))
        }.frame(minWidth:640,maxWidth:.infinity,minHeight:500,maxHeight:.infinity)
    }
    // When the site could not be read there is no tag, so the reason is shown whole here: it says
    // what to change. No site at all (menu, Dock) shows nothing.
    @ViewBuilder private var unreadable: some View {
        if let context = model.context, context.host == nil, context.message != SiteContext.all.message {
            HStack(alignment:.firstTextBaseline) {
                Image(systemName:"exclamationmark.circle")
                Text(context.message).fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
            }.foregroundColor(.secondary)
        }
    }
    // The site the list is limited to, as a tag at the front of the filter. Its cross, or Delete on an
    // empty filter, lists every account.
    // A very long host keeps its two ends, so the tag never pushes the filter out of the field.
    private func shortened(_ host: String) -> String {
        if host.count <= 34 { return host }
        let front = String(host.prefix(18)), back = String(host.suffix(15))
        return "\(front)…\(back)"
    }
    private func siteTag(_ host: String) -> some View {
        HStack(spacing:5) {
            Image(systemName:"globe")
            Text(shortened(host)).lineLimit(1).help(host)
            Button { model.scoped = false; typing = true } label: {
                Image(systemName:"xmark").font(.system(size:10,weight:.bold)).frame(width:16,height:16).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Search all accounts (Delete)").accessibilityLabel("Search all accounts")
        }
        .font(.system(size:13)).foregroundColor(.primary)
        .padding(EdgeInsets(top:3,leading:8,bottom:3,trailing:5))
        .background(Capsule().fill(Color.secondary.opacity(0.2)))
        .fixedSize()
    }
    private var queryField: some View {
        TextField("Filter",text:$model.query)
            .textFieldStyle(.plain).frame(maxWidth:.infinity,alignment:.leading).font(.system(size:15)).focused($typing)
            .onAppear { DispatchQueue.main.async { typing = true } }
    }
    // Takes off the site tag and the typed text together, only when there is something to take off.
    @ViewBuilder private var clearButton: some View {
        if model.canClear {
            Button { model.clear(); typing = true } label: {
                Text("Clear").padding(EdgeInsets(top:2,leading:8,bottom:2,trailing:2)).contentShape(Rectangle())
            }.buttonStyle(.plain).font(.system(size:13)).foregroundColor(.secondary)
                .help("Remove the site tag and the filter text")
        }
    }
    @ViewBuilder private var scopeTag: some View {
        if model.scoped, let host = model.context?.host { siteTag(host) }
    }
    private var filterShape: RoundedRectangle { RoundedRectangle(cornerRadius:7,style:.continuous) }
    private var filterField: some View {
        let row = HStack(spacing:8) {
            scopeTag
            queryField
            clearButton
        }
        let padded = row.padding(EdgeInsets(top:5,leading:8,bottom:5,trailing:10)).frame(minHeight:30)
        let filled = padded.background(filterShape.fill(Color(nsColor:.textBackgroundColor)))
        let outlined = filled.overlay(filterShape.stroke(Color(nsColor:.separatorColor),lineWidth:1))
        return outlined.contentShape(Rectangle()).onTapGesture { typing = true }
    }
    private var content: some View {
        let rows = model.rows
        return VStack(alignment:.leading,spacing:14) {
            unreadable
            HStack(spacing:14) {
                filterField
                Button { model.adding = true } label: {
                    Label("Add code",systemImage:"plus").frame(minWidth:90,minHeight:26)
                }.controlSize(.large).help("Add a code (⌘N)")
            }
            if rows.isEmpty { empty } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing:4) {
                            ForEach(Array(rows.enumerated()),id:\.element.id) { index,item in
                                Button { model.open(item.id) } label: { AccountRow(item,selected:index == model.index) }
                                    .buttonStyle(.plain).id(index)
                            }
                        }
                    }.onChange(of:model.index) { i in proxy.scrollTo(i) }
                }
            }
            Divider()
            HStack {
                Button { model.openTrash() } label: {
                    Label(model.deleted.isEmpty ? "Trash" : "Trash (\(model.deleted.count))",systemImage:"trash").padding(EdgeInsets(top:4,leading:2,bottom:4,trailing:10)).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Accounts you deleted in the last 30 days")
                Spacer()
                Text(rows.isEmpty ? "Return  Add     Esc  Close" : "↑ ↓  Select     Return  Open     Esc  Close")
            }.foregroundColor(.secondary).font(.callout)
        }
    }
    private var empty: some View {
        VStack(spacing:10) {
            Image(systemName:model.scoped ? "globe" : "magnifyingglass").font(.largeTitle)
            if model.all.isEmpty && !model.scoped {
                Text("Your vault is empty.")
            } else {
                Text(model.scoped && !model.site.hasAccounts ? "No codes saved for this site" : "No matching accounts")
            }
            if model.inTrash > 0 {
                Text("Found \(model.inTrash) deleted \(model.inTrash == 1 ? "account" : "accounts") in TouchOTP's Trash.").foregroundColor(.primary)
                Button { model.openTrash() } label: { Label("Open Trash",systemImage:"trash").frame(minWidth:120,minHeight:26) }
                    .controlSize(.large).foregroundColor(.primary)
            } else if model.query.isEmpty {
                Button { model.adding = true } label: { Label("Add code",systemImage:"plus.circle.fill").frame(minWidth:120,minHeight:26) }
                    .buttonStyle(.borderedProminent).tint(accent).controlSize(.large)
            }
        }.foregroundColor(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity)
    }
}

// Three ways to add a code. With the shortcut on a website, its host goes into the form.
@MainActor private struct AddCodeOptions: View {
    let site: EnrollmentSite
    let start: (EnrollmentMethod) -> Void
    let back: () -> Void
    private func choice(_ method: EnrollmentMethod,_ title: String,_ icon: String,_ number: String) -> some View {
        Button { start(method) } label: {
            HStack {
                Label(title,systemImage:icon)
                Spacer()
                Text(number).foregroundColor(.secondary).monospacedDigit()
            }.padding(12).frame(maxWidth:.infinity).contentShape(Rectangle())
        }.buttonStyle(.bordered).controlSize(.large)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            if let host = site.host {
                Label(host,systemImage:"globe").lineLimit(2).truncationMode(.middle).foregroundColor(.secondary)
            } else {
                Text("Enter the site hostname in the next step.").foregroundColor(.secondary)
            }
            Spacer()
            if #available(macOS 14.0, *) {
                choice(.screen,"Scan QR from screen","viewfinder","1")
            }
            choice(.file,"Choose QR image","photo","2")
            choice(.key,"Enter setup key or link","key","3")
            Spacer()
            Divider()
            HStack {
                Button("←  Back",action:back).controlSize(.large)
                Spacer()
                Text("1 2 3  Choose     Esc  Back").foregroundColor(.secondary).font(.callout)
            }
        }
    }
}

@MainActor final class EntryModel: ObservableObject {
    @Published var account: Account
    // Like the icon in a Get Info window: click it, then paste.
    @Published var picked = false
    @Published var loading = false
    var board = NSPasteboard.general
    @Published var issue = ""
    var choice: EntryChoice?
    init(_ account: Account) { self.account = account }
    func finish(_ result: EntryChoice) { choice = result; NSApp.stopModal() }
    func copy() {
        do { try Paste.put(account.token.current().code); finish(.copied) }
        catch { issue = error.localizedDescription }
    }
    func pasteIcon() {
        if let icon = IconImage.pasted(board) { account.icon = icon; issue = "" }
        else { issue = "Copy a picture, an image file or an app first." }
    }
    func websiteIcon() {
        guard let host = account.host, !loading else { return }
        loading = true
        issue = ""
        Task { @MainActor in
            let icon = await SiteIcon.fetch(host)
            loading = false
            if let icon = icon { account.icon = icon } else { issue = "No icon found at \(host)." }
        }
    }
    func key(_ event: NSEvent) -> NSEvent? {
        if picked {
            if event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers?.lowercased() == "v" { pasteIcon(); return nil }
            if [51,117].contains(event.keyCode) { account.icon = nil; return nil }
            if event.keyCode == 53 { picked = false; issue = ""; return nil }
        }
        if event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers?.lowercased() == "e" { finish(.edit); return nil }
        switch event.keyCode {
        case 53,51,123: finish(.back)
        case 36,76: if !event.isARepeat { copy() }
        default: return event
        }
        return nil
    }
}

@MainActor struct EntryView: View {
    @ObservedObject var model: EntryModel
    var body: some View {
        VStack(spacing:0) {
            WindowHeader(name:"Account",back:("Vault",{ model.finish(.back) }))
            content
        }.frame(minWidth:640,maxWidth:.infinity,minHeight:500,maxHeight:.infinity)
    }
    // Username, host and tags, whichever there are.
    private func detailLine(_ a: Account) -> String {
        var parts: [String] = [a.username]
        parts.append(a.host ?? "")
        parts.append(a.tags)
        return parts.filter { !$0.isEmpty }.joined(separator:"  ·  ")
    }
    private var content: some View {
        let a = model.account
        return VStack(spacing:14) {
            Spacer(minLength:0)
            Button { model.picked.toggle(); model.issue = "" } label: {
                AccountIcon(a,size:60).padding(5)
                    .overlay(RoundedRectangle(cornerRadius:17,style:.continuous).stroke(Color.accentColor,lineWidth:model.picked ? 3 : 0))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).help("Change icon").accessibilityLabel("Change icon")
            if model.picked {
                HStack(spacing:10) {
                    Button("Paste") { model.pasteIcon() }
                    if a.host != nil { Button(model.loading ? "Getting icon…" : "Get from website") { model.websiteIcon() }.disabled(model.loading) }
                    if a.icon != nil { Button("Use letter") { model.account.icon = nil } }
                    Button("Done") { model.picked = false; model.issue = "" }
                }.controlSize(.large)
            }
            Text(a.site).font(.title2.bold()).lineLimit(1)
            Text(detailLine(a)).foregroundColor(.secondary).lineLimit(2)
            TimelineView(.periodic(from:.now,by:0.2)) { clock in
                let display = a.token.current(clock.date.timeIntervalSince1970)
                VStack(spacing:10) {
                    Text(display.code).font(.system(size:54,weight:.medium,design:.monospaced))
                    ProgressView(value:Double(display.left),total:Double(a.token.period)).tint(accent).frame(width:240)
                    Text("Refreshes in \(display.left)s").monospacedDigit().foregroundColor(.secondary)
                }
            }
            if !model.issue.isEmpty { Label(model.issue,systemImage:"exclamationmark.triangle.fill").foregroundColor(.primary) }
            Button { model.copy() } label: { Text("Copy code").frame(width:200) }
                .buttonStyle(.borderedProminent).tint(accent).controlSize(.large)
            Spacer(minLength:0)
            Divider()
            HStack {
                Button("Edit…") { model.finish(.edit) }.help("Edit this account (⌘E)")
                Button("Show setup QR…") { model.finish(.showQR) }
                Spacer()
                Button("Delete…") { model.finish(.remove) }
            }.controlSize(.large)
        }.padding(EdgeInsets(top:10,leading:22,bottom:20,trailing:22))
    }
}

// Asked before every deletion. The trash is TouchOTP's own, so the text says whose.
@MainActor func deleteConfirmed(_ account: Account,shared: Bool) -> Bool {
    let place = shared ? "on all your connected devices" : "on this Mac"
    return confirm("Delete \(account.site)?",(account.username.isEmpty ? "" : account.username+"\n") +
        "It goes to the Trash in TouchOTP \(place). You can put it back for 30 days.\n\n" +
        "First make sure you can still sign in to \(account.site) without these codes.","Delete")
}

@MainActor private func unlockedVisit() throws -> Visit {
    NSApp.activate(ignoringOtherApps:true)
    // A new Mac: offer the accounts waiting in iCloud, or show an empty vault.
    if !Session.exists {
        if Cloud.found && confirm("Use your accounts from iCloud?","Another Mac keeps an encrypted copy of your TouchOTP accounts in iCloud. Connect to use them on this Mac too.","Connect") { try setUpCloud() }
        if !Session.exists { return Visit(session:nil) }
    }
    return Visit(session:try Session(reason:"Show your TouchOTP vault"))
}

// The account page and what follows from it, inside the visit. nil ends the visit.
@MainActor private func entryStep(_ id: UUID,in session: Session) throws -> Session? {
    var entries = session.accounts
    guard let index = entries.firstIndex(where:{ $0.id == id }) else { return session }
    let model = EntryModel(entries[index])
    runWindow(EntryView(model:model),NSSize(width:640,height:500),title:"Account",lifetime:60,secret:true) { model.key($0) }
    // A new icon is kept however the page closed.
    entries[index].icon = model.account.icon
    // Copying, another app in front, the time limit, the gear or the screen going away end the visit.
    guard !VisitLock.locked, let choice = model.choice, choice != .copied else {
        // With the screen gone it ends quietly: a failed save has no one to tell.
        if entries != session.accounts { if VisitLock.locked { try? session.save(entries) } else { try session.save(entries) } }
        return nil
    }
    switch choice {
    case .edit:
        if var changed = try accountForm(existing:entries[index]) {
            changed.icon = changed.icon ?? SiteIcon.begin(for:changed)?.wait()
            entries[index] = changed
        }
    case .remove: if deleteConfirmed(entries[index],shared:session.sync != nil) { entries.remove(at:index) }
    default: break
    }
    // Saved before the QR, which checks the account against the file.
    var current = entries != session.accounts ? try session.saving(entries) : session
    if choice == .showQR {
        do { if let fresh = try revealSetup(entries[index]) { current = fresh } }
        catch { if !isCancellation(error) { notice("TouchOTP",error.localizedDescription) } }
    }
    return current
}

// Each window runs in its own modal, outside the main queue. A visit from the Trash saves the unlock.
// context: the front browser tab when the shortcut was pressed.
// The screen going away (sleep, lock, screen saver) closes every window of the visit and drops its
// unlocked vault: see VisitLock. The next visit asks for Touch ID again.
@MainActor func showVault(context: SiteContext? = nil,visit known: Visit? = nil) async throws {
    VisitLock.enter()
    defer { VisitLock.leave() }
    var visit: Visit
    if let known = known {
        guard known.born == VisitLock.epoch else { return }
        visit = known
    } else {
        // A Touch ID check that the screen going away cancels is no error to show.
        do { visit = try await onRunLoop { try unlockedVisit() } } catch { if VisitLock.locked { return }; throw error }
    }
    if VisitLock.locked { return }
    var filter = VaultFilter(scoped:context?.host != nil)
    while true {
        let list = VaultList(visit.session), kept = filter
        let model = try await onRunLoop { () -> VaultModel in
            let model = VaultModel(list,context:context,filter:kept)
            runWindow(VaultView(model:model),NSSize(width:640,height:500),title:"Vault",lifetime:180,secret:true) { model.key($0) }
            return model
        }
        if VisitLock.locked { return }
        filter = model.filter
        switch model.result {
        case nil: return
        case .trash:
            // Back again when asked for, with what was put back.
            let current = visit
            guard let next = try await onRunLoop({ try trashWindow(visit:current) }), !VisitLock.locked else { return }
            visit = next
        case .add(let method,let site)?:
            // Adding opens the vault on its own. The keys of this visit go first.
            visit.session = nil
            do {
                switch method {
                case .screen: try await scanFromScreen(enrollment:site)
                case .file:
                    try await onRunLoop {
                        guard let link = try scanFile() else { return }
                        try addAccount(from:link,enrollment:site)
                    }
                case .key: try await onRunLoop { try addAccount(from:nil,enrollment:site) }
                }
            } catch { if !VisitLock.locked { throw error } }
            return
        case .open(let id)?:
            guard let session = visit.session else { continue }
            // A save that fails leaves an older vault in memory than on disk. Nothing more can be saved
            // from this visit, so it ends with the message.
            guard let next = try await onRunLoop({ try entryStep(id,in:session) }), !VisitLock.locked else { return }
            visit.session = next
        }
    }
}
