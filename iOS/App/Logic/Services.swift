import Foundation

// What the screens may use. No screen touches the vault, iCloud or Face ID
// itself, so a demo can stand in for all three. Everything slow is async and
// does its work away from the main thread.

enum LockProblem: Error, Equatable, Sendable {
    case canceled       // say nothing, show the button
    case failed         // the face did not match
    case lockedOut      // too many tries: the passcode comes first
    case notEnrolled
    case turnedOff      // refused for TouchOTP in Settings
    case noPasscode
    case unopenable     // this phone cannot open the vault file
    case notNow         // the key gave an odd answer, and the next try may work
    case faceUnread     // what is remembered about the faces could not be read. The vault is fine
    case newFace        // the enrolled faces changed: the backup password comes first
    case newFaceWaits(Int)  // the same without iCloud, so there is no password. Minutes left
}

// For a form that shows its errors itself. An alert uses AppModel.explain.
extension LockProblem: LocalizedError {
    var errorDescription: String? { words(Device.unlockName(.none))?.text ?? "Nothing was changed." }
}

// Thrown by open when the enrolled faces changed. The vault stays behind the gate.
struct FaceChanged: Error { let gate: any VaultGate }
// Dropping it drops the key, as with a visit.
protocol VaultGate: Sendable {
    // The backup password of this very vault. A wrong one changes nothing and can be repeated.
    func enter(_ password: String) async throws -> any VaultSession
}

protocol VaultService: Sendable {
    // True when this phone has a vault. Never asks, never waits.
    var exists: Bool { get }
    // "Face ID", or "Touch ID" on most iPads and on an iPhone with a Home button.
    var unlockName: String { get }
    // Asks once, then opens the vault. Makes an empty one when there is none.
    // Throws LockProblem when the person or the phone says no, or FaceChanged.
    func open(_ reason: String) async throws -> any VaultSession
    // One more check before a sensitive screen. Throws newFace when the faces changed since.
    func confirm(_ reason: String) async throws
    // Asks for the iPhone passcode, which makes Face ID work again.
    func clearLockout() async throws
    // Renames a vault that cannot be opened. Never deletes it.
    func setAside() async throws
}

// One unlocked visit. It can save any number of times. Dropping the last
// reference drops the key. Every change returns the new list.
protocol VaultSession: Sendable {
    func accounts() async -> [Account]
    func add(_ entry: Account) async throws -> [Account]
    func replace(_ old: Account,with new: Account) async throws -> [Account]
    // To the trash, like every account that is missing from a save.
    func remove(_ account: Account) async throws -> [Account]
    func fillIcon(_ icon: Data,for id: UUID) async throws -> [Account]
    func importAccounts(_ incoming: [Account]) async throws -> [Account]
    // What can still be put back, without setup keys. The newest deletion first.
    func trash() async -> [TrashItem]
    func putBack(_ id: UUID) async throws -> [Account]
    func erase(_ ids: Set<UUID>) async throws -> [Account]      // for good
    // What iCloud took out of the list since the last answer, because it had been deleted
    // before iCloud was turned on here. Nobody deleted it on this phone, so somebody has to say it.
    func taken() async -> [TrashItem]
    func backup(password: String) async throws -> Data
    // nil tries the iCloud backup password that is already in the vault.
    func openBackup(_ file: Data,password: String?) async throws -> [Account]
    func syncing() async -> Bool
    // Reads the other devices' files and combines them. Never throws: a problem
    // with iCloud is kept for Settings.
    func refresh() async -> [Account]
    // Returns when the newest change has been handed to iCloud, or has failed.
    func finishSending() async
    func connect(_ state: SyncState) async throws -> [Account]
    func disconnect() async throws
    func backupPassword() async -> String?
}

// What iCloud holds, as far as this phone can tell right now.
enum CloudFinding: Equatable, Sendable {
    case off                    // iCloud Drive is off, or nobody is signed in
    case looking                // iCloud has not given its first full answer
    case downloading(Int)       // files that are still on their way
    case ready(Int)             // one tap connects. 0 means the password is here before the files
    case needsPassword(Int)     // files are here, the password is not
    case asksPassword(Int)      // both are here, but the enrolled faces changed, so somebody has to type it
    case nothing                // a full answer, and it is empty
}

struct CloudStatus: Equatable, Sendable {
    var on = false
    var devices = 0
    var updated: Date? = nil
    var problem: String? = nil
    var strangers = 0           // files here that our password does not open
    var waiting = 0             // other devices' files that are still on their way
    var news = false            // one of them arrived or changed since it was last read
}

protocol CloudService: Sendable {
    func status() async -> CloudStatus
    // Live until the reader stops listening. Sends the current finding first.
    func search() -> AsyncStream<CloudFinding>
    // nil uses the password from iCloud Keychain. Changes nothing by itself.
    func join(password: String?) async throws -> SyncState
    // Makes a new backup password. Throws unless the person said that no other
    // device uses TouchOTP, because a second password would split them.
    func startNew(noOtherDevice: Bool) async throws -> SyncState
    func others(_ state: SyncState) async -> [SharedBody]
    func send(_ body: VaultBody) async
    func connected(_ state: SyncState) async
    func disconnected() async
}

enum Haptic: Sendable { case done, warning }

// The few things only the phone can do, so the model can be tested without one.
// Who can paste a copy. Codes may go to the person's other devices, passwords never do.
enum CopyReach: Sendable { case thisDevice, nearbyDevices }

struct PhoneActions: Sendable {
    var copy: @MainActor @Sendable (String,CopyReach) -> Void = { _,_ in }      // gone from this phone after 30 seconds
    var feel: @MainActor @Sendable (Haptic) -> Void = { _ in }
    // Asks iOS for time to finish. Call the result when done.
    var keepRunning: @MainActor @Sendable (String) -> @MainActor @Sendable () -> Void = { _ in {} }
    var openSettings: @MainActor @Sendable () -> Void = {}
    var openPage: @MainActor @Sendable (URL) -> Void = { _ in }      // in the browser, never inside the app
    var fetchIcon: @Sendable (Account) async -> Data? = { _ in nil }
}

struct Services: Sendable {
    var vault: any VaultService
    var cloud: any CloudService
    var phone = PhoneActions()
}
