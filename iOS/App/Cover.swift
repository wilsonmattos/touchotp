import Observation
import SwiftUI
import UIKit

// The cover and the lock screen, in a window above everything else. An ordinary
// overlay would leave sheets, alerts and the keyboard in view.
//
// It follows the scene itself instead of SwiftUI's scenePhase, because the
// cover has to be there before iOS takes the picture for the app switcher.
@MainActor final class Cover {
    static let shared = Cover()
    private var model: AppModel?
    private weak var main: UIWindow?
    private var window: UIWindow?
    private var listeners: [NSObjectProtocol] = []
    private init() {}

    func attach(to main: UIWindow,_ model: AppModel) {
        guard self.main !== main, let scene = main.windowScene else { return }
        self.main = main
        self.model = model
        let window = UIWindow(windowScene:scene)
        window.windowLevel = .alert+1
        window.backgroundColor = .systemBackground      // opaque even before the first drawing
        window.rootViewController = UIHostingController(rootView:CoverView().environment(model).environment(\.isCover,true))
        self.window = window
        if Device.isPad { (main.tintColor,window.tintColor) = (Theme.window,Theme.window) }
        let touches = TouchWatcher { [weak model] in model?.touched() }
        main.addGestureRecognizer(touches)
        window.addGestureRecognizer(TouchWatcher { [weak model] in model?.touched() })      // the page for the Recovery Key is up here
        if Device.isPad {       // somebody who reads with a pointer is there, too
            let pointer = UIHoverGestureRecognizer(target:touches,action:#selector(TouchWatcher.moved))
            pointer.delegate = touches
            main.addGestureRecognizer(pointer)
        }
        listen(scene)
        switch scene.activationState {
        case .foregroundActive: model.moved(to:.active)
        case .background: model.moved(to:.background)
        default: model.moved(to:.inactive)
        }
        follow()
    }
    private func listen(_ scene: UIWindowScene) {
        let center = NotificationCenter.default
        listeners.forEach(center.removeObserver)
        func on(_ name: Notification.Name,_ object: Any?,_ action: @escaping @MainActor () -> Void) {
            listeners.append(center.addObserver(forName:name,object:object,queue:nil) { _ in
                MainActor.assumeIsolated { action() }
            })
        }
        listeners = []
        for (name,state) in [(UIScene.didActivateNotification,AppScene.active),(UIScene.willDeactivateNotification,.inactive),
                             (UIScene.didEnterBackgroundNotification,.background)] {
            on(name,scene) { [weak self] in
                self?.model?.moved(to:state)
                self?.show()
            }
        }
        // Keys and VoiceOver never touch the app's window, but somebody is there.
        for name in [UITextField.textDidChangeNotification,UITextView.textDidChangeNotification,UIAccessibility.elementFocusedNotification] {
            on(name,nil) { [weak self] in self?.model?.touched() }
        }
    }
    // Runs again after every change of what it read.
    private func follow() {
        withObservationTracking { show() } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
    }
    private func show() {
        guard let model = model, let window = window, let main = main else { return }
        let style: UIUserInterfaceStyle = switch model.look { case .system: .unspecified; case .light: .light; case .dark: .dark }
        if main.overrideUserInterfaceStyle != style { main.overrideUserInterfaceStyle = style }
        if window.overrideUserInterfaceStyle != style { window.overrideUserInterfaceStyle = style }
        let needed = model.showsCover
        guard window.isHidden == needed else { return }
        if needed { main.endEditing(true) }         // the keyboard would stay above the cover
        else if window.isKeyWindow {                // the Recovery Key was typed up here
            window.endEditing(true)
            main.makeKey()
        }
        window.isHidden = !needed                   // a hidden window lets every touch through
        if needed && Device.isPad { window.makeKey() }      // or the keyboard still works on the page behind it
        main.accessibilityElementsHidden = needed
        if needed { window.layoutIfNeeded() }
        UIAccessibility.post(notification:.screenChanged,argument:nil)
    }
}

extension AppModel {
    var showsLock: Bool {
        switch phase { case .locked, .unlocking: return true; default: return false }
    }
    var showsCover: Bool { showsLock || covered }
}

private struct CoverView: View {
    @Environment(AppModel.self) private var model
    @State private var ready = false
    var body: some View {
        ZStack {
            Color(uiColor:.systemBackground).ignoresSafeArea()
            if model.showsLock { LockView() } else { AppMark(size:96) }
            // The app switcher must not show a password that is half typed.
            if model.covered && (model.phase == .locked(.newFace) || model.entersPin) {
                Color(uiColor:.systemBackground).ignoresSafeArea()
                AppMark(size:96)
            }
        }
        .tint(Theme.ofViews)
        .messages(when:model.showsCover && ready)
        // An alert is lost when its window is only just appearing.
        .task(id:model.showsCover) {
            ready = false
            guard model.showsCover else { return }
            try? await Task.sleep(for:.seconds(0.4))
            if !Task.isCancelled { ready = true }
        }
    }
}

// Sees that somebody touched the screen. It never takes a touch away from a button.
private final class TouchWatcher: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let seen: () -> Void
    init(_ seen: @escaping () -> Void) {
        self.seen = seen
        super.init(target:nil,action:nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }
    @objc func moved() { seen() }
    override func touchesBegan(_ touches: Set<UITouch>,with event: UIEvent) {
        seen()
        state = .failed
    }
    func gestureRecognizer(_ recognizer: UIGestureRecognizer,shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

// SwiftUI does not say which window a view is in. A plain view does.
struct WindowFinder: UIViewRepresentable {
    let found: @MainActor (UIWindow) -> Void
    func makeUIView(context: Context) -> Finder { Finder(found) }
    func updateUIView(_ view: Finder,context: Context) {}
    final class Finder: UIView {
        private let found: @MainActor (UIWindow) -> Void
        init(_ found: @escaping @MainActor (UIWindow) -> Void) {
            self.found = found
            super.init(frame:.zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { nil }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window = window { found(window) }
        }
    }
}
