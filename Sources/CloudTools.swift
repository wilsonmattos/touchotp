import AppKit
import SwiftUI

// The Mac's steps for Change Recovery Key, Start Over in iCloud and Delete the iCloud Copy. Their pages and questions
// are in SettingsPages.swift. The rules and their reasons are in Design/SYNC.md. The vault work is in Store.swift,
// the files in Cloud.swift.

extension Cloud {
    // Files from other devices are here, and no Recovery Key in iCloud Keychain fits them. Only then is Start Over
    // offered. Reads the start of each file only, so Settings can ask without the vault.
    // Also when every file here has a key that was replaced and no other key is known: the app ended in the middle of a
    // Start Over, and doing it again finishes it. And when no file proves the key that is there, which nobody may have.
    static var lockedOut: Bool {
        guard !enabled, available else { return false }
        let past = past(CloudKey.all()), found = choose(CloudKey.all(),past)
        switch found.choice {
        case .ask: return true
        // A file that is still on its way can say more. One that never came can only be set aside.
        case .none: return !past.topsLate && past.tops.values.contains { $0.salt != nil || $0.coming == .never }
        // Something that would tell which key counts never came, so no key connects by itself, see choose.
        case .wait: return !found.waits && !past.topsLate
        case .take, .replaced: return false
        }
    }
    // The Recovery Key in iCloud Keychain that connects this Mac. After a change there can be several, see choose.
    static func sharedKey() -> CloudKey? { if case .take(let key) = choose(CloudKey.all()).choice { return key }; return nil }
    // Too early to say what iCloud holds: a set-aside file or a note is on its way, or there is no device file and this Mac has
    // looked for a moment only. It has no list of iCloud's own, and right after signing in the folder looks empty. A first Turn
    // On, with no Recovery Key and nothing in iCloud, waits for nothing.
    static func early(_ looked: TimeInterval) -> Bool {
        let found = choose(CloudKey.all())
        switch found.choice {
        case .wait: return found.waits         // it had all the time that it gets: now the person is asked, see finding
        case .take: return folder.files().isEmpty && looked < 10
        // The file of the newest key, from another device, may be on its way.
        case .ask: return folder.files().isEmpty && looked < 60
        case .none, .replaced: return folder.files().isEmpty && !folder.asideFolders().isEmpty && looked < 60
        }
    }
}

// The questions before each step, in one place, so pictures of them show the same words.
enum CloudAsk {
    static let changeKey = (title:"Change the Recovery Key?",detail:"A new key is made, and the old one stops working once your devices have the new one. A device that does not receive it through iCloud Keychain asks for it, so save the new key before you leave its page.",yes:"Change Key")
    static var startOver: (title: String,detail: String,yes: String) {
        let missing = Cloud.past(CloudKey.all()).tops.values.contains { $0.coming == .never }
        return ("Start over in iCloud?",(missing ? CloudText.neverCame+" " : "")+startOverDetail,"Start Over")
    }
    private static let startOverDetail = "What is in iCloud now cannot be opened without the old Recovery Key. It is set aside, not erased. A device that still has the old Recovery Key keeps its own accounts. This Mac starts a new iCloud copy with a new Recovery Key, and your accounts here go into it."
    static let rest = (title:"Delete the rest of the iCloud copy?",detail:"Everything TouchOTP still keeps in iCloud is erased. Your accounts stay on this Mac. This cannot be undone.",yes:"Delete")
    static let turnOff = (title:"Turn off iCloud on this Mac?",detail:"Your accounts stay on this Mac, and changes here no longer reach your other devices. Keep the iCloud copy for your other devices, or delete it from iCloud. You can turn iCloud on again at any time.")
    static let eraseNow = (title:"Delete the iCloud copy now?",detail:"Everything TouchOTP keeps in iCloud is erased. This cannot be undone.",yes:"Delete")
    static func remove(_ device: CloudDevice) -> (title: String,detail: String,yes: String) {
        ("Remove device \(device.short)?","Its file and its daily copies go from iCloud. What is on that device stays there. If you still use it, turn iCloud off there instead.","Remove")
    }
}

// Change Recovery Key: the new key, shown at once. Nobody else has it yet.
@MainActor func changeRecoveryKey(in session: Session) throws -> String {
    let changed = try session.changeKey()
    KeySaved.note(false)
    return changed.password
}

// After Change Recovery Key or Start Over on another device, when the new key did not arrive by itself.
// The person typed it, so it is saved somewhere.
@MainActor func enterNewRecoveryKey(_ typed: String,in session: Session) throws {
    try session.takeKey(typed)
    KeySaved.note(true)
}

// One step in place of typing, when iCloud Keychain has the key to go on with: two keys are in use, or this Mac's was changed.
// That key was made on another device, which says whether it was saved.
@MainActor func joinOtherRecoveryKey(in session: Session) throws {
    try session.joinOtherKey()
    KeySaved.note(true)
}

extension Cloud {
    // iCloud Keychain has the Recovery Key to go on with, so that one step is there.
    static func canJoin(_ state: SyncState) -> Bool {
        let shared = CloudKey.all(), past = past(shared,state)
        if case .take = choose(shared,own:Own(state,past),past).choice { return true }
        return false
    }
}


// For somebody who lost the Recovery Key. Offered only while iCloud is off here and its files do not open.
// The new key is shown at once.
@MainActor func startOverInCloud(_ vault: () throws -> Session) throws -> String {
    let session = try vault()
    guard Cloud.prepare() else { throw Problem(CloudText.downloading) }
    // When the app ends between the two steps, nothing is put back: Start Over is offered again where the key is asked for, and
    // doing it again finishes it. The other devices keep their accounts and say what to do. To share the new key first would
    // leave a key in iCloud Keychain that no file proves. See "When TouchOTP ends in the middle" in Design/SYNC.md.
    let state = try Cloud.newState(), aside = try Cloud.setAsideAll()
    // Without a new copy in its place, what was set aside goes back: no device may wait for a key that nobody has.
    do { try session.startSync(state) } catch { throw Cloud.undone(error,left:aside.flatMap(Cloud.putBack)) }
    CloudKey.shareChanged(state)
    KeySaved.note(false)
    try tellMoved(inside:true)
    return state.password
}

// After an erase that did not finish, with iCloud off here.
@MainActor func deleteRestOfCloud(_ vault: () throws -> Session) throws -> (title: String,text: String) {
    guard Cloud.erasing else { return ("The iCloud copy is deleted","Nothing is left to delete.") }
    _ = try vault()
    let erased = Cloud.eraseAll(forget:CloudKey.forgetAll)
    return (!erased.finished ? "The iCloud copy is partly deleted" : "The iCloud copy is deleted",erased.words)
}

// Delete the iCloud Copy, from Turn Off. One Touch ID check opens the vault, which reads iCloud once more.
// The questions before Remove and Delete are asked by the page.
@MainActor final class EraseModel: ObservableObject {
    @Published private(set) var check: EraseCheck?
    @Published private(set) var erased: Erased?
    @Published private(set) var problem: String?
    let session: Session
    init(_ session: Session) { self.session = session }
    var this: String { session.sync.map { String($0.device.uuidString.prefix(8)) } ?? "" }
    func recheck() { problem = nil; check = session.eraseCheck() }
    func remove(_ device: CloudDevice) {
        do { try Cloud.remove(device) } catch { problem = error.localizedDescription }
        check = session.eraseCheck()
    }
    func erase() {
        guard check?.mayErase == true else { return }
        do {
            erased = try session.eraseCloud()
            KeySaved.note(true)
        } catch {
            problem = error.localizedDescription
            check = session.eraseCheck()
        }
    }
}
