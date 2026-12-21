import AppKit
import LocalAuthentication

// The Access PIN on the Mac: asked for when Touch ID did not open the vault, and set, changed or turned off in
// Settings. The rules are in AccessPin.swift, shared with the iPhone. Nothing typed here is kept or copied.

// Touch ID was canceled, did not recognize the finger, is locked out, turned off or has no fingers. Only then
// is the Access PIN offered. Touch ID stays the first way in.
func touchIDSaidNo(_ error: Error) -> Bool {
    if isCancellation(error) || error is TouchIDUnavailable { return true }
    let e = error as NSError
    if e.domain == LAError.errorDomain, let code = LAError.Code(rawValue:e.code),
       [.authenticationFailed,.biometryLockout,.biometryNotEnrolled,.biometryNotAvailable,.userFallback].contains(code) { return true }
    // The key's own answer for a finger it did not know.
    if e.domain == "CryptoTokenKit" && e.code == -5 { return true }
    return (e.userInfo[NSUnderlyingErrorKey] as? Error).map(touchIDSaidNo) ?? false
}

enum PinOpening { case opened(Session), canceled, notOffered }

// Right after Touch ID said no. Asks for the Access PIN until it opens, the person cancels, or the tries run out.
@MainActor func openWithPin() throws -> PinOpening {
    guard let pins = PinGuard.live, case .ready = pins.state(Session.header) else {
        // A wait or ten wrong tries: say so once, instead of a field that cannot open anything.
        if let words = PinGuard.live?.state(Session.header).words("Touch ID") { notice("Access PIN",words); return .canceled }
        return .notOffered
    }
    var problem: String?
    while !VisitLock.locked {
        let form = Form("Access PIN",problem ?? "Touch ID did not open TouchOTP. Enter the Access PIN you chose for this Mac. It is not your Mac's login password.","Open")
        let field = form.field("Access PIN",hint:"\(PinGuard.least) to \(PinGuard.most) digits",secret:true)
        guard form.ask(), !VisitLock.locked else { return .canceled }
        let typed = field.stringValue
        field.stringValue = ""
        // Not a PIN at all costs no try.
        guard PinGuard.digits(typed) else { problem = "An Access PIN has \(PinGuard.least) to \(PinGuard.most) digits. Try again."; continue }
        do { return .opened(try Session(pin:typed,with:pins)) } catch let no as PinProblem {
            switch no {
            case .wrong: problem = no.words("Touch ID")
            case .waits, .spent, .off: notice("Access PIN",no.words("Touch ID")); return .canceled
            }
        }
    }
    return .canceled
}

// Settings: its Access PIN page sets, changes and turns off the PIN with these (SettingsPages.swift).
enum PinSettings {
    static var available: Bool { PinGuard.live != nil }
    static var state: PinState { PinGuard.live?.state(Session.header) ?? .off }
    static let explained = "A PIN of at least \(PinGuard.least) digits that opens TouchOTP on this Mac when Touch ID does not recognize you or cannot be used right now. Touch ID stays the first way in. Do not use your Mac's login password. After \(PinGuard.firstWait) wrong tries TouchOTP makes you wait, and after \(PinGuard.limit) the PIN is turned off until Touch ID opens TouchOTP again."
    static let turnOffAsk = (title:"Turn off the Access PIN?",detail:"Then only Touch ID opens TouchOTP on this Mac. You can set a new PIN at any time.",yes:"Turn Off")
    // The new PIN, typed twice, then Touch ID, which opens the vault the PIN will open too, every time, for a first PIN
    // and a changed one (SettingsStep). A PIN that may not be used throws before Touch ID is asked.
    @MainActor static func keep(_ one: String,_ two: String,vault: () throws -> Session) throws {
        guard let pins = PinGuard.live else { throw Problem("The Access PIN needs TouchOTP as downloaded from GitHub. A copy you built yourself cannot keep it.") }
        guard Session.exists else { throw Problem("Add an account first. Then you can set an Access PIN.") }
        if let wrong = PinGuard.problem(one) { throw Problem(wrong) }
        guard one == two else { throw Problem("The two PINs are not the same. Try again.") }
        try vault().keepPin(one,in:pins)
    }
    // Touch ID first, as on the iPhone: somebody at an open Settings window cannot take the PIN away alone.
    // A no or a cancel throws, and the PIN stays as it was.
    @MainActor static func turnOff(vault: () throws -> Session) throws {
        guard let pins = PinGuard.live else { return }
        _ = try vault()
        try pins.turnOff()
    }
}
