import AppKit

// Run a modal window from the run loop, not from inside a main-queue job. A
// modal started inside a Task holds back every other main-queue block until it
// closes, so a second shortcut press would wait and then open a second picker.
@MainActor func onRunLoop<T>(_ body: @escaping @MainActor () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<T,Error>) in
        RunLoop.main.perform(inModes:[.default]) {
            MainActor.assumeIsolated { done.resume(with:Result { try body() }) }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}

// Activation is asynchronous, notably right after a Touch ID sheet closes. Only
// treat the app as having lost focus once it has actually had it.
@MainActor final class FocusWatch {
    private var seen = false
    private let limit = ProcessInfo.processInfo.systemUptime + 3
    var gaveUp: Bool { !seen && ProcessInfo.processInfo.systemUptime >= limit }
    func lost() -> Bool {
        if NSApp.isActive { seen = true; return false }
        if seen { return true }
        if !gaveUp { NSApp.activate(ignoringOtherApps:true) }
        return false
    }
}
