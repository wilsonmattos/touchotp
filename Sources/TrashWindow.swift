import AppKit
import SwiftUI

// Deleted accounts, for 30 days. This list is TouchOTP's own and has nothing to
// do with the Trash in the Dock. The window gets names only. The unlocked vault
// stays in showTrash, so one Touch ID check covers everything done here.
enum TrashStep { case putBack(UUID), erase(Set<UUID>) }

@MainActor final class TrashModel: ObservableObject {
    @Published private(set) var items: [TrashItem]
    @Published var index = 0
    @Published private(set) var said = ""          // what the last Put Back did, until the next step
    private(set) var failure: Error?
    private(set) var vault = false                 // the person goes on to the vault
    let leadsOn: Bool           // there is a way to the vault
    private let shared: Bool
    private let save: (TrashStep) throws -> [TrashItem]
    private var asking = false, closed = false
    init(_ items: [TrashItem],shared: Bool,leadsOn: Bool,save: @escaping (TrashStep) throws -> [TrashItem]) {
        self.items = items
        self.shared = shared
        self.leadsOn = leadsOn
        self.save = save
    }
    func close() { closed = true }
    func openVault() { if leadsOn { vault = true; NSApp.stopModal() } }
    private func run(_ step: TrashStep,saying words: String = "") {
        let selected = items.indices.contains(index) ? items[index].id : nil
        do {
            items = try save(step)
            index = items.firstIndex { $0.id == selected } ?? min(index,max(0,items.count-1))
            said = words
            if !words.isEmpty, let window = NSApp.modalWindow {
                NSAccessibility.post(element:window,notification:.announcementRequested,userInfo:[.announcement:words,.priority:NSAccessibilityPriorityLevel.high.rawValue])
            }
        } catch {
            // Nothing more can be saved from this visit. The message follows when the window is gone.
            failure = error
            NSApp.stopModal()
        }
    }
    func putBack(_ item: TrashItem) {
        // The next row moves up under the pointer. A double click must not put that one back too.
        if let click = NSApp.currentEvent, click.type == .leftMouseUp, click.clickCount > 1 { return }
        // The row is gone after this, as if it was deleted. So the window says where the account is.
        if !asking { run(.putBack(item.id),saying:"\(item.account.site) is back in your list") }
    }
    func askOne(_ item: TrashItem) { ask([item],everything:false) }
    func askAll() { ask(items,everything:true) }
    // Erases exactly what the question showed.
    private func ask(_ chosen: [TrashItem],everything: Bool) {
        guard !asking, !chosen.isEmpty else { return }
        asking = true
        // The question is a window of its own, so let this click or key press finish first.
        RunLoop.main.perform(inModes:[.modalPanel]) {
            MainActor.assumeIsolated {
                defer { self.asking = false }
                let text = Self.question(chosen,everything:everything,shared:self.shared)
                guard !self.closed, confirm(text.title,text.detail,text.yes) else { return }
                self.run(.erase(Set(chosen.map(\.id))))
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
    static func question(_ chosen: [TrashItem],everything: Bool,shared: Bool) -> (title: String,detail: String,yes: String) {
        let it = chosen.count == 1 ? "it" : "them"
        var detail = "You cannot put \(it) back after this."
        if everything { detail = (chosen.count == 1 ? "1 account" : "\(chosen.count) accounts") + " will be deleted for good. " + detail }
        if shared { detail += "\n\nYour other devices follow when you open TouchOTP there. Daily copies in iCloud can still hold \(it)." }
        return everything ? ("Empty TouchOTP's Trash?",detail,"Empty Trash") : ("Delete \(chosen[0].account.site) for good?",detail,"Delete for Good")
    }
    func key(_ event: NSEvent) -> NSEvent? {
        let item = items.indices.contains(index) ? items[index] : nil
        switch event.keyCode {
        case 53: NSApp.stopModal()
        case 123: if !event.isARepeat { openVault() }
        case 125: index = min(index+1,max(0,items.count-1))
        case 126: index = max(0,index-1)
        case 36,76: if !event.isARepeat, let item = item { putBack(item) }
        case 51,117: if !event.isARepeat, let item = item { askOne(item) }
        default: return event
        }
        return nil
    }
}

@MainActor struct TrashView: View {
    @ObservedObject var model: TrashModel
    var body: some View {
        VStack(spacing:0) {
            WindowHeader(name:"Trash",detail:model.items.isEmpty ? "" : model.items.count == 1 ? "1 account" : "\(model.items.count) accounts",
                         back:model.leadsOn ? ("Vault",{ model.openVault() }) : nil)
            content
        }.frame(minWidth:640,maxWidth:.infinity,maxHeight:.infinity)
    }
    private func row(_ index: Int,_ item: TrashItem) -> some View {
        let a = item.account
        return HStack(spacing:12) {
            AccountIcon(a,size:36)
            VStack(alignment:.leading,spacing:3) {
                Text(a.site).fontWeight(.semibold).lineLimit(1)
                // A long username gives way. The days never do.
                HStack(spacing:0) {
                    if !a.username.isEmpty {
                        Text(a.username).lineLimit(1).truncationMode(.middle)
                        Text("  ·  ").fixedSize()
                    }
                    Text(item.daysLeft == 1 ? "1 day left" : "\(item.daysLeft) days left").fixedSize()
                }.foregroundColor(.secondary)
            }.frame(maxWidth:.infinity,alignment:.leading)
            Button { model.index = index; model.putBack(item) } label: { Text("Put Back").frame(minHeight:26) }
                .buttonStyle(.borderedProminent).tint(accent).accessibilityLabel("Put Back \(a.site)")
            Button { model.index = index; model.askOne(item) } label: { Text("Delete for Good…").frame(minHeight:26) }
                .padding(.leading,4).accessibilityLabel("Delete \(a.site) for Good")
        }.controlSize(.large).padding(12).frame(minHeight:64).contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius:8).fill(index == model.index ? accent.opacity(0.17) : Color.clear))
            .onTapGesture { model.index = index }
    }
    private var content: some View {
        VStack(alignment:.leading,spacing:14) {
            // One place for both, so no row moves more than it has to.
            if !model.said.isEmpty {
                Label { Text(model.said).fontWeight(.semibold).lineLimit(2) } icon: { Image(systemName:"checkmark.circle.fill").foregroundColor(accent) }
                    .font(.system(size:14)).fixedSize(horizontal:false,vertical:true)
            } else if !model.items.isEmpty {
                Text("Deleted accounts stay here for 30 days. Put Back returns one to your list.").font(.system(size:14))
            }
            if model.items.isEmpty {
                VStack(spacing:10) {
                    Image(systemName:"trash").font(.largeTitle)
                    Text("Trash is empty").font(.title3.bold())
                    Text("Accounts you delete stay here for 30 days.")
                }.foregroundColor(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing:3) {
                            ForEach(Array(model.items.enumerated()),id:\.element.id) { index,item in row(index,item).id(item.id) }
                        }
                    }.onChange(of:model.index) { i in if model.items.indices.contains(i) { proxy.scrollTo(model.items[i].id) } }
                }
            }
            Divider()
            HStack {
                if !model.items.isEmpty {
                    Button { model.askAll() } label: { Text("Empty Trash…").frame(minHeight:26) }.controlSize(.large)
                }
                Spacer()
                Text(model.items.isEmpty ? "Esc  Close" : "↑ ↓  Select     Return  Put Back     Esc  Close").foregroundColor(.secondary).font(.callout)
            }
        }.padding(EdgeInsets(top:10,leading:22,bottom:20,trailing:22))
    }
}

@MainActor func showTrash() async throws {
    // Without a vault there is no list yet. The vault window then offers the accounts in iCloud.
    if let visit = try await onRunLoop({ try trashWindow() }) { try await showVault(visit:Session.exists ? visit : nil) }
}
// Sleep, lock or the screen saver closes the Trash and drops its unlocked vault, like the vault window.
// Returns the visit for the vault window when the person chose to go there. It is this same visit, so
// it needs no second Touch ID check. From the vault the Trash takes the vault's visit and asks nothing.
@MainActor func trashWindow(leadsOn: Bool = true,visit: Visit? = nil) throws -> Visit? {
    VisitLock.enter()
    defer { VisitLock.leave() }
    NSApp.activate(ignoringOtherApps:true)
    // Without a vault there is nothing to unlock.
    var session: Session?
    do { session = try visit.map(\.session) ?? (Session.exists ? Session(reason:"open the Trash") : nil) }
    catch { if VisitLock.locked { return nil }; throw error }
    if VisitLock.locked { return nil }
    Session.moved = []          // they are on the screen now
    let model = TrashModel(session?.trash ?? [],shared:session?.sync != nil,leadsOn:leadsOn) { step in
        guard let open = session else { return [] }
        let next: Session
        switch step {
        case .putBack(let id): next = try open.putBack(id)
        case .erase(let ids): next = try open.erase(ids)
        }
        session = next
        return next.trash
    }
    runWindow(TrashView(model:model),NSSize(width:640,height:500),title:"Trash",lifetime:120,secret:true,remembers:.vault) { model.key($0) }
    model.close()
    // Closed by the screen going away: nothing is carried on and nothing is said.
    if VisitLock.locked { return nil }
    if let failure = model.failure { throw failure }
    return model.vault ? Visit(session:session) : nil
}
// Turning iCloud on can take an account out of the list here, because it was deleted from the
// shared accounts before. Nobody would look for it in the Trash, so this says it. Run from the run loop.
// inside: another window goes on after this one, so the Trash has no button to the vault.
@MainActor @discardableResult func tellMoved(inside: Bool = false) throws -> Visit? {
    let items = Session.moved, one = items.count == 1
    guard let first = items.first else { return nil }
    // A lock closes the question, which names an account. It then comes after the next visit.
    VisitLock.enter()
    defer { VisitLock.leave() }
    Session.moved = []
    let title = one ? "\(first.account.site) went to the Trash in TouchOTP" : "\(items.count) accounts went to the Trash in TouchOTP"
    let detail = "\(one ? "It" : "They") had been deleted from your accounts in iCloud. You can put \(one ? "it" : "them") back for 30 days."
    let yes = confirm(title,detail,"Open Trash",no:"Not Now")
    if VisitLock.locked { Session.moved = items; return nil }
    return yes ? try trashWindow(leadsOn:!inside) : nil
}
