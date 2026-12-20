import Foundation
import Observation

// The Access PIN, as the screens see it: on the lock screen, and as a page of Settings. What it does is in
// Sources/AccessPin.swift, and the steps that open, set and turn it off are at the end of AppModel.swift.
// Nothing here keeps a PIN: the screens hand it over and forget it.
@MainActor @Observable final class PinDesk {
    var state = PinState.off
    var entry = false                   // the lock screen shows the field for the PIN
    var problem: String?                // of the lock screen, or of the page
    var busy = false
    var offering = false                // the page was offered once, right after the vault was made
    func lock() { (entry,problem,busy) = (false,nil,false) }
    func opened() { (entry,problem) = (false,nil) }
}
