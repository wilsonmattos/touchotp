import Foundation

// What this phone knows about iCloud at one moment.
struct CloudKnown: Equatable, Sendable {
    var reachable = true            // signed in, and TouchOTP's iCloud folder exists
    var files = 0                   // TouchOTP files of other devices, here or not
    var waiting = 0                 // how many of them are not on this phone yet
    var neverCame = false           // and iCloud has had all the time that it gets to bring them, see Arrivals
    var password = false            // iCloud Keychain has a Recovery Key that may connect, see Cloud.choose
    var unsure = false              // it has one that no file proves, and this iCloud had another key before
    var aside = false               // a Start Over set something aside here
    var opens = false               // and it opens at least one of the files
    var sameFace = true             // the enrolled faces are still the ones that may use it
    var gathered = false            // iCloud has finished its first list
    var looked: TimeInterval = 0    // seconds this phone has been looking
    // A list can be finished and empty because a new iPhone has not caught up.
    static let patience: TimeInterval = 10
    // After a Start Over on another device its new file can still be on its way.
    static let longPatience: TimeInterval = 60
    var answered: Bool { gathered && looked >= (aside || unsure ? Self.longPatience : Self.patience) }
}

// The one place that decides what may be said. A late file or a late password
// must never look like a new person: a second Recovery Key would split
// somebody's devices without a sign. The first line that fits wins.
func cloudFinding(_ known: CloudKnown) -> CloudFinding {
    if !known.reachable { return .off }
    if known.files == 0 {
        // Never before iCloud's whole list: it may name a file, or show that this key was replaced.
        guard known.answered else { return .looking }
        if known.unsure { return .unproven }
        if known.password { return known.sameFace ? .ready(0) : .asksPassword(0) }      // the same password the other devices use
        return .nothing
    }
    if known.waiting > 0, !known.neverCame { return .downloading(known.waiting) }
    guard known.password, known.opens else { return known.waiting > 0 ? .missing(known.files) : .needsPassword(known.files) }
    return known.sameFace ? .ready(known.files) : .asksPassword(known.files)
}

// The name a device's file goes by, also while iOS keeps only a hidden
// placeholder (.TouchOTP-1A2B3C4D.touchotp.icloud). nil for everything else,
// such as a daily copy or an exported backup that somebody put there.
func deviceFileName(_ name: String) -> String? {
    var plain = name[...]
    if plain.hasPrefix("."), plain.hasSuffix(".icloud") { plain = plain.dropFirst().dropLast(7) }
    guard plain.hasPrefix("TouchOTP-"), plain.hasSuffix(SyncFolder.suffix) else { return nil }
    let device = plain.dropFirst(9).dropLast(SyncFolder.suffix.count)
    return device.count == 8 && device.allSatisfy(\.isHexDigit) ? String(plain) : nil
}

// A password that TouchOTP made, typed from another screen: small letters, spaces
// and missing hyphens are no mistakes. nil when it is not one of those.
func madePassword(_ typed: String) -> String? {
    let plain = Array(typed.uppercased().filter { !$0.isWhitespace && $0 != "-" })
    guard plain.count == 30, plain.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
    return stride(from:0,to:30,by:5).map { String(plain[$0..<$0+5]) }.joined(separator:"-")
}

// What somebody typed or pasted, against a password this phone already has.
func samePassword(_ typed: String,_ password: String) -> Bool {
    typed.trimmed == password.trimmed || madePassword(typed) == password
}

extension CloudFinding {
    var title: String {
        switch self {
        case .off: return "iCloud Drive is off"
        case .looking: return "Looking in iCloud…"
        case .downloading: return "Getting your accounts…"
        case .ready(0): return "Your accounts are not here yet"       // only the password is
        case .ready: return "Your accounts are in iCloud"
        case .needsPassword, .missing, .unproven: return "One more step"
        case .asksPassword: return LockProblem.newFace.words(Device.unlockName(.none))?.title ?? ""      // the page knows whether it is Touch ID
        case .nothing: return "Nothing in iCloud yet"
        }
    }
    var text: String {
        switch self {
        case .off: return "Turn it on in Settings → your name → iCloud → iCloud Drive, then come back."
        case .looking: return "This can take a minute on a new \(Device.name)."
        case .downloading(1): return "1 file is on its way."
        case .downloading(let n): return "\(n) files are on their way."
        case .ready(0): return "The Recovery Key is here already. Connect now, and your accounts appear as soon as iCloud brings them."
        case .ready: return "They are encrypted. Connect to use them on this \(Device.name)."
        // The Mac's own Copy stays on the Mac, so it is no way to bring it here.
        case .needsPassword: return "TouchOTP needs your newest Recovery Key, and it has not arrived from iCloud Keychain. Wait a moment, or paste it or type it here. \(Device.showsPassword)"
        case .missing: return "iCloud named files and has not brought them, so TouchOTP cannot tell which Recovery Key is the newest. Check that this \(Device.name) is online, or type your newest Recovery Key. A device that is connected shows it in Settings, under Recovery Key."
        case .unproven: return "TouchOTP in iCloud was started over, or its Recovery Key was changed, and no file in iCloud shows which Recovery Key is the newest. Wait a moment, or type your newest one. A device that is connected shows it in Settings, under Recovery Key. If nobody has it anymore, you can begin a new iCloud copy."
        case .asksPassword: return LockProblem.newFace.words(Device.unlockName(.none))?.text ?? ""
        case .nothing: return "Do you already use TouchOTP on \(Device.others)?"
        }
    }
    // Nothing to tap: only time helps.
    var waits: Bool {
        switch self { case .looking, .downloading: return true; default: return false }
    }
}

enum CloudWords {
    static let off = "iCloud Drive is off. Turn it on in Settings → your name → iCloud → iCloud Drive."
    static let late = "The Recovery Key has not arrived from iCloud Keychain yet."
    static let wrong = "That Recovery Key does not open your TouchOTP files. Nothing was changed."
    static let downloading = "iCloud is still downloading your TouchOTP files. Try again in a minute."
    static var slow: String { "iCloud has not answered yet. Check that this \(Device.name) is online, then try again." }
    static let nothing = "There is nothing in iCloud to connect to yet."
    static let taken = "Another device already uses TouchOTP. Connect to it instead."
    static let ask = "First say whether another device already uses TouchOTP."
    static var full: String { "Your iCloud storage is full. Your newest changes are only on this \(Device.name)." }
    // The Keychain holds another device's password, and none of its files is readable yet.
    static let split = "Another device uses a different Recovery Key. Reconnect to share accounts with it."
}
