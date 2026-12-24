import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

struct Problem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var folded: String { folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")) }
    private static func unsafe(_ scalar: Unicode.Scalar) -> Bool {
        [.control, .format, .lineSeparator, .paragraphSeparator, .surrogate].contains(scalar.properties.generalCategory)
    }
    var safeLabel: Bool { utf8.count <= 1024 && !unicodeScalars.contains(where:Self.unsafe) }
    var displaySafe: String {
        if safeLabel { return self }
        var result = String(String.UnicodeScalarView(unicodeScalars.filter { !Self.unsafe($0) }))
        while result.utf8.count > 1024 { result.removeLast() }
        return result
    }
}

enum Algorithm: String, Codable, CaseIterable { case SHA1, SHA256, SHA512 }

struct Token: Codable, Hashable {
    var key: Data
    var algorithm: Algorithm = .SHA1
    var digits = 6
    var period = 30

    func validate() throws {
        guard (10...512).contains(key.count), (6...8).contains(digits), (5...300).contains(period)
        else { throw Problem("Expected a 10–512 byte secret, 6–8 digits and a 5–300 second period.") }
    }
    // RFC 6238. Compute both values from one time sample, including at rollover.
    func current(_ time: TimeInterval = Date().timeIntervalSince1970) -> (code: String, left: Int) {
        let seconds = UInt64(max(0, time))
        var counter = (seconds / UInt64(period)).bigEndian
        let message = withUnsafeBytes(of: &counter) { Data($0) }
        let secret = SymmetricKey(data: key)
        let mac: [UInt8]
        switch algorithm {
        case .SHA1: mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: secret))
        case .SHA256: mac = Array(HMAC<SHA256>.authenticationCode(for: message, using: secret))
        case .SHA512: mac = Array(HMAC<SHA512>.authenticationCode(for: message, using: secret))
        }
        let i = Int(mac.last! & 15)
        let number = mac[i..<(i+4)].reduce(UInt32(0)) { $0 << 8 | UInt32($1) } & 0x7fff_ffff
        return (String((String(repeating:"0", count: digits) + String(number)).suffix(digits)),
                period - Int(seconds % UInt64(period)))
    }

    static func decodeKey(_ input: String) throws -> Data {
        let bad = Problem("Invalid Base32 setup key. Use the original key, not a rotating code.")
        guard input.utf8.count <= 2048, input.utf8.allSatisfy({ $0 < 128 }) else { throw bad }
        let raw = input.uppercased().filter { !" -\t\r\n".contains($0) }
        let body = raw.prefix(while: { $0 != "=" })
        let padding = raw.dropFirst(body.count)
        guard padding.allSatisfy({ $0 == "=" }), padding.count < 8,
              padding.isEmpty || raw.count % 8 == 0, [0,2,4,5,7].contains(body.count % 8) else { throw bad }
        var out = Data(), bits = 0, buf = 0
        for c in body.utf8 {
            let v: Int
            switch c {
            case 65...90: v = Int(c) - 65
            case 50...55: v = Int(c) - 24
            default: throw bad
            }
            buf = (buf << 5) | v
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8(buf >> bits))
                buf &= (1 << bits) - 1
            }
        }
        // Leftover bits cannot affect the key. Some sites issue random Base32
        // text where they are not zero, so ignore them like other apps do.
        return out
    }
    static func enroll(_ input: String, algorithm: Algorithm, digits: Int, period: Int) throws -> (Token,String,String) {
        var name = "", user = ""
        var token = Token(key: Data(), algorithm: algorithm, digits: digits, period: period)
        let s = input.trimmed
        if s.lowercased().hasPrefix("otpauth:") {
            let bad = Problem("Expected an otpauth://totp link with one secret and valid settings. HOTP and push approvals aren't supported.")
            guard s.utf8.count <= 8192, let u = URLComponents(string:s),
                  u.host?.lowercased() == "totp", u.user == nil, u.password == nil, u.port == nil,
                  u.fragment == nil, u.path.hasPrefix("/") else { throw bad }
            var args: [String:String] = [:]
            for item in u.queryItems ?? [] {
                let field = item.name.lowercased()
                guard let value = item.value, args[field] == nil, !["counter","encoder"].contains(field) else { throw bad }
                args[field] = value
            }
            guard let key = args["secret"], let d = Int(args["digits"] ?? "6"),
                  let p = Int(args["period"] ?? "30"),
                  let a = Algorithm(rawValue:(args["algorithm"] ?? "SHA1").uppercased()) else { throw bad }
            let label = String(u.path.dropFirst()).split(separator:":",maxSplits:1,omittingEmptySubsequences:false)
            if label.count == 2 { name = String(label[0]).trimmed }
            if let issuer = args["issuer"] {
                // The issuer setting wins over the label prefix. Some sites write
                // spaces as "+". The form shows the name for review before saving.
                let encoded = u.percentEncodedQueryItems?.first { $0.name.lowercased() == "issuer" }?.value
                let spaced = encoded?.replacingOccurrences(of:"+",with:"%20").removingPercentEncoding ?? issuer
                let chosen = (name == issuer.trimmed ? issuer : spaced).trimmed
                if !chosen.isEmpty { name = chosen }
            }
            user = label.last.map { String($0).trimmed } ?? ""
            token = Token(key:try decodeKey(key), algorithm:a, digits:d, period:p)
        } else { token.key = try decodeKey(s) }
        try token.validate()
        return (token,name,user)
    }
}

func webHost(_ value: String, requireScheme: Bool = false) -> String? {
    let raw = value.trimmed
    // Ignore everything after the authority *before* applying length limits:
    // SSO redirects routinely have several kilobytes of query parameters.
    let remainder: Substring
    if raw.prefix(8).lowercased() == "https://" { remainder = raw.dropFirst(8) }
    else if raw.prefix(7).lowercased() == "http://" { remainder = raw.dropFirst(7) }
    else if requireScheme { return nil }
    else { remainder = raw[...] }
    let authority = String(remainder.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
    guard !authority.isEmpty, authority.safeLabel, !authority.contains("\\"),
          !authority.contains("%"), !authority.contains("@"), !authority.contains(" "),
          !authority.hasSuffix(":"), let u = URLComponents(string:"https://"+authority),
          u.user == nil, u.password == nil, u.path.isEmpty,
          u.port.map({ (0...65535).contains($0) }) ?? true,
          var host = u.url?.host?.lowercased(), host.utf8.count <= 253 else { return nil }
    if host.hasSuffix(".") { host.removeLast() }
    guard !host.isEmpty, !host.contains(".."), !host.hasPrefix(".") else { return nil }
    return host
}

// "www." names the same site as the name without it. People often type the
// address they know, www.example.com, while the sign-in page is on
// example.com or login.example.com. Matching only, never what is stored.
func siteRoot(_ host: String) -> String {
    guard host.hasPrefix("www."), host.dropFirst(4).contains(".") else { return host }
    return String(host.dropFirst(4))
}

// Where a site ends. The Public Suffix List in Suffixes.swift names the endings under
// which unrelated people get their own names, such as co.uk, github.io or
// herokuapp.com. Two names belong to one site only below such an ending, so a code
// saved for one person's page never ranks on another person's page beside it.
enum PublicSuffix {
    private static let rules = Set(suffixRules.split(separator:"\n").map(String.init))
    private static let hashes = Set(suffixRuleHashes.split(separator:"\n").compactMap { UInt64($0,radix:16) })

    // FNV-1a, 64 bits. The same function as in Design/suffixes.swift.
    static func hash(_ rule: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for byte in rule.utf8 { h = (h ^ UInt64(byte)) &* 0x100000001b3 }
        return h
    }
    private static func listed(_ rule: String) -> Bool { rules.contains(rule) || hashes.contains(hash(rule)) }

    // An IP address has no site around it. No top-level domain is all digits.
    static func isAddress(_ host: String) -> Bool {
        host.contains(":") || host.split(separator:".").last.map { $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) } ?? true
    }

    // The registrable domain: the public suffix and one name more, as in
    // mail.google.co.uk → google.co.uk. nil for an IP address, a single name such as
    // localhost, or a public suffix itself. The list's own algorithm: an exception
    // rule wins, then the rule with the most labels, then the default rule "*".
    static func site(_ host: String) -> String? {
        let name = host.lowercased()
        guard !isAddress(name) else { return nil }
        let labels = name.split(separator:".",omittingEmptySubsequences:false).map(String.init)
        guard labels.count >= 2, !labels.contains(where:\.isEmpty) else { return nil }
        func tail(_ from: Int) -> String { labels[from...].joined(separator:".") }
        var suffix = 1
        if let i = labels.indices.first(where:{ listed("!" + tail($0)) }) {
            suffix = labels.count - i - 1
        } else if let i = labels.indices.first(where:{ listed(tail($0)) || ($0 + 1 < labels.count && listed("*." + tail($0 + 1))) }) {
            suffix = labels.count - i
        }
        guard labels.count > suffix else { return nil }
        return labels.suffix(suffix + 1).joined(separator:".")
    }
}

// The order of the shortcut's list on a website, best first. Custom login URLs rank
// above every plain address (LoginMatch.rank on top of `custom`). Then the address
// itself, then the names it sits under, nearest first, then the other names of the
// same site, all with one rank.
enum SiteRank {
    static let custom = 10_000, exact = 10_000, parent = 1_000, sibling = 100

    // How close an address saved in an account is to the website's, both without
    // "www.". 0 when it is another site. On mail.google.com: mail.google.com, then
    // google.com, then myaccount.google.com; never google.co.uk or google.com.evil.net.
    static func of(saved: String, on current: String) -> Int {
        if saved == current { return exact }
        guard let site = PublicSuffix.site(current), saved == site || saved.hasSuffix("." + site) else { return 0 }
        guard current.hasSuffix("." + saved) else { return sibling }
        return parent + saved.split(separator:".").count
    }
}

// A comparison key, never a destination. Only a manually entered key may
// be stored. The browser's path stays in memory for this picker invocation.
struct LoginMatch {
    let host: String
    let path: String
    var key: String { host + path }

    init?(_ input: String) {
        let raw = String(input.trimmed.prefix { $0 != "?" && $0 != "#" })
        guard raw.safeLabel, !raw.contains("\\"), !raw.contains(" "),
              let hostname = webHost(raw) else { return nil }
        let lower = raw.lowercased()
        let absolute = lower.hasPrefix("http://") || lower.hasPrefix("https://") ? raw : "https://" + raw
        guard let parsed = URLComponents(string:absolute), parsed.user == nil, parsed.password == nil,
              parsed.query == nil, parsed.fragment == nil else { return nil }
        var route = parsed.percentEncodedPath
        while route.last == "/" { route.removeLast() }
        for part in route.split(separator:"/",omittingEmptySubsequences:false) {
            guard let decoded = String(part).removingPercentEncoding, decoded.safeLabel,
                  decoded != ".", decoded != "..", !decoded.contains("/"), !decoded.contains("\\") else { return nil }
        }
        guard (hostname + route).safeLabel else { return nil }
        self.host = hostname
        self.path = route
    }

    static func fromField(_ value: String) throws -> String? {
        guard !value.trimmed.isEmpty else { return nil }
        guard let result = LoginMatch(value) else {
            throw Problem("Use a hostname or an HTTP(S) login URL without credentials, such as login.example.com/team.")
        }
        return result.key
    }

    func rank(on current: String, path active: String) -> Int {
        guard siteRoot(host) == siteRoot(current) else { return 0 }
        if path.isEmpty { return 3 }
        if active == path { return 2048 }
        if active.hasPrefix(path + "/") { return 4 + path.utf8.count }
        return 0
    }
}

// This value follows the picker into the add form. It can never hold a tab URL.
struct EnrollmentSite {
    let host: String?
    let hasAccounts: Bool
    var title: String { hasAccounts ? "Add another code" : "Add code" }
    init(host: String?, accounts: [Account], path: String = "") {
        let sanitized = host.flatMap { webHost($0) }
        self.host = sanitized
        self.hasAccounts = sanitized.map { current in
            accounts.contains { $0.matchRank(host:current,path:path) > 0 }
        } ?? false
    }
    func savedHost(_ field: String) throws -> String {
        if field.trimmed.isEmpty && host == nil { return "" }
        guard let value = webHost(field) else {
            throw Problem("Enter the sign-in hostname, such as login.example.com.")
        }
        return value
    }
}

// Existing 1.x records may contain manually entered URLs. Keep their original
// parsing rules so a tighter enrollment policy cannot invalidate a whole vault.
private func storedAccountHost(_ value: String) -> String? {
    let raw = value.trimmed
    guard !raw.isEmpty, raw.safeLabel, !raw.contains("\\"), !raw.contains(" ") else { return nil }
    let url = raw.contains("://") ? raw : "https://" + raw
    guard let u = URLComponents(string:url), let scheme = u.scheme?.lowercased(),
          ["http","https"].contains(scheme), u.user == nil, u.password == nil,
          var host = u.url?.host?.lowercased(), !host.isEmpty else { return nil }
    if host.hasSuffix(".") { host.removeLast() }
    guard !host.isEmpty, !host.contains(".."), !host.hasPrefix(".") else { return nil }
    return host
}

struct Account: Codable, Identifiable, Hashable {
    var id = UUID()
    var site: String
    var username: String
    var url: String
    var tags: String
    var notes: String
    var token: Token
    var customLoginURL: String? = nil
    // A small PNG. Optional, so vaults and backups from before 1.4 still open.
    var icon: Data? = nil
    static let iconLimit = 100_000
    var label: String { [site,username,tags].filter { !$0.isEmpty }.joined(separator:"  ·  ") }
    var host: String? { storedAccountHost(url) }
    func validate() throws {
        guard !site.trimmed.isEmpty, [site,username,url,tags,notes].allSatisfy({ $0.safeLabel }) else {
            throw Problem("Include a site name. Each field can have up to 1,024 UTF-8 bytes and no control characters.")
        }
        if !url.isEmpty && host == nil { throw Problem("Use an HTTP(S) URL or a hostname without embedded credentials.") }
        if let login = customLoginURL, try LoginMatch.fromField(login) != login {
            throw Problem("Invalid saved login match.")
        }
        try token.validate()
    }
    // Rules for data already saved: only what keeps codes computable and text
    // safe to display. URL parsing can change between macOS versions, so it
    // is checked when details are entered, never when a vault is opened.
    func validateStored() throws {
        guard !site.trimmed.isEmpty, [site,username,url,tags,notes,customLoginURL ?? ""].allSatisfy({ $0.safeLabel }) else {
            throw Problem("An account contains text that cannot be displayed safely.")
        }
        try token.validate()
    }
    func repaired() -> Account {
        var copy = self
        copy.site = site.displaySafe
        if copy.site.trimmed.isEmpty { copy.site = "Unnamed account" }
        copy.username = username.displaySafe
        copy.url = url.displaySafe
        copy.tags = tags.displaySafe
        copy.notes = notes.displaySafe
        copy.customLoginURL = customLoginURL?.displaySafe
        if (icon?.count ?? 0) > Self.iconLimit { copy.icon = nil }
        return copy
    }
    // A custom login URL matches only its own host. The site address also matches
    // the names around it, ranked by SiteRank.
    func matchRank(host active: String,path: String) -> Int {
        if let login = customLoginURL, let custom = LoginMatch(login) {
            let match = custom.rank(on:active,path:path)
            if match > 0 { return SiteRank.custom + match }
        }
        guard let saved = host else { return 0 }
        if saved == active { return SiteRank.exact + 1 }
        return SiteRank.of(saved:siteRoot(saved),on:siteRoot(active))
    }
}

func matches(_ accounts: [Account], query: String = "", host: String? = nil, path: String = "") -> [Account] {
    let terms = query.folded.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    var hits: [(rank:Int,score:Int,account:Account)] = []
    for a in accounts {
        let rank = host.map { a.matchRank(host:$0,path:path) } ?? 0
        if host != nil && rank == 0 { continue }
        var fields = [a.site,a.username,a.url,a.tags,a.notes].map { $0.folded }
        if let login = a.customLoginURL {
            fields.append(login.folded)
            if let decoded = login.removingPercentEncoding { fields.append(decoded.folded) }
        }
        guard terms.allSatisfy({ term in fields.contains { $0.contains(term) } }) else { continue }
        var score = 0
        for t in terms {
            score += fields.contains(t) ? 5 : fields.contains(where:{ $0.hasPrefix(t) }) ? 2 : 1
        }
        hits.append((rank,score,a))
    }
    return hits.sorted {
        if $0.rank != $1.rank { return $0.rank > $1.rank }
        if $0.score != $1.score { return $0.score > $1.score }
        return $0.account.label.localizedStandardCompare($1.account.label) == .orderedAscending
    }.map { $0.account }
}

func checked(_ entries: [Account]) throws -> [Account] {
    guard entries.count <= 5000, Set(entries.map(\.id)).count == entries.count else {
        throw Problem("Too many accounts or duplicate record IDs.")
    }
    for e in entries { try e.validateStored() }
    return entries
}

// Preserve local data. An account whose setup key is here is the same one, whatever was edited since, as when adding
// by hand. Of the incoming ones, identical records come once and different versions both.
func merge(_ incoming: [Account], into local: [Account]) throws -> [Account] {
    let here = Set(local.map(\.token.key))
    var result = local
    var ids = Set(local.map(\.id))
    var index: [Data:[Account]] = [:]
    for var e in incoming where !here.contains(e.token.key) {
        if index[e.token.key]?.contains(where:{ a in
            var copy = e
            copy.id = a.id
            copy.icon = a.icon   // a different picture is not a different account
            return copy == a
        }) == true { continue }
        if ids.contains(e.id) { e.id = UUID() }
        ids.insert(e.id)
        index[e.token.key,default:[]].append(e)
        result.append(e)
    }
    return try checked(result)
}
