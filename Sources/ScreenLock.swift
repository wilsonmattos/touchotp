import AppKit

// The moments when whatever is on the screen has to go: the Mac goes to sleep, the screen locks,
// or the screen saver starts. The setup QR panel and a vault visit both listen through here, so
// there is one list of those moments.
enum ScreenLock {
    // Posted by the system for this app.
    static let workspace: [Notification.Name] = [
        NSWorkspace.willSleepNotification,NSWorkspace.screensDidSleepNotification,NSWorkspace.sessionDidResignActiveNotification]
    // Posted by the login window for every app on the Mac.
    static let distributed: [Notification.Name] = [
        Notification.Name("com.apple.screenIsLocked"),Notification.Name("com.apple.screensaver.didstart")]
    // Asked for at once, because a distributed notification waits while the app is in the background.
    static func observe(_ target: AnyObject,_ selector: Selector) {
        for name in workspace { NSWorkspace.shared.notificationCenter.addObserver(target,selector:selector,name:name,object:nil) }
        for name in distributed { DistributedNotificationCenter.default().addObserver(target,selector:selector,name:name,object:nil,suspensionBehavior:.deliverImmediately) }
    }
    static func stopObserving(_ target: AnyObject) {
        for name in workspace { NSWorkspace.shared.notificationCenter.removeObserver(target,name:name,object:nil) }
        for name in distributed { DistributedNotificationCenter.default().removeObserver(target,name:name,object:nil) }
    }
}

// The moments the screen goes away, for what is not part of a vault visit, or must end at once.
@MainActor final class ScreenWatch: NSObject {
    private let gone: @MainActor () -> Void
    init(_ gone: @escaping @MainActor () -> Void) {
        self.gone = gone
        super.init()
        ScreenLock.observe(self,#selector(went(_:)))
    }
    func stop() { ScreenLock.stopObserving(self) }
    @objc func went(_ note: Notification) { MainActor.assumeIsolated { gone() } }
}

// A vault visit lasts from the Touch ID check until its last window closes. When the screen goes
// away during one, every window of the visit closes and the visit's unlocked vault is dropped.
// locked stays true until the whole visit has unwound, so nothing in it opens a window or asks
// again on the way out. Outside a visit, the picker, Settings and the forms of otp are left alone.
@MainActor enum VisitLock {
    private(set) static var depth = 0
    private(set) static var locked = false
    // Counts every such moment. A Visit handed from one window to the next carries the number
    // it had, so a moment in between ends it too.
    private(set) static var epoch = 0
    private static let watch = Watch()

    static func enter() { _ = watch; depth += 1 }
    static func leave() {
        depth = max(0,depth-1)
        if depth == 0 { locked = false }
    }

    fileprivate static func screenGone() {
        epoch += 1
        guard depth > 0 else { return }
        locked = true
        // The innermost window. A question over a window is stopped the same way, and the window
        // under it follows at its next tick of runWindow.
        if NSApp.modalWindow != nil { NSApp.stopModal() }
    }

    @MainActor private final class Watch: NSObject {
        override init() {
            super.init()
            ScreenLock.observe(self,#selector(gone(_:)))
        }
        @objc func gone(_ note: Notification) { MainActor.assumeIsolated { VisitLock.screenGone() } }
    }
}
