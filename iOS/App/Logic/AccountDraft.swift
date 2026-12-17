import Foundation

// What is in the account form. Making an account from it never changes it, so
// whatever goes wrong, everything typed is still there.
struct AccountDraft: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case typed              // the person gives the key
        case read(Token)        // from a QR code or a setup link
        case stored(Account)    // an edit. Its key is never shown
    }
    struct Details: Equatable, Sendable { var site = "", username = "", url = "", login = "", tags = "", notes = "" }
    static let periods = [15,20,30,45,60,90,120,180,300]

    let source: Source
    private let start: Details
    var details: Details
    var key = "", algorithm = Algorithm.SHA1, digits = 6, period = 30

    private init(_ source: Source,_ details: Details) {
        self.source = source
        self.details = details
        start = details
    }
    init(key: String = "") {
        self.init(.typed,Details())
        self.key = key
    }
    init(link: String) throws {
        // The first one has the better words for what is wrong with a link.
        let (token,name,user) = try Token.enroll(link,algorithm:.SHA1,digits:6,period:30)
        _ = try QRCodec.validatedLink([link.trimmed])
        self.init(.read(token),Details(site:name,username:user))
    }
    init(editing account: Account) {
        self.init(.stored(account),Details(site:account.site,username:account.username,url:account.url,
                                           login:account.customLoginURL ?? "",tags:account.tags,notes:account.notes))
    }

    var isTyped: Bool { source == .typed }
    var isEdit: Bool { if case .stored = source { return true } else { return false } }
    var changed: Bool { details != start || !key.isEmpty }
    // True when leaving the form would lose something. A scan alone counts: some
    // websites show their QR code only once.
    var hasWork: Bool { if case .read = source { return true } else { return changed } }
    private var keyIsLink: Bool { key.trimmed.lowercased().hasPrefix("otpauth:") }

    // A link in the key field brings the names along. What is typed already stays.
    mutating func readKey() {
        guard isTyped, keyIsLink, let (_,name,user) = try? Token.enroll(ScanReading.tidy(key),algorithm:.SHA1,digits:6,period:30) else { return }
        if details.site.trimmed.isEmpty, name.safeLabel { details.site = name }
        if details.username.trimmed.isEmpty, user.safeLabel { details.username = user }
    }

    // The account as it would be saved, or the reason why it cannot be.
    func account() throws -> Account {
        var entry: Account
        switch source {
        case .stored(let old): entry = old      // the ID, the key and the icon stay
        case .read(let token): entry = Account(site:start.site,username:start.username,url:"",tags:"",notes:"",token:token)
        case .typed:
            if details.site.trimmed.isEmpty && !keyIsLink { throw Problem(Self.noSite) }
            guard !key.trimmed.isEmpty else { throw Problem("Enter the setup key. The website shows it next to its QR code.") }
            let (token,name,user) = try Token.enroll(ScanReading.tidy(key),algorithm:algorithm,digits:digits,period:period)
            entry = Account(site:name,username:user,url:"",tags:"",notes:"",token:token)
        }
        // Only what the person changed. Older accounts may hold text that today's
        // rules would write differently, and that is not the form's business.
        let fields: [(KeyPath<Details,String>,WritableKeyPath<Account,String>)] =
            [(\.site,\.site),(\.username,\.username),(\.url,\.url),(\.tags,\.tags),(\.notes,\.notes)]
        for (typed,saved) in fields where details[keyPath:typed] != start[keyPath:typed] {
            entry[keyPath:saved] = Self.line(details[keyPath:typed])
        }
        if details.login != start.login { entry.customLoginURL = try LoginMatch.fromField(Self.line(details.login)) }
        guard !entry.site.trimmed.isEmpty else { throw Problem(Self.noSite) }
        try entry.validate()
        return entry
    }
    private static let noSite = "Enter the site name."

    // What to look for in the vault and what to write there. A website icon that
    // arrived while the form was open is no conflict. Anything else is, and the
    // vault refuses it.
    func edit(of current: Account?) throws -> (old: Account,new: Account)? {
        guard case .stored(let old) = source else { return nil }
        var new = try account()
        guard let current = current, old.icon == nil else { return (old,new) }
        var same = old
        same.icon = current.icon
        guard same == current else { return (old,new) }
        new.icon = current.icon
        return (current,new)
    }

    // True when the trouble is in a field that the closed "More" part hides.
    var troubleInMore: Bool {
        let rest = Account(site:"x",username:"",url:Self.line(details.url),tags:Self.line(details.tags),notes:Self.line(details.notes),
                           token:Token(key:Data(count:20)))
        do { try rest.validate(); _ = try LoginMatch.fromField(Self.line(details.login)); return false } catch { return true }
    }
    // Every field is one line, as on the Mac.
    private static func line(_ text: String) -> String { text.split(whereSeparator:\.isNewline).joined(separator:" ").trimmed }
}
