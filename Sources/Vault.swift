import AppKit
import SwiftUI

// The whole vault in one window, opened from the menu, the Dock or the shortcut. One Touch ID
// check starts a visit: the unlocked vault stays in memory, in showVault, until the last window
// of the visit closes. The list window itself gets names only. Only the account page gets the
// one account with its key. Show setup QR still asks for a fresh check of its own.
enum EntryChoice { case back, copied, edit, showQR, share, remove }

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

// What the list keeps between two looks in one visit. The pills are the finished words.
struct VaultFilter { var query = "", pills: [String] = [], scoped = false }

// Accounts that match ANY of the groups. A group is what a pill holds, or the text still being typed, and
// matches() treats it as it always has: every word of the group must match. Site ranking first (matches()
// with a site drops accounts that do not belong to it), then the accounts that match more groups, then the
// order matches() gives one group: its score, then its label. With one group or none this is exactly matches().
func matchesAny(_ accounts: [Account],words: [String],host: String? = nil,path: String = "") -> [Account] {
    if words.count < 2 { return matches(accounts,query:words.first ?? "",host:host,path:path) }
    var byID: [UUID:Account] = [:], count: [UUID:Int] = [:], best: [UUID:Int] = [:], rank: [UUID:Int] = [:]
    for word in words {
        var seen: [Int:Int] = [:]        // how far down each site rank this word's list is: that order is the score
        for a in matches(accounts,query:word,host:host,path:path) {
            let r = host.map { a.matchRank(host:$0,path:path) } ?? 0
            let place = seen[r,default:0]
            seen[r] = place + 1
            byID[a.id] = a; rank[a.id] = r; count[a.id,default:0] += 1
            best[a.id] = min(best[a.id] ?? Int.max,place)
        }
    }
    return byID.values.sorted {
        let x = $0.id, y = $1.id
        if rank[x] != rank[y] { return rank[x]! > rank[y]! }
        if count[x] != count[y] { return count[x]! > count[y]! }
        if best[x] != best[y] { return best[x]! < best[y]! }
        return $0.label.localizedStandardCompare($1.label) == .orderedAscending
    }
}

@MainActor final class VaultModel: ObservableObject {
    let all: [Account], deleted: [Account]
    // The front browser tab when the shortcut was pressed. nil when opened another way.
    let context: SiteContext?
    let site: EnrollmentSite
    // A comma, or Return, turns the text into a pill. The text left over is the group being typed.
    @Published var query: String { didSet { index = 0; if query.contains(",") { DispatchQueue.main.async { [weak self] in self?.takePills() } } } }
    @Published var pills: [String] { didSet { index = 0 } }
    @Published var scoped: Bool { didSet { index = 0 } }
    @Published var index = 0
    @Published var adding = false
    @Published var overflowing = false      // more in the filter row than fits
    var result: VaultResult?
    init(_ list: VaultList,context: SiteContext?,filter: VaultFilter) {
        all = list.names
        deleted = list.deleted
        self.context = context
        site = EnrollmentSite(host:context?.host,accounts:list.names,path:context?.path ?? "")
        query = filter.query
        pills = filter.pills
        scoped = filter.scoped && context?.host != nil
    }
    private func addPill(_ text: String) {
        let group = text.split(whereSeparator:{ $0.isWhitespace }).joined(separator:" ")
        if !group.isEmpty && !pills.contains(where:{ $0.folded == group.folded }) { pills.append(group) }
    }
    // Every comma ends a group, also in pasted text. What follows the last comma stays text. Empty groups are dropped.
    private func takePills() {
        guard query.contains(",") else { return }
        var groups = query.split(separator:",",omittingEmptySubsequences:false).map(String.init)
        let open = groups.removeLast()
        for group in groups { addPill(group) }
        query = open
    }
    // Return with text in the box: the text becomes a pill. false when there is no text.
    func endText() -> Bool {
        guard !query.trimmingCharacters(in:.whitespaces).isEmpty else { return false }
        addPill(query); query = ""
        return true
    }
    // The text still being typed counts as one more group, when it holds a word.
    var typed: [String] { query.trimmingCharacters(in:.whitespaces).isEmpty ? [] : [query] }
    func removePill(_ i: Int) { if pills.indices.contains(i) { pills.remove(at:i) } }
    var canClear: Bool { !query.isEmpty || !pills.isEmpty || (scoped && context?.host != nil) }
    func clear() { query = ""; pills = []; scoped = false }
    var filter: VaultFilter { VaultFilter(query:query,pills:pills,scoped:scoped) }
    private func found(_ list: [Account]) -> [Account] {
        matchesAny(list,words:pills + typed,host:scoped ? context?.host : nil,path:scoped ? context?.path ?? "" : "")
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
        // Delete on an empty text box takes the last pill off, then the site tag, like their crosses.
        if [51,117].contains(event.keyCode) && !command && query.isEmpty {
            if !pills.isEmpty { pills.removeLast(); return nil }
            if scoped && context?.host != nil { scoped = false; return nil }
        }
        switch event.keyCode {
        case 125: index = min(index+1,max(0,list.count-1))
        case 126: index = max(0,index-1)
        case 36,76:
            guard !event.isARepeat, !command else { return nil }
            if endText() { return nil }
            if list.indices.contains(index) { open(list[index].id) } else { adding = true }
        default: return event
        }
        return nil
    }
}

private struct RowWidth: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat,nextValue: () -> CGFloat) { value = max(value,nextValue()) }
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
        }.frame(minWidth:640,maxWidth:.infinity,maxHeight:.infinity)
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
    // A finished search, after the site tag: one word or several, and an account must match all of its words.
    // Several pills list the accounts that match any of them. A long pill keeps both ends, so it never takes the whole field.
    private func pill(_ word: String,_ i: Int) -> some View {
        HStack(spacing:5) {
            Text(word).lineLimit(1).truncationMode(.middle).frame(maxWidth:130,alignment:.leading).help(word)
            Button { model.removePill(i); typing = true } label: {
                Image(systemName:"xmark").font(.system(size:10,weight:.bold)).frame(width:16,height:16).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Take this off the filter").accessibilityLabel("Remove \(word)")
        }
        .font(.system(size:13)).foregroundColor(.primary)
        .padding(EdgeInsets(top:3,leading:9,bottom:3,trailing:5))
        .background(Capsule().fill(Color.secondary.opacity(0.2)))
        .fixedSize()
    }
    private var orLabel: some View {
        Text("or").font(.system(size:12)).foregroundColor(.secondary).fixedSize()
    }
    private var queryField: some View {
        TextField("Filter",text:$model.query)
            .textFieldStyle(.plain).frame(minWidth:90,maxWidth:.infinity,alignment:.leading).font(.system(size:15)).focused($typing)
            .onAppear { DispatchQueue.main.async { typing = true } }
    }
    // The site tag stays in front. After it the pills and the text box share one row of fixed height. With
    // more than fit, that row scrolls to the text box and fades out at its left edge, so the field never
    // grows and never reaches the Clear link.
    private var tokens: some View {
        HStack(spacing:6) {
            scopeTag
            GeometryReader { box in
                ScrollViewReader { proxy in
                    ScrollView(.horizontal,showsIndicators:false) {
                        HStack(spacing:6) {
                            ForEach(Array(model.pills.enumerated()),id:\.offset) { i,word in
                                if i > 0 { orLabel }
                                pill(word,i)
                            }
                            // The or shows only between two things that are ORed: not before the first pill, not after the site tag.
                            if !model.pills.isEmpty && !model.typed.isEmpty { orLabel }
                            queryField.id("end")
                        }.frame(minWidth:box.size.width,minHeight:22,alignment:.leading)
                            .background(GeometryReader { Color.clear.preference(key:RowWidth.self,value:$0.size.width) })
                    }
                    .onPreferenceChange(RowWidth.self) { [model,room = box.size.width] width in DispatchQueue.main.async { model.overflowing = width > room + 1 } }
                    .mask(HStack(spacing:0) {
                        LinearGradient(colors:[.clear,.black],startPoint:.leading,endPoint:.trailing).frame(width:model.overflowing ? 16 : 0)
                        Rectangle()
                    })
                    .onChange(of:model.pills.count) { _ in proxy.scrollTo("end",anchor:.trailing) }
                    .onChange(of:model.typed.isEmpty) { _ in proxy.scrollTo("end",anchor:.trailing) }
                    .onAppear { DispatchQueue.main.async { proxy.scrollTo("end",anchor:.trailing) } }
                }
            }
        }.frame(height:22)
    }
    // Takes off the site tag, the pills and the typed text together, only when there is something to take off.
    @ViewBuilder private var clearButton: some View {
        if model.canClear {
            Button { model.clear(); typing = true } label: {
                Text("Clear").padding(EdgeInsets(top:2,leading:8,bottom:2,trailing:2)).contentShape(Rectangle())
            }.buttonStyle(.plain).font(.system(size:13)).foregroundColor(.secondary)
                .help("Remove the site tag, the pills and the filter text")
        }
    }
    @ViewBuilder private var scopeTag: some View {
        if model.scoped, let host = model.context?.host { siteTag(host) }
    }
    private var filterShape: RoundedRectangle { RoundedRectangle(cornerRadius:7,style:.continuous) }
    private var filterField: some View {
        let row = HStack(spacing:8) {
            tokens
            clearButton
        }
        // The field is as tall as it always was: 32 points with the site tag, 30 without.
        let edge: CGFloat = model.scoped && model.context?.host != nil ? 5 : 4
        let padded = row.padding(EdgeInsets(top:edge,leading:8,bottom:edge,trailing:10)).frame(minHeight:30)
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
                                    .buttonStyle(.plain)
                            }
                        }
                    }.onChange(of:model.index) { i in if rows.indices.contains(i) { proxy.scrollTo(rows[i].id) } }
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
            } else if model.query.isEmpty && model.pills.isEmpty {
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
        do { try Paste.put(account.token.current().code,.nearbyDevices); finish(.copied) }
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
        // The website can take long. The page and its account do not wait for it.
        Task { @MainActor [weak self] in
            let icon = await SiteIcon.fetch(host)
            guard let self = self else { return }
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
    // SF Symbols 5 (macOS 14) has the two-people-and-a-line symbol; macOS 13 gets the plain pair of people.
    private static let shareSymbol = NSImage(systemSymbolName:"person.line.dotted.person",accessibilityDescription:nil) != nil ? "person.line.dotted.person" : "person.2"
    @ObservedObject var model: EntryModel
    var body: some View {
        ShortScreen(height:500) {
            VStack(spacing:0) {
                WindowHeader(name:"Account",back:("Vault",{ model.finish(.back) }))
                content
            }.frame(minWidth:640,maxWidth:.infinity,maxHeight:.infinity)
        }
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
                // Only for TouchOTP as downloaded: a build from source has no sharing keys (ShareKeys.swift).
                if ShareDevice.live != nil { Button { model.finish(.share) } label: { Label("Share via TouchOTP…",systemImage:Self.shareSymbol) }.help("Share this account with someone in People") }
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
    return Visit(session:try Session(reason:"open your vault"))
}

// The account page and what follows from it, inside the visit. nil ends the visit.
@MainActor private func entryStep(_ id: UUID,in session: Session) throws -> Session? {
    var entries = session.accounts
    guard let index = entries.firstIndex(where:{ $0.id == id }) else { return session }
    let model = EntryModel(entries[index])
    runWindow(EntryView(model:model),NSSize(width:640,height:500),title:"Account",lifetime:60,secret:true,remembers:.vault) { model.key($0) }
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
    // Share, over the vault, on this visit's unlock. The page says when it was sent.
    if choice == .share { current = shareAccount(entries[index],in:current).session }
    return current
}

// The three ways to add a code, from the vault, the menu or otp.
@MainActor private func addStep(_ method: EnrollmentMethod,_ site: EnrollmentSite?,in session: Session?) async throws -> Added? {
    switch method {
    case .screen: return try await scanFromScreen(enrollment:site,session:session)
    case .file:
        return try await onRunLoop {
            guard let link = try scanFile() else { return nil }
            return try addAccount(from:link,enrollment:site,session:session)
        }
    case .key: return try await onRunLoop { try addAccount(from:nil,enrollment:site,session:session) }
    }
}

// Each window runs in its own modal, outside the main queue. A visit from the Trash saves the unlock.
// context: the front browser tab when the shortcut was pressed.
// adding: starts with a new account, whose page opens once it is saved.
// The screen going away (sleep, lock, screen saver) closes every window of the visit and drops its
// unlocked vault: see VisitLock. The next visit asks for Touch ID again.
@MainActor func showVault(context: SiteContext? = nil,visit known: Visit? = nil,adding: EnrollmentMethod? = nil) async throws {
    VisitLock.enter()
    defer { VisitLock.leave() }
    var visit: Visit
    var opening: UUID?      // the account whose page comes next, instead of the list
    if let known = known {
        guard known.born == VisitLock.epoch else { return }
        visit = known
    } else if let method = adding {
        do {
            guard let added = try await addStep(method,nil,in:nil) else { return }
            visit = Visit(session:added.session)
            opening = added.id
        } catch { if VisitLock.locked { return }; throw error }
    } else {
        // A Touch ID check that the screen going away cancels is no error to show.
        do { visit = try await onRunLoop { try unlockedVisit() } } catch {
            if VisitLock.locked { return }
            // Touch ID said no or cannot be used: the Access PIN, if this Mac has one.
            guard touchIDSaidNo(error) else { throw error }
            switch try await onRunLoop({ try openWithPin() }) {
            case .opened(let session): visit = Visit(session:session)
            case .canceled: return
            case .notOffered: throw error
            }
        }
    }
    if VisitLock.locked { return }
    // The app ended while it was writing a file: said at the next opening.
    if SafeCopy.cut {
        try await onRunLoop { notice(SafeCopy.cutTitle,SafeCopy.cutText); if !VisitLock.locked { SafeCopy.cutSaid() } }
        if VisitLock.locked { return }
    }
    // The gear ends the visit and opens Settings, which takes this visit's unlock and asks for nothing.
    defer { SettingsWindow.handOver(visit) }
    var filter = VaultFilter(scoped:context?.host != nil)
    while true {
        if let id = opening {
            opening = nil
            guard let session = visit.session else { continue }
            // A save that fails leaves an older vault in memory than on disk. Nothing more can be saved
            // from this visit, so it ends with the message.
            guard let next = try await onRunLoop({ try entryStep(id,in:session) }), !VisitLock.locked else { return }
            visit.session = next
            continue
        }
        let list = VaultList(visit.session), kept = filter
        let model = try await onRunLoop { () -> VaultModel in
            let model = VaultModel(list,context:context,filter:kept)
            runWindow(VaultView(model:model),NSSize(width:640,height:500),title:"Vault",lifetime:180,secret:true,remembers:.vault) { model.key($0) }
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
            // The visit's own unlock saves it, so Save asks for nothing. Canceling ends the visit.
            do {
                guard let added = try await addStep(method,site,in:visit.session) else { return }
                visit.session = added.session
                opening = added.id
            } catch { if VisitLock.locked { return }; throw error }
            if VisitLock.locked { return }
        case .open(let id)?: opening = id
        }
    }
}
