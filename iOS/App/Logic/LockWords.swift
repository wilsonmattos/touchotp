import Foundation

// What the big button does, on the lock screen and wherever Face ID said no.
enum LockStep: Equatable, Sendable {
    case unlock, again, passcode, settings, startAgain
    var title: String {
        switch self {
        case .unlock: return "Unlock"
        case .again: return "Try Again"
        case .passcode: return "Enter Passcode"
        case .settings: return "Open Settings"
        case .startAgain: return "Start Again"
        }
    }
    func symbol(_ unlockName: String) -> String {
        switch self {
        case .unlock: return unlockName == "Touch ID" ? "touchid" : "faceid"
        case .again: return "arrow.clockwise"
        case .passcode: return "circle.grid.3x3.fill"
        case .settings: return "gear"
        case .startAgain: return "arrow.counterclockwise"
        }
    }
}

extension LockProblem {
    // What to tell the person. nil for a cancel: they know what they did.
    func words(_ unlockName: String) -> (title: String,text: String)? {
        switch self {
        case .canceled: return nil
        case .failed: return ("\(unlockName) did not recognize you","Try again.")
        case .lockedOut: return ("\(unlockName) needs your passcode","There were too many tries. Enter your \(Device.name) passcode once and \(unlockName) works again.")
        case .notEnrolled: return ("Set up \(unlockName) first","TouchOTP opens with \(unlockName). Set it up in Settings → \(unlockName) & Passcode, then come back.")
        // Only Face ID has a switch for each app. Touch ID is either there for all of them or for none.
        case .turnedOff where unlockName == "Touch ID":
            return ("Touch ID is not available","Look in Settings → Touch ID & Passcode. If it is set up there, restart this \(Device.name).")
        case .turnedOff: return ("\(unlockName) is off for TouchOTP","Turn it on in Settings → Apps → TouchOTP.")
        case .noPasscode: return ("This \(Device.name) has no passcode","TouchOTP needs a passcode and \(unlockName) to protect your codes.")
        case .unopenable: return ("This \(Device.name) cannot open its saved accounts","This can happen after moving to a new \(Device.name). Try once more. If iCloud was on, your accounts are there too.")
        case .notNow: return ("Your accounts did not open","Nothing was changed. Try again. If it keeps happening, restart this \(Device.name).")
        case .faceUnread: return ("Your accounts did not open","Nothing was changed. Try again.")
        // Whoever added a face or a finger reads this too. So it does not say where on this device to look.
        case .newFace: return ("\(unlockName) changed on this \(Device.name)","Enter your TouchOTP backup password once. \(Device.showsPassword) An \(Device.system) update can also cause this.")
        case .newFaceWaits(let minutes): return ("\(unlockName) changed on this \(Device.name)","iCloud is off here, so there is no backup password to ask for. To protect your codes, TouchOTP opens in \(minutes == 1 ? "1 minute" : "\(minutes) minutes"). Nothing is lost.")
        }
    }
    var step: LockStep {
        switch self {
        case .canceled, .failed: return .unlock
        case .lockedOut: return .passcode
        case .notEnrolled, .noPasscode, .unopenable, .notNow, .faceUnread, .newFace, .newFaceWaits: return .again
        case .turnedOff: return .settings
        }
    }
    // Gives up the accounts on this phone, so it is never the first button and always asks.
    var mayStartAgain: Bool { self == .unopenable || self == .notNow || self == .newFace }
    // What helps on a page that has its own button for trying again. nil: nothing else does.
    var wayOut: LockStep? { step == .settings || step == .passcode ? step : nil }
    // The same on this device. TouchOTP's page in Settings has a switch for Face ID and none for Touch ID.
    func step(with unlockName: String) -> LockStep { self == .turnedOff && unlockName == "Touch ID" ? .again : step }
    func wayOut(with unlockName: String) -> LockStep? { step(with:unlockName) == step ? wayOut : nil }
}
