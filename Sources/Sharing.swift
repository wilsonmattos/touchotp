import CryptoKit
import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#endif
import Security

// Sharing one account with a person (2.7, and 2.7.1: the sender's card in every share, adding each other both ways).
// Shared by the Mac and the iPhone app. No server: everything travels as a file through any way the person likes
// (Messages, Mail, AirDrop, Files), and only the receiver's own devices can open it.
//
// The parts
//   - Each device has two keys in its Secure Enclave, made on first use: a P-256 KeyAgreement key that receives, and a
//     P-256 Signing key that signs. Their private halves never leave the chip; the handles are kept in this device's own
//     Keychain, never in iCloud Keychain (ShareKeyStore). The access rule is in DeviceVault.shareAccess().
//   - A card (Card): the owner's name and, for each of their devices, its two public keys, signed by one of those devices.
//     Nothing else about the devices: no names, no kinds, so nobody learns what devices another person has. A device knows
//     the owner's other devices through their iCloud files (SharedBody.sharing.own). A reply card (2.7.1) also carries
//     `answers`: the digest (Card.digest, SHA-256 of the signed bytes) of the card it answers, signed inside it. Cards
//     stay version 1, so 2.7.0 reads a reply as a plain card.
//   - People (SharingBook.people): kept beside the vault in people.v1 and in every iCloud file, merged by stamp like
//     accounts, so all the owner's devices have the same list. A person's name is the owner's own label and no card
//     update ever changes it. SharingBook.cards: the digests of the owner's own cards from the last 30 days (the newest 64),
//     merged across the owner's devices, so a reply to a card made on the iPhone is known on the Mac too.
//   - A share file (ShareFile): one account, sealed for every device of one person. Per device an ephemeral P-256 key,
//     ECDH with the device's KeyAgreement key, HKDF-SHA256, and AES-GCM over one content key that all of them share. The
//     header binds the version, the share ID, the sender's name, the time made and the deadline (made + 24 hours), and
//     the sending device signs the whole file. It opens until the deadline, with 2 minutes of slack for clocks, once.
//     A share from 2.7.4 or earlier has a deadline of 5 minutes, which is kept. Those versions refuse a longer one.
//     Since 2.7.1 the sealed content also holds the sender's card, so only the receiver sees it; a file whose card is not
//     signed by the device that signed the share is refused (.changed). 2.7.0 skips the card; a 2.7.0 share has none.
//
// The 6 words
//   - A card checked by itself: from every key on it (Card.words), the same words as 2.7.0.
//   - A card and its reply: from both whole cards (CardWords.of(answered:reply:)), so one call verifies both owners, and
//     the words change when either card changes. The owner who made the reply shows reply.words(answering:original); the
//     owner who gets the reply shows book.words(for:reply). A reply to a card this owner never made (or no longer
//     remembers) is a plain card: book.words(for:) then gives its own words, which never match the replier's screen.
//
// The API for the screens (iPhone in iOS/App, Mac in its own lane). All of it is pure apart from ShareDevice.
// "body" is the vault body; every function that returns one expects the caller to save it.
//   ShareDevice.live                      this device's keys (ShareKeys.swift; nil where the Keychain cannot be used, as in a build from source)
//   Sharing.myCard(body,me:,now:)         the owner's card, signed here. Makes the keys on first use and records them in
//                                         the body (own), and remembers the card (cards), so a reply to it is recognized.
//                                         Shows the same card again for up to 7 days while the keys and name stay (latest)
//   Card(text:) / Card(file:)             a card read from a QR code or a .touchotp-card file; its signature is checked
//   card.text, card.file, card.digest     for the QR code, for the file, and what a reply names
//   card.answers                          nil for a plain card; the digest of the answered card for a reply
//   body.sharing.check(card,now:)         .new, .same(id), .update(id) (signed by a key already trusted: no words) or
//                                         .words(id?) (unknown signer, or dated past now: the 6 words first; nil: can never
//                                         be added). now: this device's clock, the current time when left out
//   body.sharing.answered(card)           the digest of the owner's own card this one answers, or nil (a plain card)
//   body.sharing.words(for: card)         the 6 words to show for a card that came from a distance: from both cards for a
//                                         reply to one of the owner's cards, from the card alone otherwise. Slow (PBKDF2):
//                                         call it off the main thread, as card.words
//   body.sharing.canAnswer(card)          offer "Send Your Card Back": not a reply to the owner's card, not their own card,
//                                         not one that can never be added
//   Sharing.reply(to:card,in:,me:,now:)   the owner's card that answers `card`, signed here and remembered; send its .file.
//                                         Then show reply.words(answering:card), and on a match Sharing.add(card,proven:true)
//   Sharing.add(card,proven:,name:,in:,now:)  saves or updates the person. proven: scanned nearby, or the owner confirmed the
//                                         words (either kind). The same call for a card and for a reply
//   Sharing.rename / remove / name        the owner's label of a person, removing one, the owner's own name on the card
//   Sharing.seal(account,for:,in:,me:,now:)   the .touchotp-share file for every device of that person, with the owner's
//                                         card inside (remembered like myCard's)
//   Sharing.open(file,in:,me:,now:)       a share opened here, and the next body: a card signed by a key already trusted
//                                         for that person (.update) is applied at once, the owner's label kept. Throws a
//                                         ShareRefusal that says why not (refusal.words(...)). ShareFile.open is the same
//                                         without changing the body
//   received.card, .cardCheck             the sender's card (nil from 2.7.0) and its check when opened. Only an .update
//                                         changes People (Sharing.open); a share never offers to add its sender, because
//                                         the sender has no screen with the 6 words. Nothing is added by taking the share
//   Sharing.take(received,into:,now:)     adds the account and remembers the share ID, so no device of the owner takes it twice
//   ShareRules                            the 24 hours, the 5 minutes of the sender's copy, the slack, the file names and type identifiers
//
// Mutual adding, from a distance (ISA F23):
//   1. Ann sends her card (Sharing.myCard, or the card inside a share). Her devices remember it.
//   2. Ben opens it. canAnswer: he sends his card back (Sharing.reply) and sees reply.words(answering:annsCard).
//   3. Ann opens Ben's reply. answered(reply) is her card's digest, so words(for:reply) are the same 6 words.
//   4. On one call both read the words; each confirms, and each calls Sharing.add(theOtherCard,proven:true).

enum ShareRules {
    static let life = 86_400                // a share opens until 24 hours after it was made
    static let copyKept = 300               // the sender's own copy of the file is erased after 5 minutes at the latest
    static let slack = 120                  // the clocks of two devices may differ by this much
    static let remembered = 30*86_400       // a share ID that was used is kept this long, also on a device with a slow clock
    static let iconLimit = 32_000           // a larger picture stays at home; the receiver fetches it again
    static let devicesLimit = 16
    static let cardsKept = 64              // the owner's newest cards that a reply may answer, each for `remembered`
    static let cardReused = 7*86_400        // a device shows and shares the same card this long while its keys and name stay,
                                            // so sharing adds no new card to remember, and a reply has 23 days or more left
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
    func overlaps(_ other: Person) -> Bool { !removed && !other.removed && devices.contains { d in other.devices.contains { $0.agree == d.agree || $0.sign == d.sign } } }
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
    var cards: [String:Int] = [:]           // the owner's own cards (Card.digest, URL-safe Base64) made here or on another device
                                            // of the owner, and when: a reply card may answer one of these (2.7.1)
    var latest: String? = nil               // the newest plain card this device made (Card.text), to show and share again. Never sent
    var isEmpty: Bool { own == nil && siblings.isEmpty && me == nil && people.isEmpty && taken.isEmpty && cards.isEmpty && latest == nil }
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
            for (digest,made) in other.cards { next.cards[digest] = max(next.cards[digest] ?? made,made) }
        }
        // The owner's other devices, as their files say now. Without any file nothing is known, and the last list stays.
        if !others.isEmpty {
            var seen = Set<Data>()
            next.siblings = DeviceKeys.sorted(others.compactMap(\.own).filter { $0.valid && $0.agree != own?.agree && seen.insert($0.agree).inserted })
        }
        next.taken = next.taken.filter { !Trash.sensible(now) || !ShareRules.sensible($0.value) || now <= $0.value+ShareRules.remembered }
        next.cards = Self.pruned(next.cards,now:now)
        return next.folded()
    }
    // One person under one record. Two devices of the owner that add the same person before they sync make two records with
    // the same keys; then no key has exactly one holder, a share from that person looks unknown, and their next card is
    // refused. Records that share any key fold into the one with the lowest ID, the same on every device:
    //   - its keys are the keys every record of the group has. Never the union: a card added on one device before it
    //     synced must not attach somebody else's keys to a person trusted on another (F22: no card carries another
    //     person's keys). The person's next card, signed by a kept key, adds the rest without the words;
    //   - its card name and date are those of the oldest card, so that next card counts as newer;
    //   - its label is the one with the highest stamp, and its stamp is one above that, so this record wins every merge;
    //   - the others become removed marks with that stamp, so an older copy cannot bring them back.
    // A group with no key common to all is left as it is: nothing says whose keys those are.
    func folded() -> SharingBook {
        let live = people.values.filter { !$0.removed }.sorted { $0.id.uuidString < $1.id.uuidString }
        guard live.count > 1 else { return self }
        var parent = Array(live.indices)
        func root(_ i: Int) -> Int { var at = i; while parent[at] != at { at = parent[at] }; return at }
        for i in live.indices {
            for j in live.indices where j > i && live[i].overlaps(live[j]) {
                let (a,b) = (root(i),root(j))
                parent[max(a,b)] = min(a,b)
            }
        }
        var next = self
        for group in Dictionary(grouping:live.indices,by:root).values.map({ $0.sorted().map { live[$0] } }) where group.count > 1 {
            let common = group.dropFirst().reduce(Set(group[0].devices)) { $0.intersection($1.devices) }
            guard !common.isEmpty else { continue }
            let keeper = group[0]       // the lowest ID: the group is in ID order
            let labelled = group.max { $0.stamp != $1.stamp ? $0.stamp < $1.stamp : $0.id.uuidString > $1.id.uuidString }!
            let oldest = group.min { ($0.cardMade ?? Int.min) != ($1.cardMade ?? Int.min) ? ($0.cardMade ?? Int.min) < ($1.cardMade ?? Int.min) : $0.id.uuidString < $1.id.uuidString }!
            let stamp = Mark(count:labelled.stamp.count+1,device:labelled.stamp.device)
            next.people[keeper.id] = Person(id:keeper.id,name:labelled.name,cardName:oldest.cardName,devices:DeviceKeys.sorted(Array(common)),stamp:stamp,cardMade:oldest.cardMade)
            for person in group.dropFirst() {
                next.people[person.id] = Person(id:person.id,name:person.name,cardName:person.cardName,devices:[],stamp:stamp,removed:true)
            }
        }
        return next
    }
    // The owner's own card, remembered so that a reply to it is known as one, on every device of the owner.
    func noting(_ card: Card,now: Int) -> SharingBook {
        var next = self
        next.cards[card.digest.base64URL] = card.made
        next.cards = Self.pruned(next.cards,now:now)
        if card.answers == nil, card.signerKeys == own { next.latest = card.text }
        return next
    }
    // This device's newest plain card, when it can be shown again: signed here, with every device of the owner and the
    // owner's name as they are now, made at most 7 days ago and not in the future, and still remembered for replies.
    func reusable(now: Int) -> Card? {
        guard let text = latest, let card = try? Card(text:text), let own, card.signerKeys == own, card.answers == nil,
              card.name == me?.name, DeviceKeys.sorted(card.devices) == DeviceKeys.sorted(mine),
              ShareRules.sensible(now), card.made <= now+ShareRules.slack, now-card.made <= ShareRules.cardReused,
              cards[card.digest.base64URL] != nil else { return nil }
        return card
    }
    // Within the 30 days (a clock out of range forgets nothing), and only the newest, the same on every device.
    private static func pruned(_ cards: [String:Int],now: Int) -> [String:Int] {
        let recent = cards.filter { !Trash.sensible(now) || !ShareRules.sensible($0.value) || $0.value+ShareRules.remembered >= now }
        guard recent.count > ShareRules.cardsKept else { return recent }
        let newest = recent.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(ShareRules.cardsKept)
        return Dictionary(uniqueKeysWithValues:newest.map { ($0.key,$0.value) })
    }

    // A reply card that answers one of the owner's own cards: the digest of that card. nil for every other card, which is
    // then a plain card, whatever it says it answers.
    func answered(_ card: Card) -> Data? {
        guard let digest = card.answers, cards[digest.base64URL] != nil else { return nil }
        return digest
    }
    // The 6 words for a card that came from a distance: from both cards when it answers one of the owner's own cards (one
    // call then verifies both ways), from its keys alone otherwise, as in 2.7.0.
    func words(for card: Card) throws -> [String] {
        if let digest = answered(card) { return try CardWords.of(answered:digest,reply:card) }
        return try card.words
    }
    // Whether the owner may send their own card back to answer this one: not a reply to one of theirs (that one is
    // checked with the words from both cards), not their own card, and not one that can never be added.
    func canAnswer(_ card: Card) -> Bool {
        answered(card) == nil && !isMine(card) && check(card) != .words(nil)
    }
    // A card that has a key of one of the owner's own devices.
    func isMine(_ card: Card) -> Bool { card.devices.contains { d in mine.contains { $0.agree == d.agree || $0.sign == d.sign } } }
    // What goes into this device's iCloud file: its keys, and nothing that only this device needs.
    var sent: SharingBook? {
        var copy = self
        copy.siblings = []
        copy.latest = nil
        return copy.isEmpty ? nil : copy
    }

    // .new: no key of it is in People. .same and .update: signed by a key trusted for exactly that person, no key of anybody
    // else on it, and (for .update) made later than the card already kept. .words(id): theirs, but not newer, so the 6 words
    // first. .words(nil): it has keys of somebody in People without being their signed update, and it can never be added.
    enum CardCheck: Equatable { case new, same(UUID), update(UUID), words(UUID?) }
    // A key that is trusted for a person vouches for the others on their card (a new phone, an old one that went).
    // `now`: this device's clock. A card dated beyond it (and the slack) never updates anybody silently, so a signer cannot
    // date a card far ahead and block every later update; a kept date beyond it counts as unknown.
    func check(_ card: Card,now: Int = Int(Date().timeIntervalSince1970)) -> CardCheck {
        let near = overlapping(card)
        if let known = person(signedBy:card.signerKeys.sign), near.allSatisfy({ $0.id == known.id }) {
            let sameKeys = DeviceKeys.sorted(known.devices) == DeviceKeys.sorted(card.devices)
            if sameKeys && known.cardName == card.name { return .same(known.id) }
            guard ShareRules.sensible(now), card.made <= now+ShareRules.slack else { return .words(known.id) }
            let kept = known.cardMade.flatMap { $0 <= now+ShareRules.slack ? $0 : nil } ?? Int.min
            return card.made > kept ? .update(known.id) : .words(known.id)
        }
        return near.isEmpty ? .new : .words(nil)
    }
}

// Earlier versions skip `sharing` in an iCloud file. A strange record never costs the others.
extension SharingBook: Codable {
    private enum Key: String, CodingKey { case own, siblings, me, people, taken, cards, latest }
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
        people = SharingBook(people:people).folded().people        // a list from before the fold, as written by 2.7.0
        taken = (try? c.decode([UUID:Int].self,forKey:.taken)) ?? [:]
        // Only the one spelling this device writes: a digest under another spelling would be a second key for the same card.
        cards = ((try? c.decode([String:Int].self,forKey:.cards)) ?? [:]).filter { key,_ in
            Data(base64URL:key).map { $0.count == 32 && $0.base64URL == key } ?? false
        }
        latest = (try? c.decode(String.self,forKey:.latest)).flatMap { (try? Card(text:$0)) != nil ? $0 : nil }
    }
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy:Key.self)
        try c.encodeIfPresent(own,forKey:.own)
        if !siblings.isEmpty { try c.encode(siblings,forKey:.siblings) }
        try c.encodeIfPresent(me,forKey:.me)
        if !people.isEmpty { try c.encode(people.values.sorted { $0.id.uuidString < $1.id.uuidString },forKey:.people) }
        if !taken.isEmpty { try c.encode(taken,forKey:.taken) }
        if !cards.isEmpty { try c.encode(cards,forKey:.cards) }
        try c.encodeIfPresent(latest,forKey:.latest)
    }
}

// The owner's card. `body` is exactly what was signed, so reading it again needs no agreement on how JSON is written.
struct Card: Equatable, Sendable {
    let name: String
    let devices: [DeviceKeys]
    let made: Int
    let signer: Int                 // which of the devices signed
    let answers: Data?              // a reply card (2.7.1): the digest of the card it answers, signed inside it. nil: a plain card
    let body: Data
    let signature: Data
    static let magic = Data("TouchOTP/card/1".utf8)
    var signerKeys: DeviceKeys { devices[signer] }
    // Version 1 still: 2.7.0 reads a reply card as a plain card, as it skips `answers`, and a plain card has no `answers` at all.
    private struct Body: Codable { var version = 1; var name: String; var devices: [DeviceKeys]; var made: Int; var answers: Data? = nil }
    // What names a card: a reply carries this of the card it answers. Over exactly the signed bytes.
    var digest: Data { Data(SHA256.hash(data:Self.magic+body)) }

    static func make(name: String,devices: [DeviceKeys],signer: DeviceKeys,made: Int,answers: Data? = nil,sign: (Data) throws -> Data) throws -> Card {
        guard let name = ShareRules.tidy(name) else { throw Problem(ShareRules.nameProblem) }
        let all = DeviceKeys.sorted(devices)
        guard !all.isEmpty, all.count <= ShareRules.devicesLimit, all.allSatisfy(\.valid), let at = all.firstIndex(of:signer),
              answers.map({ $0.count == 32 }) ?? true else {
            throw Problem("Your card could not be made. Nothing was changed.")
        }
        let body = try JSONEncoder().encode(Body(name:name,devices:all,made:made,answers:answers))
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
              read.answers.map({ $0.count == 32 }) ?? true, ShareRules.sensible(read.made),
              read.devices.indices.contains(signer), let key = read.devices[signer].signKey,
              let mark = try? P256.Signing.ECDSASignature(rawRepresentation:signature),
              key.isValidSignature(mark,for:Self.magic+body) else { throw bad }
        (name,devices,made,self.signer,answers,self.body,self.signature) = (read.name,read.devices,read.made,signer,read.answers,body,signature)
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
    // The 6 words of this card alone, from its keys: a card checked by itself, as in 2.7.0.
    var words: [String] { get throws { try CardWords.of(devices) } }
    // The 6 words of this reply and the card it answers, on the screen of the owner who made the reply.
    func words(answering original: Card) throws -> [String] {
        guard answers == original.digest else { throw Problem("This card does not answer that one. Nothing was added.") }
        return try CardWords.of(answered:original.digest,reply:self)
    }
}

// The 6 words: from every key on the card, through a slow derivation, so that making a second card with the same words is
// expensive. Both screens find the same words for the same keys, and different words for different ones.
enum CardWords {
    static let rounds = 100_000
    private static let failed = Problem("The 6 words could not be made. Nothing was added.")
    // One card: every key on it. Never change this: 2.7.0 shows the same words for the same card.
    static func of(_ devices: [DeviceKeys],rounds: Int = rounds) throws -> [String] {
        guard !devices.isEmpty else { throw failed }
        var keys = Data()
        for d in DeviceKeys.sorted(devices) { keys += d.agree+d.sign }
        return try derive(keys,salt:"TouchOTP/words/1",rounds:rounds)
    }
    // A card and the reply that answers it: both whole cards, in that order, so the words change when either one does,
    // and nothing can move from one card to the other. Both owners find the same words; the reply must name the card.
    static func of(answered digest: Data,reply: Card,rounds: Int = rounds) throws -> [String] {
        guard digest.count == 32, reply.answers == digest else { throw failed }
        return try derive(digest+reply.digest,salt:"TouchOTP/words/2",rounds:rounds)
    }
    private static func derive(_ keys: Data,salt text: String,rounds: Int) throws -> [String] {
        guard rounds > 0, !keys.isEmpty else { throw failed }
        let salt = [UInt8](Data(text.utf8))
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

// What a share seals: the account, and since 2.7.1 the sender's card beside its fields. 2.7.0 reads the account and skips
// the card; a share from 2.7.0 has none.
private struct ShareContent: Codable {
    var account: SharedAccount
    var card: String?
    private enum Key: String, CodingKey { case card }
    init(account: SharedAccount,card: String?) { (self.account,self.card) = (account,card) }
    init(from d: Decoder) throws {
        account = try SharedAccount(from:d)
        card = try d.container(keyedBy:Key.self).decodeIfPresent(String.self,forKey:.card)
    }
    func encode(to e: Encoder) throws {
        try account.encode(to:e)
        var c = e.container(keyedBy:Key.self)
        try c.encodeIfPresent(card,forKey:.card)
    }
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
    var until: Int              // made + 24 hours. Up to 2.7.4: made + 5 minutes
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
    let card: Card?             // the sender's card, signed by the device that signed the share. nil: a share from 2.7.0
    let cardCheck: SharingBook.CardCheck?   // that card against People when the share opened. Sharing.open has already
                                            // applied an .update. Nobody is ever added from a share: its sender has no
                                            // screen with the 6 words, so they could not be checked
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

    // One account for these devices, with `card` sealed beside it. The sending device signs the whole file. `card` must be
    // signed by this device or the receiver refuses the file: Sharing.seal makes it so. nil makes a share as 2.7.0 did.
    static func seal(_ account: Account,to devices: [DeviceKeys],from name: String,card: Card?,id: UUID = UUID(),made: Int,me: ShareDevice) throws -> Data {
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
        var plain = try JSONEncoder().encode(ShareContent(account:SharedAccount(account),card:card?.text))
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
        // Any limit up to the 24 hours, such as the 5 minutes of 2.7.4 and earlier. Never none, and never a longer one.
        guard let head = try? JSONDecoder().decode(ShareHead.self,from:outer.head), head.version == 1,
              ShareRules.sensible(head.made), ShareRules.sensible(head.until), (1...ShareRules.life).contains(head.until &- head.made),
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
        guard let content = try? JSONDecoder().decode(ShareContent.self,from:plain) else { throw ShareRefusal.unreadable(asked) }
        // The sender's card: whole, and signed by the very device that signed the share, or the file is not theirs as made.
        var card: Card?
        if let text = content.card {
            guard let read = try? Card(text:text), read.signerKeys.sign == head.signer else { throw ShareRefusal.changed }
            card = read
        }
        let account = content.account.account.repaired()
        guard (try? account.validateStored()) != nil else { throw ShareRefusal.unreadable(asked) }
        return ReceivedShare(id:head.id,account:account,sender:sender,known:known != nil,made:head.made,until:head.until,
                             card:card,cardCheck:card.map { book.check($0,now:now) })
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
    // Every card made is remembered in the body (SharingBook.cards), so a reply to it is known on all the owner's devices.
    // While this device's keys, the owner's other devices and name stay the same, the card of up to 7 days ago is shown
    // again (SharingBook.reusable), so showing and sharing do not push out cards a reply may still answer.
    static func myCard(_ body: VaultBody,me: ShareDevice,now: Int) throws -> (card: Card,body: VaultBody) {
        let next = try adopt(body,me:me,create:true)
        if let again = next.sharing.reusable(now:now) { return (again,next) }
        return try card(next,me:me,now:now,answers:nil)
    }
    // The owner's own card, sent back to answer a card that came from a distance. It names that card, so the 6 words on
    // both screens come from both cards (Card.words(answering:)) and one call verifies both ways.
    static func reply(to original: Card,in body: VaultBody,me: ShareDevice,now: Int) throws -> (card: Card,body: VaultBody) {
        if body.sharing.isMine(original) { throw Problem(PeopleShareWords.ownCard) }
        guard body.sharing.canAnswer(original) else {
            throw Problem(body.sharing.answered(original) != nil ? PeopleShareWords.alreadyAnswers : PeopleShareWords.overlap(
                body.sharing.overlapping(original).map(\.name).sorted().joined(separator:", ")))
        }
        return try card(body,me:me,now:now,answers:original.digest)
    }
    private static func card(_ body: VaultBody,me: ShareDevice,now: Int,answers: Data?) throws -> (card: Card,body: VaultBody) {
        guard let name = body.sharing.me?.name else { throw Problem("Choose the name people see first.") }
        var next = try adopt(body,me:me,create:true)
        guard let own = next.sharing.own else { throw Problem("Your card could not be made. Nothing was changed.") }
        let card = try Card.make(name:name,devices:next.sharing.mine,signer:own,made:now,answers:answers) { try me.sign($0) }
        next.sharing = next.sharing.noting(card,now:now)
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
    // `now`: this device's clock. A card dated beyond it is kept as made now (with the slack), never later.
    static func add(_ card: Card,proven: Bool,name: String? = nil,in body: VaultBody,now: Int = Int(Date().timeIntervalSince1970)) throws -> (body: VaultBody,person: UUID) {
        if body.sharing.isMine(card) { throw Problem(PeopleShareWords.ownCard) }
        var next = body
        let stamp = body.sharing.stamp(device(body))
        let made = ShareRules.sensible(now) ? min(card.made,now+ShareRules.slack) : card.made
        func update(_ id: UUID) -> (body: VaultBody,person: UUID) {
            next.sharing.people[id]?.devices = card.devices
            next.sharing.people[id]?.cardName = card.name
            next.sharing.people[id]?.cardMade = made
            next.sharing.people[id]?.stamp = stamp
            return (next,id)
        }
        switch body.sharing.check(card,now:now) {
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
            let person = Person(id:UUID(),name:name.flatMap(ShareRules.tidy) ?? card.name,cardName:card.name,devices:card.devices,stamp:stamp,cardMade:made)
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
    // The file for every device of one person, with the owner's card, signed here, inside. Nothing in the vault changes,
    // except this device's keys on first use and the card remembered (myCard).
    static func seal(_ account: UUID,for person: UUID,in body: VaultBody,me: ShareDevice,now: Int) throws -> (file: Data,body: VaultBody) {
        guard let entry = body.accounts.first(where:{ $0.id == account }) else { throw Problem("This account is not in your list anymore.") }
        guard let to = body.sharing.people[person], !to.removed else { throw Problem("This person is not in People anymore.") }
        guard let name = body.sharing.me?.name else { throw Problem("Choose the name people see first.") }
        let (card,next) = try myCard(body,me:me,now:now)
        return (try ShareFile.seal(entry,to:to.devices,from:name,card:card,made:now,me:me),next)
    }
    // A share opened here (ShareFile.open), and the next body: when the sender's card is signed by a key already trusted
    // for that person and is newer, they are updated at once, with the owner's label kept. Nothing else changes: a card
    // from anybody else only offers "Add <name> to People", which needs the 6 words (Sharing.add, proven).
    static func open(_ file: Data,in body: VaultBody,me: ShareDevice,now: Int) throws -> (received: ReceivedShare,body: VaultBody) {
        let received = try ShareFile.open(file,me:me,book:body.sharing,now:now)
        guard let card = received.card, case .update = received.cardCheck else { return (received,body) }
        return (received,try add(card,proven:false,in:body,now:now).body)
    }
    // Adds what was opened, and remembers the share so that no device of the owner adds it again. The deadline is for opening
    // the file, see ShareFile.open. A share that was opened in time is on this device already, so refusing it here would
    // protect nothing and only lose it.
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
    var remove: @Sendable () throws -> Void             // forgets them, see ShareDevice.forget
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
    // The keys live and die with the vault: the iPhone's Start Again and a new vault on the iPhone or the Mac forget them.
    // Without their handles the chip's keys are useless, so whoever has this device next never signs a card that the
    // people of the owner before trust, and never opens a share meant for them. The next card brings new keys.
    func forget() throws { try lock.withLock { try store.remove() } }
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
        return ShareKeyStore(load:{ box.lock.withLock { box.value } },save:{ v in box.lock.withLock { box.value = v } },
                             remove:{ box.lock.withLock { box.value = nil } })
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
    static let ownCard = "This is your own card. Show it to the person you want to share with."
    static let alreadyAnswers = "This card answers yours. Check the 6 words with this person on a call; nothing needs to go back."
    static func overlap(_ names: String) -> String {
        "This card has keys that belong to \(names) in your People, so it was not added. If it is really theirs, remove them first, then add the card again."
    }
}
