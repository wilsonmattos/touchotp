import AppKit
import SwiftUI

enum Action: String, CaseIterable {
    case browse = "Find a code"
    case vault = "Open vault"
    case trash = "Trash"
    case add = "Add account"
    case scan = "Scan QR from screen"
    case qr = "Add from QR image"
    case showQR = "Show setup QR"
    case edit = "Edit account"
    case remove = "Delete account"
    case backup = "Export encrypted backup"
    case restore = "Import encrypted backup"
}

enum EnrollmentMethod { case screen, file, key }
enum PickerResult {
    case account(Account)
    case edit(Account)
    case add(EnrollmentMethod,EnrollmentSite)
    case trash
}

@MainActor final class Selection: ObservableObject {
    let accounts: [Account], deleted: [Account]     // the second from TouchOTP's Trash, without keys
    let context: SiteContext
    let action: Action
    @Published var query = "" { didSet { index = 0; refresh() } }
    @Published var scoped: Bool { didSet { index = 0; refresh() } }
    @Published var index = 0
    @Published var rows: [Account] = []
    @Published var preview: Account?
    @Published var issue = ""
    let site: EnrollmentSite
    @Published var adding = false
    var result: PickerResult?
    var deadline = ProcessInfo.processInfo.systemUptime + 60
    init(_ accounts: [Account],_ context: SiteContext,_ action: Action,deleted: [Account] = []) {
        self.deleted = deleted
        self.site = EnrollmentSite(host:context.host,accounts:accounts,path:context.path)
        self.accounts = accounts
        self.context = context
        self.action = action
        self.scoped = context.host != nil
        refresh()
    }
    private func found(_ list: [Account]) -> [Account] { matches(list,query:query,host:scoped ? context.host : nil,path:scoped ? context.path : "") }
    func refresh() { rows = found(accounts) }
    // Only a number. A deleted account is never in this list, and has no code here.
    var inTrash: Int { rows.isEmpty ? found(deleted).count : 0 }
    func openTrash() { result = .trash; NSApp.stopModal() }
    func choose(_ row: Account) {
        if action == .browse { preview = row }
        else { result = .account(row); NSApp.stopModal() }
    }
    func edit(_ account: Account) { result = .edit(account); NSApp.stopModal() }
    func start(_ method: EnrollmentMethod) {
        guard action == .browse, adding, ProcessInfo.processInfo.systemUptime < deadline else { return }
        result = .add(method,site)
        NSApp.stopModal()
    }
    func key(_ event: NSEvent) -> NSEvent? {
        let code = event.keyCode
        if [36,76].contains(code) && event.modifierFlags.contains(.command) { return nil }
        if code == 53 {
            if adding { adding = false } else { NSApp.stopModal() }
            return nil
        }
        if event.isARepeat && [36,76].contains(code) { return nil }
        if ProcessInfo.processInfo.systemUptime >= deadline { NSApp.stopModal(); return nil }
        if adding {
            switch event.charactersIgnoringModifiers {
            case "1": if #available(macOS 14.0, *) { start(.screen) }
            case "2": start(.file)
            case "3": start(.key)
            default: return event
            }
            return nil
        }
        if action == .browse && preview == nil && event.modifierFlags.contains(.command)
            && event.charactersIgnoringModifiers?.lowercased() == "n" {
            adding = true
            return nil
        }
        if let account = preview {
            if event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers?.lowercased() == "e" {
                edit(account)
                return nil
            }
            if [36,76].contains(code) {
                let value = account.token.current()
                do { try Paste.put(value.code); NSApp.stopModal() }
                catch { issue = error.localizedDescription }
            } else if [51,123].contains(code) { preview = nil; issue = "" }
            else { return event }
        } else if code == 125 { index = min(index+1,max(0,rows.count-1)) }
        else if code == 126 { index = max(0,index-1) }
        else if [36,76].contains(code) {
            if rows.indices.contains(index) { choose(rows[index]) }
            else if action == .browse { adding = true }
        } else { return event }
        return nil
    }
}

@MainActor struct PickerView: View {
    @ObservedObject var model: Selection
    @FocusState private var typing: Bool
    var body: some View {
        VStack(spacing:0) {
            WindowHeader(name:model.adding ? model.site.title : model.action.rawValue)
            content
        }.frame(minWidth:530,maxWidth:.infinity,minHeight:410,maxHeight:.infinity)
    }
    private var content: some View {
        VStack(alignment:.leading,spacing:14) {
            if model.adding {
                AddCodeOptions(model:model)
            } else if let a = model.preview {
                VStack(spacing:12) {
                    AccountIcon(a,size:48)
                    Text(a.site).font(.title2.bold()).lineLimit(1)
                    Text([a.username,a.host ?? "",a.tags].filter{ !$0.isEmpty }.joined(separator:"  ·  "))
                        .foregroundColor(.secondary).lineLimit(2)
                    TimelineView(.periodic(from:.now,by:0.2)) { clock in
                        let display = a.token.current(clock.date.timeIntervalSince1970)
                        VStack(spacing:10) {
                            Text(display.code).font(.system(size:54,weight:.medium,design:.monospaced))
                            ProgressView(value:Double(display.left),total:Double(a.token.period))
                                .tint(accent).frame(width:240)
                            Text("Refreshes in \(display.left)s").monospacedDigit().foregroundColor(.secondary)
                        }
                    }
                    if !model.issue.isEmpty { Label(model.issue,systemImage:"exclamationmark.triangle.fill").foregroundColor(.primary) }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
                Divider()
                HStack {
                    Button("←  Accounts") { model.preview = nil; model.issue = "" }
                    Button("Edit…") { model.edit(a) }.help("Edit this account (⌘E)")
                    Button("Show setup QR…") {
                        model.result = .account(a)
                        NSApp.stopModal()
                    }
                    Spacer()
                    Text("Return to copy").fontWeight(.medium)
                }.controlSize(.large)
            } else {
                HStack {
                    Image(systemName:model.scoped ? "globe" : "key")
                    Text(model.scoped ? model.context.message : (model.context.host == nil ? model.context.message : "All accounts"))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if model.context.host != nil {
                        Button(model.scoped ? "Search all" : "Only this site") {
                            model.scoped.toggle(); typing = true
                        }
                    }
                }.foregroundColor(.secondary)
                TextField("Search sites, usernames, URLs, tags and notes",text:$model.query)
                    .textFieldStyle(.roundedBorder).font(.system(size:15)).focused($typing)
                    .onAppear { DispatchQueue.main.async { typing = true } }
                if model.rows.isEmpty {
                    VStack(spacing:10) {
                        Image(systemName:"magnifyingglass").font(.largeTitle)
                        Text(model.scoped && !model.site.hasAccounts ? "No codes saved for this site" : "No matching accounts")
                        if model.inTrash > 0 {
                            Text("Found \(model.inTrash) deleted \(model.inTrash == 1 ? "account" : "accounts") in TouchOTP's Trash.").foregroundColor(.primary)
                            Button { model.openTrash() } label: { Label("Open Trash",systemImage:"trash").frame(minWidth:120,minHeight:26) }
                                .controlSize(.large).foregroundColor(.primary)
                        }
                    }.foregroundColor(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing:3) {
                                ForEach(Array(model.rows.enumerated()),id:\.element.id) { index,item in
                                    Button {
                                        model.index = index
                                        model.choose(item)
                                    } label: {
                                        HStack(spacing:12) {
                                            AccountIcon(item,size:32)
                                            VStack(alignment:.leading,spacing:3) {
                                                Text(item.site).fontWeight(.semibold).lineLimit(1)
                                                Text([item.username,item.host ?? "",item.tags,item.customLoginURL ?? ""].filter{ !$0.isEmpty }.joined(separator:"  ·  "))
                                                    .lineLimit(1).foregroundColor(.secondary)
                                            }
                                            Spacer()
                                            Image(systemName:"chevron.right").foregroundColor(.secondary)
                                        }.padding(10).contentShape(Rectangle())
                                            .background(RoundedRectangle(cornerRadius:8).fill(index == model.index ? accent.opacity(0.17) : Color.clear))
                                    }.buttonStyle(.plain).id(index)
                                }
                            }
                        }.onChange(of:model.index) { i in proxy.scrollTo(i) }
                    }
                }
                if model.action == .browse {
                    Button { model.adding = true } label: {
                        HStack {
                            Label(model.site.title,systemImage:"plus.circle.fill")
                            Spacer()
                            Text("⌘N").font(.callout)
                        }.padding(.vertical,4).padding(.horizontal,6).frame(maxWidth:.infinity)
                    }.buttonStyle(.borderedProminent).tint(accent)
                }
                Divider()
                HStack {
                    Text("\(model.rows.count) found")
                    Spacer()
                    if model.action == .browse && model.rows.isEmpty {
                        Text("Return  Add     Esc  Close")
                    } else {
                        Text("↑ ↓  Select     Return  \(model.action == .browse ? "View" : "Choose")     Esc  Close")
                    }
                }.foregroundColor(.secondary).font(.callout)
            }
        }.padding(EdgeInsets(top:10,leading:22,bottom:20,trailing:22))
    }
}

@MainActor func selectAccount(_ entries: [Account],context: SiteContext,action: Action,query: String = "",deleted: [Account] = []) -> PickerResult? {
    let model = Selection(entries,context,action,deleted:deleted)
    model.query = query
    runWindow(PickerView(model:model),NSSize(width:530,height:410),title:action.rawValue,lifetime:60,secret:true) { model.key($0) }
    return model.result
}

@MainActor private struct AddCodeOptions: View {
    @ObservedObject var model: Selection
    private func choice(_ method: EnrollmentMethod,_ title: String,_ icon: String,_ number: String) -> some View {
        Button { model.start(method) } label: {
            HStack {
                Label(title,systemImage:icon)
                Spacer()
                Text(number).foregroundColor(.secondary).monospacedDigit()
            }.padding(10).frame(maxWidth:.infinity).contentShape(Rectangle())
        }.buttonStyle(.bordered)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            if let host = model.site.host {
                Label(host,systemImage:"globe").lineLimit(2).truncationMode(.middle)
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
            Button("←  Back") { model.adding = false }.buttonStyle(.plain)
        }
    }
}
