import Foundation
import LocalAuthentication

// The words for the device in the hand. One app runs on the iPhone and the iPad, and
// most iPads have Touch ID. The app sets isPad once, before its first screen, and
// everything else only reads it.
enum Device {
    nonisolated(unsafe) static var isPad = false { didSet { DeviceName.standard = name } }     // also the name its iCloud file sends until it is renamed
    static var name: String { isPad ? "iPad" : "iPhone" }
    static var system: String { isPad ? "iPadOS" : "iOS" }
    // For "Do you already use TouchOTP on …?". Whoever forgets one of them says no,
    // and then a second Recovery Key splits the devices.
    static var others: String { isPad ? "a Mac, an iPhone or another iPad" : "a Mac, an iPad or another iPhone" }
    // Never where it may be on this very device: somebody who stole it reads this too.
    static var showsPassword: String { "Your Mac\(isPad ? " or iPhone" : "") shows it in TouchOTP → Settings → Recovery Key → Show Recovery Key." }
    // Without an answer from the system, what most of these devices have.
    static func unlockName(_ kind: LABiometryType) -> String {
        switch kind {
        case .touchID: return "Touch ID"
        case .faceID: return "Face ID"
        default: return isPad ? "Touch ID" : "Face ID"
        }
    }
}
