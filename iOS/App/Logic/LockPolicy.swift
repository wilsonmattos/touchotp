import Foundation

enum AppScene: Equatable, Sendable { case active, inactive, background }

// When to hide, when to lock and when to ask. No clocks and no screens here,
// so every rule can be tested.
struct LockPolicy: Equatable, Sendable {
    enum Step: Equatable, Sendable { case nothing, lock, unlock }
    static let idle: TimeInterval = 180
    private(set) var covered = true
    private var away = true         // a launch counts as coming back
    private var last: Date?         // the newest touch
    init() {}
    // Inactive only covers: the Face ID sheet itself makes the app inactive.
    // Only a real return from the background may ask for unlock by itself.
    mutating func moved(to scene: AppScene,isOpen: Bool,now: Date) -> Step {
        covered = scene != .active
        switch scene {
        case .inactive: return .nothing
        case .background:
            away = true
            return .lock
        case .active:
            let back = away
            away = false
            if isOpen { return check(now,isOpen:true) }
            return back ? .unlock : .nothing
        }
    }
    mutating func touched(_ now: Date) { last = now }
    // A clock that was set back by as much also locks. Guessing would keep codes open.
    func check(_ now: Date,isOpen: Bool) -> Step {
        guard isOpen, let last = last, abs(now.timeIntervalSince(last)) >= Self.idle else { return .nothing }
        return .lock
    }
}
