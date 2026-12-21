import CryptoKit
import Foundation

// Sharing an account with a person (Sources/Sharing.swift, ISA F22). Software keys stand in for the Secure Enclave.

// A device that has made its keys, from a seed: the same seed is the same device.
private func chip(_ seed: String) -> ShareDevice {
    let device = ShareDevice(chip:.software(seed:Data(seed.utf8)),store:.memory())
    _ = try? device.handles(create:true)
    return device
}
private func keys(_ device: ShareDevice) throws -> DeviceKeys {
    let h = try device.handles(create:true)!
    return DeviceKeys(agree:h.agreeKey,sign:h.signKey)
}
// A vault body that has a name and its own keys, with iCloud on.
private func owner(_ name: String,_ device: ShareDevice,label: String = "iPhone") throws -> VaultBody {
    var body = VaultBody(accounts:[],sync:SyncState(password:"P",salt:Data(repeating:1,count:32)))
    body.sync?.name = label
    body = try Sharing.name(name,in:body)
    return try Sharing.adopt(body,me:device,create:true)
}
private let made = 1_800_000_000        // 2027-01-15
// Opens what the share holds on this device, with this vault.
private func opens(_ file: Data,_ me: ShareDevice,_ book: SharingBook = SharingBook(),at now: Int = made) throws -> ReceivedShare {
    try ShareFile.open(file,me:me,book:book,now:now)
}
private func refusal(_ body: () throws -> Void) -> ShareRefusal? {
    do { try body() } catch let r as ShareRefusal { return r } catch { return nil }
    return nil
}
// The shared body exactly as TouchOTP 2.6.0 decodes it (Sources/Sync.swift at a0cdf72), to prove that a file with sharing
// still opens there with everything in it.
private struct Version260Body: Decodable {
    var accounts: [Account], marks: [UUID:Mark], gone: [UUID:Mark], trash: [UUID:Trashed] = [:], off = false, name: String?
    private enum Key: String, CodingKey { case accounts, marks, gone, trash, off, name }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy:Key.self)
        accounts = try c.decode([Account].self,forKey:.accounts)
        marks = try c.decode([UUID:Mark].self,forKey:.marks)
        gone = try c.decode([UUID:Mark].self,forKey:.gone)
        trash = (try? c.decode(TrashList.self,forKey:.trash))?.trash ?? [:]
        off = (try? c.decode(Bool.self,forKey:.off)) ?? false
        name = (try? c.decode(String.self,forKey:.name)).flatMap(DeviceName.tidy)
    }
}
// The vault as TouchOTP 2.6.0 decodes it (Sources/Cipher.swift at a0cdf72): a plain list, or accounts with sync.
private struct Version260Vault: Decodable { var accounts: [Account]; var sync: SyncState }

// iCloud that never answers: the tests here are about the vault and its files.
private final class NoCloud: CloudService, @unchecked Sendable {
    func status() async -> CloudStatus { CloudStatus() }
    func search() -> AsyncStream<CloudFinding> { AsyncStream { $0.finish() } }
    func join(password: String?) async throws -> SyncState { throw Problem("no") }
    func startNew(noOtherDevice: Bool) async throws -> SyncState { throw Problem("no") }
    func others(_ state: SyncState) async -> [SharedBody] { [] }
    func send(_ body: VaultBody) async {}
    func connected(_ state: SyncState) async {}
    func disconnected() async {}
}

enum SharingTests { @MainActor static func run() async {
    await keysAndFiles()
    await cards()
    await shares()
    await people()
    await labels()
    await audit()
    await screens()
}

@MainActor private static func keysAndFiles() async {
    await test("T-520 the keys are made once, in the chip, and only their public halves reach the vault and iCloud") {
        nonisolated(unsafe) var count = 0
        let soft = ShareChip.software()
        let counted = ShareChip(make:{ count += 1; return try soft.make() },agree:soft.agree,sign:soft.sign)
        let store = ShareKeyStore.memory(), device = ShareDevice(chip:counted,store:store)
        try expect(try device.handles(create:false) == nil && count == 0,"a key was made without being asked for")
        let body = try owner("Wil",device)
        _ = try Sharing.myCard(body,me:device,now:1)
        try expect(count == 1,"the keys were made \(count) times")
        let handles = try store.load()!
        let sent = try JSONEncoder().encode(body.shared!), kept = try JSONEncoder().encode(body.sharing)
        for secret in [handles.agree,handles.sign] {
            try expect(sent.range(of:secret) == nil && sent.range(of:Data(secret.base64EncodedString().utf8)) == nil,"a private half is in the iCloud file")
            try expect(kept.range(of:Data(secret.base64EncodedString().utf8)) == nil,"a private half is in people.v1")
        }
        try expect(body.sharing.own?.agree == handles.agreeKey && body.sharing.own?.sign == handles.signKey,"the vault does not have this device's public keys")
        // The real store stays on this device: never synchronized, never in iCloud Keychain.
        let code = try String(contentsOfFile:(ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? "")+"/Sources/ShareKeys.swift",encoding:.utf8)
        try expect(code.contains("kSecAttrSynchronizable:false") && !code.contains("kSecAttrSynchronizable:true") && code.contains("kSecAttrAccessibleWhenUnlockedThisDeviceOnly"),
                   "the sharing keys' Keychain item may leave this device")
    }
    await test("T-520 People live beside the vault, which TouchOTP 2.6.0 still reads unchanged, and in the iCloud file, which 2.6.0 reads whole") {
        let folder = try scratchFolder(), url = folder.appendingPathComponent("vault.v1"), key = SymmetricKey(size:.bits256)
        let env = DeviceFile(version:1,wrapped:Data("wrapped".utf8),peer:Data(repeating:4,count:65),box:Data())
        let account = demoAccount("Harbor"), device = chip("a")
        var body = try owner("Wil",device)
        body = Sync.change(body,to:[account],now:made)
        let jamie = try Card.make(name:"Jamie",devices:[keys(chip("j"))],signer:keys(chip("j")),made:made) { try chip("j").sign($0) }
        body = try Sharing.add(jamie,proven:true,in:body).body
        let written = try DeviceVault.write(body,over:VaultBody(accounts:[],sync:nil),to:url,envelope:env,key:key,expecting:nil)
        // The vault file: the same JSON 2.6.0 writes, without a word about sharing.
        let saved = try JSONDecoder().decode(DeviceFile.self,from:written.bytes)
        let clear = try AES.GCM.open(AES.GCM.SealedBox(combined:saved.box),using:key,authenticating:saved.header)
        let old = try JSONDecoder().decode(Version260Vault.self,from:clear)
        try expect(old.accounts == [account] && old.sync == body.sync,"2.6.0 reads the vault differently")
        try expect(String(decoding:clear,as:UTF8.self).range(of:"sharing") == nil && String(decoding:clear,as:UTF8.self).range(of:"people") == nil,"the vault file holds sharing")
        try expect(FileManager.default.fileExists(atPath:folder.appendingPathComponent("people.v1").path),"people.v1 was not written")
        let back = try DeviceVault.read(url,envelope:saved,key:key)
        try expect(back.sharing == body.sharing && back.sharing.list.map(\.name) == ["Jamie"],"People did not come back")
        // Without iCloud the vault is the plain list, as 2.6.0 writes it, and People stay beside it.
        let alone = try DeviceVault.write(Sync.alone(back),over:back,to:url,envelope:saved,key:key,expecting:written.bytes)
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined:JSONDecoder().decode(DeviceFile.self,from:alone.bytes).box),using:key,authenticating:saved.header)
        try expect((try? JSONDecoder().decode([Account].self,from:plain)) == [account],"without iCloud the vault is not the plain list")
        try expect(try DeviceVault.read(url,envelope:saved,key:key).sharing == body.sharing,"People went with iCloud")
        // The iCloud file: 2.6.0 reads the accounts, marks, removals and name, and skips sharing.
        let shared = try JSONEncoder().encode(body.shared!)
        let read260 = try JSONDecoder().decode(Version260Body.self,from:shared)
        try expect(read260.accounts == [account] && read260.marks == body.sync!.marks && read260.name == "iPhone","2.6.0 reads the iCloud file differently")
        let readNow = try JSONDecoder().decode(SharedBody.self,from:shared)
        try expect(readNow.sharing?.people.count == 1 && readNow.sharing?.own?.agree == body.sharing.own?.agree && readNow.sharing?.siblings == [],"the iCloud file lost sharing")
        // A body without anything about sharing writes exactly what 2.6.0 wrote.
        let bare = try JSONEncoder().encode(VaultBody(accounts:[account],sync:body.sync).shared!)
        try expect(String(decoding:bare,as:UTF8.self).range(of:"sharing") == nil,"a body without sharing sends it")
    }
    await test("T-520 a people.v1 that cannot be read is set aside, never overwritten, and never stops the vault") {
        let folder = try scratchFolder(), url = folder.appendingPathComponent("vault.v1"), key = SymmetricKey(size:.bits256)
        let blank = DeviceFile(version:1,wrapped:Data("w".utf8),peer:Data(repeating:4,count:65),box:Data())
        let first = try DeviceVault.write(VaultBody(accounts:[demoAccount("Harbor")],sync:nil),over:VaultBody(accounts:[],sync:nil),to:url,envelope:blank,key:key,expecting:nil)
        let env = try JSONDecoder().decode(DeviceFile.self,from:first.bytes)
        try Data("damaged".utf8).write(to:folder.appendingPathComponent("people.v1"))
        let read = try DeviceVault.read(url,envelope:env,key:key)
        try expect(read.accounts.map(\.site) == ["Harbor"] && read.sharing.isEmpty,"a damaged people.v1 stopped the vault")
        let next = try Sharing.name("Wil",in:read)
        _ = try DeviceVault.write(next,over:read,to:url,envelope:env,key:key,expecting:first.bytes)
        let names = try FileManager.default.contentsOfDirectory(atPath:folder.path)
        try expect(names.contains { $0.hasPrefix("people.old-") },"the damaged file was overwritten: \(names)")
        try expect(try DeviceVault.read(url,envelope:env,key:key).sharing.me?.name == "Wil","the new People were not written")
    }
}

@MainActor private static func cards() async {
    await test("T-521 a card holds the name and every device's public keys, signed by one of them, and reads back from its text and its file") {
        let phone = chip("wil-phone"), mac = chip("wil-mac")
        var body = try owner("Wil",phone)
        let macBody = try owner("Wil",mac,label:"MacBook")
        // The Mac's file in iCloud tells the phone about it.
        body = try Sync.merge(body,with:[macBody.shared!],now:made)
        try expect(body.sharing.siblings.map(\.agree) == [macBody.sharing.own!.agree],"the phone does not know the Mac: \(body.sharing.siblings)")
        let card = try Sharing.myCard(body,me:phone,now:made).card
        try expect(card.name == "Wil" && Set(card.devices.map(\.agree)) == [body.sharing.own!.agree,macBody.sharing.own!.agree] && card.signerKeys.agree == body.sharing.own?.agree,"the card is \(card)")
        try expect(try Card(text:card.text) == card && Card(file:card.file) == card,"the card does not read back")
        try expect(ShareFile.isCard(card.file) && !ShareFile.isShare(card.file),"a card is not known by its first bytes")
        try expect(card.text.utf8.count < 1500,"the QR code would be too dense: \(card.text.utf8.count)")
        // A changed body, a changed signer or a changed signature: no card at all.
        let parts = card.text.dropFirst(Card.qrPrefix.count).split(separator:".").map(String.init)
        var other = try JSONSerialization.jsonObject(with:card.body) as! [String:Any]
        other["name"] = "Mallory"
        let forged = Card.qrPrefix+[try JSONSerialization.data(withJSONObject:other).base64URL,parts[1],parts[2]].joined(separator:".")
        try await refuses("a card with another name was read") { _ = try Card(text:forged) }
        try await refuses("a card with another signer was read") { _ = try Card(text:Card.qrPrefix+[parts[0],parts[1] == "0" ? "1" : "0",parts[2]].joined(separator:".")) }
        try await refuses("nonsense was read as a card") { _ = try Card(text:"touchotp-card:abc.0.def") }
        try expect(Card.found([card.text]) == card && Card.found([card.text,card.text]) == nil && Card.found(["otpauth://totp/x"]) == nil,"the camera's choice is wrong")
    }
    await test("T-523 the 6 words are the same on both screens and differ for other keys") {
        let dan = chip("dan-phone")
        let danBody = try owner("Dan",dan)
        let sent = try Sharing.myCard(danBody,me:dan,now:made).card
        let arrived = try Card(file:sent.file)
        let words = try sent.words
        try expect(try arrived.words == words && words.count == 6 && Set(words).isSubset(of:Set(cardWordList)),"the words differ")
        let mallory = try Sharing.myCard(owner("Dan",chip("mallory")),me:chip("mallory"),now:made).card
        try expect(try mallory.words != words,"another key gives the same words")
        // Only the keys count: a later card of the same devices has the same words.
        try expect(try Sharing.myCard(danBody,me:dan,now:made+999).card.words == words,"the time changed the words")
        try expect(cardWordList.count == 512 && Set(cardWordList).count == 512 && cardWordList.allSatisfy { $0.allSatisfy(\.isLowercase) },"the word list is not 512 plain words")
    }
    await test("T-523 a card from a file is saved only after the owner confirms the words, with their name prefilled") {
        var wil = try owner("Wil",chip("w"))
        let dan = try Sharing.myCard(owner("Dan Brooks",chip("d")),me:chip("d"),now:made).card
        try expect(wil.sharing.check(dan) == .new,"an unknown card is \(wil.sharing.check(dan))")
        try await refuses("a card from a file was saved without the words") { _ = try Sharing.add(dan,proven:false,in:wil) }
        let (next,id) = try Sharing.add(dan,proven:true,in:wil)
        wil = next
        try expect(wil.sharing.people[id]?.name == "Dan Brooks" && wil.sharing.list.count == 1,"the person is \(String(describing:wil.sharing.people[id]))")
        try await refuses("the owner's own card was saved") { _ = try Sharing.add(Sharing.myCard(wil,me:chip("w"),now:made).card,proven:true,in:wil) }
    }
    await test("T-522 a card scanned nearby is saved without further checks") {
        let wil = try owner("Wil",chip("w"))
        let dan = try Card(text:Sharing.myCard(owner("Dan",chip("d")),me:chip("d"),now:made).card.text)
        let (next,id) = try Sharing.add(dan,proven:true,in:wil)
        try expect(next.sharing.people[id]?.devices == dan.devices,"the scanned card was not saved")
        try expect(Sharing.add(dan,proven:true,in:next).person == id && Sharing.add(dan,proven:true,in:next).body == next,"scanning again changed something")
    }
    await test("T-524 a card signed by a trusted key updates the person without the words, and one with only new keys needs them again") {
        let oldPhone = chip("dan-old"), newPhone = chip("dan-new")
        var wil = try owner("Wil",chip("w"))
        let first = try Sharing.myCard(owner("Dan",oldPhone),me:oldPhone,now:made).card
        let (added,id) = try Sharing.add(first,proven:true,in:wil)
        wil = try Sharing.rename(id,to:"Dan at work",in:added)
        // The old phone vouches for the new one: it signs a card with both.
        var danBody = try owner("Dan",oldPhone)
        danBody = try Sync.merge(danBody,with:[owner("Dan",newPhone,label:"iPhone 17").shared!],now:made)
        let vouched = try Sharing.myCard(danBody,me:oldPhone,now:made+60).card
        try expect(wil.sharing.check(vouched) == .update(id),"a vouched card is \(wil.sharing.check(vouched))")
        let updated = try Sharing.add(vouched,proven:false,in:wil).body
        try expect(updated.sharing.people[id]?.devices.count == 2 && updated.sharing.people[id]?.name == "Dan at work","the update is \(String(describing:updated.sharing.people[id]))")
        // The phone was lost: a card from the new phone alone, signed by a key nobody trusted.
        let lost = try Sharing.myCard(owner("Dan",chip("dan-third")),me:chip("dan-third"),now:made+120).card
        try expect(wil.sharing.check(lost) == .new,"a card with only new keys is \(wil.sharing.check(lost))")
        try await refuses("a card with new keys was trusted without the words") { _ = try Sharing.add(lost,proven:false,in:wil) }
        // Known keys signed by a stranger are no vouching either, and the 6 words do not make it Dan's (T-527).
        let mixed = try Card.make(name:"Dan",devices:first.devices+[keys(chip("eve"))],signer:keys(chip("eve")),made:made) { try chip("eve").sign($0) }
        try expect(wil.sharing.check(mixed) == .words(nil),"a stranger's card with Dan's keys is \(wil.sharing.check(mixed))")
        try await refuses("a stranger's card with known keys was trusted") { _ = try Sharing.add(mixed,proven:false,in:wil) }
        try await refuses("a stranger's card with known keys was added after the words") { _ = try Sharing.add(mixed,proven:true,in:wil) }
        _ = id
    }
}

@MainActor private static func shares() async {
    let wilPhone = chip("wil-phone"), danPhone = chip("dan-phone"), danPad = chip("dan-pad")
    func setup() throws -> (wil: VaultBody,dan: VaultBody,person: UUID,account: Account) {
        var wil = try owner("Wil",wilPhone)
        var account = demoAccount("Northwind")
        account.notes = "Branch 4411"; account.tags = "money"
        wil = Sync.change(wil,to:[account],now:made)
        var dan = try owner("Dan",danPhone)
        dan = try Sync.merge(dan,with:[owner("Dan",danPad,label:"iPad").shared!],now:made)
        let (next,id) = try Sharing.add(Sharing.myCard(dan,me:danPhone,now:made).card,proven:true,in:wil)
        dan = try Sharing.add(Sharing.myCard(wil,me:wilPhone,now:made).card,proven:true,in:dan).body      // Wil is in Dan's People
        return (next,dan,id,account)
    }
    await test("T-525 a share is sealed for each of the person's devices, with the time made, a 5-minute deadline and its ID bound in") {
        let s = try setup()
        let file = try Sharing.seal(s.account.id,for:s.person,in:s.wil,me:wilPhone,now:made).file
        let head = try ShareFile.head(file).head
        try expect(head.to.count == 2 && head.made == made && head.until == made+300 && head.from == "Wil","the header is \(head)")
        try expect(ShareFile.isShare(file) && !ShareFile.isCard(file),"a share is not known by its first bytes")
        for device in [danPhone,danPad] {
            let got = try opens(file,device,s.dan.sharing)
            try expect(got.account.site == "Northwind" && got.account.token == s.account.token && got.id == head.id,"a device of the person cannot open it")
            try expect(got.account.notes.isEmpty && got.account.tags.isEmpty && got.account.id != s.account.id,"notes, tags or the ID went along")
        }
        try expect(String(decoding:file,as:UTF8.self).range(of:"Northwind") == nil,"the site is readable in the file")
    }
    await test("T-526 a share opens until its deadline with 2 minutes of slack, and says why after that") {
        let s = try setup()
        let file = try Sharing.seal(s.account.id,for:s.person,in:s.wil,me:wilPhone,now:made).file
        _ = try opens(file,danPhone,s.dan.sharing,at:made+300+120)
        let late = refusal { _ = try opens(file,danPhone,s.dan.sharing,at:made+300+121) }
        try expect(late == .ended(made+300,"Wil"),"after the slack: \(String(describing:late))")
        let zone = TimeZone(identifier:"America/New_York")!
        try expect(late?.words(at:zone,now:made+600).text == "This share expired at 3:05 AM. Ask Wil to share it again.","the words are \(late!.words(at:zone,now:made+600).text)")
        try expect(late?.words().title == "This share has expired","the title is \(late!.words().title)")
        try expect(late?.words(at:zone,now:made+3*86_400).text == "This share expired on Jan 15 at 3:05 AM. Ask Wil to share it again.","the words on a later day are \(late!.words(at:zone,now:made+3*86_400).text)")
        _ = try opens(file,danPhone,s.dan.sharing,at:made-120)
        try expect(refusal { _ = try opens(file,danPhone,s.dan.sharing,at:made-121) } == .early("Wil"),"a share from the future opened")
        for text in [late!.words().text,ShareRefusal.otherDevice("Wil").words().text,ShareRefusal.early("Wil").words().text] {
            try expect(!text.contains("\u{2014}"),"an em dash in \(text)")
        }
    }
    await test("T-526 a share that was added is refused on every device of the receiver") {
        var s = try setup()
        let file = try Sharing.seal(s.account.id,for:s.person,in:s.wil,me:wilPhone,now:made).file
        let got = try opens(file,danPhone,s.dan.sharing)
        s.dan = try Sharing.take(got,into:s.dan,now:made)
        try expect(s.dan.accounts.map(\.site) == ["Northwind"],"the account was not added")
        try expect(refusal { _ = try opens(file,danPhone,s.dan.sharing) } == .taken,"the phone took it twice")
        // The iPad learns it through the phone's iCloud file.
        var pad = try owner("Dan",danPad,label:"iPad")
        try expect((try? opens(file,danPad,pad.sharing)) != nil,"the iPad could not open it before")
        pad = try Sync.merge(pad,with:[s.dan.shared!],now:made)
        try expect(refusal { _ = try opens(file,danPad,pad.sharing) } == .taken,"the iPad took it after the phone")
        try await refuses("take accepted a share a second time") { _ = try Sharing.take(got,into:s.dan,now:made) }
        // Remembered for 30 days, then forgotten.
        try expect(Sync.merge(pad,with:[],now:made+300+30*86_400).sharing.taken.isEmpty == false && SharingBook(taken:[got.id:made+300]).merged(with:[],now:made+301+30*86_400).taken.isEmpty,"the 30 days are wrong")
    }
    await test("T-527 a share does not open on another device, nor after its header, time or contents changed") {
        let s = try setup()
        let file = try Sharing.seal(s.account.id,for:s.person,in:s.wil,me:wilPhone,now:made).file
        try expect(refusal { _ = try opens(file,chip("mallory"),s.dan.sharing) } == .otherDevice("Wil"),"another device opened it")
        try expect(refusal { _ = try opens(file,wilPhone) } == .otherDevice("the sender"),"the sender's own device opened it")
        // Any changed byte of the header, such as a later deadline, or of the sealed account.
        let text = String(decoding:file.dropFirst(ShareFile.magic.count),as:UTF8.self)
        let outer = try JSONSerialization.jsonObject(with:Data(text.utf8)) as! [String:String]
        var head = try JSONDecoder().decode(ShareHead.self,from:Data(base64Encoded:outer["head"]!)!)
        head.until += 3600; head.made += 3600
        var changed = outer; changed["head"] = try JSONEncoder().encode(head).base64EncodedString()
        try expect(refusal { _ = try opens(ShareFile.magic+JSONSerialization.data(withJSONObject:changed),danPhone,at:made+3000) } == .changed,"a later deadline opened")
        var box = Data(base64Encoded:outer["box"]!)!; box[box.count/2] ^= 1
        changed = outer; changed["box"] = box.base64EncodedString()
        try expect(refusal { _ = try opens(ShareFile.magic+JSONSerialization.data(withJSONObject:changed),danPhone) } == .changed,"a changed account opened")
        try expect(refusal { _ = try opens(Data("hello".utf8),danPhone) } == .notShare,"nonsense was taken for a share")
        // A sender who is in People is named by the owner's own label.
        var named = s.dan
        let wilCard = try Sharing.myCard(s.wil,me:wilPhone,now:made).card
        let (withWil,wilID) = try Sharing.add(wilCard,proven:true,in:named)
        named = try Sharing.rename(wilID,to:"Dad",in:withWil)
        let got = try opens(file,danPhone,named.sharing)
        try expect(got.sender == "Dad" && got.known,"the sender is \(got.sender)")
        try expect(try opens(file,danPhone).known == false,"an unknown sender counts as known")
    }
    await test("T-528 a share made for a device that no longer has its key says to ask the sender to share again") {
        let s = try setup()
        let file = try Sharing.seal(s.account.id,for:s.person,in:s.wil,me:wilPhone,now:made).file
        // Dan's new phone: new keys, the same person.
        let fresh = chip("dan-replacement")
        let r = refusal { _ = try opens(file,fresh) }
        try expect(r == .otherDevice("the sender"),"the new phone said \(String(describing:r))")
        try expect(r?.words().text == "This was shared with your old device. Ask the sender to share it again.","the words are \(r!.words().text)")
        try expect(refusal { _ = try opens(file,fresh,s.dan.sharing) }?.words().text == "This was shared with your old device. Ask Wil to share it again.","with Wil in People")
        // A device whose keys were never made says the same, and makes none.
        let empty = ShareDevice(chip:.software(),store:.memory())
        try expect(refusal { _ = try opens(file,empty) } == .otherDevice("the sender") && (try empty.handles(create:false)) == nil,"opening made keys")
    }
}

@MainActor private static func people() async {
    await test("T-531 a person's name is the owner's label: prefilled, editable, never changed by a card, and merged across devices") {
        let phone = chip("w"), dan = chip("d")
        var wil = try owner("Wil",phone)
        let card = try Sharing.myCard(owner("Daniel B.",dan),me:dan,now:made).card
        let (added,id) = try Sharing.add(card,proven:true,in:wil)
        try expect(added.sharing.people[id]?.name == "Daniel B.","not prefilled from the card")
        wil = try Sharing.rename(id,to:"  Dan\nfrom work ",in:added)
        try expect(wil.sharing.people[id]?.name == "Dan from work","the name is \(String(describing:wil.sharing.people[id]?.name))")
        try await refuses("an empty name was kept") { _ = try Sharing.rename(id,to:"   ",in:wil) }
        // His new card with another name of his own: the label stays.
        let renamed = try Sharing.myCard(Sharing.name("Daniel Brooks",in:owner("Daniel B.",dan)),me:dan,now:made+5).card
        let after = try Sharing.add(renamed,proven:false,in:wil).body
        try expect(after.sharing.people[id]?.name == "Dan from work" && after.sharing.people[id]?.cardName == "Daniel Brooks","a card changed the label")
        // Another device of the owner renames later: the higher stamp wins everywhere, and a removal stays removed.
        var mac = try owner("Wil",chip("w-mac"),label:"Mac")
        mac.sync?.device = UUID()
        mac = try Sync.merge(mac,with:[after.shared!],now:made)
        mac = try Sharing.rename(id,to:"Dan B",in:mac)
        let phoneNow = try Sync.merge(after,with:[mac.shared!],now:made)
        try expect(phoneNow.sharing.people[id]?.name == "Dan B" && phoneNow.sharing.list.count == 1,"the rename did not arrive")
        let removed = Sharing.remove(id,in:phoneNow)
        let macNow = try Sync.merge(mac,with:[removed.shared!],now:made)
        try expect(macNow.sharing.list.isEmpty && removed.sharing.people[id]?.devices.isEmpty == true,"the removal did not arrive, or kept keys")
        try expect(try Sync.merge(removed,with:[mac.shared!],now:made).sharing.list.isEmpty,"an older copy brought the person back")
    }
}

@MainActor private static func labels() async {
    await test("T-521 a card says nothing about the person's devices, an earlier card's device names are ignored, and People shows only names") {
        let phone = chip("quiet-phone"), mac = chip("quiet-mac")
        var body = try owner("Wil",phone,label:"Wil's iPhone 17 Pro")
        body = try Sync.merge(body,with:[owner("Wil",mac,label:"Studio Mac").shared!],now:made)
        let card = try Sharing.myCard(body,me:phone,now:made).card
        let json = try JSONSerialization.jsonObject(with:card.body) as! [String:Any], devices = json["devices"] as! [[String:Any]]
        try expect(devices.count == 2 && devices.allSatisfy { Set($0.keys) == ["agree","sign"] },"a device on the card has more than its keys: \(devices.map { $0.keys.sorted() })")
        for word in ["iPhone","iPad","Mac","Studio","label","kind"] {
            try expect(String(decoding:card.body,as:UTF8.self).range(of:word,options:.caseInsensitive) == nil && card.text.range(of:word) == nil,"the card says \(word)")
        }
        // The iCloud file of a device and People in it carry no device names either.
        let wil = try Sharing.add(card,proven:true,in:owner("Dan",chip("dan-quiet"))).body
        let sent = String(decoding:try JSONEncoder().encode(wil.shared!.sharing!),as:UTF8.self)
        try expect(sent.range(of:"Studio") == nil && sent.range(of:"label") == nil,"sharing in iCloud names a device")
        // A card from before, with a name for each device: read, and the names are gone.
        let old = chip("old-card")
        let h = try old.handles(create:true)!
        let oldBody = try JSONSerialization.data(withJSONObject:["version":1,"name":"Sam","made":made,
            "devices":[["agree":h.agreeKey.base64EncodedString(),"sign":h.signKey.base64EncodedString(),"label":"Sam's iPad"]]])
        let oldCard = try Card(text:Card.qrPrefix+[oldBody.base64URL,"0",try old.sign(Card.magic+oldBody).base64URL].joined(separator:"."))
        let kept = try JSONEncoder().encode(Sharing.add(oldCard,proven:true,in:owner("Wil",chip("w"))).body.sharing)
        try expect(String(decoding:kept,as:UTF8.self).range(of:"iPad") == nil,"an earlier card's device name was kept")
        // The People list, the Share picker and a person's page: names only.
        let repo = ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? ""
        for file in ["iOS/App/Share/PeopleView.swift","iOS/App/Share/SharePages.swift","iOS/App/Logic/People.swift"] {
            let code = try String(contentsOfFile:repo+"/"+file,encoding:.utf8).split(separator:"\n").map { String($0.split(separator:"//",maxSplits:1,omittingEmptySubsequences:false).first ?? "") }.joined(separator:"\n")
            for word in [".devices","device"] {
                try expect(code.range(of:word,options:.caseInsensitive) == nil,"\(file) shows \(word)")
            }
        }
        try expect(PeopleWords.updated("Jamie Rivera") == "Updated Jamie Rivera's card.","the update banner is \(PeopleWords.updated("Jamie Rivera"))")
    }

    await test("T-531 the owner's label is chosen when adding, and survives a silent card update from that person") {
        let dan = chip("dan-label"), danPad = chip("dan-label-pad")
        let wil = try owner("Wil",chip("w"))
        let first = try Sharing.myCard(owner("Daniel",dan),me:dan,now:made).card
        let (added,id) = try Sharing.add(first,proven:true,name:"Dan from the office",in:wil)
        try expect(added.sharing.people[id]?.name == "Dan from the office" && added.sharing.people[id]?.cardName == "Daniel","the label chosen when adding was not kept")
        try await refuses("an empty label was accepted when adding") { _ = try Sharing.add(first,proven:true,name:"  ",in:wil) }
        // A new iPad, vouched for by his phone, and a new name of his own: an update without words.
        var his = try Sharing.name("Daniel Brooks",in:owner("Daniel",dan))
        his = try Sync.merge(his,with:[owner("Daniel",danPad,label:"iPad").shared!],now:made)
        let update = try Sharing.myCard(his,me:dan,now:made+60).card
        try expect(added.sharing.check(update) == .update(id),"the update is \(added.sharing.check(update))")
        let after = try Sharing.add(update,proven:false,name:"Ignored",in:added).body
        try expect(after.sharing.people[id]?.name == "Dan from the office","a silent update changed the label to \(String(describing:after.sharing.people[id]?.name))")
        try expect(after.sharing.people[id]?.cardName == "Daniel Brooks" && after.sharing.people[id]?.devices.count == 2,"the update did not arrive")
        try expect(PeopleWords.callsThemselves(after.sharing.people[id]!) == "Calls themselves: Daniel Brooks","the second line is wrong")
        // The share picker and a share from him use the label.
        try expect(after.sharing.list.map(\.name) == ["Dan from the office"],"the picker shows another name")
        var account = demoAccount("Harbor")
        account.id = UUID()
        let (hisWithWil,wilID) = try Sharing.add(Sharing.myCard(after,me:chip("w"),now:made).card,proven:true,in:his)
        let file = try Sharing.seal(account.id,for:wilID,in:Sync.change(hisWithWil,to:[account],now:made),me:dan,now:made).file
        try expect(try opens(file,chip("w"),after.sharing).sender == "Dan from the office","the preview names the sender otherwise")
    }
}

// A share file built by hand, signed by any key: what an attacker can make without the sender's or receiver's keys.
private static func forged(made: Int,until: Int,from: String = "Mallory",to device: ShareDevice,signer: ShareDevice = chip("forger")) throws -> Data {
    let mine = try device.handles(create:true)!, signing = try signer.handles(create:true)!
    let head = ShareHead(id:UUID(),from:from,made:made,until:until,signer:signing.signKey,
                         to:[ShareHead.Slot(device:mine.agreeKey,once:P256.KeyAgreement.PrivateKey().publicKey.x963Representation,key:Data(repeating:1,count:60))])
    let headBytes = try JSONEncoder().encode(head), box = Data(repeating:2,count:64)
    let sig = try signer.sign(ShareFile.magic+headBytes+box)
    return ShareFile.magic+(try JSONSerialization.data(withJSONObject:["head":headBytes.base64EncodedString(),"box":box.base64EncodedString(),"sig":sig.base64EncodedString()]))
}

@MainActor private static func audit() async {
    await test("T-527 a share with times at the limits of a number is refused, never a crash") {
        let me = chip("limits")
        for (made,until) in [(Int.max-100,0),(Int.max-350,Int.max-50),(Int.min,Int.min+300),(-5,295)] {
            let file = try forged(made:made,until:until,to:me)
            let r = refusal { _ = try opens(file,me) }
            try expect(r == .changed,"made \(made) until \(until) gave \(String(describing:r))")
        }
    }
    await test("T-527 a card that shares keys with another person never updates or replaces them") {
        let dan = chip("sub-dan"), eve = chip("sub-eve")
        var wil = try owner("Wil",chip("w"))
        let danCard = try Sharing.myCard(owner("Dan",dan),me:dan,now:made).card
        let (withDan,danID) = try Sharing.add(danCard,proven:true,in:wil)
        wil = withDan
        // Eve signs a card that carries Dan's keys beside her own.
        let mixed = try Card.make(name:"Dan",devices:danCard.devices+[keys(eve)],signer:keys(eve),made:made+10) { try eve.sign($0) }
        try expect(wil.sharing.check(mixed) == .words(nil),"a stranger's card with Dan's keys is \(wil.sharing.check(mixed))")
        try await refuses("a card with Dan's keys was added after the words") { _ = try Sharing.add(mixed,proven:true,in:wil) }
        try await refuses("a card with Dan's keys was added nearby") { _ = try Sharing.add(mixed,proven:true,name:"Eve",in:wil) }
        try expect(wil.sharing.people[danID]?.devices == danCard.devices,"Dan's keys changed")
        // A person whose key is trusted signs a card that also holds another person's key: no silent update either.
        let sam = chip("sub-sam")
        let samCard = try Sharing.myCard(owner("Sam",sam),me:sam,now:made).card
        let (withSam,samID) = try Sharing.add(samCard,proven:true,in:wil)
        let grab = try Card.make(name:"Sam",devices:samCard.devices+danCard.devices,signer:samCard.devices[0],made:made+20) { try sam.sign($0) }
        try expect(withSam.sharing.check(grab) == .words(nil),"Sam's card with Dan's keys is \(withSam.sharing.check(grab))")
        try await refuses("Sam's card took Dan's keys") { _ = try Sharing.add(grab,proven:false,in:withSam) }
        try await refuses("Sam's card took Dan's keys after the words") { _ = try Sharing.add(grab,proven:true,in:withSam) }
        try expect(withSam.sharing.people[samID]?.devices == samCard.devices,"Sam changed")
    }
    await test("T-521 a card that repeats a signing key on two devices is refused") {
        let a = chip("dup-a"), b = chip("dup-b")
        let ka = try keys(a), kb = try keys(b)
        let twin = DeviceKeys(agree:kb.agree,sign:ka.sign)
        let raw = try JSONSerialization.data(withJSONObject:["version":1,"name":"Twin","made":made,
            "devices":[["agree":ka.agree.base64EncodedString(),"sign":ka.sign.base64EncodedString()],["agree":twin.agree.base64EncodedString(),"sign":twin.sign.base64EncodedString()]]])
        let text = Card.qrPrefix+[raw.base64URL,"0",try a.sign(Card.magic+raw).base64URL].joined(separator:".")
        try await refuses("a card with one signing key on two devices was read") { _ = try Card(text:text) }
    }
    await test("T-524 an older card from a trusted key does not update silently") {
        let dan = chip("roll-dan"), pad = chip("roll-pad")
        var his = try owner("Dan",dan)
        his = try Sync.merge(his,with:[owner("Dan",pad,label:"iPad").shared!],now:made)
        let newer = try Sharing.myCard(his,me:dan,now:made+100).card
        let older = try Sharing.myCard(owner("Dan",dan),me:dan,now:made+50).card
        let (wil,id) = try Sharing.add(newer,proven:true,in:owner("Wil",chip("w")))
        try expect(wil.sharing.check(older) == .words(id),"an older card is \(wil.sharing.check(older))")
        try await refuses("an older card rolled Dan back without the words") { _ = try Sharing.add(older,proven:false,in:wil) }
        try expect(wil.sharing.people[id]?.devices.count == 2,"Dan lost his iPad")
        let later = try Sharing.myCard(his,me:dan,now:made+200).card
        try expect(wil.sharing.check(later) == .same(id) || wil.sharing.check(later) == .update(id),"a newer card of the same devices is \(wil.sharing.check(later))")
    }
    await test("T-523 the 6 words are never made when the derivation fails") {
        let k = try keys(chip("words-fail"))
        try await refuses("words came out of a failed derivation") { _ = try CardWords.of([k],rounds:0) }
    }
    await test("T-527 an unknown sender is shown as unknown with a key fingerprint, never by a name in People") {
        let me = chip("rx"), mallory = chip("mallory-signer")
        var book = try owner("Wil",me)
        let dad = try Sharing.myCard(owner("Dad",chip("real-dad")),me:chip("real-dad"),now:made).card
        book = try Sharing.add(dad,proven:true,in:book).body
        // Mallory seals a real share for this device and calls herself Dad.
        var account = demoAccount("Bait")
        account.id = UUID()
        let file = try ShareFile.seal(account,to:[keys(me)],from:"Dad",made:made,me:mallory)
        let got = try opens(file,me,book.sharing)
        let fingerprint = ShareFile.fingerprint(try mallory.handles(create:false)!.signKey)
        try expect(!got.known && got.sender == "Unknown sender, says it is Dad (key \(fingerprint))","the sender reads \(got.sender)")
        try expect(fingerprint.count == 9 && fingerprint.dropFirst(4).first == " ","the fingerprint is \(fingerprint)")
    }
}

@MainActor private static func screens() async {
    await test("T-526 a share that came while a form held work opens as soon as the form closes") {
        UserDefaults.standard.set("share",forKey:"receive")
        defer { UserDefaults.standard.removeObject(forKey:"receive") }
        let m = AppModel(.demo(.full))
        await m.start(); m.moved(to:.active)
        for _ in 0..<400 where !(m.isOpen && !m.refreshing) { try await Task.sleep(for:.milliseconds(5)) }
        m.sheet = .add(link:nil)
        m.holdsWork = true                      // somebody is typing in the form
        m.receive(DemoSharing.incoming!)
        for _ in 0..<200 where m.notice == nil { try await Task.sleep(for:.milliseconds(10)) }
        try expect(m.notice?.title == "Finish this page first" && m.sheet == .add(link:nil),"the form was replaced: \(String(describing:m.notice)), \(String(describing:m.sheet))")
        m.notice = nil
        m.holdsWork = false
        m.sheet = nil                           // the form is done
        for _ in 0..<300 where m.sheet != .received { try await Task.sleep(for:.milliseconds(10)) }
        try expect(m.sheet == .received && m.people.received?.account.site == "Maple Library","the waiting share did not open: \(String(describing:m.sheet))")
    }
    await test("T-529 a share left behind by an app that was stopped is erased at the next start") {
        let left = AppModel.outbox.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:left,withIntermediateDirectories:true)
        let file = left.appendingPathComponent(ShareRules.shareFileName)
        try Data("sealed".utf8).write(to:file)
        _ = AppModel(.demo(.full))
        try expect(!FileManager.default.fileExists(atPath:file.path),"the file of an earlier run is still there")
    }
    await test("T-526 a share that came as a file opens after unlock, is added once, and is refused the second time") {
        UserDefaults.standard.set("share",forKey:"receive")
        defer { UserDefaults.standard.removeObject(forKey:"receive") }
        let m = AppModel(.demo(.full))
        let file = DemoSharing.incoming!, bytes = try Data(contentsOf:file)
        m.receive(file)
        try expect(!FileManager.default.fileExists(atPath:file.path),"the inbox copy was not erased")
        await m.start(); m.moved(to:.active)
        for _ in 0..<400 where m.sheet != .received { try await Task.sleep(for:.milliseconds(10)) }
        try expect(m.notice == nil,"it said \(String(describing:m.notice)) \(m.isOpen)")
        try expect(m.sheet == .received && m.people.received?.account.site == "Maple Library" && m.people.received?.sender == "Jamie Rivera","the preview is \(String(describing:m.people.received))")
        await m.addReceived()
        try expect(m.accounts.contains { $0.site == "Maple Library" } && m.sheet == nil,"the account was not added")
        try bytes.write(to:file)            // the same share, handed over once more
        m.receive(file)
        for _ in 0..<400 where m.notice == nil { try await Task.sleep(for:.milliseconds(10)) }
        try expect(m.notice?.title == "Already added","the second time said \(String(describing:m.notice))")
    }
    await test("T-529 the sender's copy is erased once it is sent or the sheet closes, after the time limit and at the lock") {
        let m = AppModel(.demo(.full))
        await m.start(); m.moved(to:.active)
        for _ in 0..<400 where !(m.isOpen && !m.refreshing) { try await Task.sleep(for:.milliseconds(5)) }
        guard let account = m.accounts.first else { throw Failed(message:"the demo has no accounts, open: \(m.isOpen)") }
        @MainActor func sealed() async throws -> URL {
            m.startShare(account)
            for _ in 0..<200 where m.people.book.list.isEmpty { try await Task.sleep(for:.milliseconds(10)) }
            guard let person = m.people.book.list.first else { throw Failed(message:"nobody to share with, sheet \(String(describing:m.sheet)), open \(m.isOpen)") }
            await m.share(account.id,with:person)
            guard let url = m.people.outgoing else { throw Failed(message:"nothing was sealed: \(m.people.problem ?? "")") }
            try expect(FileManager.default.fileExists(atPath:url.path) && url.lastPathComponent == "TouchOTP Share.touchotp-share","the file is \(url.lastPathComponent), or not there")
            return url
        }
        var url = try await sealed()
        m.shareSheetReported(activity:true,completed:false)       // an activity came back, the sheet is still up
        try expect(FileManager.default.fileExists(atPath:url.path),"an activity that came back erased the file")
        m.shareSheetReported(activity:true,completed:true)
        try expect(!FileManager.default.fileExists(atPath:url.path) && m.sheet == nil,"sending did not erase it")
        url = try await sealed()
        m.shareSheetReported(activity:false,completed:false)      // closed without sending
        try expect(!FileManager.default.fileExists(atPath:url.path),"closing did not erase it")
        url = try await sealed()
        m.lock()
        try expect(!FileManager.default.fileExists(atPath:url.path),"the lock did not erase it")
        await m.unlock()
        for _ in 0..<400 where !(m.isOpen && !m.refreshing) { try await Task.sleep(for:.milliseconds(5)) }
        m.shareLife = 0.2
        url = try await sealed()
        try await Task.sleep(for:.seconds(0.6))
        try expect(!FileManager.default.fileExists(atPath:url.path) && m.sheet == nil,"the time limit did not erase it")
    }
    await test("T-522 scanning a person's code in People saves them at once and opens their page") {
        let m = AppModel(.demo(.full))
        await m.start(); m.moved(to:.active)
        for _ in 0..<400 where !(m.isOpen && !m.refreshing) { try await Task.sleep(for:.milliseconds(5)) }
        m.openPeople()
        for _ in 0..<200 where m.people.book.list.isEmpty { try await Task.sleep(for:.milliseconds(10)) }
        await m.scanned(DemoSharing.card("Riley Chen",DemoSharing.riley).text)
        guard case .person(let id) = m.people.step else { throw Failed(message:"the step is \(m.people.step), \(m.people.problem ?? "")") }
        try expect(m.people.book.people[id]?.name == "Riley Chen" && m.people.book.list.count == 3,"Riley was not saved")
    }
    await test("T-523 a card that came as a file waits for the words, and is saved only when they match") {
        UserDefaults.standard.set("card",forKey:"receive")
        defer { UserDefaults.standard.removeObject(forKey:"receive") }
        let m = AppModel(.demo(.full))
        await m.start(); m.moved(to:.active)
        for _ in 0..<400 where !(m.isOpen && !m.refreshing) { try await Task.sleep(for:.milliseconds(5)) }
        m.receive(DemoSharing.incoming!)
        for _ in 0..<400 where m.people.checkWords.isEmpty { try await Task.sleep(for:.milliseconds(10)) }
        try expect(m.sheet == .card && m.people.checkWords == (try DemoSharing.card("Riley Chen",DemoSharing.riley).words),"the words page is not up")
        await m.cardWordsMatch(false)
        await m.loadPeople()
        try expect(m.notice?.title == "Not added" && !m.people.book.list.contains { $0.name == "Riley Chen" },"a card was saved without matching words")
        m.notice = nil
        m.receive(DemoSharing.incoming!)
        for _ in 0..<400 where m.sheet != .card { try await Task.sleep(for:.milliseconds(10)) }
        await m.cardWordsMatch(true)
        await m.loadPeople()
        try expect(m.people.book.list.contains { $0.name == "Riley Chen" },"the confirmed card was not saved")
    }
    await test("T-524 a card from a person's trusted device updates them without a question") {
        UserDefaults.standard.set("update",forKey:"receive")
        defer { UserDefaults.standard.removeObject(forKey:"receive") }
        let m = AppModel(.demo(.full))
        await m.start(); m.moved(to:.active)
        for _ in 0..<400 where !(m.isOpen && !m.refreshing) { try await Task.sleep(for:.milliseconds(5)) }
        m.receive(DemoSharing.incoming!)
        for _ in 0..<400 where m.banner == nil { try await Task.sleep(for:.milliseconds(10)) }
        try expect(m.sheet == nil && m.banner?.text == "Updated Jamie Rivera's card.","it said \(String(describing:m.banner)) with \(String(describing:m.sheet))")
        await m.loadPeople()
        try expect(m.people.book.list.first { $0.name == "Jamie Rivera" }?.devices.count == 3,"the new device was not added")
    }
}
}
