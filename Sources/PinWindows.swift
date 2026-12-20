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

// Settings
enum PinSettings {
    static var available: Bool { PinGuard.live != nil }
    static var state: PinState { PinGuard.live?.state(Session.header) ?? .off }
    // Asks for the new PIN twice, then Touch ID, which opens the vault the PIN will open too.
    @MainActor static func set() throws {
        guard let pins = PinGuard.live else { throw Problem("The Access PIN needs TouchOTP as downloaded from GitHub. A copy you built yourself cannot keep it.") }
        guard Session.exists else { throw Problem("Add an account first. Then you can set an Access PIN.") }
        var problem: String?
        while !VisitLock.locked {
            let form = Form(state.isOn ? "Change Access PIN" : "Set Access PIN",problem ?? "A PIN of at least \(PinGuard.least) digits that opens TouchOTP on this Mac when Touch ID does not recognize you or cannot be used right now. Touch ID stays the first way in. Do not use your Mac's login password. After \(PinGuard.firstWait) wrong tries TouchOTP makes you wait, and after \(PinGuard.limit) the PIN is turned off until Touch ID opens TouchOTP again.","Save")
            let first = form.field("Access PIN",hint:"\(PinGuard.least) to \(PinGuard.most) digits",secret:true)
            let again = form.field("The same PIN again",secret:true)
            guard form.ask() else { return }
            let (one,two) = (first.stringValue,again.stringValue)
            (first.stringValue,again.stringValue) = ("","")
            if let wrong = PinGuard.problem(one) { problem = wrong; continue }
            guard one == two else { problem = "The two PINs are not the same. Try again."; continue }
            try Session(reason:"set your Access PIN").keepPin(one,in:pins)
            notice("Your Access PIN is set","It opens TouchOTP on this Mac when Touch ID cannot.")
            return
        }
    }
    @MainActor static func turnOff() throws {
        guard let pins = PinGuard.live, confirm("Turn off the Access PIN?","Then only Touch ID opens TouchOTP on this Mac. You can set a new PIN at any time.","Turn Off") else { return }
        try pins.turnOff()
    }
}
