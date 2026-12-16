import AppKit
import SwiftUI

// The whole vault in one window. Listing needs one unlock, and the window then
// holds names only: keys are dropped before it opens. Opening an entry unlocks
// the vault again and shows its code with Edit, Show setup QR and Remove.
enum EntryChoice { case back, copied, edit, showQR, remove }

func withoutKeys(_ accounts: [Account]) -> [Account] {
    accounts.map { var copy = $0; copy.token = Token(key:Data()); return copy }
}

// Shared by both windows. Closes on Esc or on timeout. The list holds no secrets,
// so it stays open when another app takes focus. A window with a code does not.
@MainActor private func runPanel<V: View>(_ view: V,_ size: NSSize,lifetime: Double,secret: Bool,key: @escaping (NSEvent) -> NSEvent?) {
    let panel = NSPanel(contentRect:NSRect(origin:.zero,size:size),
                        styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
    panel.titleVisibility = .hidden
    panel.titlebarAppearsTransparent = true
    panel.level = secret ? .floating : .normal
    panel.hidesOnDeactivate = false
    panel.sharingType = .none
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.moveToActiveSpace,.fullScreenAuxiliary]
    panel.contentView = NSHostingView(rootView:view)
    panel.center()
    NSApp.activate(ignoringOtherApps:true)
    panel.makeKeyAndOrderFront(nil)
    let observer = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { event in
        MainActor.assumeIsolated { event.window === panel ? key(event) : event }
    }
    let deadline = ProcessInfo.processInfo.systemUptime + lifetime
    let focus = FocusWatch()
    let timer = Timer(timeInterval:0.3,repeats:true) { _ in
        MainActor.assumeIsolated {
            if (focus.lost() && secret) || ProcessInfo.processInfo.systemUptime >= deadline { NSApp.stopModal() }
        }
    }
    RunLoop.main.add(timer,forMode:.modalPanel)
    _ = NSApp.runModal(for:panel)
    timer.invalidate()
    if let observer = observer { NSEvent.removeMonitor(observer) }
    panel.orderOut(nil)
    panel.contentView = nil
}

private let accent = Color(red:0.12,green:0.57,blue:0.51)

@MainActor final class VaultModel: ObservableObject {
    let all: [Account]
    @Published var query = "" { didSet { index = 0 } }
    @Published var index = 0
    var choice: UUID?
    var rows: [Account] { matches(all,query:query) }
    init(_ names: [Account]) { all = names }
    func open(_ id: UUID) { choice = id; NSApp.stopModal() }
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
        let rows = model.rows
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Image(systemName:"lock.shield").foregroundColor(accent).font(.title2)
                Text("Vault").font(.system(size:18,weight:.semibold))
                Text(model.all.count == 1 ? "1 account" : "\(model.all.count) accounts").foregroundColor(.secondary)
                Spacer()
                Button("Close") { NSApp.stopModal() }.controlSize(.large)
            }
            TextField("Filter",text:$model.query)
                .textFieldStyle(.roundedBorder).font(.system(size:15)).focused($typing)
                .onAppear { DispatchQueue.main.async { typing = true } }
            if rows.isEmpty {
                Text(model.all.isEmpty ? "Your vault is empty" : "No matching accounts")
                    .foregroundColor(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing:4) {
                            ForEach(Array(rows.enumerated()),id:\.element.id) { index,item in
                                Button { model.open(item.id) } label: {
                                    HStack {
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
        }.padding(22).frame(width:640,height:520)
    }
}

@MainActor final class EntryModel: ObservableObject {
    let account: Account
    @Published var issue = ""
    var choice: EntryChoice?
    init(_ account: Account) { self.account = account }
    func finish(_ result: EntryChoice) { choice = result; NSApp.stopModal() }
    func copy() {
        do { try Paste.put(account.token.current().code); finish(.copied) }
        catch { issue = error.localizedDescription }
    }
    func key(_ event: NSEvent) -> NSEvent? {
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
        let a = model.account
        VStack(spacing:14) {
            HStack {
                Button("←  Vault") { model.finish(.back) }.controlSize(.large)
                Spacer()
            }
            Spacer(minLength:0)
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
                Button("Remove…") { model.finish(.remove) }
            }.controlSize(.large)
        }.padding(22).frame(width:640,height:520)
    }
}

@MainActor private func removeConfirmed(_ account: Account) -> Bool {
    confirm("Remove \(account.site)?","\(account.username)\nThis only deletes the local entry. Verify another sign-in method before continuing.","Remove")
}

// Each step runs in its own modal, outside the main queue.
@MainActor func showVault() async throws {
    var names = try await onRunLoop { () -> [Account] in
        NSApp.activate(ignoringOtherApps:true)
        return withoutKeys(try Session(reason:"Show your TouchOTP vault").accounts)
    }
    let size = NSSize(width:640,height:520)
    while true {
        let list = names
        let choice = try await onRunLoop { () -> UUID? in
            let model = VaultModel(list)
            runPanel(VaultView(model:model),size,lifetime:180,secret:false) { model.key($0) }
            return model.choice
        }
        guard let id = choice else { return }
        do {
            let updated = try await onRunLoop { () -> [Account]? in
                let session = try Session(reason:"Open \(list.first(where:{ $0.id == id })?.site ?? "this account")")
                var entries = session.accounts
                guard let index = entries.firstIndex(where:{ $0.id == id }) else { return withoutKeys(entries) }
                let model = EntryModel(entries[index])
                runPanel(EntryView(model:model),size,lifetime:60,secret:true) { model.key($0) }
                switch model.choice {
                case .back: return withoutKeys(entries)
                case .edit:
                    guard let changed = try accountForm(existing:entries[index]) else { return withoutKeys(entries) }
                    entries[index] = changed
                    try session.save(entries)
                case .remove:
                    guard removeConfirmed(entries[index]) else { return withoutKeys(entries) }
                    entries.remove(at:index)
                    try session.save(entries)
                case .showQR: try revealSetup(entries[index])
                case .copied,nil: return nil
                }
                return withoutKeys(entries)
            }
            guard let updated = updated else { return }
            names = updated
        } catch {
            // Canceling Touch ID goes back to the list without another message.
            if !isCancellation(error) {
                let detail = error.localizedDescription
                try await onRunLoop { notice("TouchOTP",detail) }
            }
        }
    }
}
