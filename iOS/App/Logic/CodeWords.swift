import Foundation

// "123 456", "123 4567" or "1234 5678". For the eye only: copying uses the plain code.
func grouped(_ code: String) -> String {
    guard (6...8).contains(code.count) else { return code }
    let half = code.count/2
    return code.prefix(half)+" "+code.dropFirst(half)
}

// For VoiceOver: one digit at a time, never "one hundred twenty-three thousand".
func spoken(_ code: String) -> String { code.map(String.init).joined(separator:" ") }

// The site first, then the username when there is one.
func spokenName(_ account: Account) -> String {
    [account.site,account.username].filter { !$0.trimmed.isEmpty }.joined(separator:", ")
}

// What the question before deleting says. The way back comes in the first words,
// because large letters push the rest out of view. The username tells two accounts
// on the same site apart.
func removalText(_ account: Account,syncing: Bool) -> String {
    let name = account.username.trimmed.isEmpty ? "" : " (\(account.username))"
    let reach = syncing
        ? "All your devices that share accounts through iCloud move this account\(name)."
        : "Only this \(Device.name) moves this account\(name). Your other devices do not change."
    return "It goes to TouchOTP's Trash for 30 days, and you can put it back. "+reach+"\n\nFirst make sure you can still sign in to \(account.site) without these codes."
}
func deletedElsewhere(inTrash: Bool) -> String {
    "This account was deleted on another device."+(inTrash ? " You can put it back from the Trash." : "")
}

enum TrashWords {
    static let about = "Deleted accounts stay here for 30 days. Put Back returns one to your list."
    static let empty = "Trash is empty"
    static let emptyText = "Accounts you delete stay here for 30 days."
    static func back(_ account: Account) -> String { "\(account.site) is back in your list" }
    // The list is empty, but not because the person is new here.
    static let noneLeft = "No accounts in your list"
    static func waiting(_ count: Int) -> String {
        (count == 1 ? "1 deleted account is" : "\(count) deleted accounts are")+" in TouchOTP's Trash. You can put \(count == 1 ? "it" : "them") back."
    }
    // After a search without a match. Only a number: a deleted account is never in that list.
    static func found(_ count: Int) -> String {
        count == 0 ? "" : "Found \(count) deleted \(count == 1 ? "account" : "accounts") in TouchOTP's Trash."
    }
    static func left(_ days: Int) -> String { days == 1 ? "1 day left" : "\(days) days left" }
    // After turning iCloud on. These accounts had been deleted from the shared ones before.
    static func moved(_ items: [TrashItem]) -> (title: String,text: String) {
        let one = items.count == 1
        return ((one ? items[0].account.site : "\(items.count) accounts")+" went to TouchOTP's Trash",
                "\(one ? "It" : "They") had been deleted from your accounts in iCloud. You can put \(one ? "it" : "them") back for 30 days.")
    }
    static func count(_ accounts: Int) -> String { accounts == 0 ? "Empty" : accounts == 1 ? "1 account" : "\(accounts) accounts" }      // read aloud
}

// Asked before anything is gone for good. It keeps what it showed, so an account
// that arrives in the trash meanwhile is never deleted with the others.
enum TrashQuestion: Equatable {
    case one(TrashItem), all([TrashItem])
    var items: [TrashItem] {
        switch self { case .one(let item): return [item]; case .all(let items): return items }
    }
    var title: String {
        switch self { case .one(let item): return "Delete \(item.account.site) for good?"; case .all: return "Empty TouchOTP's Trash?" }
    }
    var button: String {
        switch self { case .one: return "Delete for Good"; case .all: return "Empty Trash" }
    }
    // The question can open right under the finger. Nobody reads it this fast, so that
    // was the second half of one shaky tap, and nothing is deleted.
    static func wasRead(after seconds: TimeInterval) -> Bool { seconds > 0.6 }
    func text(syncing: Bool) -> String {
        let one = items.count == 1, start: String
        switch self {
        case .one: start = "You cannot put it back after this."
        case .all: start = one ? "1 account will be deleted for good. You cannot put it back after this."
                               : "\(items.count) accounts will be deleted for good. You cannot put them back after this."
        }
        return start+(syncing ? "\n\nYour other devices follow when you open TouchOTP there. Daily copies in iCloud can still hold \(one ? "it" : "them")." : "")
    }
}
