import CryptoKit
import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#endif
import Security

// Sharing one account with a person (2.7). Shared by the Mac and the iPhone app. No server: everything travels as a file
// through any way the person likes (Messages, Mail, AirDrop, Files), and only the receiver's own devices can open it.
//
// The parts
//   - Each device has two keys in its Secure Enclave, made on first use: a P-256 KeyAgreement key that receives, and a
//     P-256 Signing key that signs. Their private halves never leave the chip; the handles are kept in this device's own
//     Keychain, never in iCloud Keychain (ShareKeyStore). The access rule is in DeviceVault.shareAccess().
//   - A card (Card): the owner's name and, for each of their devices, its two public keys, signed by one of those devices.
//     Nothing else about the devices: no names, no kinds, so nobody learns what devices another person has. A device knows the owner's other devices through their iCloud files (SharedBody.sharing.own).
//   - People (SharingBook.people): kept beside the vault in people.v1 and in every iCloud file, merged by stamp like
//     accounts, so all the owner's devices have the same list. A person's name is the owner's own label and no card
//     update ever changes it.
//   - A share file (ShareFile): one account, sealed for every device of one person. Per device an ephemeral P-256 key,
//     ECDH with the device's KeyAgreement key, HKDF-SHA256, and AES-GCM over one content key that all of them share. The
//     header binds the version, the share ID, the sender's name, the time made and the deadline (made + 5 minutes), and
//     the sending device signs the whole file. It opens until the deadline, with 2 minutes of slack for clocks, once.
//
// The API for the screens (iPhone in iOS/App, Mac in its own lane). All of it is pure apart from ShareDevice:
//   ShareDevice.live                      this device's keys (ShareKeys.swift; nil where the Keychain cannot be used, as in a build from source)
//   Sharing.myCard(body,me:,now:)         the owner's card, signed here. Makes the keys on first use and records them in
//                                         the body (own), so the next iCloud send tells the other devices
//   Card(text:) / Card(file:)             a card read from a QR code or a .touchotp-card file; its signature is checked
//   card.text, card.file, card.words      for the QR code, for the file, and the 6 words both screens show
//   body.sharing.check(card)              .new, .same(id), .update(id) (signed by a key already trusted: no words) or
//                                         .words(id?) (unknown signer: the 6 words first)
//   Sharing.add(card,proven:,in:,stamp:)  saves or updates the person. proven: scanned nearby, or the owner confirmed the words
//   Sharing.rename / remove / name        the owner's label of a person, removing one, the owner's own name on the card
//   Sharing.seal(account,for:,in:,me:,now:)   the .touchotp-share file for every device of that person
//   ShareFile.open(file,me:,book:,now:)   a share opened here, or a ShareRefusal that says why not (refusal.words(...))
//   Sharing.take(received,into:,now:)     adds the account and remembers the share ID, so no device of the owner takes it twice
//   ShareRules                            the 5 minutes, the slack, the file names and type identifiers

enum ShareRules {
    static let life = 300                   // a share opens until 5 minutes after it was made
    static let slack = 120                  // the clocks of two devices may differ by this much
    static let remembered = 30*86_400       // a share ID that was used is kept this long, also on a device with a slow clock
    static let iconLimit = 32_000           // a larger picture stays at home; the receiver fetches it again
    static let devicesLimit = 16
    static let fileLimit = 1 << 20
    // A time that any arithmetic here can take without overflowing: 1970 to about the year 36812.
    static func sensible(_ time: Int) -> Bool { time >= 0 && time < 1 << 40 }
    static let cardType = "com.rapidcrush.touchotp.card", shareType = "com.rapidcrush.touchotp.share"
    static let cardExtension = "touchotp-card", shareExtension = "touchotp-share"
    static let qrPrefix = "touchotp-card:"
    // Never the site: the name shows in the previews of Messages and Mail. Each file has a folder of its own, so no number is needed.
    static let shareFileName = "TouchOTP Share.touchotp-share"
    // A name the owner gives: one line of 1 to 40 characters, as a device name.
    static func tidy(_ typed: String) -> String? { DeviceName.tidy(typed) }
    static let longest = DeviceName.longest
    static let nameProblem = "Give a name of 1 to \(longest) characters."
}

// The public halves of one device's sharing keys. Nothing secret, and nothing that says what the device is: an earlier
// card's device name is ignored when it is read.
struct DeviceKeys: Codable, Hashable, Sendable {
    var agree: Data             // P-256 KeyAgreement, X9.63 (65 bytes)
    var sign: Data              // P-256 Signing, X9.63 (65 bytes)
    var agreeKey: P256.KeyAgreement.PublicKey? { try? P256.KeyAgreement.PublicKey(x963Representation:agree) }
    var signKey: P256.Signing.PublicKey? { try? P256.Signing.PublicKey(x963Representation:sign) }
    var valid: Bool { agree.count == 65 && sign.count == 65 && agreeKey != nil && signKey != nil }
    // A stable order, so two lists of the same devices are equal.
    static func sorted(_ all: [DeviceKeys]) -> [DeviceKeys] { all.sorted { $0.agree.base64EncodedString() < $1.agree.base64EncodedString() } }
}

// A person the owner shares with.
struct Person: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String            // the owner's own label: prefilled from the card, editable, never changed by a card
    var cardName: String        // what the person called themselves on their last card
    var devices: [DeviceKeys]
    var stamp: Mark             // the last change, of any device of the owner; the higher wins in a merge
    var removed = false         // kept without devices, so a device that still has the person does not bring them back
    var cardMade: Int? = nil    // when their newest card here was made, by their clock. nil: a record from before 2.7 kept it
    func holds(sign key: Data) -> Bool { !removed && devices.contains { $0.sign == key } }
    func overlaps(_ card: Card) -> Bool { !removed && devices.contains { d in card.devices.contains { $0.agree == d.agree || $0.sign == d.sign } } }
}

// The owner's own name on their card, with the stamp of its last change.
struct OwnName: Codable, Equatable, Sendable {
    var name: String
    var stamp: Mark
}

// Everything about sharing that a vault keeps. In people.v1 beside the vault (see DeviceVault), and without `siblings`
// in this device's iCloud file, where the owner's other devices read it.
struct SharingBook: Equatable, Sendable {
    var own: DeviceKeys? = nil              // this device's public keys. Never taken from another device
    var siblings: [DeviceKeys] = []         // the owner's other devices, from their iCloud files. Never sent
    var me: OwnName? = nil
    var people: [UUID:Person] = [:]
    var taken: [UUID:Int] = [:]             // share IDs that were added here or on another device of the owner, and their deadlines
    var isEmpty: Bool { own == nil && siblings.isEmpty && me == nil && people.isEmpty && taken.isEmpty }
    // The people to show, by name.
    var list: [Person] { people.values.filter { !$0.removed }.sorted { a,b in
        let order = a.name.localizedStandardCompare(b.name)
        return order == .orderedSame ? a.id.uuidString < b.id.uuidString : order == .orderedAscending
    } }
    var highest: Int { max(me?.stamp.count ?? 0,people.values.map(\.stamp.count).max() ?? 0) }
    func stamp(_ device: UUID) -> Mark { Mark(count:highest+1,device:device) }
    // Who signed with this key, among the people: only when exactly one person holds it. Never chosen by name or order.
    func person(signedBy key: Data) -> Person? {
        let holders = people.values.filter { $0.holds(sign:key) }
        return holders.count == 1 ? holders.first : nil
    }
    // Everyone in People who has any key of this card.
    func overlapping(_ card: Card) -> [Person] { people.values.filter { $0.overlaps(card) } }
    // The owner's devices as far as this one knows: itself first.
    var mine: [DeviceKeys] { (own.map { [$0] } ?? [])+siblings.filter { $0.agree != own?.agree } }

    // The same on every device of the owner, in any order. Removed people stay as a mark.
    func merged(with others: [SharingBook],now: Int) -> SharingBook {
        var next = self
        for other in others {
            if let theirs = other.me, next.me.map({ $0.stamp < theirs.stamp }) ?? true { next.me = theirs }
            for (id,person) in other.people where next.people[id].map({ $0.stamp < person.stamp }) ?? true { next.people[id] = person }
            for (id,until) in other.taken { next.taken[id] = max(next.taken[id] ?? until,until) }
        }
        // The owner's other devices, as their files say now. Without any file nothing is known, and the last list stays.
        if !others.isEmpty {
            var seen = Set<Data>()
            next.siblings = DeviceKeys.sorted(others.compactMap(\.own).filter { $0.valid && $0.agree != own?.agree && seen.insert($0.agree).inserted })
        }
        next.taken = next.taken.filter { !Trash.sensible(now) || !ShareRules.sensible($0.value) || now <= $0.value+ShareRules.remembered }
        return next
    }
    // What goes into this device's iCloud file: its keys, and nothing that only this device needs.
    var sent: SharingBook? {
        var copy = self
        copy.siblings = []
        return copy.isEmpty ? nil : copy
    }

    // .new: no key of it is in People. .same and .update: signed by a key trusted for exactly that person, no key of anybody
    // else on it, and (for .update) made later than the card already kept. .words(id): theirs, but not newer, so the 6 words
    // first. .words(nil): it has keys of somebody in People without being their signed update, and it can never be added.
    enum CardCheck: Equatable { case new, same(UUID), update(UUID), words(UUID?) }
    // A key that is trusted for a person vouches for the others on their card (a new phone, an old one that went).
    func check(_ card: Card) -> CardCheck {
        let near = overlapping(card)
        if let known = person(signedBy:card.signerKeys.sign), near.allSatisfy({ $0.id == known.id }) {
            let sameKeys = DeviceKeys.sorted(known.devices) == DeviceKeys.sorted(card.devices)
            if sameKeys && known.cardName == card.name { return .same(known.id) }
            return card.made > (known.cardMade ?? Int.min) ? .update(known.id) : .words(known.id)
        }
        return near.isEmpty ? .new : .words(nil)
    }
}

// Earlier versions skip `sharing` in an iCloud file. A strange record never costs the others.
extension SharingBook: Codable {
    private enum Key: String, CodingKey { case own, siblings, me, people, taken }
    private struct Record<T: Decodable>: Decodable {
        var value: T?
        init(from d: Decoder) { value = try? T(from:d) }
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy:Key.self)
        own = (try? c.decode(DeviceKeys.self,forKey:.own)).flatMap { $0.valid ? $0 : nil }
        siblings = ((try? c.decode([Record<DeviceKeys>].self,forKey:.siblings)) ?? []).compactMap(\.value).filter(\.valid)
        me = (try? c.decode(OwnName.self,forKey:.me)).flatMap { DeviceName.tidy($0.name) == $0.name ? $0 : nil }
        let found = ((try? c.decode([Record<Person>].self,forKey:.people)) ?? []).compactMap(\.value)
        people = Dictionary(found.filter { $0.removed || (!$0.devices.isEmpty && $0.devices.allSatisfy(\.valid) && DeviceName.tidy($0.name) == $0.name) }.map { ($0.id,$0) },
                            uniquingKeysWith:{ $0.stamp < $1.stamp ? $1 : $0 })
        taken = (try? c.decode([UUID:Int].self,forKey:.taken)) ?? [:]
    }
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy:Key.self)
        try c.encodeIfPresent(own,forKey:.own)
        if !siblings.isEmpty { try c.encode(siblings,forKey:.siblings) }
        try c.encodeIfPresent(me,forKey:.me)
        if !people.isEmpty { try c.encode(people.values.sorted { $0.id.uuidString < $1.id.uuidString },forKey:.people) }
        if !taken.isEmpty { try c.encode(taken,forKey:.taken) }
    }
}

// The owner's card. `body` is exactly what was signed, so reading it again needs no agreement on how JSON is written.
struct Card: Equatable, Sendable {
    let name: String
    let devices: [DeviceKeys]
    let made: Int
    let signer: Int                 // which of the devices signed
    let body: Data
    let signature: Data
    static let magic = Data("TouchOTP/card/1".utf8)
    var signerKeys: DeviceKeys { devices[signer] }
    private struct Body: Codable { var version = 1; var name: String; var devices: [DeviceKeys]; var made: Int }

    static func make(name: String,devices: [DeviceKeys],signer: DeviceKeys,made: Int,sign: (Data) throws -> Data) throws -> Card {
        guard let name = ShareRules.tidy(name) else { throw Problem(ShareRules.nameProblem) }
        let all = DeviceKeys.sorted(devices)
        guard !all.isEmpty, all.count <= ShareRules.devicesLimit, all.allSatisfy(\.valid), let at = all.firstIndex(of:signer) else {
            throw Problem("Your card could not be made. Nothing was changed.")
        }
        let body = try JSONEncoder().encode(Body(name:name,devices:all,made:made))
        let card = try Card(body:body,signer:at,signature:sign(magic+body))
        return card
    }
    // Checks everything, the signature last. Throws for anything that is not a whole, signed card.
    private init(body: Data,signer: Int,signature: Data) throws {
        let bad = Problem("This is not a TouchOTP card, or it was changed. Ask for a new one.")
        guard body.count <= 16_384, let read = try? JSONDecoder().decode(Body.self,from:body), read.version == 1,
              ShareRules.tidy(read.name) == read.name, !read.devices.isEmpty, read.devices.count <= ShareRules.devicesLimit,
              read.devices.allSatisfy(\.valid), Set(read.devices.map(\.agree)).count == read.devices.count,
              Set(read.devices.map(\.sign)).count == read.devices.count, Set(read.devices.map(\.agree)).isDisjoint(with:read.devices.map(\.sign)),
              read.devices.indices.contains(signer), let key = read.devices[signer].signKey,
              let mark = try? P256.Signing.ECDSASignature(rawRepresentation:signature),
              key.isValidSignature(mark,for:Self.magic+body) else { throw bad }
        (name,devices,made,self.signer,self.body,self.signature) = (read.name,read.devices,read.made,signer,body,signature)
    }
    // For the QR code and inside the file: the body, the signer and the signature, each in URL-safe Base64.
    var text: String { Self.qrPrefix+[body.base64URL,String(signer),signature.base64URL].joined(separator:".") }
    var file: Data { Data((text+"\n").utf8) }
    static let qrPrefix = ShareRules.qrPrefix
    init(text: String) throws {
        let bad = Problem("This is not a TouchOTP card. Ask for a new one.")
        var plain = text.trimmed
        guard plain.utf8.count <= 32_768, plain.lowercased().hasPrefix(Self.qrPrefix) else { throw bad }
        plain.removeFirst(Self.qrPrefix.count)
        let parts = plain.split(separator:".",omittingEmptySubsequences:false)
        guard parts.count == 3, let body = Data(base64URL:String(parts[0])), let signer = Int(parts[1]), let signature = Data(base64URL:String(parts[2])) else { throw bad }
        try self.init(body:body,signer:signer,signature:signature)
    }
    init(file: Data) throws {
        guard file.count <= ShareRules.fileLimit, let text = String(data:file,encoding:.utf8) else { throw Problem("This is not a TouchOTP card. Ask for a new one.") }
        try self.init(text:text)
    }
    // The one card among what a camera sees, or nil.
    static func found(_ codes: [String?]) -> Card? {
        let cards = codes.compactMap { $0.flatMap { try? Card(text:$0) } }
        return codes.count == 1 ? cards.first : nil
    }
    var words: [String] { get throws { try CardWords.of(devices) } }
}

// The 6 words: from every key on the card, through a slow derivation, so that making a second card with the same words is
// expensive. Both screens find the same words for the same keys, and different words for different ones.
enum CardWords {
    static let rounds = 100_000
    static func of(_ devices: [DeviceKeys],rounds: Int = rounds) throws -> [String] {
        let failed = Problem("The 6 words could not be made. Nothing was added.")
        guard rounds > 0, !devices.isEmpty else { throw failed }
        var keys = Data()
        for d in DeviceKeys.sorted(devices) { keys += d.agree+d.sign }
        let salt = [UInt8](Data("TouchOTP/words/1".utf8))
        var out = [UInt8](repeating:0,count:8)
        #if canImport(CommonCrypto)
        let status = keys.withUnsafeBytes { raw in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),raw.bindMemory(to:CChar.self).baseAddress,keys.count,salt,salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),UInt32(rounds),&out,out.count)
        }
        guard status == kCCSuccess else { throw failed }
        #else
        throw failed
        #endif
        // 6 times 9 bits: 54 of the 64.
        let number = out.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return (0..<6).map { cardWordList[Int((number >> UInt64(55-9*$0)) & 511)] }
    }
}

// One account as it travels: never the notes or tags, which may say more than the sender meant to give.
struct SharedAccount: Codable, Equatable, Sendable {
    var site: String
    var username: String
    var url: String
    var token: Token
    var icon: Data?
    init(_ a: Account) {
        (site,username,url,token) = (a.site,a.username,a.url,a.token)
        icon = (a.icon?.count ?? 0) <= ShareRules.iconLimit ? a.icon : nil
    }
    var account: Account { Account(site:site,username:username,url:url,tags:"",notes:"",token:token,icon:icon) }
}

// What a share says before it is opened, and what binds it.
struct ShareHead: Codable, Equatable, Sendable {
    struct Slot: Codable, Equatable, Sendable {
        var device: Data        // the receiving device's KeyAgreement key
        var once: Data          // the ephemeral key's public half
        var key: Data           // the content key, sealed for that device
    }
    var version = 1
    var id: UUID
    var from: String            // the sender's own name
    var made: Int
    var until: Int              // made + 5 minutes
    var signer: Data            // the sending device's Signing key
    var to: [Slot]
    // Binds the version, the share ID, the sender's name, the time made and the deadline into each sealed content key.
    var core: Data {
        var d = ShareFile.magic
        func add(_ part: Data) { var n = UInt32(part.count).bigEndian; d += Data(bytes:&n,count:4); d += part }
        add(Data("\(version)".utf8)); add(Data(id.uuidString.utf8)); add(Data(from.utf8)); add(Data("\(made)".utf8)); add(Data("\(until)".utf8))
        return d
    }
}

// What came out of a share file that opens here.
struct ReceivedShare: Equatable, Sendable {
    let id: UUID
    let account: Account        // with an ID of its own
    let sender: String          // the owner's label of the person who sent it, or the name they gave
    let known: Bool             // the sending device belongs to someone in People
    let made: Int, until: Int
}

// Why a share does not open. Nothing was changed.
enum ShareRefusal: Error, Equatable {
    case notShare                       // not a share file of TouchOTP
    case changed                        // it was changed after it was made
    case otherDevice(String)            // made for another device, or for one this device was before. Sender
    case ended(Int,String)              // expired: after the deadline and the slack. Deadline, sender
    case early(String)                  // made later than this clock says, beyond the slack
    case taken                          // added already, here or on another device of the owner
    case unreadable(String)             // the sealed account cannot be used
    func words(at zone: TimeZone = .current,now: Int = Int(Date().timeIntervalSince1970)) -> (title: String,text: String) {
        switch self {
        case .notShare: return ("This is not a share","This file is not a TouchOTP share. Nothing was added.")
        case .changed: return ("This share was changed","It was changed after it was made, so TouchOTP does not open it. Ask the sender to share it again.")
        case .otherDevice(let who): return ("This share is for another device","This was shared with your old device. Ask \(who) to share it again.")
        case .ended(let until,let who): return ("This share has expired","This share expired \(Self.time(until,zone,now)). Ask \(who) to share it again.")
        case .early(let who): return ("Check the time","This share was made at a time that is still ahead on this device. Check the date and time here, then ask \(who) to share it again.")
        case .taken: return ("Already added","You added this share before, on this device or another one. It opens only once.")
        case .unreadable(let who): return ("This share cannot be used","This version of TouchOTP cannot read the account in it. Ask \(who) to share it again.")
        }
    }
    // "at 3:41 PM" today, "on Dec 20 at 3:41 PM" on another day.
    private static func time(_ at: Int,_ zone: TimeZone,_ now: Int) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier:"en_US_POSIX")
        f.timeZone = zone
        var days = Calendar(identifier:.gregorian)
        days.timeZone = zone
        let date = Date(timeIntervalSince1970:TimeInterval(at))
        f.dateFormat = "h:mm a"
        let clock = f.string(from:date)
        if days.isDate(date,inSameDayAs:Date(timeIntervalSince1970:TimeInterval(now))) { return "at \(clock)" }
        f.dateFormat = "MMM d"
        return "on \(f.string(from:date)) at \(clock)"
    }
}

enum ShareFile {
    static let magic = Data("TouchOTP/share/1\n".utf8)
    private static let info = Data("TouchOTP/share/1".utf8)
    private struct Outer: Codable { var head: Data; var box: Data; var sig: Data }

    // One account for these devices. The sending device signs the whole file.
    static func seal(_ account: Account,to devices: [DeviceKeys],from name: String,id: UUID = UUID(),made: Int,me: ShareDevice) throws -> Data {
        guard !devices.isEmpty, devices.count <= ShareRules.devicesLimit, devices.allSatisfy(\.valid) else { throw Problem("This person has no device to share with. Add them again.") }
        guard let handles = try me.handles(create:true) else { throw Problem(PeopleShareWords.noKeys) }
        let content = SymmetricKey(size:.bits256)
        var head = ShareHead(id:id,from:ShareRules.tidy(name) ?? "TouchOTP",made:made,until:made+ShareRules.life,signer:handles.signKey,to:[])
        var clear = content.withUnsafeBytes { Data($0) }
        defer { clear.resetBytes(in:0..<clear.count) }
        for device in DeviceKeys.sorted(devices) {
            guard let peer = device.agreeKey else { throw Problem("This person has a device that cannot receive. Add them again.") }
            let once = P256.KeyAgreement.PrivateKey()
            let wrap = try once.sharedSecretFromKeyAgreement(with:peer).hkdfDerivedSymmetricKey(using:SHA256.self,salt:once.publicKey.x963Representation+device.agree,
                                                                                               sharedInfo:info,outputByteCount:32)
            guard let key = try AES.GCM.seal(clear,using:wrap,authenticating:head.core).combined else { throw Problem("The share could not be sealed. Nothing was sent.") }
            head.to.append(ShareHead.Slot(device:device.agree,once:once.publicKey.x963Representation,key:key))
        }
        let headBytes = try JSONEncoder().encode(head)
        var plain = try JSONEncoder().encode(SharedAccount(account))
        defer { plain.resetBytes(in:0..<plain.count) }
        guard let box = try AES.GCM.seal(plain,using:content,authenticating:magic+headBytes).combined else { throw Problem("The share could not be sealed. Nothing was sent.") }
        let signature = try me.sign(magic+headBytes+box)
        let file = magic+(try JSONEncoder().encode(Outer(head:headBytes,box:box,sig:signature)))
        guard file.count <= ShareRules.fileLimit else { throw Problem("This account is too large to share. Remove its picture and try again.") }
        return file
    }

    // The header, read and signed, without opening anything.
    static func head(_ file: Data) throws -> (head: ShareHead,outer: (head: Data,box: Data)) {
        guard file.count <= ShareRules.fileLimit, file.starts(with:magic),
              let outer = try? JSONDecoder().decode(Outer.self,from:file.dropFirst(magic.count)) else { throw ShareRefusal.notShare }
        guard let head = try? JSONDecoder().decode(ShareHead.self,from:outer.head), head.version == 1,
              ShareRules.sensible(head.made), ShareRules.sensible(head.until), head.until &- head.made == ShareRules.life,
              let key = try? P256.Signing.PublicKey(x963Representation:head.signer),
              let mark = try? P256.Signing.ECDSASignature(rawRepresentation:outer.sig),
              key.isValidSignature(mark,for:magic+outer.head+outer.box) else { throw ShareRefusal.changed }
        return (head,(outer.head,outer.box))
    }

    // Opens on one of the devices it was sealed for, before its deadline, and once for all the owner's devices.
    static func open(_ file: Data,me: ShareDevice,book: SharingBook,now: Int) throws -> ReceivedShare {
        let (head,outer) = try head(file)
        // Somebody in People by the key that signed, or unknown: then never a bare name, which could be any label in People.
        let known = book.person(signedBy:head.signer)
        let sender = known?.name ?? "Unknown sender, says it is \(ShareRules.tidy(head.from) ?? "nobody") (key \(fingerprint(head.signer)))"
        let asked = known?.name ?? "the sender"
        if book.taken[head.id] != nil { throw ShareRefusal.taken }
        guard let handles = try me.handles(create:false), let slot = head.to.first(where:{ $0.device == handles.agreeKey }) else {
            throw ShareRefusal.otherDevice(asked)
        }
        // Both times are in range (head), so nothing here can overflow. A clock out of range decides nothing in the share's favor.
        guard ShareRules.sensible(now) else { throw ShareRefusal.ended(head.until,asked) }
        if now > head.until+ShareRules.slack { throw ShareRefusal.ended(head.until,asked) }
        if head.made > now+ShareRules.slack { throw ShareRefusal.early(asked) }
        guard let once = try? P256.KeyAgreement.PublicKey(x963Representation:slot.once) else { throw ShareRefusal.changed }
        let wrap = try me.agree(once).hkdfDerivedSymmetricKey(using:SHA256.self,salt:slot.once+slot.device,sharedInfo:info,outputByteCount:32)
        guard var clear = try? AES.GCM.open(AES.GCM.SealedBox(combined:slot.key),using:wrap,authenticating:head.core), clear.count == 32 else { throw ShareRefusal.changed }
        let content = SymmetricKey(data:clear)
        clear.resetBytes(in:0..<clear.count)
        guard var plain = try? AES.GCM.open(AES.GCM.SealedBox(combined:outer.box),using:content,authenticating:magic+outer.head) else { throw ShareRefusal.changed }
        defer { plain.resetBytes(in:0..<plain.count) }
        guard let shared = try? JSONDecoder().decode(SharedAccount.self,from:plain) else { throw ShareRefusal.unreadable(asked) }
        let account = shared.account.repaired()
        guard (try? account.validateStored()) != nil else { throw ShareRefusal.unreadable(asked) }
        return ReceivedShare(id:head.id,account:account,sender:sender,known:known != nil,made:head.made,until:head.until)
    }
    // Eight hex digits of the key that signed, in two groups, so two unknown senders can be told apart.
    static func fingerprint(_ key: Data) -> String {
        let hex = SHA256.hash(data:key).prefix(4).map { String(format:"%02X",$0) }.joined()
        return hex.prefix(4)+" "+hex.suffix(4)
    }
    // A share file or a card, by its first bytes.
    static func isShare(_ file: Data) -> Bool { file.starts(with:magic) }
    static func isCard(_ file: Data) -> Bool { file.count <= ShareRules.fileLimit && (String(data:file.prefix(Card.qrPrefix.count),encoding:.utf8)?.lowercased() == Card.qrPrefix) }
}

// The changes to a vault that sharing makes. Each returns the next body; the caller writes it as any other change.
enum Sharing {
    // This device's keys in the body. Makes them on first use when `create`.
    static func adopt(_ body: VaultBody,me: ShareDevice,create: Bool) throws -> VaultBody {
        guard let handles = try me.handles(create:create) else { return body }
        let keys = DeviceKeys(agree:handles.agreeKey,sign:handles.signKey)
        var next = body
        if next.sharing.own != keys { next.sharing.own = keys }
        return next
    }
    // The owner's card, signed by this device, with every device of the owner that this one knows.
    static func myCard(_ body: VaultBody,me: ShareDevice,now: Int) throws -> (card: Card,body: VaultBody) {
        guard let name = body.sharing.me?.name else { throw Problem("Choose the name people see first.") }
        let next = try adopt(body,me:me,create:true)
        guard let own = next.sharing.own else { throw Problem("Your card could not be made. Nothing was changed.") }
        let card = try Card.make(name:name,devices:next.sharing.mine,signer:own,made:now) { try me.sign($0) }
        return (card,next)
    }
    static func name(_ typed: String,in body: VaultBody) throws -> VaultBody {
        guard let name = ShareRules.tidy(typed) else { throw Problem(ShareRules.nameProblem) }
        guard body.sharing.me?.name != name else { return body }
        var next = body
        next.sharing.me = OwnName(name:name,stamp:body.sharing.stamp(device(body)))
        return next
    }
    // Saves or updates the person on the card. `proven`: it was scanned nearby, or the owner confirmed the 6 words. Without
    // that only a card signed by a key already trusted for that person counts.
    // `name`: the owner's own label for a new person, prefilled from the card. A person already in People keeps theirs.
    static func add(_ card: Card,proven: Bool,name: String? = nil,in body: VaultBody) throws -> (body: VaultBody,person: UUID) {
        if card.devices.contains(where:{ d in body.sharing.mine.contains { $0.agree == d.agree || $0.sign == d.sign } }) {
            throw Problem("This is your own card. Show it to the person you want to share with.")
        }
        var next = body
        let stamp = body.sharing.stamp(device(body))
        func update(_ id: UUID) -> (body: VaultBody,person: UUID) {
            next.sharing.people[id]?.devices = card.devices
            next.sharing.people[id]?.cardName = card.name
            next.sharing.people[id]?.cardMade = card.made
            next.sharing.people[id]?.stamp = stamp
            return (next,id)
        }
        switch body.sharing.check(card) {
        case .same(let id): return (body,id)
        case .update(let id): return update(id)
        case .words(let id?):
            guard proven else { throw Problem("Check the 6 words with this person first.") }
            return update(id)
        case .words(nil):
            // Keys of somebody in People, and not their signed update: it may be meant to take their place.
            let names = body.sharing.overlapping(card).map(\.name).sorted().joined(separator:", ")
            throw Problem(PeopleShareWords.overlap(names))
        case .new:
            guard proven else { throw Problem("Check the 6 words with this person first.") }
            if let name, ShareRules.tidy(name) == nil { throw Problem(ShareRules.nameProblem) }
            let person = Person(id:UUID(),name:name.flatMap(ShareRules.tidy) ?? card.name,cardName:card.name,devices:card.devices,stamp:stamp,cardMade:card.made)
            next.sharing.people[person.id] = person
            return (next,person.id)
        }
    }
    static func rename(_ id: UUID,to typed: String,in body: VaultBody) throws -> VaultBody {
        guard let name = ShareRules.tidy(typed) else { throw Problem(ShareRules.nameProblem) }
        guard let person = body.sharing.people[id], !person.removed else { throw Problem("This person is not in People anymore.") }
        guard person.name != name else { return body }
        var next = body
        next.sharing.people[id]?.name = name
        next.sharing.people[id]?.stamp = body.sharing.stamp(device(body))
        return next
    }
    static func remove(_ id: UUID,in body: VaultBody) -> VaultBody {
        guard let person = body.sharing.people[id], !person.removed else { return body }
        var next = body
        next.sharing.people[id] = Person(id:id,name:person.name,cardName:person.cardName,devices:[],stamp:body.sharing.stamp(device(body)),removed:true)
        return next
    }
    // The file for every device of one person. Nothing in the vault changes, except this device's keys on first use.
    static func seal(_ account: UUID,for person: UUID,in body: VaultBody,me: ShareDevice,now: Int) throws -> (file: Data,body: VaultBody) {
        guard let entry = body.accounts.first(where:{ $0.id == account }) else { throw Problem("This account is not in your list anymore.") }
        guard let to = body.sharing.people[person], !to.removed else { throw Problem("This person is not in People anymore.") }
        guard let name = body.sharing.me?.name else { throw Problem("Choose the name people see first.") }
        let next = try adopt(body,me:me,create:true)
        return (try ShareFile.seal(entry,to:to.devices,from:name,made:now,me:me),next)
    }
    // Adds what was opened, and remembers the share so that no device of the owner adds it again.
    static func take(_ received: ReceivedShare,into body: VaultBody,now: Int,from first: Int = 1) throws -> VaultBody {
        guard body.sharing.taken[received.id] == nil else { throw ShareRefusal.taken }
        guard !body.accounts.contains(where:{ $0.token.key == received.account.token.key }) else {
            throw Problem("This account is already in TouchOTP. Open it to make changes.")
        }
        var next = Sync.change(body,to:try checked(body.accounts+[received.account]),now:now,from:first)
        next.sharing.taken[received.id] = received.until
        return next
    }
    private static func device(_ body: VaultBody) -> UUID { body.sync?.device ?? UUID(uuid:(0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)) }
}

// This device's sharing keys. Tests bring a stand-in chip and store, so nothing here asks anybody or touches the Secure Enclave.
struct ShareHandles: Codable, Equatable, Sendable {
    var agree: Data             // the handle of the KeyAgreement key in the chip, useless to every other chip
    var sign: Data              // the handle of the Signing key
    var agreeKey: Data          // their public halves, X9.63
    var signKey: Data
}
struct ShareChip: Sendable {
    var make: @Sendable () throws -> ShareHandles
    var agree: @Sendable (_ handle: Data,_ peer: P256.KeyAgreement.PublicKey) throws -> SharedSecret
    var sign: @Sendable (_ handle: Data,_ message: Data) throws -> Data         // a raw 64-byte signature
}
struct ShareKeyStore: Sendable {
    var load: @Sendable () throws -> ShareHandles?
    var save: @Sendable (ShareHandles) throws -> Void
}
final class ShareDevice: @unchecked Sendable {
    private let chip: ShareChip, store: ShareKeyStore, lock = NSLock()
    init(chip: ShareChip,store: ShareKeyStore) { self.chip = chip; self.store = store }
    // nil: none yet, and none was to be made.
    func handles(create: Bool) throws -> ShareHandles? {
        try lock.withLock {
            if let found = try store.load() { return found }
            guard create else { return nil }
            let made = try chip.make()
            try store.save(made)
            return made
        }
    }
    func sign(_ message: Data) throws -> Data {
        guard let h = try handles(create:true) else { throw Problem("This device cannot share right now.") }
        return try chip.sign(h.sign,message)
    }
    func agree(_ peer: P256.KeyAgreement.PublicKey) throws -> SharedSecret {
        guard let h = try handles(create:false) else { throw ShareRefusal.otherDevice("the sender") }
        return try chip.agree(h.agree,peer)
    }
}

// A chip in software: for tests and the simulator, which has no Secure Enclave. The handle is the private key itself.
extension ShareChip {
    static func software(seed: Data? = nil) -> ShareChip {
        ShareChip(make:{
            let agree = seed.flatMap { try? P256.KeyAgreement.PrivateKey(rawRepresentation:Data(SHA256.hash(data:$0+Data("agree".utf8)))) } ?? P256.KeyAgreement.PrivateKey()
            let sign = seed.flatMap { try? P256.Signing.PrivateKey(rawRepresentation:Data(SHA256.hash(data:$0+Data("sign".utf8)))) } ?? P256.Signing.PrivateKey()
            return ShareHandles(agree:agree.rawRepresentation,sign:sign.rawRepresentation,agreeKey:agree.publicKey.x963Representation,signKey:sign.publicKey.x963Representation)
        },agree:{ handle,peer in try P256.KeyAgreement.PrivateKey(rawRepresentation:handle).sharedSecretFromKeyAgreement(with:peer) },
          sign:{ handle,message in try P256.Signing.PrivateKey(rawRepresentation:handle).signature(for:message).rawRepresentation })
    }
}
extension ShareKeyStore {
    static func memory() -> ShareKeyStore {
        final class Box: @unchecked Sendable { let lock = NSLock(); var value: ShareHandles? }
        let box = Box()
        return ShareKeyStore(load:{ box.lock.withLock { box.value } },save:{ v in box.lock.withLock { box.value = v } })
    }
}

extension Data {
    var base64URL: String { base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"") }
    init?(base64URL text: String) {
        var plain = text.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        guard plain.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "/") }) else { return nil }
        while plain.count % 4 != 0 { plain += "=" }
        self.init(base64Encoded:plain)
    }
}

// For a page that shows a problem in its own words.
extension ShareRefusal: LocalizedError {
    var errorDescription: String? { words().text }
}

enum PeopleShareWords {
    static let noKeys = "This device cannot share right now. Nothing was sent."
    static func overlap(_ names: String) -> String {
        "This card has keys that belong to \(names) in your People, so it was not added. If it is really theirs, remove them first, then add the card again."
    }
}
