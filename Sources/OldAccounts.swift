import Foundation

// Get My Accounts: what a Recovery Key that was replaced still opens. It connects nothing, writes nothing to iCloud and
// is never given the key: it takes the files as they were opened and gives back the vault with the missing accounts.

// What came, for the page. Accounts by name.
struct OldAccounts: Equatable, Sendable {
    var accounts: [String] = []
    var left: [String] = []          // here already in another version. Those stay as they are
    var unread = Unread()            // device files at the top that may hold more
    var connects = false             // the newer key is in iCloud Keychain, so no page offers Start Over
    var title: String { accounts.isEmpty ? "No accounts are missing here" : "Your accounts are here" }
    func words(_ device: String) -> String {
        var said = [accounts.isEmpty ? "This key opens no accounts that are missing here." : accounts.count == 1 ? "1 account came." : "\(accounts.count) accounts came."]
        if !left.isEmpty {
            let names = left.prefix(5).joined(separator:", ")+(left.count > 5 ? " and \(left.count-5) more" : "")
            said.append("Not brought, because the \(left.count == 1 ? "account is" : "accounts are") here already: \(names).")
        }
        said += unread.words(device,waiting:true,startOver:!connects)
        said.append("Daily backups and People were not read.")
        return said.joined(separator:"\n\n")
    }
}

// Device files of which nobody here knows what they hold: not arrived, damaged, or written by a newer version.
private extension Unread {
    // `waiting`: those that are away are named too. The question has words of its own for them.
    // `startOver`: the page offers Start Over, which it does not when iCloud Keychain has the newer key.
    func words(_ device: String,waiting: Bool,startOver: Bool) -> [String] {
        func files(_ n: Int) -> String { n == 1 ? "file of 1 device" : "files of \(n) devices" }
        func over(_ n: Int) -> String { startOver ? " Start Over sets \(n == 1 ? "it" : "them") aside unread." : "" }
        var said: [String] = []
        if broken > 0 {
            said.append("The \(files(broken)) in iCloud \(broken == 1 ? "is" : "are") damaged and could not be read. \(broken == 1 ? "It" : "They") may hold more accounts."+over(broken))
        }
        if waiting, away > 0 {
            said.append("iCloud has not brought the \(files(away)). \(away == 1 ? "It" : "They") may hold more accounts. Try again later."+over(away))
        }
        if newer > 0 {
            said.append("The \(files(newer)) in iCloud \(newer == 1 ? "is" : "are") from a newer version of TouchOTP. Update the app on this \(device) to get what \(newer == 1 ? "it holds" : "they hold")."+over(newer))
        }
        return said
    }
}

// The question before anything is added.
extension OldKey {
    static let stay = "Cancel"
    var title: String { certain ? "A newer Recovery Key replaced this one" : "A newer Recovery Key may have replaced this one" }
    var go: String {
        let count = unread.away+unread.broken+unread.newer
        return count == 0 ? "Get My Accounts" : "Go On Without \(count == 1 ? "It" : "Them")"
    }
    func text(_ device: String,now: Date) -> String {
        var said = [connects ? "The newer one is in iCloud Keychain on this \(device). To connect, choose Cancel and then Connect."
            : "If another device has it, type that one: it is in Settings, under Recovery Key."]
        let away = unread.away
        if away > 0 {
            said.append("iCloud has not brought the file\(away == 1 ? "" : "s") of \(away == 1 ? "1 other device" : "\(away) other devices"). This key may open \(away == 1 ? "it" : "them") too. Check that this \(device) is online and try again later.")
        }
        if others > 0 {
            var line = "This key does not open the file\(others == 1 ? "" : "s") of \(others == 1 ? "1 other device" : "\(others) other devices")."
            if let newest {
                let calendar = Calendar.current
                let days = max(0,calendar.dateComponents([.day],from:calendar.startOfDay(for:newest),to:calendar.startOfDay(for:now)).day ?? 0)
                line += " The newest was changed \(days == 0 ? "today" : days == 1 ? "yesterday" : "\(days) days ago")."
            }
            if away > 0 { said.append(line) } else { said[0] += " "+line }
        }
        said += unread.words(device,waiting:false,startOver:!connects)
        said.append("You can still get the accounts that this one opens. It will not connect this \(device), and accounts you deleted since may come back. People are not brought. If you change one of them before you connect, the version in iCloud can replace your change.")
        return said.joined(separator:"\n\n")
    }
}

extension OldKey {
    // The one way from the key to the vault and to what the page says. So what nobody could read, and whether the page offers
    // Start Over, is never left out. Throws, and changes nothing, when iCloud was turned on meanwhile.
    func added(to body: VaultBody) throws -> (body: VaultBody, result: OldAccounts) {
        var (next,result) = try body.gaining(bodies)
        (result.unread,result.connects) = (unread,connects)
        return (next,result)
    }
}

extension VaultBody {
    // The accounts of the old files that are missing here: neither the ID nor the setup key is in the list or in the
    // Trash. Nothing else of those files comes along, and nothing here changes. Only for a vault where iCloud is off.
    // Such a vault forgets an account that was deleted for good, so that one can come back.
    func gaining(_ old: [SharedBody]) throws -> (body: VaultBody, result: OldAccounts) {
        guard sync == nil else { throw Problem("iCloud is on here now. Nothing was changed.") }
        let none = UUID(uuid:(0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0))
        // The newest version of each account, and its newest removal, over all files.
        var newest: [UUID:(account: Account,mark: Mark)] = [:], gone: [UUID:Mark] = [:]
        for file in old {
            for account in file.accounts {
                let mark = file.marks[account.id] ?? Mark(count:0,device:none)
                if newest[account.id].map({ $0.mark < mark }) ?? true { newest[account.id] = (account,mark) }
            }
            for (id,mark) in file.gone.merging(file.trash.mapValues(\.mark),uniquingKeysWith:max) { gone[id] = gone[id].map { max($0,mark) } ?? mark }
        }
        let live = newest.filter { id,found in gone[id].map { !(found.mark < $0) } ?? true }
        // Two that one file lists side by side with one setup key are two accounts. Otherwise a key is one account.
        var rows: [Data:Int] = [:]
        for file in old {
            for (key,all) in Dictionary(grouping:file.accounts.filter { live[$0.id] != nil },by:\.token.key) { rows[key] = max(rows[key] ?? 0,all.count) }
        }
        // As an import and a merge see it, another picture is not another version.
        func plain(_ account: Account) -> Account { var one = account; one.id = none; one.icon = nil; return one }
        let mine = accounts+trash.values.compactMap(\.account).sorted { $0.id.uuidString < $1.id.uuidString }
        var added: [Account] = [], other: [UUID:Account] = [:]
        for (account,_) in live.values.sorted(by:{ $0.mark != $1.mark ? $1.mark < $0.mark : $0.account.id.uuidString < $1.account.id.uuidString }) {
            let same = mine.filter { $0.id == account.id || $0.token.key == account.token.key }
            if let first = same.first(where:{ $0.id == account.id }) ?? same.first {
                if !same.contains(where:{ plain($0) == plain(account) }) { other[first.id] = first }
                continue
            }
            guard trash[account.id] == nil else { continue }
            let twins = added.indices.filter { added[$0].token.key == account.token.key }
            if twins.count < rows[account.token.key] ?? 1 { added.append(account) }
            else if let bare = twins.first(where:{ added[$0].icon == nil }) { added[bare].icon = account.icon }
        }
        added.sort { $0.id.uuidString < $1.id.uuidString }
        var result = OldAccounts()
        (result.accounts,result.left) = (Self.names(added),Self.names(Array(other.values)))
        guard !added.isEmpty else { return (self,result) }
        var next = self
        next.accounts = try checked(accounts+added)
        return (next,result)
    }
    // By site, with the user name where two of them have one site.
    private static func names(_ accounts: [Account]) -> [String] {
        let sites = Dictionary(grouping:accounts,by:\.site)
        return accounts.map { sites[$0.site]!.count > 1 && !$0.username.isEmpty ? "\($0.site) (\($0.username))" : $0.site }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}
