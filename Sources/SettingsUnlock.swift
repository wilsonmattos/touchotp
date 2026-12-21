import Foundation

// Mac Settings asks for Touch ID once, when it opens, or not at all when the vault window hands over its own unlock
// (the gear). Pages never ask. Exactly ten actions ask once more, each time (Wil, 2026-12-21): Show, Copy and Change
// Recovery Key, Change Access PIN (a first PIN too), Turn Off Access PIN, Export, Remove a device, Start Over in
// iCloud, Delete the iCloud Copy (with Delete the Rest after one that did not finish) and Turn Off iCloud. No AppKit, so the rules are tested in Tests/main.swift. The window side is in
// Settings.swift.

enum SettingsStep: String, CaseIterable {
    case open                       // the Settings window itself
    case devices, dailyBackups, people
    case addPerson, openShare       // a card or share file opened in Finder, Mail or Messages
    case turnOnCloud, newRecoveryKey, startOver, turnOffCloud, deleteCloud, deleteRest
    case eraseCheck                 // the Delete the iCloud Copy page, which only reads; its Delete asks (deleteCloud)
    case importFile
    case setPin
    case showRecoveryKey, copyRecoveryKey, changeRecoveryKey, changePin, turnOffPin, export, removeDevice

    // A fresh Touch ID check, even while Settings holds the vault open. Never the Access PIN in its place.
    var asksAgain: Bool {
        switch self {
        case .showRecoveryKey, .copyRecoveryKey, .changeRecoveryKey, .setPin, .changePin, .turnOffPin, .export, .removeDevice,
             .startOver, .deleteCloud, .deleteRest, .turnOffCloud: return true
        default: return false
        }
    }
    // May make the vault where there is none yet.
    var creates: Bool { [.turnOnCloud,.startOver,.importFile].contains(self) }
    // What the Touch ID window says TouchOTP is trying to do.
    var reason: String {
        switch self {
        case .open: return "open Settings"
        case .devices: return "show your devices"
        case .dailyBackups: return "show your daily backups"
        case .people: return "open People"
        case .addPerson: return "add a person"
        case .openShare: return "open a share"
        case .turnOnCloud: return "turn on iCloud"
        case .newRecoveryKey: return "use the new Recovery Key"
        case .startOver: return "start over in iCloud"
        case .turnOffCloud: return "turn off iCloud"
        case .deleteCloud: return "delete the iCloud copy"
        case .eraseCheck: return "check who still uses iCloud"
        case .deleteRest: return "delete the rest of the iCloud copy"
        case .turnOffPin: return "turn off the Access PIN"
        case .importFile: return "import accounts"
        case .showRecoveryKey: return "show your Recovery Key"
        case .copyRecoveryKey: return "copy your Recovery Key"
        case .removeDevice: return "remove a device"
        case .changeRecoveryKey: return "change the Recovery Key"
        case .setPin: return "set your Access PIN"
        case .changePin: return "change your Access PIN"
        case .export: return "export your accounts"
        }
    }
}

// The vault Settings holds open for one visit. It goes when Settings closes (also after three minutes without use),
// when the screen goes away and when another app comes to the front; the next step then asks once more. A class: the
// screen can go away while a step waits for Touch ID, and its end() then runs in the middle of vault(for:).
final class SettingsUnlock<Vault> {
    private(set) var held: Vault?
    init() {}
    var holds: Bool { held != nil }
    // The gear hands the vault window's unlock to Settings at once. One that waited longer is not taken. Times are
    // seconds of the Mac's uptime.
    static var handOverLimit: TimeInterval { 5 }
    static func handOverFresh(givenAt: TimeInterval,now: TimeInterval) -> Bool { now >= givenAt && now - givenAt < handOverLimit }

    // The vault for one step. `open` asks for Touch ID. `reopen` reads the held vault again from its file with the key
    // it already has, so a page sees what another window saved in between. A vault that no longer opens that way (made
    // again, or unreadable) is asked for again. A fresh check also becomes the unlock of the visit.
    func vault(for step: SettingsStep,reopen: (Vault) throws -> Vault,open: () throws -> Vault) throws -> Vault {
        if !step.asksAgain, let kept = held {
            do {
                let fresh = try reopen(kept)
                held = fresh
                return fresh
            } catch { held = nil }
        }
        let opened = try open()
        held = opened
        return opened
    }
    // The vault window's own unlock, from its gear.
    func handed(_ vault: Vault) { held = vault }
    func end() { held = nil }
}

// Settings closes after three minutes without use, as the vault window closes after its three minutes. Use is a click,
// a key or a scroll in it, or a step at work (a Touch ID check, a file panel), which never counts as idle.
enum SettingsIdle {
    static let limit: TimeInterval = 180
    static func closes(lastUse: TimeInterval,now: TimeInterval,working: Bool,limit: TimeInterval = limit) -> Bool {
        !working && now - lastUse >= limit
    }
}
