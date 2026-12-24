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
        .overlay { if model.opensFile { OpeningFileView() } }       // between the unlock and the page of a file that opened the app
        .tint(Theme.ofViews)
        .messages(when:model.sheet == nil && !model.showsCover)
        .sheet(item:shown(full:false)) { sheet in
            NavigationStack { page(sheet) }
                .tint(Theme.ofViews)
                .messages(when:!model.showsCover)
        }
        // Settings and the pages that belong with it cover the whole screen, as in TouchSafe.
        .fullScreenCover(item:shown(full:true)) { sheet in
            full(sheet)
                .tint(Theme.ofViews)
                .interactiveDismissDisabled(sheet == .settings && model.settingsBackup != nil)       // Escape on an iPad must not throw away a File Password
                .messages(when:!model.showsCover && (sheet != .settings || model.settingsPage == nil && model.data.page == nil))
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
    // One of the two ways a sheet is shown. Only its own kind reaches each, so one never closes the other.
    private func shown(full: Bool) -> Binding<Sheet?> {
        Binding(get:{ model.sheet?.isFull == full ? model.sheet : nil },
                set:{ next in if let next { model.sheet = next } else if model.sheet?.isFull == full { model.sheet = nil } })
    }
    @ViewBuilder private func page(_ sheet: Sheet) -> some View {
        switch sheet {
        case .add(let link): AddView(link:link)
        case .edit(let id): EditView(id:id)
        case .setupQR(let id): SetupQRView(id:id)
        case .restore: ImportBackupView { model.sheet = nil }
        case .trash: TrashView { model.sheet = nil }
        case .settings, .connect, .pin, .newKey, .share, .card, .received: EmptyView()        // see full
        }
    }
    @ViewBuilder private func full(_ sheet: Sheet) -> some View {
        switch sheet {
        case .settings: SettingsView()
        case .connect: ConnectView { model.sheet = nil }
        case .pin: AccessPinView(offered:true) { model.closePinOffer() }
        case .newKey: RecoveryKeyView { model.sheet = nil }.onDisappear { model.newKey = nil }
        case .share(let id): ShareView(id:id)
        case .card: CardCheckView()
        case .received: ReceivedView()
        default: EmptyView()        // see page
        }
    }
    #if DEBUG
    @State private var shownDemo = false
    // For pictures of one screen. What is inside a screen is up to that screen.
    private func openDemoScreen() async {
        guard !shownDemo, let screen = Demo.screen, model.phase == .open || model.phase == .welcome else { return }
        shownDemo = true
        if let link = Demo.link { model.openLink(link); return }
        if screen == .coveredShare {
            // As on a phone with a Dynamic Island: the scene stays inactive for a while after the Face ID yes.
            model.moved(to:.inactive)
            Task { try? await Task.sleep(for:.seconds(3)); model.moved(to:.active) }
        }
        if let file = DemoSharing.incoming ?? DemoSharing.file(for:screen) { model.receive(file); await DemoSharing.after(screen,model); return }
        let first = model.results.first
        switch screen {
        case .list, .search: break
        case .detail, .remove: if let first = first { model.path = [first.id] }
        case .setupQR: if let first = first { model.path = [first.id]; await model.showSetupQR(first) }
        case .edit: if let first = first { model.path = [first.id]; model.sheet = .edit(first.id) }
        case .add, .cameraOff, .manual, .review: model.sheet = .add(link:nil)
        case .connect, .oldAccounts, .oldAccountsCame, .typeAnother: model.sheet = .connect
        case .startOver: break                          // its question comes up on the page that offers it
        case .trash: model.sheet = .trash
        case .restore where model.phase == .welcome: model.sheet = .restore
        case .settings, .settingsEnd, .devices, .dailyBackups, .password, .keyShown, .export, .exportReady, .restore, .pinOn, .erase, .newKey, .changeKey, .turnOff, .eraseRest, .restPage: model.sheet = .settings
        case .pin: break                                // the lock screen, see LockView
        case .people, .person, .addPerson, .myCode, .scanCode, .sendCard, .yourName: model.sheet = .settings
        case .shareAccount, .shareReady:
            guard let first = first else { break }
            model.path = [first.id]
            model.startShare(first)
            if screen == .shareReady {
                try? await Task.sleep(for:.seconds(1.2))
                if let person = model.people.book.list.first { await model.share(first.id,with:person) }
            }
        case .openingFile: model.reading = 1; model.settleOpening()        // a file that never arrives: the plain screen stays
        case .cardWords, .received, .shareEnded, .shareOther, .cardUpdated, .strangerShare, .shareAdded, .coveredShare, .vouchedShare, .cardSent, .replyWords: break        // see DemoSharing.file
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
        let notice = front ? model.noticeInFront : nil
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
            // A question of Settings or its pages, see Question.
            .overlay { if front, !model.showsCover, let question = model.question { Panel(question:question).id(question.id) } }
            .animation(.easeOut(duration:0.2),value:model.question)
            .alert(notice?.title ?? "",isPresented:Binding(get:{ notice != nil },set:{ _ in }),presenting:notice) { shown in
                if let step = shown.wayOut { Button(step.title) { Task { await model.solve(shown) } } }
                if shown.opensTrash { Button("Open Trash") { model.openTrash(shown) } }
                Button("OK",role:.cancel) { model.dismiss(shown) }
            } message: { Text($0.text) }
    }
}
