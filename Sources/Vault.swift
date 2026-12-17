import AppKit
import SwiftUI

// The whole vault in one window. Listing needs one unlock, and the window then
// holds names only: keys are dropped before it opens. Opening an entry unlocks
// the vault again and shows its code with Edit, Show setup QR and Delete.
enum EntryChoice { case back, copied, edit, showQR, remove }

func withoutKeys(_ accounts: [Account]) -> [Account] {
    accounts.map { var copy = $0; copy.token = Token(key:Data()); return copy }
}

// What the vault window may know. The keys are dropped here, before it opens.
struct VaultList {
    let names: [Account], trashed: Int
    init(_ session: Session?) { names = withoutKeys(session?.accounts ?? []); trashed = session?.trash.count ?? 0 }
    init(_ accounts: [Account],trashed: Int) { names = withoutKeys(accounts); self.trashed = trashed }
}

@MainActor final class VaultModel: ObservableObject {
    let all: [Account], trashed: Int
    @Published var query = "" { didSet { index = 0 } }
    @Published var index = 0
    var choice: UUID?
    var trash = false
    var rows: [Account] { matches(all,query:query) }
    init(_ list: VaultList) { all = list.names; trashed = list.trashed }
    func open(_ id: UUID) { choice = id; NSApp.stopModal() }
    func openTrash() { trash = true; NSApp.stopModal() }
    func key(_ event: NSEvent) -> NSEvent? {
        let list = rows
        switch event.keyCode {
        case 53: NSApp.stopModal()
        case 125: index = min(index+1,max(0,list.count-1))
        case 126: index = max(0,index-1)
        case 36,76: if !event.isARepeat, list.indices.contains(index) { open(list[index].id) }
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
            WindowHeader(name:"Vault",detail:model.all.count == 1 ? "1 account" : "\(model.all.count) accounts")
            content
        }.frame(minWidth:640,maxWidth:.infinity,minHeight:500,maxHeight:.infinity)
    }
    private var content: some View {
        let rows = model.rows
        return VStack(alignment:.leading,spacing:14) {
            HStack(spacing:14) {
                TextField("Filter",text:$model.query)
                    .textFieldStyle(.roundedBorder).font(.system(size:15)).focused($typing)
                    .onAppear { DispatchQueue.main.async { typing = true } }
                Button { model.openTrash() } label: {
                    Label(model.trashed == 0 ? "Trash" : "Trash (\(model.trashed))",systemImage:"trash").frame(minWidth:90,minHeight:26)
                }.controlSize(.large).help("Accounts you deleted in the last 30 days")
            }
            if rows.isEmpty {
                Text(model.all.isEmpty ? "Your vault is empty.\nChoose Add account or Scan QR from the shield in the menu bar." : "No matching accounts")
                    .multilineTextAlignment(.center).foregroundColor(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing:4) {
                            ForEach(Array(rows.enumerated()),id:\.element.id) { index,item in
                                Button { model.open(item.id) } label: {
                                    HStack(spacing:12) {
                                        AccountIcon(item,size:32)
                                        VStack(alignment:.leading,spacing:3) {
                                            Text(item.site).fontWeight(.semibold).lineLimit(1)
                                            Text([item.username,item.host ?? "",item.tags].filter{ !$0.isEmpty }.joined(separator:"  ·  "))
                                                .lineLimit(1).foregroundColor(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName:"chevron.right").foregroundColor(.secondary)
                                    }.padding(12).contentShape(Rectangle())
                                        .background(RoundedRectangle(cornerRadius:8).fill(index == model.index ? accent.opacity(0.17) : Color.clear))
                                }.buttonStyle(.plain).id(index)
                            }
                        }
                    }.onChange(of:model.index) { i in proxy.scrollTo(i) }
                }
            }
            Divider()
            HStack {
                Image(systemName:"touchid")
                Text("Choose an account to see its code and options")
                Spacer()
                Text("↑ ↓  Select     Return  Open     Esc  Close")
            }.foregroundColor(.secondary).font(.callout)
        }.padding(EdgeInsets(top:10,leading:22,bottom:20,trailing:22))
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
            Text([a.username,a.host ?? "",a.tags].filter{ !$0.isEmpty }.joined(separator:"  ·  "))
                .foregroundColor(.secondary).lineLimit(2)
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
                Button("Edit…") { model.finish(.edit) }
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

@MainActor private func unlockedList() async throws -> VaultList {
    try await onRunLoop {
        NSApp.activate(ignoringOtherApps:true)
        // A new Mac: offer the accounts waiting in iCloud, or show an empty vault.
        if !Session.exists {
            if Cloud.found && confirm("Use your accounts from iCloud?","Another Mac keeps an encrypted copy of your TouchOTP accounts in iCloud. Connect to use them on this Mac too.","Connect") { try setUpCloud() }
            if !Session.exists { return VaultList(nil) }
        }
        return VaultList(try Session(reason:"Show your TouchOTP vault"))
    }
}
// Each step runs in its own modal, outside the main queue. A list from the Trash saves the unlock.
@MainActor func showVault(_ known: VaultList? = nil) async throws {
    var current: VaultList
    if let known = known { current = known } else { current = try await unlockedList() }
    let size = NSSize(width:640,height:500)
    while true {
        let list = current
        let model = try await onRunLoop { () -> VaultModel in
            let model = VaultModel(list)
            runWindow(VaultView(model:model),size,title:"Vault",lifetime:180,secret:false) { model.key($0) }
            return model
        }
        if model.trash {
            // Back again when asked for, with what was put back.
            guard let next = try await onRunLoop({ try trashWindow() }) else { return }
            current = next
            continue
        }
        guard let id = model.choice else { return }
        do {
            let updated = try await onRunLoop { () -> VaultList? in
                let session = try Session(reason:"Open \(list.names.first(where:{ $0.id == id })?.site ?? "this account")")
                var entries = session.accounts
                guard let index = entries.firstIndex(where:{ $0.id == id }) else { return VaultList(session) }
                let model = EntryModel(entries[index])
                runWindow(EntryView(model:model),size,title:"Account",lifetime:60,secret:true) { model.key($0) }
                // One save per unlock, so a new icon and an edit go in together.
                entries[index].icon = model.account.icon
                switch model.choice {
                case .edit:
                    if var changed = try accountForm(existing:entries[index]) {
                        changed.icon = changed.icon ?? SiteIcon.begin(for:changed)?.wait()
                        entries[index] = changed
                    }
                case .remove: if deleteConfirmed(entries[index],shared:session.sync != nil) { entries.remove(at:index) }
                default: break
                }
                if entries != session.accounts { try session.save(entries) }
                switch model.choice {
                case .showQR: try revealSetup(entries[index])
                case .copied,nil: return nil
                default: break
                }
                return VaultList(entries,trashed:session.trash.count + session.accounts.count - entries.count)
            }
            guard let updated = updated else { return }
            current = updated
        } catch {
            // Canceling Touch ID goes back to the list without another message.
            if !isCancellation(error) {
                let detail = error.localizedDescription
                try await onRunLoop { notice("TouchOTP",detail) }
            }
        }
    }
}
