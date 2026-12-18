import SwiftUI

// What the iPad adds: room for the open account beside the list, and keys.

extension EnvironmentValues {
    // The window has room for two columns. A sidebar or a sheet cannot tell: it only knows its own width.
    @Entry var hasRoom = false
    // This is the lock screen's own window.
    @Entry var isCover = false
}

extension Metrics {
    static let column: CGFloat = 560
}

extension View {
    // On the iPad, text and buttons stay in a column in the middle instead of growing with the window.
    func column() -> some View { frame(maxWidth:Device.isPad ? Metrics.column : .infinity).frame(maxWidth:.infinity) }
    // For the keyboard of an iPad. A page behind the lock screen gets no keys.
    func key(_ shortcut: KeyboardShortcut,when wanted: Bool = true) -> some View { modifier(Key(shortcut:shortcut,wanted:wanted)) }
    // The same without a button that anybody can see. The title is for the list of keys that iPadOS shows.
    func unseenKey(_ title: String,_ shortcut: KeyboardShortcut,when wanted: Bool = true,_ action: @escaping () -> Void) -> some View {
        background {
            if Device.isPad && wanted {
                Button(title,action:action).key(shortcut).opacity(0).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
    // Escape on a page inside Settings goes back to Settings.
    func escapeGoesBack() -> some View { modifier(BackKey()) }
}

private struct BackKey: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    func body(content: Content) -> some View { content.unseenKey("Back",.cancelAction) { dismiss() } }
}

extension Button {
    // In a question that could delete something. Without it, Return on the iPad's keyboard means yes.
    func takesReturn() -> some View { keyboardShortcut(Device.isPad ? .defaultAction : nil) }
}

private struct Key: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.isCover) private var isCover
    let shortcut: KeyboardShortcut, wanted: Bool
    func body(content: Content) -> some View {
        content.keyboardShortcut(Device.isPad && wanted && isCover == model.showsCover ? shortcut : nil)
    }
}

// The list, and beside it the open account. In a narrow window iPadOS folds both into
// one column, the same as on the iPhone, so resizing never loses the open account.
struct WideView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width
    @State private var room: CGFloat = 0        // how wide the window is
    private var list: CGFloat { min(400,max(300,room*0.45)) }
    // Always both. Asked for before the window has a size, as at the first start after installing,
    // iPadOS lays the list over the account instead. Nothing it sets counts: there is no button to undo a swipe.
    private var columns: Binding<NavigationSplitViewVisibility> { Binding(get:{ room > 0 ? .all : .automatic },set:{ _ in }) }
    // Set by iPadOS too: its Back button in a narrow window shows the list again.
    private var front: Binding<NavigationSplitViewColumn> {
        Binding(get:{ model.path.isEmpty ? .sidebar : .detail },set:{ if $0 == .sidebar && width == .compact { model.path = [] } })
    }
    var body: some View {
        if model.isOpen && model.accounts.isEmpty && model.path.isEmpty {
            NavigationStack { AccountListView() }       // nothing to put beside it
        } else {
            NavigationSplitView(columnVisibility:columns,preferredCompactColumn:front) {
                AccountListView()
                    .toolbar(removing:.sidebarToggle)       // the list is the app, so it never goes away
                    .navigationSplitViewColumnWidth(list)
            } detail: {
                if let id = model.path.last { AccountDetailView(id:id).id(id) } else { none }
            }
            .navigationSplitViewStyle(.balanced)
            .environment(\.hasRoom,width == .regular)
            .onGeometryChange(for:CGFloat.self) { $0.size.width } action: { room = $0 }
            .unseenKey("Back",.cancelAction,when:width == .compact && !model.path.isEmpty && model.sheet == nil) { model.path = [] }
        }
    }
    private var none: some View {
        EmptyState("No account chosen",symbol:"hand.tap",text:model.hideCodes ? "Touch an account to see its code here." : "Touch an account to copy its code and see it here.") {}
            .column()
            .frame(maxHeight:.infinity)
            .background(Color(uiColor:.systemGroupedBackground).ignoresSafeArea())
    }
}
