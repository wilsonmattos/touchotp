import AppKit
import SwiftUI

enum Action: String, CaseIterable {
    case vault = "Open vault"
    case add = "Add account"
    case scan = "Scan QR from screen"
    case qr = "Add from QR image"
    case showQR = "Show setup QR"
    case edit = "Edit account"
    case remove = "Delete account"
    case backup = "Export encrypted backup"
    case restore = "Import encrypted backup"
}

// One account in a list: the same in the vault, in the account forms and in otp's own list.
@MainActor struct AccountRow: View {
    let account: Account
    var selected = false
    var chevron = true
    init(_ account: Account,selected: Bool = false,chevron: Bool = true) {
        self.account = account
        self.selected = selected
        self.chevron = chevron
    }
    var body: some View {
        HStack(spacing:12) {
            AccountIcon(account,size:32)
            VStack(alignment:.leading,spacing:3) {
                Text(account.site).fontWeight(.semibold).lineLimit(1)
                Text([account.username,account.host ?? "",account.tags].filter{ !$0.isEmpty }.joined(separator:"  ·  "))
                    .lineLimit(1).foregroundColor(.secondary)
            }
            Spacer()
            if chevron { Image(systemName:"chevron.right").foregroundColor(.secondary) }
        }.padding(12).contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius:8).fill(selected ? accent.opacity(0.17) : Color.clear))
    }
}

// The list of otp edit, otp remove and otp show-qr: choose one account, then act on it.
@MainActor final class Selection: ObservableObject {
    let accounts: [Account]
    let action: Action
    @Published var query = "" { didSet { index = 0; refresh() } }
    @Published var index = 0
    @Published var rows: [Account] = []
    var result: Account?
    init(_ accounts: [Account],_ action: Action) {
        self.accounts = accounts
        self.action = action
        refresh()
    }
    func refresh() { rows = matches(accounts,query:query) }
    func choose(_ row: Account) { result = row; NSApp.stopModal() }
    func key(_ event: NSEvent) -> NSEvent? {
        let code = event.keyCode
        if [36,76].contains(code) && event.modifierFlags.contains(.command) { return nil }
        if code == 53 { NSApp.stopModal(); return nil }
        if event.isARepeat && [36,76].contains(code) { return nil }
        if code == 125 { index = min(index+1,max(0,rows.count-1)) }
        else if code == 126 { index = max(0,index-1) }
        else if [36,76].contains(code) { if rows.indices.contains(index) { choose(rows[index]) } }
        else { return event }
        return nil
    }
}

@MainActor struct PickerView: View {
    @ObservedObject var model: Selection
    @FocusState private var typing: Bool
    var body: some View {
        VStack(spacing:0) {
            WindowHeader(name:model.action.rawValue)
            content
        }.frame(minWidth:640,maxWidth:.infinity,maxHeight:.infinity)
    }
    private var content: some View {
        VStack(alignment:.leading,spacing:14) {
            TextField("Search sites, usernames, URLs, tags and notes",text:$model.query)
                .textFieldStyle(.roundedBorder).font(.system(size:15)).focused($typing)
                .onAppear { DispatchQueue.main.async { typing = true } }
            if model.rows.isEmpty {
                VStack(spacing:10) {
                    Image(systemName:"magnifyingglass").font(.largeTitle)
                    Text("No matching accounts")
                }.foregroundColor(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing:4) {
                            ForEach(Array(model.rows.enumerated()),id:\.element.id) { index,item in
                                Button {
                                    model.index = index
                                    model.choose(item)
                                } label: { AccountRow(item,selected:index == model.index) }.buttonStyle(.plain).id(index)
                            }
                        }
                    }.onChange(of:model.index) { i in proxy.scrollTo(i) }
                }
            }
            Divider()
            HStack {
                Text("\(model.rows.count) found")
                Spacer()
                Text("↑ ↓  Select     Return  Choose     Esc  Close")
            }.foregroundColor(.secondary).font(.callout)
        }.padding(EdgeInsets(top:10,leading:22,bottom:20,trailing:22))
    }
}

@MainActor func selectAccount(_ entries: [Account],action: Action,query: String = "") -> Account? {
    let model = Selection(entries,action)
    model.query = query
    runWindow(PickerView(model:model),NSSize(width:640,height:500),title:action.rawValue,lifetime:60,secret:true,remembers:.picker) { model.key($0) }
    return model.result
}

extension Action {
    // macOS shows "TouchOTP is trying to <reason>.", so it starts in lowercase and does not name the app.
    var touchIDReason: String {
        switch self {
        case .vault: return "open your vault"
        case .add: return "add an account"
        case .scan,.qr: return "add an account"
        case .showQR: return "show a setup QR code"
        case .edit: return "edit an account"
        case .remove: return "delete an account"
        case .backup: return "export your accounts"
        case .restore: return "import accounts"
        }
    }
}
