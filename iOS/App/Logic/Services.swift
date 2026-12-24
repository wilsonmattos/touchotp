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
    case newFace        // the enrolled faces changed: the Recovery Key comes first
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
    // The Recovery Key of this very vault. A wrong one changes nothing and can be repeated.
    func enter(_ password: String) async throws -> any VaultSession
}

// Allows one step to change something after Face ID or Touch ID said yes. Taken before the question, and ended by a lock.
final class StepPass: @unchecked Sendable {
    private let lock = NSLock()
    private var ended = false
    var holds: Bool { lock.withLock { !ended } }
    // Waits for a write that has begun in run, so it falls before the whole of it or after it, never in between.
    func end() { lock.withLock { ended = true } }
    // For a write away from the main thread. Nothing in it may wait for the main thread.
    func run<T>(_ write: () throws -> T) throws -> T {
        try lock.withLock {
            guard !ended else { throw LockProblem.canceled }
            return try write()
        }
    }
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
    // The Access PIN, see AccessPin.swift. Each has a default for a vault without one.
    var hasPin: Bool { get }                // this device can have one
    func pinState() async -> PinState       // never asks
    // Opens with the PIN alone. Throws PinProblem, LockProblem or FaceChanged.
    func open(pin: String) async throws -> any VaultSession
    // Asks Face ID or Touch ID once more before the PIN is kept.
    // `pass`: of the step that asked. Once it has ended, nothing is kept or turned off.
    func setPin(_ pin: String,for session: any VaultSession,while pass: StepPass) async throws
    func turnOffPin(while pass: StepPass) async throws
    // Sharing (Sources/Sharing.swift): this device has its sharing keys, or can make them.
    var canShare: Bool { get }
}
extension VaultService {
    var hasPin: Bool { false }
    func pinState() async -> PinState { .off }
    func open(pin: String) async throws -> any VaultSession { throw PinProblem.off }
    func setPin(_ pin: String,for session: any VaultSession,while pass: StepPass) async throws { throw Problem("An Access PIN is not available here.") }
    func turnOffPin(while pass: StepPass) async throws {}
    var canShare: Bool { false }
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
    // The accounts that a replaced Recovery Key still opens and that are missing here, see Sources/OldAccounts.swift. In one save.
    // Refused while iCloud is on. `pass`: of the opening that asked. Once it has ended, nothing is added.
    func getOldAccounts(_ old: OldKey,while pass: StepPass) async throws -> OldAccounts
    // What can still be put back, without setup keys. The newest deletion first.
    func trash() async -> [TrashItem]
    func putBack(_ id: UUID) async throws -> [Account]
    func erase(_ ids: Set<UUID>) async throws -> [Account]      // for good
    // What iCloud took out of the list since the last answer, because it had been deleted
    // before iCloud was turned on here. Nobody deleted it on this phone, so somebody has to say it.
    func taken() async -> [TrashItem]
    func backup(password: String) async throws -> Data
    // nil tries the iCloud Recovery Key that is already in the vault.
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
    func changeKey() async throws -> String
    func eraseCheck() async -> EraseCheck
    func removeDevice(_ device: CloudDevice) async throws
    func eraseCloud() async throws -> Erased
    func eraseRest() async throws -> Erased
    // The Devices and Daily Backups pages, see DataPages.swift
    func devices() async -> [CloudDevice]
    func rename(_ name: String) async throws -> [CloudDevice]
    func copies() async -> [DailyCopy]
    func accounts(in copy: DailyCopy) async throws -> [Account]
    // Sharing, see Sources/Sharing.swift. One step: `work` gets the body, the clock (seconds since 1970), the first mark of a
    // change made here and this device's keys, and returns its answer with the next body, which is written and sent when it
    // differs. Every screen of sharing goes through it, so the iPhone, the demo and the tests share the same rules.
    func sharing<T: Sendable>(_ work: @escaping @Sendable (VaultBody,Int,Int,ShareDevice) throws -> (T,VaultBody)) async throws -> T
}

// Change Recovery Key and Delete the iCloud Copy, see Design/SYNC.md. Each has a default for a vault without them.
extension VaultSession {
    func getOldAccounts(_ old: OldKey,while pass: StepPass) async throws -> OldAccounts { throw Problem("iCloud is not available here.") }
    // A new Recovery Key. The old one stays until no file in iCloud needs it. Returns the new one, to be shown at once.
    func changeKey() async throws -> String { throw Problem("iCloud is not available here.") }
    // Reads iCloud once more, then says what still needs the iCloud copy.
    func eraseCheck() async -> EraseCheck { EraseCheck(problem:"iCloud is not available here.") }
    func removeDevice(_ device: CloudDevice) async throws { throw Problem("iCloud is not available here.") }
    // Checks again, turns iCloud off here as Turn Off does, then erases. Throws only before anything changed.
    func eraseCloud() async throws -> Erased { throw Problem("iCloud is not available here.") }
    // With iCloud off, after an erase that did not finish.
    func eraseRest() async throws -> Erased { throw Problem("iCloud is not available here.") }
    // Every device in iCloud, this one first. Empty with iCloud off.
    func devices() async -> [CloudDevice] { [] }
    // This device's name, kept in the vault and sent in its own iCloud file. Returns the list again.
    func rename(_ name: String) async throws -> [CloudDevice] { throw Problem("iCloud is not available here.") }
    // This device's daily copies in iCloud, the newest first.
    func copies() async -> [DailyCopy] { [] }
    func accounts(in copy: DailyCopy) async throws -> [Account] { throw Problem("iCloud is not available here.") }
    func sharing<T: Sendable>(_ work: @escaping @Sendable (VaultBody,Int,Int,ShareDevice) throws -> (T,VaultBody)) async throws -> T { throw Problem(PeopleWords.unavailable) }
}

// What iCloud holds, as far as this phone can tell right now.
enum CloudFinding: Equatable, Sendable {
    case off                    // iCloud Drive is off, or nobody is signed in
    case looking                // iCloud has not given its first full answer
    case downloading(Int)       // files that are still on their way
    case ready(Int)             // one tap connects. 0 means the password is here before the files
    case needsPassword(Int)     // files are here, the password is not
    case missing(Int)           // the same, and iCloud named files that it never brought
    case unproven               // no file here shows which Recovery Key is the newest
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
    var asks: String? = nil     // a new Recovery Key is wanted: "changed" on another device, or "over" after a Start Over there
    var stillOld = 0            // files of a device that still uses a key that a Start Over set aside
    var gone = false            // off: the iCloud copy was deleted elsewhere, so iCloud was turned off here
    var erasing = false         // off: Delete the iCloud Copy did not finish
    var keyStays = false        // two Recovery Keys are in use, and the one of this device stays: the other device connects
}
extension CloudStatus {
    // One touch or a typed key joins this device to the key of the others.
    var reconnects: Bool { !keyStays && (strangers > 0 || problem == CloudWords.split) }
    // The row in Settings that leads to the page for a Recovery Key. nil: there is nothing to type.
    var keyRow: (title: String,detail: String)? {
        switch asks {
        case "both"?: return nil
        case "over"?: return ("Enter New Recovery Key","TouchOTP was started over on another device")
        case "foreign"?: return ("Enter Another Recovery Key","The files in iCloud use one that this \(Device.name) never had")
        case .some: return ("Enter New Recovery Key","It was changed on another device")
        // Its problem says to connect the other device. That one may be lost, and typing its key here still works.
        case nil: return reconnects ? ("Reconnect","Connect with the Recovery Key of your other devices")
                       : keyStays ? ("Type Another Recovery Key","Only if you cannot connect the other device") : nil
        }
    }
}

protocol CloudService: Sendable {
    func status() async -> CloudStatus
    // Live until the reader stops listening. Sends the current finding first.
    func search() -> AsyncStream<CloudFinding>
    // nil uses the password from iCloud Keychain. Changes nothing by itself.
    func join(password: String?) async throws -> SyncState
    // Makes a new Recovery Key. Throws unless the person said that no other
    // device uses TouchOTP, because a second password would split them.
    func startNew(noOtherDevice: Bool) async throws -> SyncState
    func others(_ state: SyncState) async -> [SharedBody]
    func send(_ body: VaultBody) async
    func connected(_ state: SyncState) async
    func disconnected() async
    func held(_ state: SyncState) async -> String?
    func copyGone(_ state: SyncState) async -> Bool
    func taking(after state: SyncState) async -> SyncState?
    func shareChanged(_ state: SyncState) async
    func settled(_ state: SyncState) async -> Bool
    func leave(_ body: VaultBody) async
    func eraseCheck(_ state: SyncState) async -> EraseCheck
    func remove(_ device: CloudDevice) async throws
    func eraseAll() async -> Erased
    func startOver() async throws -> SyncState
    func undoStartOver() async -> String?
    func devices(_ state: SyncState) async -> [CloudDevice]
    func copies(_ state: SyncState) async -> [DailyCopy]
    func accounts(in copy: DailyCopy,_ state: SyncState) async throws -> [Account]
}

// Change Recovery Key, Start Over in iCloud and Delete the iCloud Copy. Each has a default for an iCloud without them.
extension CloudService {
    // Why this device must not read or write in iCloud now, or nil. See Cloud.held.
    func held(_ state: SyncState) async -> String? { nil }
    // The iCloud copy was deleted elsewhere. Only after iCloud's whole list.
    func copyGone(_ state: SyncState) async -> Bool { false }
    // A Recovery Key that another device changed this one to: from iCloud Keychain, for the faces that were
    // trusted for the old one, or nil, and then the person is asked.
    func taking(after state: SyncState) async -> SyncState? { nil }
    func shareChanged(_ state: SyncState) async {}
    func settled(_ state: SyncState) async -> Bool { true }
    // Turn Off: the last word in this device's file.
    func leave(_ body: VaultBody) async {}
    func eraseCheck(_ state: SyncState) async -> EraseCheck { EraseCheck(problem:"iCloud is not available here.") }
    func remove(_ device: CloudDevice) async throws { throw Problem("iCloud is not available here.") }
    func eraseAll() async -> Erased { Erased(left:1) }
    // For somebody who lost the Recovery Key: what is in iCloud is set aside, and a new key is made.
    func startOver() async throws -> SyncState { throw Problem("iCloud is not available here.") }
    // The new key was not taken, so what startOver set aside goes back. The folder that something stayed in, see Cloud.putBack.
    func undoStartOver() async -> String? { nil }
    // The other devices in iCloud, with the names in their files. See Cloud.devices.
    func devices(_ state: SyncState) async -> [CloudDevice] { [] }
    func copies(_ state: SyncState) async -> [DailyCopy] { [] }
    func accounts(in copy: DailyCopy,_ state: SyncState) async throws -> [Account] { throw Problem("iCloud is not available here.") }
}

enum Haptic: Sendable { case done, warning }

// The few things only the phone can do, so the model can be tested without one.
// Who can paste a copy. Codes and the Recovery Key may go to the other devices, any other password never does.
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
