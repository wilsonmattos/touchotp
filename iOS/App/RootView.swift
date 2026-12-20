import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        ZStack {        // one place that stays, so a sheet survives the first unlock
            switch model.phase {
            case .starting: Color(uiColor:.systemBackground).ignoresSafeArea()
            case .welcome: NavigationStack { WelcomeView() }
            case .locked, .unlocking, .open:
                if Device.isPad { WideView() } else {
                    NavigationStack(path:$model.path) {
                        AccountListView().navigationDestination(for:UUID.self) { AccountDetailView(id:$0) }
                    }
                    // iOS places the search field once. Added to a list that was empty before,
                    // it would float over the codes, so the first account gets a new stack.
                    .id(model.isOpen && model.accounts.isEmpty && model.path.isEmpty)
                }
            }
        }
        .tint(Theme.ofViews)
        .messages(when:model.sheet == nil && !model.showsCover)
        .sheet(item:$model.sheet) { sheet in
            NavigationStack { page(sheet) }
                .tint(Theme.ofViews)
                .messages(when:!model.showsCover)
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for:.seconds(5))
                model.tick()
            }
        }
        #if DEBUG
        .task(id:model.phase) { await openDemoScreen() }
        #endif
    }
    @ViewBuilder private func page(_ sheet: Sheet) -> some View {
        switch sheet {
        case .add(let link): AddView(link:link)
        case .edit(let id): EditView(id:id)
        case .setupQR(let id): SetupQRView(id:id)
        case .connect: ConnectView()
        case .settings: SettingsView()
        case .restore: ImportBackupView()
        case .trash: TrashView(isSheet:true)
        case .pin: AccessPinView(offered:true)
        case .newKey: NewKeyView(model.newKey ?? "").onDisappear { model.newKey = nil }
        }
    }
    #if DEBUG
    @State private var shownDemo = false
    // For pictures of one screen. What is inside a screen is up to that screen.
    private func openDemoScreen() async {
        guard !shownDemo, let screen = Demo.screen, model.phase == .open || model.phase == .welcome else { return }
        shownDemo = true
        if let link = Demo.link { model.openLink(link); return }
        let first = model.results.first
        switch screen {
        case .list, .search: break
        case .detail, .remove: if let first = first { model.path = [first.id] }
        case .setupQR: if let first = first { model.path = [first.id]; await model.showSetupQR(first) }
        case .edit: if let first = first { model.path = [first.id]; model.sheet = .edit(first.id) }
        case .add, .cameraOff, .manual, .review: model.sheet = .add(link:nil)
        case .connect: model.sheet = .connect
        case .startOver: break                          // its question comes up on the page that offers it
        case .trash: model.sheet = .trash
        case .restore where model.phase == .welcome: model.sheet = .restore
        case .settings, .password, .export, .restore, .pinOn, .erase, .newKey, .changeKey, .turnOff, .eraseRest, .restPage: model.sheet = .settings
        case .pin: break                                // the lock screen, see LockView
        case .pinSetup: model.pin.offering = true; model.sheet = .pin
        }
    }
    #endif
}

extension View {
    // The banner and the one alert. Only the view in front shows them: an alert
    // below a sheet would never appear.
    func messages(when front: Bool) -> some View { modifier(Messages(front:front)) }
}

private struct Messages: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var still
    let front: Bool
    func body(content: Content) -> some View {
        let notice = front ? model.notice : nil
        content
            .overlay(alignment:.top) {
                if front, let banner = model.banner {
                    Text(banner.text)
                        .font(.body.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .padding(.horizontal,20)
                        .padding(.vertical,12)
                        .background(Theme.fill,in:RoundedRectangle(cornerRadius:22,style:.continuous))
                        .shadow(color:.black.opacity(0.2),radius:8,y:3)
                        .padding(.horizontal,Metrics.gap)
                        .column()
                        .allowsHitTesting(false)
                        .transition(still ? .opacity : .move(edge:.top).combined(with:.opacity))
                        .id(banner.id)
                        .accessibilityHidden(true)      // read aloud below instead
                }
            }
            .animation(.easeOut(duration:0.2),value:model.banner)
            .onChange(of:model.banner) { _,banner in
                if front, let banner = banner { AccessibilityNotification.Announcement(banner.text).post() }
            }
            // Only its buttons clear it. When a sheet closes or the app locks, SwiftUI also
            // says "not presented", and the next view in front must still show it.
            .alert(notice?.title ?? "",isPresented:Binding(get:{ notice != nil },set:{ _ in }),presenting:notice) { shown in
                if let step = shown.wayOut { Button(step.title) { Task { await model.solve(shown) } } }
                if shown.opensTrash { Button("Open Trash") { model.openTrash(shown) } }
                Button("OK",role:.cancel) { model.dismiss(shown) }
            } message: { Text($0.text) }
    }
}
