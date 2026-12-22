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
// The receiving device's clock where a test does not set one: after every card made here, never the real clock.
private let clock = made+3600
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

// Made by TouchOTP 2.7.0 (f07d0d6) with software keys from the seeds "v270-sender" (Jamie Rivera) and "v270-receiver",
// at `made`: Jamie's card, the 6 words 2.7.0 showed for it, and a share of Harbor Bank for the receiver.
private enum Version270 {
    static let card = [
        "touchotp-card:eyJ2ZXJzaW9uIjoxLCJuYW1lIjoiSmFtaWUgUml2ZXJhIiwiZGV2aWNlcyI6W3siYWdyZWUiOiJCRHFtN0EreE5hOXQ0dW0x",
        "XC94WFhCUnAwd250bExjRW5TRkFIK3V5MG9FVTROUXc5dUVDVks0THFlYThlWTVqbE5EUFBzN2hNM0JZdFdrTGc5eHNqV2dzPSIsInNpZ24iOi",
        "JCSUgwdFwvbkdrblR1Wnd3ZWpFSXlvemZwXC85bmhTdUxmZzZtNjR6SGdYOWpKMDFlM3hncU9qVWFIalJxVUNsWCtcL3FBbmI0MzFKencyNHMy",
        "citlNjg2ajg9In1dLCJtYWRlIjoxODAwMDAwMDAwfQ.0.jxZt7LJf8RI9ZvNsXxoA3n1XLiJG5xY5buPtl7f3VyTQzOjIFQcO6v_aY2Yyu_Yj1",
        "hA-gQcT6btmamla2UtCxA"
    ].joined()
    static let words = ["owl","studio","yogurt","guitar","guitar","lemur"]
    static let share = [
        "VG91Y2hPVFAvc2hhcmUvMQp7ImJveCI6IlJmbmxhc2h3VjVacVRcL3FRa1B2NE04WHB6ZmNWT3ZlQUlpR0ZHaUEzZ0dCN29uRjVSRFwvd3pNQU",
        "RBU0wya05zbjJLNUoxTzNIcFZXNWJraGVLdWVKWWZEanlCSkdJOWphUVRiRm13ZWlIU05jWHh1T2RuV01TV0RcL2dcLzMzQ1huN1wvUjIwcmV0",
        "XC9FVWhWQkVEOHVMalZnQTJHNGNFakJEU1d1VzhmMEJKQm03b3lPVFZTSlRZaWJjaUlJS2FuXC9jS1RyTmM0VzRwMGl5YnhkZEN0NHFXU09NVk",
        "92MWszNVJ2aW1oRGxNWjNtRjU5b1lrdmY3NnZhem5ubkhKN0xlVFlJbzAxVzFqdnZqS0RadmdxMVZEMGtTcFE1QW1ZR3hzOW5HZz09IiwiaGVh",
        "ZCI6ImV5SnBaQ0k2SWpJM01EQXdNREF3TFRBd01EQXROREF3TUMwNE1EQXdMVEF3TURBd01EQXdNREkzTUNJc0luUnZJanBiZXlKclpYa2lPaU",
        "pqVVhoWk1YbEVPVlZPV2xaUGIzQlJSMWxGTWxoaFJFVTJRV2xUTnpJNVRWTkxZWEpsU0U1RldrSmFhRlZHVTNCTFpGRlNZMjFyWTFweFpIWnVZ",
        "MlpGWVVJeFVEUmlkVU00WXlzMmFETTRZeUlzSW1SbGRtbGpaU0k2SWtKRFNtTTROMEpPZVRORFhDOXNSM05PWnpkSEszaHhiRloyU0ZGSWFrVj",
        "ZhRVZMWVhsTE1FeGhURVpxTURBd05sY3hRVXh0TnpRd2FVdHphblF3ZGtodVJGZENaWFEzUmxGdlpYUnlPWGwxYldZMU1UaDRWVEE5SWl3aWIy",
        "NWpaU0k2SWtKTlZVbFdZamd3ZVVkbGVYWTVLell5VlNzMVRXZDVTVUpMTlc0emQwNUVRbmg0VVdwNFYybG9ZMlZFVDBWc1FYcEdYQzlET1VZck",
        "0wbExPRnByWkdzclhDOXhOaXRhUVVGa1EzWTRZWFZSUTBGdVVFTkhiVWhCUFNKOVhTd2ljMmxuYm1WeUlqb2lRa2xJTUhSY0wyNUhhMjVVZFZw",
        "M2QyVnFSVWw1YjNwbWNGd3ZPVzVvVTNWTVptYzJiVFkwZWtobldEbHFTakF4WlRONFozRlBhbFZoU0dwU2NWVkRiRmdyWEM5eFFXNWlORE14U2",
        "5wM01qUnpNbklyWlRZNE5tbzRQU0lzSW1aeWIyMGlPaUpLWVcxcFpTQlNhWFpsY21FaUxDSjFiblJwYkNJNk1UZ3dNREF3TURNd01Dd2liV0Zr",
        "WlNJNk1UZ3dNREF3TURBd01Dd2lkbVZ5YzJsdmJpSTZNWDA9Iiwic2lnIjoicElmUE8yM0J6VWVtK2I4dFlwQmw4RjhHUWFtMkZqcHUzRGEzdU",
        "41U014V1hiN3F6Z3dlTFBkSXMrS1VHbm5jaEtkZndWd2tlb25wTHRUS3hlNEhITlE9PSJ9"
    ].joined()
    static let shareID = UUID(uuidString:"27000000-0000-4000-8000-000000000270")!
}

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
    await carried()
    await bothWays()
    await older()
    await handedOn()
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
        body = try Sharing.add(jamie,proven:true,in:body,now:clock).body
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
        try expect(wil.sharing.check(dan,now:clock) == .new,"an unknown card is \(wil.sharing.check(dan,now:clock))")
        try await refuses("a card from a file was saved without the words") { _ = try Sharing.add(dan,proven:false,in:wil,now:clock) }
        let (next,id) = try Sharing.add(dan,proven:true,in:wil,now:clock)
        wil = next
        try expect(wil.sharing.people[id]?.name == "Dan Brooks" && wil.sharing.list.count == 1,"the person is \(String(describing:wil.sharing.people[id]))")
        try await refuses("the owner's own card was saved") { _ = try Sharing.add(Sharing.myCard(wil,me:chip("w"),now:made).card,proven:true,in:wil,now:clock) }
    }
    await test("T-522 a card scanned nearby is saved without further checks") {
        let wil = try owner("Wil",chip("w"))
        let dan = try Card(text:Sharing.myCard(owner("Dan",chip("d")),me:chip("d"),now:made).card.text)
        let (next,id) = try Sharing.add(dan,proven:true,in:wil,now:clock)
        try expect(next.sharing.people[id]?.devices == dan.devices,"the scanned card was not saved")
        try expect(Sharing.add(dan,proven:true,in:next,now:clock).person == id && Sharing.add(dan,proven:true,in:next,now:clock).body == next,"scanning again changed something")
    }
    await test("T-524 a card signed by a trusted key updates the person without the words, and one with only new keys needs them again") {
        let oldPhone = chip("dan-old"), newPhone = chip("dan-new")
        var wil = try owner("Wil",chip("w"))
        let first = try Sharing.myCard(owner("Dan",oldPhone),me:oldPhone,now:made).card
        let (added,id) = try Sharing.add(first,proven:true,in:wil,now:clock)
        wil = try Sharing.rename(id,to:"Dan at work",in:added)
        // The old phone vouches for the new one: it signs a card with both.
        var danBody = try owner("Dan",oldPhone)
        danBody = try Sync.merge(danBody,with:[owner("Dan",newPhone,label:"iPhone 17").shared!],now:made)
        let vouched = try Sharing.myCard(danBody,me:oldPhone,now:made+60).card
        try expect(wil.sharing.check(vouched,now:clock) == .update(id),"a vouched card is \(wil.sharing.check(vouched,now:clock))")
        let updated = try Sharing.add(vouched,proven:false,in:wil,now:clock).body
        try expect(updated.sharing.people[id]?.devices.count == 2 && updated.sharing.people[id]?.name == "Dan at work","the update is \(String(describing:updated.sharing.people[id]))")
        // The phone was lost: a card from the new phone alone, signed by a key nobody trusted.
        let lost = try Sharing.myCard(owner("Dan",chip("dan-third")),me:chip("dan-third"),now:made+120).card
        try expect(wil.sharing.check(lost,now:clock) == .new,"a card with only new keys is \(wil.sharing.check(lost,now:clock))")
        try await refuses("a card with new keys was trusted without the words") { _ = try Sharing.add(lost,proven:false,in:wil,now:clock) }
        // Known keys signed by a stranger are no vouching either, and the 6 words do not make it Dan's (T-527).
        let mixed = try Card.make(name:"Dan",devices:first.devices+[keys(chip("eve"))],signer:keys(chip("eve")),made:made) { try chip("eve").sign($0) }
        try expect(wil.sharing.check(mixed,now:clock) == .words(nil),"a stranger's card with Dan's keys is \(wil.sharing.check(mixed,now:clock))")
        try await refuses("a stranger's card with known keys was trusted") { _ = try Sharing.add(mixed,proven:false,in:wil,now:clock) }
        try await refuses("a stranger's card with known keys was added after the words") { _ = try Sharing.add(mixed,proven:true,in:wil,now:clock) }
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
        let (next,id) = try Sharing.add(Sharing.myCard(dan,me:danPhone,now:made).card,proven:true,in:wil,now:clock)
        dan = try Sharing.add(Sharing.myCard(wil,me:wilPhone,now:made).card,proven:true,in:dan,now:clock).body      // Wil is in Dan's People
        return (next,dan,id,account)
    }
    await test("T-525 a share is sealed for each of the person's devices, with the time made, a 24-hour deadline and its ID bound in") {
        let s = try setup()
        let file = try Sharing.seal(s.account.id,for:s.person,in:s.wil,me:wilPhone,now:made).file
        let head = try ShareFile.head(file).head
        try expect(head.to.count == 2 && head.made == made && head.until == made+86_400 && head.from == "Wil","the header is \(head)")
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
        _ = try opens(file,danPhone,s.dan.sharing,at:made+86_400+120)
        let late = refusal { _ = try opens(file,danPhone,s.dan.sharing,at:made+86_400+121) }
        try expect(late == .ended(made+86_400,"Wil"),"after the slack: \(String(describing:late))")
        let zone = TimeZone(identifier:"America/New_York")!
        try expect(late?.words(at:zone,now:made+86_700).text == "This share expired at 3:00 AM. Ask Wil to share it again.","the words are \(late!.words(at:zone,now:made+86_700).text)")
        try expect(late?.words().title == "This share has expired","the title is \(late!.words().title)")
        try expect(late?.words(at:zone,now:made+3*86_400).text == "This share expired on Jan 16 at 3:00 AM. Ask Wil to share it again.","the words on a later day are \(late!.words(at:zone,now:made+3*86_400).text)")
        _ = try opens(file,danPhone,s.dan.sharing,at:made-120)
        try expect(refusal { _ = try opens(file,danPhone,s.dan.sharing,at:made-121) } == .early("Wil"),"a share from the future opened")
        for text in [late!.words().text,ShareRefusal.otherDevice("Wil").words().text,ShareRefusal.early("Wil").words().text] {
            try expect(!text.contains("\u{2014}"),"an em dash in \(text)")
        }
    }
    await test("T-562 a share opens for 24 hours, one from 2.7.4 or earlier for its own 5 minutes, and no other limit is taken") {
        let s = try setup()
        let file = try Sharing.seal(s.account.id,for:s.person,in:s.wil,me:wilPhone,now:made).file
        try expect(ShareRules.life == 24*3600,"the limit is \(ShareRules.life)")
        try expect((try? opens(file,danPhone,s.dan.sharing,at:made+24*3600-1)) != nil,"it did not open just before its deadline")
        try expect((try? opens(file,danPad,s.dan.sharing,at:made+24*3600+120)) != nil,"it did not open within the slack")
        try expect(refusal { _ = try opens(file,danPhone,s.dan.sharing,at:made+24*3600+121) } == .ended(made+24*3600,"Wil"),"it opened after the slack")
        // Once added, it is refused for as long as it would open, and long after, with the book tidied at every step.
        let taken = try Sharing.take(opens(file,danPhone,s.dan.sharing),into:s.dan,now:made)
        for later in [made+24*3600-1,made+24*3600+120,made+30*86_400] {
            let book = taken.sharing.merged(with:[],now:later)
            try expect(refusal { _ = try opens(file,danPad,book,at:later) } == .taken,"a used share was forgotten after \(later-made) s")
        }
        // A real share of 2.7.0, with its 5 minutes: opened to its own deadline and the slack, not to 24 hours.
        let receiver = chip("v270-receiver"), body = try owner("Wil",receiver)
        guard let old = Data(base64Encoded:Version270.share) else { throw Failed(message:"the 2.7.0 share does not decode") }
        try expect(try ShareFile.head(old).head.until == made+300,"the 2.7.0 share has another limit")
        try expect((try? opens(old,receiver,body.sharing,at:made+299)) != nil && (try? opens(old,receiver,body.sharing,at:made+420)) != nil,"a 5-minute share did not open")
        try expect(refusal { _ = try opens(old,receiver,body.sharing,at:made+421) } == .ended(made+300,"the sender"),"a 5-minute share opened after its own deadline")
        // Signed files with other limits. The header alone decides, so nothing is opened.
        for limit in [1,300,24*3600] { try expect((try? ShareFile.head(forged(made:made,until:made+limit,to:danPhone))) != nil,"a limit of \(limit) s was refused") }
        for limit in [0,-1,-300,24*3600+1,7*86_400] {
            let odd = try forged(made:made,until:made+limit,to:danPhone)
            try expect(refusal { _ = try ShareFile.head(odd) } == .changed,"a limit of \(limit) s was taken")
        }
        for (from,until) in [(0,Int.max),(Int.min,Int.max),(Int.max,Int.min),(Int.min,Int.min+300),(1<<40,(1<<40)+300)] {
            let odd = try forged(made:from,until:until,to:danPhone)
            try expect(refusal { _ = try ShareFile.head(odd) } == .changed,"made \(from) until \(until) was taken")
        }
        for text in [PeopleWords.note,PeopleWords.pickNote,PeopleWords.shareNote("Dan")] { try expect(text.contains("24 hours"),"the words are \(text)") }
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
        try expect(Sync.merge(pad,with:[],now:made+31*86_400).sharing.taken.isEmpty == false && SharingBook(taken:[got.id:made+86_400]).merged(with:[],now:made+1+31*86_400).taken.isEmpty,"the 30 days are wrong")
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
        let (withWil,wilID) = try Sharing.add(wilCard,proven:true,in:named,now:clock)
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
    await test("T-531 two devices of the owner that add the same person before they sync end with one record, the same on both, and updates stay silent") {
        let dan = chip("fold-dan"), danPad = chip("fold-dan-pad"), phone = chip("fold-wil"), mac = chip("fold-wil-mac")
        let card = try Sharing.myCard(owner("Dan",dan),me:dan,now:made).card
        // Both add Dan's card before either has seen the other's file. The Mac also gives him its own label.
        let onPhone = try Sharing.add(card,proven:true,in:owner("Wil",phone),now:clock).body
        var onMac = try owner("Wil",mac,label:"Mac")
        onMac.sync?.device = UUID()
        let added = try Sharing.add(card,proven:true,in:onMac,now:clock)
        onMac = try Sharing.rename(added.person,to:"Dan at work",in:added.body)
        let a = try Sync.merge(onPhone,with:[onMac.shared!],now:made), b = try Sync.merge(onMac,with:[onPhone.shared!],now:made)
        try expect(a.sharing.list.count == 1 && a.sharing.people == b.sharing.people,"the devices keep \(a.sharing.list.count) and \(b.sharing.list.count) records, or different ones")
        guard let one = a.sharing.list.first else { throw Failed(message:"Dan is gone") }
        try expect(one.name == "Dan at work" && one.devices == card.devices && a.sharing.person(signedBy:card.signerKeys.sign)?.id == one.id,"Dan is \(one)")
        // Merged again, in either order, nothing changes; an older copy of the other record does not come back.
        try expect(try Sync.merge(a,with:[b.shared!,onMac.shared!,onPhone.shared!],now:made).sharing.people == a.sharing.people,"a later merge changed People")
        // A share from Dan is known, and his next card, with a new iPad, still updates him without the words.
        var his = try Sync.merge(owner("Dan",dan),with:[owner("Dan",danPad,label:"iPad").shared!],now:made)
        let withWil = try Sharing.add(Sharing.myCard(a,me:phone,now:made).card,proven:true,in:his,now:clock)
        var account = demoAccount("Quarry")
        account.id = UUID()
        his = Sync.change(withWil.body,to:[account],now:made)
        let file = try Sharing.seal(account.id,for:withWil.person,in:his,me:dan,now:made+60).file
        let (got,after) = try Sharing.open(file,in:a,me:phone,now:made+60)
        try expect(got.known && got.sender == "Dan at work" && got.cardCheck == .update(one.id) && after.sharing.people[one.id]?.devices.count == 2,"the share is \(got.sender), \(String(describing:got.cardCheck))")
        // Removing him on one device holds, also against a device that still has its own record.
        let removed = Sharing.remove(one.id,in:a)
        try expect(try Sync.merge(removed,with:[onMac.shared!,onPhone.shared!],now:made).sharing.list.isEmpty,"an older record brought Dan back")
    }
    await test("T-531 folding never gives a trusted person keys that only one record had") {
        let dan = chip("fold2-dan"), danPad = chip("fold2-pad"), eve = chip("fold2-eve"), phone = chip("fold2-wil"), mac = chip("fold2-wil-mac")
        let first = try Sharing.myCard(owner("Dan",dan),me:dan,now:made).card
        // The phone has Dan with his iPad already (his signed update); the Mac added his first card before syncing.
        var his = try Sync.merge(owner("Dan",dan),with:[owner("Dan",danPad,label:"iPad").shared!],now:made)
        his = try Sharing.name("Dan",in:his)
        let later = try Sharing.myCard(his,me:dan,now:made+60).card
        var onPhone = try Sharing.add(first,proven:true,in:owner("Wil",phone),now:clock).body
        onPhone = try Sharing.add(later,proven:false,in:onPhone,now:clock).body
        var onMac = try owner("Wil",mac,label:"Mac")
        onMac.sync?.device = UUID()
        onMac = try Sharing.add(first,proven:true,in:onMac,now:clock).body
        let a = try Sync.merge(onPhone,with:[onMac.shared!],now:made)
        guard let one = a.sharing.list.first, a.sharing.list.count == 1 else { throw Failed(message:"\(a.sharing.list.count) records") }
        try expect(one.devices == first.devices && one.cardMade == made,"Dan kept \(one.devices.count) devices, card of \(String(describing:one.cardMade))")
        try expect(a.sharing.check(later,now:clock) == .update(one.id),"his newer card is \(a.sharing.check(later,now:clock))")
        // Eve's card with Dan's key beside hers, confirmed on the Mac before it knew Dan: Eve's key is never Dan's.
        let mixed = try Card.make(name:"Eve",devices:first.devices+[keys(eve)],signer:keys(eve),made:made) { try eve.sign($0) }
        var macEve = try owner("Wil",mac,label:"Mac")
        macEve.sync?.device = UUID()
        macEve = try Sharing.add(mixed,proven:true,in:macEve,now:clock).body
        let phoneDan = try Sharing.add(first,proven:true,in:owner("Wil",phone),now:clock).body
        let folded = try Sync.merge(phoneDan,with:[macEve.shared!],now:made).sharing
        try expect(folded.list.count == 1 && folded.list[0].devices == first.devices && folded.person(signedBy:try keys(eve).sign) == nil,"Eve's key was trusted: \(folded.list.map(\.devices.count))")
    }
    await test("T-531 a person's name is the owner's label: prefilled, editable, never changed by a card, and merged across devices") {
        let phone = chip("w"), dan = chip("d")
        var wil = try owner("Wil",phone)
        let card = try Sharing.myCard(owner("Daniel B.",dan),me:dan,now:made).card
        let (added,id) = try Sharing.add(card,proven:true,in:wil,now:clock)
        try expect(added.sharing.people[id]?.name == "Daniel B.","not prefilled from the card")
        wil = try Sharing.rename(id,to:"  Dan\nfrom work ",in:added)
        try expect(wil.sharing.people[id]?.name == "Dan from work","the name is \(String(describing:wil.sharing.people[id]?.name))")
        try await refuses("an empty name was kept") { _ = try Sharing.rename(id,to:"   ",in:wil) }
        // His new card with another name of his own: the label stays.
        let renamed = try Sharing.myCard(Sharing.name("Daniel Brooks",in:owner("Daniel B.",dan)),me:dan,now:made+5).card
        let after = try Sharing.add(renamed,proven:false,in:wil,now:clock).body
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
        let wil = try Sharing.add(card,proven:true,in:owner("Dan",chip("dan-quiet")),now:clock).body
        let sent = String(decoding:try JSONEncoder().encode(wil.shared!.sharing!),as:UTF8.self)
        try expect(sent.range(of:"Studio") == nil && sent.range(of:"label") == nil,"sharing in iCloud names a device")
        // A card from before, with a name for each device: read, and the names are gone.
        let old = chip("old-card")
        let h = try old.handles(create:true)!
        let oldBody = try JSONSerialization.data(withJSONObject:["version":1,"name":"Sam","made":made,
            "devices":[["agree":h.agreeKey.base64EncodedString(),"sign":h.signKey.base64EncodedString(),"label":"Sam's iPad"]]])
        let oldCard = try Card(text:Card.qrPrefix+[oldBody.base64URL,"0",try old.sign(Card.magic+oldBody).base64URL].joined(separator:"."))
        let kept = try JSONEncoder().encode(Sharing.add(oldCard,proven:true,in:owner("Wil",chip("w")),now:clock).body.sharing)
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
        let (added,id) = try Sharing.add(first,proven:true,name:"Dan from the office",in:wil,now:clock)
        try expect(added.sharing.people[id]?.name == "Dan from the office" && added.sharing.people[id]?.cardName == "Daniel","the label chosen when adding was not kept")
        try await refuses("an empty label was accepted when adding") { _ = try Sharing.add(first,proven:true,name:"  ",in:wil,now:clock) }
        // A new iPad, vouched for by his phone, and a new name of his own: an update without words.
        var his = try Sharing.name("Daniel Brooks",in:owner("Daniel",dan))
        his = try Sync.merge(his,with:[owner("Daniel",danPad,label:"iPad").shared!],now:made)
        let update = try Sharing.myCard(his,me:dan,now:made+60).card
        try expect(added.sharing.check(update,now:clock) == .update(id),"the update is \(added.sharing.check(update,now:clock))")
        let after = try Sharing.add(update,proven:false,name:"Ignored",in:added,now:clock).body
        try expect(after.sharing.people[id]?.name == "Dan from the office","a silent update changed the label to \(String(describing:after.sharing.people[id]?.name))")
        try expect(after.sharing.people[id]?.cardName == "Daniel Brooks" && after.sharing.people[id]?.devices.count == 2,"the update did not arrive")
        try expect(PeopleWords.callsThemselves(after.sharing.people[id]!) == "Calls themselves: Daniel Brooks","the second line is wrong")
        // The share picker and a share from him use the label.
        try expect(after.sharing.list.map(\.name) == ["Dan from the office"],"the picker shows another name")
        var account = demoAccount("Harbor")
        account.id = UUID()
        let (hisWithWil,wilID) = try Sharing.add(Sharing.myCard(after,me:chip("w"),now:made).card,proven:true,in:his,now:clock)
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
        let (withDan,danID) = try Sharing.add(danCard,proven:true,in:wil,now:clock)
        wil = withDan
        // Eve signs a card that carries Dan's keys beside her own.
        let mixed = try Card.make(name:"Dan",devices:danCard.devices+[keys(eve)],signer:keys(eve),made:made+10) { try eve.sign($0) }
        try expect(wil.sharing.check(mixed,now:clock) == .words(nil),"a stranger's card with Dan's keys is \(wil.sharing.check(mixed,now:clock))")
        try await refuses("a card with Dan's keys was added after the words") { _ = try Sharing.add(mixed,proven:true,in:wil,now:clock) }
        try await refuses("a card with Dan's keys was added nearby") { _ = try Sharing.add(mixed,proven:true,name:"Eve",in:wil,now:clock) }
        try expect(wil.sharing.people[danID]?.devices == danCard.devices,"Dan's keys changed")
        // A person whose key is trusted signs a card that also holds another person's key: no silent update either.
        let sam = chip("sub-sam")
        let samCard = try Sharing.myCard(owner("Sam",sam),me:sam,now:made).card
        let (withSam,samID) = try Sharing.add(samCard,proven:true,in:wil,now:clock)
        let grab = try Card.make(name:"Sam",devices:samCard.devices+danCard.devices,signer:samCard.devices[0],made:made+20) { try sam.sign($0) }
        try expect(withSam.sharing.check(grab,now:clock) == .words(nil),"Sam's card with Dan's keys is \(withSam.sharing.check(grab,now:clock))")
        try await refuses("Sam's card took Dan's keys") { _ = try Sharing.add(grab,proven:false,in:withSam,now:clock) }
        try await refuses("Sam's card took Dan's keys after the words") { _ = try Sharing.add(grab,proven:true,in:withSam,now:clock) }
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
        let (wil,id) = try Sharing.add(newer,proven:true,in:owner("Wil",chip("w")),now:clock)
        try expect(wil.sharing.check(older,now:clock) == .words(id),"an older card is \(wil.sharing.check(older,now:clock))")
        try await refuses("an older card rolled Dan back without the words") { _ = try Sharing.add(older,proven:false,in:wil,now:clock) }
        try expect(wil.sharing.people[id]?.devices.count == 2,"Dan lost his iPad")
        let later = try Sharing.myCard(his,me:dan,now:made+200).card
        try expect(wil.sharing.check(later,now:clock) == .same(id) || wil.sharing.check(later,now:clock) == .update(id),"a newer card of the same devices is \(wil.sharing.check(later,now:clock))")
    }
    await test("T-523 the 6 words are never made when the derivation fails") {
        let k = try keys(chip("words-fail"))
        try await refuses("words came out of a failed derivation") { _ = try CardWords.of([k],rounds:0) }
    }
    await test("T-527 an unknown sender is shown as unknown with a key fingerprint, never by a name in People") {
        let me = chip("rx"), mallory = chip("mallory-signer")
        var book = try owner("Wil",me)
        let dad = try Sharing.myCard(owner("Dad",chip("real-dad")),me:chip("real-dad"),now:made).card
        book = try Sharing.add(dad,proven:true,in:book,now:clock).body
        // Mallory seals a real share for this device and calls herself Dad.
        var account = demoAccount("Bait")
        account.id = UUID()
        let file = try ShareFile.seal(account,to:[keys(me)],from:"Dad",card:nil,made:made,me:mallory)
        let got = try opens(file,me,book.sharing)
        let fingerprint = ShareFile.fingerprint(try mallory.handles(create:false)!.signKey)
        try expect(!got.known && got.sender == "Unknown sender, says it is Dad (key \(fingerprint))","the sender reads \(got.sender)")
        try expect(fingerprint.count == 9 && fingerprint.dropFirst(4).first == " ","the fingerprint is \(fingerprint)")
    }
}

// 2.7.1 (ISA F23): the sender's card inside every share, and adding each other with one set of 6 words.
@MainActor private static func carried() async {
    let wilPhone = chip("carry-wil"), wilMac = chip("carry-wil-mac"), danPhone = chip("carry-dan"), danPad = chip("carry-dan-pad")
    // Wil and Dan, each in the other's People from cards made at `made`. Wil has one account to share.
    func pair() throws -> (wil: VaultBody,dan: VaultBody,danID: UUID,wilID: UUID,account: Account) {
        var wil = try owner("Wil",wilPhone), dan = try owner("Dan",danPhone)
        let account = demoAccount("Northwind")
        wil = Sync.change(wil,to:[account],now:made)
        let (withDan,danID) = try Sharing.add(Sharing.myCard(dan,me:danPhone,now:made).card,proven:true,in:wil,now:clock)
        let (withWil,wilID) = try Sharing.add(Sharing.myCard(wil,me:wilPhone,now:made).card,proven:true,in:dan,now:clock)
        return (withDan,withWil,danID,wilID,account)
    }
    // An account of Dan's, made after his pad joined, with a new name of his own.
    func danWithPad(_ dan: VaultBody) throws -> (body: VaultBody,account: Account) {
        var next = try Sync.merge(dan,with:[owner("Dan",danPad,label:"iPad").shared!],now:made)
        next = try Sharing.name("Daniel Brooks",in:next)
        var account = demoAccount("Quarry")
        account.id = UUID()
        return (Sync.change(next,to:[account],now:made),account)
    }
    await test("T-536 every share carries the sender's card, sealed inside and signed by the device that signed the share") {
        let p = try pair()
        let (file,after) = try Sharing.seal(p.account.id,for:p.danID,in:p.wil,me:wilPhone,now:made)
        let head = try ShareFile.head(file).head
        let got = try opens(file,danPhone,p.dan.sharing)
        guard let card = got.card else { throw Failed(message:"the share has no card") }
        try expect(card.signerKeys.sign == head.signer && card.name == "Wil" && Set(card.devices) == Set(p.wil.sharing.mine) && card.answers == nil,"the card is \(card)")
        try expect(got.cardCheck == .same(p.wilID),"the check is \(String(describing:got.cardCheck))")
        try expect(after.sharing.cards[card.digest.base64URL] == made,"the card in the share was not remembered, so no reply could answer it")
        try expect(file.range(of:Data(Card.qrPrefix.utf8)) == nil && file.range(of:card.body.base64EncodedData()) == nil,"the card is readable in the file")
        // A card of another device of the sender, his Mac, in a share his phone signs: refused.
        var mac = try owner("Wil",wilMac,label:"Mac")
        mac = try Sync.merge(mac,with:[p.wil.shared!],now:made)
        let macCard = try Sharing.myCard(mac,me:wilMac,now:made).card
        let devices = p.wil.sharing.people[p.danID]!.devices
        let mixed = try ShareFile.seal(p.account,to:devices,from:"Wil",card:macCard,made:made,me:wilPhone)
        try expect(refusal { _ = try opens(mixed,danPhone,p.dan.sharing) } == .changed,"a card of another device was accepted")
        // Somebody else's card in Wil's share: refused.
        let danCard = try Sharing.myCard(p.dan,me:danPhone,now:made).card
        let foreign = try ShareFile.seal(p.account,to:devices,from:"Wil",card:danCard,made:made,me:wilPhone)
        try expect(refusal { _ = try opens(foreign,danPhone,p.dan.sharing) } == .changed,"a card of another person was accepted")
    }
    await test("T-537 a share whose card is signed by a key trusted for that person updates them at once, and keeps the owner's label") {
        let p = try pair()
        let wil = try Sharing.rename(p.danID,to:"Dan at work",in:p.wil)
        let (dan,account) = try danWithPad(p.dan)
        let file = try Sharing.seal(account.id,for:p.wilID,in:dan,me:danPhone,now:made+60).file
        let (got,next) = try Sharing.open(file,in:wil,me:wilPhone,now:made+60)
        try expect(got.cardCheck == .update(p.danID) && got.known && got.sender == "Dan at work","opened as \(String(describing:got.cardCheck)), \(got.sender)")
        let person = next.sharing.people[p.danID]
        try expect(person?.devices.count == 2 && person?.name == "Dan at work" && person?.cardName == "Daniel Brooks" && person?.cardMade == made+60,"Dan is \(String(describing:person))")
        try expect(next.sharing.list.count == 1 && next.accounts == wil.accounts,"opening changed more than Dan")
        // The account is added as before, and Dan stays updated.
        let taken = try Sharing.take(got,into:next,now:made+60)
        try expect(taken.accounts.contains { $0.site == "Quarry" } && taken.sharing.people[p.danID] == person,"adding lost the update")
        // Opened again, the same card is no news.
        let (again,same) = try Sharing.open(file,in:next,me:wilPhone,now:made+60)
        try expect(again.cardCheck == .same(p.danID) && same == next,"the second opening is \(String(describing:again.cardCheck))")
    }
    await test("T-537 a card dated far ahead never updates silently, and cannot block the updates after it") {
        let p = try pair()
        let (dan,account) = try danWithPad(p.dan)
        let pad = try keys(danPad), phone = try keys(danPhone)
        // Dan's trusted phone signs a card dated decades ahead, and one beyond what the numbers here can take.
        let ahead = try Card.make(name:"Dan",devices:[phone,pad],signer:phone,made:made+40*365*86_400) { try danPhone.sign($0) }
        try expect(p.wil.sharing.check(ahead,now:clock) == .words(p.danID),"a card from the future is \(p.wil.sharing.check(ahead,now:clock))")
        try await refuses("a card from the future updated Dan without the words") { _ = try Sharing.add(ahead,proven:false,in:p.wil,now:clock) }
        try await refuses("a card dated Int.max/2 was made") { _ = try Card.make(name:"Dan",devices:[phone,pad],signer:phone,made:Int.max/2) { try danPhone.sign($0) } }
        for when in [Int.max/2,-1] {
            let raw = try JSONSerialization.data(withJSONObject:["version":1,"name":"Dan","made":when,
                "devices":[["agree":phone.agree.base64EncodedString(),"sign":phone.sign.base64EncodedString()]]])
            let text = Card.qrPrefix+[raw.base64URL,"0",try danPhone.sign(Card.magic+raw).base64URL].joined(separator:".")
            try await refuses("a signed card dated \(when) was read") { _ = try Card(text:text) }
        }
        // Even with the words, Dan is kept as of now: his next real card still updates him silently.
        let confirmed = try Sharing.add(ahead,proven:true,in:p.wil,now:clock).body
        try expect(confirmed.sharing.people[p.danID]?.cardMade == clock+ShareRules.slack,"kept as made \(String(describing:confirmed.sharing.people[p.danID]?.cardMade))")
        let next = try Card.make(name:"Dan B",devices:[phone,pad],signer:phone,made:clock+600) { try danPhone.sign($0) }
        try expect(confirmed.sharing.check(next,now:clock+600) == .update(p.danID),"the next card is \(confirmed.sharing.check(next,now:clock+600))")
        // A date kept by an earlier version beyond the clock counts as unknown, so it blocks nothing.
        var poisoned = confirmed
        poisoned.sharing.people[p.danID]?.cardMade = Int.max/2
        try expect(poisoned.sharing.check(next,now:clock+600) == .update(p.danID),"a kept date far ahead blocks updates")
        // In a share: the card of a share dated ahead of the receiver's clock (inside the slack the share still opens) is no update.
        let file = try Sharing.seal(account.id,for:p.wilID,in:dan,me:danPhone,now:clock+119).file
        let (got,after) = try Sharing.open(file,in:p.wil,me:wilPhone,now:clock)
        try expect(got.cardCheck == .update(p.danID) && after.sharing.people[p.danID]?.cardMade == clock+119,"inside the slack: \(String(describing:got.cardCheck))")
        let early = try Sharing.seal(account.id,for:p.wilID,in:dan,me:danPhone,now:clock+121).file
        try expect(refusal { _ = try Sharing.open(early,in:p.wil,me:wilPhone,now:clock) } == .early("Dan"),"a share from the future opened")
    }
    await test("T-538 a share from someone not in People adds the account as before, and never adds its sender") {
        let p = try pair(), riley = chip("carry-riley")
        var rileyBody = try owner("Riley Chen",riley)
        var account = demoAccount("Lakeside")
        account.id = UUID()
        rileyBody = Sync.change(rileyBody,to:[account],now:made)
        let (withWil,wilID) = try Sharing.add(Sharing.myCard(p.wil,me:wilPhone,now:made).card,proven:true,in:rileyBody,now:clock)
        let file = try Sharing.seal(account.id,for:wilID,in:withWil,me:riley,now:made).file
        let (got,next) = try Sharing.open(file,in:p.wil,me:wilPhone,now:made)
        guard let card = got.card else { throw Failed(message:"the share has no card") }
        try expect(!got.known && got.cardCheck == .new && card.name == "Riley Chen","opened as \(String(describing:got.cardCheck)), known \(got.known)")
        try expect(got.sender.hasPrefix("Unknown sender, says it is Riley Chen (key "),"the sender reads \(got.sender)")
        try expect(next == p.wil,"opening a stranger's share changed the vault")
        let taken = try Sharing.take(got,into:next,now:made)
        try expect(taken.accounts.map(\.site).sorted() == ["Lakeside","Northwind"] && taken.sharing.people == p.wil.sharing.people,"adding the account changed People")
        // Her card in the share proves nothing about who sent it: without the 6 words it adds nobody.
        try await refuses("a stranger in a share was added without the words") { _ = try Sharing.add(card,proven:false,in:taken,now:clock) }
    }
    await test("T-539 a card inside a share never makes a person trusted, nor adds a key to one, without the words or a trusted signer") {
        let p = try pair(), eve = chip("carry-eve")
        let danCard = try Sharing.myCard(p.dan,me:danPhone,now:made).card
        var bait = demoAccount("Bait")
        bait.id = UUID()
        let to = [p.wil.sharing.own!]
        // Eve's real share to Wil, her card carrying Dan's keys beside hers.
        let mixed = try Card.make(name:"Dan",devices:danCard.devices+[keys(eve)],signer:keys(eve),made:made+100) { try eve.sign($0) }
        let file = try ShareFile.seal(bait,to:to,from:"Dan",card:mixed,made:made,me:eve)
        let (got,next) = try Sharing.open(file,in:p.wil,me:wilPhone,now:made)
        try expect(got.cardCheck == .words(nil) && !got.known && next == p.wil,"Eve's card did \(String(describing:got.cardCheck))")
        try expect(!next.sharing.canAnswer(mixed),"Eve's card may be answered")
        try await refuses("Eve's card was added after the words") { _ = try Sharing.add(mixed,proven:true,in:next,now:clock) }
        // Dan's new phone, never trusted, signs a share whose card names his trusted phone too: nothing changes.
        let danNew = chip("carry-dan-new")
        var newBody = try Sync.merge(owner("Dan",danNew,label:"iPhone 17"),with:[p.dan.shared!],now:made)
        newBody = Sync.change(newBody,to:[bait],now:made)
        guard let wilID = newBody.sharing.list.first?.id else { throw Failed(message:"Dan's new phone does not know Wil") }
        let fromNew = try Sharing.seal(bait.id,for:wilID,in:newBody,me:danNew,now:made+100).file
        let (viaNew,afterNew) = try Sharing.open(fromNew,in:p.wil,me:wilPhone,now:made+100)
        try expect(viaNew.cardCheck == .words(nil) && afterNew == p.wil && afterNew.sharing.people[p.danID]?.devices == danCard.devices,"an untrusted phone changed Dan")
        // An older card from Dan's trusted phone, with a new device on it: no silent change.
        let (dan,account) = try danWithPad(p.dan)
        let old = try Sharing.seal(account.id,for:p.wilID,in:dan,me:danPhone,now:made-60).file
        let (viaOld,afterOld) = try Sharing.open(old,in:p.wil,me:wilPhone,now:made)
        try expect(viaOld.cardCheck == .words(p.danID) && afterOld == p.wil,"an older card did \(String(describing:viaOld.cardCheck))")
        // Taking the account never trusts the card either.
        try expect(try Sharing.take(got,into:next,now:made).sharing.people == p.wil.sharing.people,"taking Eve's account changed People")
    }
    await test("T-538 the iPhone stand-in shows a stranger's share, a share that updates Jamie, and a reply to its own card") {
        let book = DemoSharing.book
        func opened(_ kind: String) throws -> ReceivedShare {
            guard let url = DemoSharing.file(kind) else { throw Failed(message:"no stand-in file \(kind)") }
            return try ShareFile.open(Data(contentsOf:url),me:DemoSharing.this,book:book,now:Demo.now)
        }
        let stranger = try opened("stranger"), vouched = try opened("vouched"), plain = try opened("share")
        try expect(stranger.cardCheck == .new && stranger.card?.name == "Riley Chen" && !stranger.known,"the stranger's share is \(String(describing:stranger.cardCheck))")
        guard case .update? = vouched.cardCheck, vouched.known, case .same? = plain.cardCheck else {
            throw Failed(message:"Jamie's shares are \(String(describing:vouched.cardCheck)) and \(String(describing:plain.cardCheck))")
        }
        guard let url = DemoSharing.file("reply") else { throw Failed(message:"no stand-in reply") }
        let reply = try Card(file:Data(contentsOf:url))
        try expect(book.answered(reply) == DemoSharing.sent.digest && (try book.words(for:reply)) == (try reply.words(answering:DemoSharing.sent)),"the stand-in reply is a plain card")
    }
}

@MainActor private static func bothWays() async {
    let a = chip("both-ann"), b = chip("both-ben")
    // Ann sends her card; Ben opens it and sends his back.
    func exchange() throws -> (ann: VaultBody,ben: VaultBody,sent: Card,reply: Card) {
        let (sent,ann) = try Sharing.myCard(owner("Ann",a),me:a,now:made)
        let (reply,ben) = try Sharing.reply(to:Card(file:sent.file),in:owner("Ben",b),me:b,now:made+30)
        return (ann,ben,sent,reply)
    }
    await test("T-540 after a card opens from a distance the owner can send their own card back, and that reply names the card it answers") {
        let ben = try owner("Ben",b)
        let e = try exchange()
        try expect(e.ann.sharing.cards[e.sent.digest.base64URL] == made,"Ann's card was not remembered")
        let arrived = try Card(file:e.sent.file)
        try expect(ben.sharing.canAnswer(arrived) && ben.sharing.answered(arrived) == nil && arrived.answers == nil,"Ben is not offered to answer")
        let back = try Card(file:e.reply.file)
        try expect(back == e.reply && back.answers == e.sent.digest && back.name == "Ben" && back.signerKeys == (try keys(b)),"the reply is \(back)")
        try expect(e.ben.sharing.cards[back.digest.base64URL] == made+30,"Ben's reply was not remembered")
        // The answer is signed inside the reply: another one breaks the card.
        let parts = back.text.dropFirst(Card.qrPrefix.count).split(separator:".").map(String.init)
        var json = try JSONSerialization.jsonObject(with:back.body) as! [String:Any]
        json["answers"] = Data(repeating:9,count:32).base64EncodedString()
        let swapped = Card.qrPrefix+[try JSONSerialization.data(withJSONObject:json).base64URL,parts[1],parts[2]].joined(separator:".")
        try await refuses("a reply with another answer was read") { _ = try Card(text:swapped) }
        // Ann knows it as a reply to her card, on her phone and on her Mac, which learns her cards through iCloud.
        try expect(e.ann.sharing.answered(back) == e.sent.digest && !e.ann.sharing.canAnswer(back),"Ann does not know the reply")
        let mac = try Sync.merge(owner("Ann",chip("both-ann-mac"),label:"Mac"),with:[e.ann.shared!],now:made)
        try expect(mac.sharing.answered(back) == e.sent.digest,"Ann's Mac does not know the reply")
        // Nothing goes back for the owner's own card, nor for a reply to one of theirs.
        try await refuses("the owner answered their own card") { _ = try Sharing.reply(to:e.sent,in:e.ann,me:a,now:made) }
        try await refuses("a reply was answered") { _ = try Sharing.reply(to:back,in:e.ann,me:a,now:made) }
        // The card inside a share can be answered as well: sealing remembers it.
        var ann = e.ann
        let (added,benID) = try Sharing.add(back,proven:true,in:ann,now:clock)
        var account = demoAccount("Harbor")
        account.id = UUID()
        ann = Sync.change(added,to:[account],now:made)
        let (file,sealed) = try Sharing.seal(account.id,for:benID,in:ann,me:a,now:made+40)
        let got = try opens(file,b,e.ben.sharing,at:made+40)
        try expect(sealed.sharing.answered(try Sharing.reply(to:got.card!,in:e.ben,me:b,now:made+50).card) == got.card?.digest,"a reply to the card in a share is not known")
    }
    await test("T-541 the 6 words for a card and its reply come from both cards, are the same on both screens, and change when either card changes") {
        let e = try exchange()
        let onBen = try e.reply.words(answering:Card(file:e.sent.file))
        let onAnn = try e.ann.sharing.words(for:Card(file:e.reply.file))
        try expect(onBen == onAnn && onBen.count == 6 && Set(onBen).isSubset(of:Set(cardWordList)),"Ben sees \(onBen), Ann sees \(onAnn)")
        try expect(onBen != (try e.sent.words) && onBen != (try e.reply.words),"the words are those of one card")
        // Ann's card changes (a new name of her own): new words.
        let (sent2,ann2) = try Sharing.myCard(Sharing.name("Ann Lee",in:e.ann),me:a,now:made+5)
        try expect(sent2 != e.sent,"Ann's renamed card is her old one")
        let reply2 = try Sharing.reply(to:sent2,in:owner("Ben",b),me:b,now:made+30).card
        try expect(try reply2.words(answering:sent2) != onBen && ann2.sharing.words(for:reply2) == reply2.words(answering:sent2),"a new card of Ann's kept the words")
        // Ben's reply changes: new words, the same on both screens.
        let later = try Sharing.reply(to:e.sent,in:owner("Ben",b),me:b,now:made+31).card
        try expect(try later.words(answering:e.sent) != onBen && e.ann.sharing.words(for:later) == later.words(answering:e.sent),"a new reply kept the words")
        // A reply is checked only against the card it names.
        try await refuses("a reply gave words for a card it does not answer") { _ = try e.reply.words(answering:sent2) }
        try await refuses("a plain card gave the words of two") { _ = try CardWords.of(answered:e.sent.digest,reply:e.sent) }
    }
    await test("T-542 when both owners confirm the same 6 words each adds the other, so one call verifies both directions") {
        let e = try exchange()
        let atBen = try Card(file:e.sent.file), atAnn = try Card(file:e.reply.file)
        try expect(e.ben.sharing.check(atBen,now:clock) == .new && e.ann.sharing.check(atAnn,now:clock) == .new,"someone was added before the call")
        let benWords = try e.reply.words(answering:atBen), annWords = try e.ann.sharing.words(for:atAnn)
        try expect(benWords == annWords,"the screens differ")
        // Both read the same words on the call and confirm.
        let (ben,annID) = try Sharing.add(atBen,proven:true,in:e.ben,now:clock)
        let (ann,benID) = try Sharing.add(atAnn,proven:true,in:e.ann,now:clock)
        try expect(ann.sharing.people[benID]?.devices == [try keys(b)] && ann.sharing.people[benID]?.name == "Ben","Ann did not add Ben")
        try expect(ben.sharing.people[annID]?.devices == [try keys(a)] && ben.sharing.people[annID]?.name == "Ann","Ben did not add Ann")
        // Each can now share with the other, and is known by name.
        var account = demoAccount("Northwind")
        account.id = UUID()
        let file = try Sharing.seal(account.id,for:annID,in:Sync.change(ben,to:[account],now:made),me:b,now:made+60).file
        let got = try opens(file,a,ann.sharing,at:made+60)
        try expect(got.known && got.sender == "Ben" && got.cardCheck == .same(benID),"Ann sees \(got.sender), \(String(describing:got.cardCheck))")
    }
    await test("T-543 a reply that answers a card this owner never made is a plain card, and its words never verify the other direction") {
        let e = try exchange(), eve = chip("both-eve")
        let eveCard = try Sharing.myCard(owner("Eve",eve),me:eve,now:made).card
        let toEve = try Sharing.reply(to:eveCard,in:owner("Ben",b),me:b,now:made+30).card
        // Ben's answer to Eve reaches Ann: a plain card to her, with the words of that card alone.
        let arrived = try Card(file:toEve.file)
        try expect(e.ann.sharing.answered(arrived) == nil && e.ann.sharing.canAnswer(arrived),"Ann took it for a reply to her")
        let annSees = try e.ann.sharing.words(for:arrived)
        try expect(annSees == (try arrived.words) && annSees != (try toEve.words(answering:eveCard)),"Ann's words verify Ben's call with Eve")
        // A reply that names a digest Ann never made.
        let fake = try Card.make(name:"Ben",devices:[keys(b)],signer:keys(b),made:made,answers:Data(repeating:7,count:32)) { try b.sign($0) }
        try expect(e.ann.sharing.answered(fake) == nil && (try e.ann.sharing.words(for:fake)) == (try fake.words),"a made-up answer counted")
        // Ann's own card, forgotten after 30 days or beyond her newest 64: a reply to it is a plain card again.
        try expect(e.ann.sharing.merged(with:[],now:made+ShareRules.remembered).answered(e.reply) != nil,"forgotten too soon")
        try expect(e.ann.sharing.merged(with:[],now:made+ShareRules.remembered+1).answered(e.reply) == nil,"remembered after 30 days")
        var book = e.ann
        for i in 1...ShareRules.cardsKept { book = try Sharing.myCard(Sharing.name("Ann \(i)",in:book),me:a,now:made+i).body }
        try expect(book.sharing.cards.count == ShareRules.cardsKept && book.sharing.answered(e.reply) == nil,"\(book.sharing.cards.count) cards kept")
        let synced = try Sync.merge(owner("Ann",chip("both-ann-mac"),label:"Mac"),with:[book.shared!,e.ann.shared!],now:made+100)
        try expect(synced.sharing.cards == book.sharing.cards,"two devices keep different cards")
    }
    await test("T-540 showing and sharing reuse the owner's card while it is unchanged, so they never push out a card a reply may answer") {
        let e = try exchange(), ben = chip("both-ben")
        var ann = try Sharing.add(e.reply,proven:true,in:e.ann,now:clock).body
        guard let benID = ann.sharing.list.first?.id else { throw Failed(message:"Ben was not added") }
        var account = demoAccount("Harbor")
        account.id = UUID()
        ann = Sync.change(ann,to:[account],now:made)
        // A hundred shares and cards over 6 days: the same card each time, and nothing new to remember.
        for i in 0..<100 {
            let at = made+i*5000
            let (file,next) = try Sharing.seal(account.id,for:benID,in:ann,me:a,now:at)
            let got = try opens(file,ben,e.ben.sharing,at:at)
            try expect(got.card == e.sent,"share \(i) carried another card")
            ann = try Sharing.myCard(next,me:a,now:at).body
        }
        try expect(ann.sharing.cards.count == 1 && ann.sharing.answered(Card(file:e.reply.file)) == e.sent.digest,"\(ann.sharing.cards.count) cards remembered")
        // A new card when it would be over 7 days old, when the name or the owner's devices change, and never a reply.
        try expect(try Sharing.myCard(ann,me:a,now:made+ShareRules.cardReused+1).card != e.sent,"a card older than 7 days was shown again")
        try expect(try Sharing.myCard(Sharing.name("Ann Lee",in:ann),me:a,now:made+60).card.name == "Ann Lee","a renamed owner showed the old card")
        let withMac = try Sync.merge(ann,with:[owner("Ann",chip("both-ann-mac"),label:"Mac").shared!],now:made+60)
        try expect(try Sharing.myCard(withMac,me:a,now:made+60).card.devices.count == 2,"a new device of the owner is not on the card")
        try expect(e.ben.sharing.latest == nil && ann.sharing.sent?.latest == nil,"a reply is shown again, or the card goes to iCloud")
        // The card is kept in people.v1, and a device never shows a card another device signed.
        let back = try JSONDecoder().decode(SharingBook.self,from:JSONEncoder().encode(ann.sharing))
        try expect(back.latest == ann.sharing.latest && back.reusable(now:made+60) == e.sent,"the card does not read back")
        var other = back
        other.own = withMac.sharing.siblings.first
        try expect(other.reusable(now:made+60) == nil,"a card signed by another device would be shown here")
    }
    await test("T-541 one card is remembered under one spelling only, so two spellings of a digest never count twice") {
        let e = try exchange()
        let key = e.sent.digest.base64URL
        // The same 32 bytes in a second spelling: the last character with bits that a decoder drops.
        let last = key.last!, alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        let index = alphabet.firstIndex(of:last)!
        let twin = String(key.dropLast())+String(alphabet[index ^ 1])
        try expect(Data(base64URL:twin) == e.sent.digest && twin != key,"the test spelling is not a second spelling")
        var json = try JSONSerialization.jsonObject(with:JSONEncoder().encode(e.ann.sharing)) as! [String:Any]
        json["cards"] = [key:made,twin:made+1]
        let read = try JSONDecoder().decode(SharingBook.self,from:JSONSerialization.data(withJSONObject:json))
        try expect(read.cards == [key:made] && read.answered(e.reply) == e.sent.digest,"read as \(read.cards)")
        json["cards"] = [twin:made]
        try expect(try JSONDecoder().decode(SharingBook.self,from:JSONSerialization.data(withJSONObject:json)).cards.isEmpty,"a second spelling was kept")
    }
}

@MainActor private static func older() async {
    await test("T-544 a card made by 2.7.0 still opens as a plain card, with the 6 words 2.7.0 showed, and can be added") {
        let card = try Card(text:Version270.card)
        try expect(card.answers == nil && card.name == "Jamie Rivera" && (try card.words) == Version270.words,"the 2.7.0 card reads as \(card)")
        let wil = try owner("Wil",chip("v270-wil"))
        try expect(wil.sharing.answered(card) == nil && (try wil.sharing.words(for:card)) == Version270.words && wil.sharing.canAnswer(card),"the 2.7.0 card is not plain")
        let (added,id) = try Sharing.add(card,proven:true,in:wil,now:clock)
        try expect(added.sharing.people[id]?.name == "Jamie Rivera","the 2.7.0 card was not added")
        // A plain card made now has no answer in it, as 2.7.0 wrote cards, and an owner who made none keeps no list.
        let fresh = try Sharing.myCard(wil,me:chip("v270-wil"),now:made).card
        try expect(String(decoding:fresh.body,as:UTF8.self).range(of:"answers") == nil,"a plain card names an answer")
        try expect(String(decoding:try JSONEncoder().encode(wil.sharing),as:UTF8.self).range(of:"cards") == nil,"a book without cards writes them")
        try expect(try JSONDecoder().decode(SharingBook.self,from:JSONEncoder().encode(added.sharing)) == added.sharing,"People do not read back")
    }
    await test("T-544 a share made by 2.7.0 still opens, without a card, and its account is added as before") {
        let receiver = chip("v270-receiver")
        let body = try owner("Wil",receiver)
        guard let file = Data(base64Encoded:Version270.share) else { throw Failed(message:"the 2.7.0 share does not decode") }
        let (got,next) = try Sharing.open(file,in:body,me:receiver,now:made)
        try expect(got.id == Version270.shareID && got.account.site == "Harbor Bank" && got.card == nil && got.cardCheck == nil && next == body,
                   "the 2.7.0 share opened as \(got)")
        try expect(try Sharing.take(got,into:next,now:made).accounts.map(\.site) == ["Harbor Bank"],"its account was not added")
        // Its sender, added from the 2.7.0 card, is known by the owner's label.
        let (withJamie,jamie) = try Sharing.add(Card(text:Version270.card),proven:true,in:body,now:clock)
        let named = try Sharing.rename(jamie,to:"Jamie R.",in:withJamie)
        let known = try opens(file,receiver,named.sharing)
        try expect(known.known && known.sender == "Jamie R." && known.cardCheck == nil,"the sender is \(known.sender)")
        try expect(refusal { _ = try opens(file,receiver,named.sharing,at:made+421) } == .ended(made+300,"Jamie R."),"the 2.7.0 deadline is not kept")
    }
}

// The sharing keys go with the vault: a device handed on, or started again, never signs as its owner before.
@MainActor private static func handedOn() async {
    // An iPhone vault in a scratch folder: a random key in place of the Secure Enclave, and software sharing keys.
    func phone(_ share: ShareDevice) throws -> DeviceVaultService {
        let folder = try scratchFolder().appendingPathComponent("TouchOTP",isDirectory:true), key = SymmetricKey(size:.bits256)
        let blank = DeviceFile(version:1,wrapped:Data("not a real key".utf8),peer:Data(repeating:4,count:65),box:Data())
        return DeviceVaultService(cloud:NoCloud(),folder:folder,check:DeviceCheck(name:{ "Face ID" },face:{ _ in { file in
            guard FileManager.default.fileExists(atPath:file.path) else { return (nil,blank,key) }
            let raw = try readLimited(file)
            return (raw,try JSONDecoder().decode(DeviceFile.self,from:raw),key)
        } },passcode:{ _ in }),share:share)
    }
    // The owner's card, made in an open vault, as Show My Code makes it.
    func card(_ service: DeviceVaultService,_ name: String) async throws -> Card {
        let session = try await service.open("test")
        return try await session.sharing { body,now,_,me in try Sharing.myCard(Sharing.name(name,in:body),me:me,now:now) }
    }
    await test("T-548 Start Again and a new vault forget this device's sharing keys, so its next card carries new keys") {
        let keys = ShareDevice(chip:.software(),store:.memory())
        let service = try phone(keys)
        let first = try await card(service,"Wil")
        guard let old = try keys.handles(create:false) else { throw Failed(message:"no keys were made") }
        try expect(first.devices == [DeviceKeys(agree:old.agreeKey,sign:old.signKey)],"the card does not carry this device's keys")
        // The same vault opened again keeps them.
        _ = try await service.open("test")
        try expect(try keys.handles(create:false) == old,"the keys changed while the vault stayed")
        // Start Again: the vault is set aside, and its keys go with it.
        try await service.setAside()
        try expect(try keys.handles(create:false) == nil,"the keys outlived the vault that was set aside")
        // Keys left in the Keychain without a vault (an earlier version, or a Start Again that ended early): a new vault drops them.
        guard let leftover = try keys.handles(create:true) else { throw Failed(message:"no keys") }
        let next = try await card(service,"Kid")
        guard let now = try keys.handles(create:false) else { throw Failed(message:"no new keys") }
        try expect(now != old && now != leftover && next.devices == [DeviceKeys(agree:now.agreeKey,sign:now.signKey)],"the new vault signs with keys from before")
        // The Mac does the same where it makes a new vault, and the real Keychain item is deleted, not emptied.
        let repo = ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? ""
        let store = try String(contentsOfFile:repo+"/Sources/Store.swift",encoding:.utf8), keychain = try String(contentsOfFile:repo+"/Sources/ShareKeys.swift",encoding:.utf8)
        try expect(store.contains("if testDirectory == nil, bytes == nil { try ShareDevice.live?.forget() }"),"the Mac keeps the keys for a new vault")
        try expect(keychain.contains("SecItemDelete(place as CFDictionary)"),"the Keychain item is never deleted")
    }
    await test("T-549 a device that started again never signs a card or opens a share as its owner before") {
        let phoneKeys = ShareDevice(chip:.software(),store:.memory()), mac = chip("handed-mac"), dan = chip("handed-dan")
        let service = try phone(phoneKeys)
        let old = try await card(service,"Wil")
        // Dan trusts Wil's phone, and Wil's Mac, from a card the phone signed.
        let both = try Card.make(name:"Wil",devices:old.devices+[keys(mac)],signer:old.devices[0],made:made) { try phoneKeys.sign($0) }
        var danBody = try owner("Dan",dan)
        let (withWil,wilID) = try Sharing.add(both,proven:true,in:danBody,now:clock)
        var account = demoAccount("Harbor")
        account.id = UUID()
        danBody = Sync.change(withWil,to:[account],now:made)
        let file = try Sharing.seal(account.id,for:wilID,in:danBody,me:dan,now:made).file
        // The phone is handed on: Start Again, a new vault, a new owner who even calls themselves Wil.
        try await service.setAside()
        let fresh = try await card(service,"Wil")
        try expect(Set(fresh.devices).isDisjoint(with:old.devices),"the new card holds a key of the owner before")
        try expect(danBody.sharing.check(fresh,now:clock) == .new,"at Dan the new card is \(danBody.sharing.check(fresh,now:clock))")
        try await refuses("the new owner was taken for Wil without the words") { _ = try Sharing.add(fresh,proven:false,in:danBody,now:clock) }
        // With Wil's Mac on it, as a new vault that joined his iCloud would list it: never his update either.
        let joined = try Card.make(name:"Wil",devices:fresh.devices+[keys(mac)],signer:fresh.devices[0],made:made+60) { try phoneKeys.sign($0) }
        try expect(danBody.sharing.check(joined,now:clock) == .words(nil),"a card with Wil's Mac is \(danBody.sharing.check(joined,now:clock))")
        // A share Dan made for the phone of the owner before does not open for the new one.
        try expect(refusal { _ = try ShareFile.open(file,me:phoneKeys,book:SharingBook(),now:made) } == .otherDevice("the sender"),"the new owner opened Dan's share")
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
    await test("T-533 a share tapped in Files (where AirDrop puts it) opens from where it is and is left there") {
        UserDefaults.standard.set("share",forKey:"receive")
        defer { UserDefaults.standard.removeObject(forKey:"receive") }
        let m = AppModel(.demo(.full))
        await m.start(); m.moved(to:.active)
        for _ in 0..<400 where !(m.isOpen && !m.refreshing) { try await Task.sleep(for:.milliseconds(5)) }
        // Outside the temporary folder, which holds this test's home and counts as the app's own.
        let repo = URL(fileURLWithPath:ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? FileManager.default.currentDirectoryPath)
        let folder = repo.appendingPathComponent(".build/Downloads \(UUID().uuidString)",isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        let file = folder.appendingPathComponent(ShareRules.shareFileName)
        try Data(contentsOf:DemoSharing.incoming!).write(to:file)
        m.receive(file)
        for _ in 0..<400 where m.sheet != .received { try await Task.sleep(for:.milliseconds(10)) }
        try expect(m.notice == nil && m.sheet == .received && m.people.received?.account.site == "Maple Library","it opened as \(String(describing:m.sheet)), \(String(describing:m.notice))")
        try expect(FileManager.default.fileExists(atPath:file.path),"a file of Files was erased")
        m.sheet = nil; m.people.clear()
        let gone = folder.appendingPathComponent("Gone.touchotp-share")
        m.receive(gone)
        for _ in 0..<400 where m.notice == nil { try await Task.sleep(for:.milliseconds(10)) }
        try expect(m.notice?.title == "This file could not be opened" && m.sheet == nil,"a missing file said \(String(describing:m.notice))")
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
        m.shareSheetReported(activity:"com.apple.UIKit.activity.Message",completed:false)       // an activity came back, the sheet is still up
        try expect(FileManager.default.fileExists(atPath:url.path),"an activity that came back erased the file")
        m.shareSheetReported(activity:"com.apple.UIKit.activity.Message",completed:true)
        try expect(!FileManager.default.fileExists(atPath:url.path) && m.sheet == nil,"sending did not erase it")
        url = try await sealed()
        m.shareSheetReported(activity:nil,completed:false)      // closed without sending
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
    await test("T-570 a share saved to Files is not called shared") {
        let m = AppModel(.demo(.full))
        await m.start(); m.moved(to:.active)
        for _ in 0..<400 where !(m.isOpen && !m.refreshing) { try await Task.sleep(for:.milliseconds(5)) }
        guard let account = m.accounts.first else { throw Failed(message:"the demo has no accounts") }
        for (way,words) in [("com.apple.DocumentManagerUICore.SaveToFiles","Saved a file for "),("com.apple.UIKit.activity.Message","Shared with ")] {
            m.startShare(account)
            for _ in 0..<200 where m.people.book.list.isEmpty { try await Task.sleep(for:.milliseconds(10)) }
            guard let person = m.people.book.list.first else { throw Failed(message:"nobody to share with") }
            await m.share(account.id,with:person)
            guard let file = m.people.outgoing else { throw Failed(message:"nothing was sealed: \(m.people.problem ?? "")") }
            m.shareSheetReported(activity:way,completed:true)
            try expect(m.banner?.text == words+person.name,"after \(way) it said \(m.banner?.text ?? "nothing")")
            try expect(!FileManager.default.fileExists(atPath:file.path) && m.people.outgoing == nil && m.sheet == nil,"the file or the page stayed after \(way)")
        }
    }
    await test("T-563 the sender's copy is kept 5 minutes at the most, though the share opens for 24 hours") {
        try expect(ShareRules.copyKept == 300 && AppModel(.demo(.full)).shareLife == 300,"the copy is kept \(AppModel(.demo(.full)).shareLife) s")
        let words = PeopleWords.shareNote("Dan")
        try expect(words.contains("The copy here is erased once it is sent, or after 5 minutes."),"the words are \(words)")
    }
    await test("T-567 the words about the 24 hours count from when the share was made, never from when they are read") {
        let words = PeopleWords.shareNote("Dan")
        try expect(words.contains("Only Dan can open it, and only for 24 hours after it was made."),"the words are \(words)")
        for text in [words,PeopleWords.note,PeopleWords.pickNote] { try expect(!text.contains("from now") && !text.contains("next 24"),"counted from now: \(text)") }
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
    await test("T-557 the 6 words under My Code are the words a scanner derives from the code's own card") {
        let m = AppModel(.demo(.full))
        await m.start(); m.moved(to:.active)
        for _ in 0..<400 where !(m.isOpen && !m.refreshing) { try await Task.sleep(for:.milliseconds(5)) }
        m.openPeople()
        for _ in 0..<200 where m.people.book.list.isEmpty { try await Task.sleep(for:.milliseconds(10)) }
        m.go(.showCode)
        try expect(m.people.cardWords.isEmpty,"words showed before they were found")
        for _ in 0..<600 where m.people.cardWords.isEmpty { try await Task.sleep(for:.milliseconds(10)) }
        guard let card = m.people.card else { throw Failed(message:"no code: \(m.people.problem ?? "")") }
        // What a Mac that scans this code reads: the card from the code's text, and the words it shows for it.
        let scanned = try Card(text:card.text)
        try expect(!m.people.cardWords.isEmpty && m.people.cardWords == (try scanned.words),"My Code shows other words than the scanner derives")
        try expect(m.people.cardWords == (try m.people.book.words(for:scanned)),"the words differ from the ones a scanning device checks")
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
    // The screens of 2.7.1 (ISA F23): each opens the stand-in file the way the app does, and waits for what the page shows.
    func model(_ kind: String) async throws -> AppModel {
        UserDefaults.standard.set(kind,forKey:"receive")
        let m = AppModel(.demo(.full))
        await m.start(); m.moved(to:.active)
        for _ in 0..<400 where !(m.isOpen && !m.refreshing) { try await Task.sleep(for:.milliseconds(5)) }
        return m
    }
    await test("T-537 a share from a trusted phone updates the person at once on the screen, and the owner's label stays") {
        defer { UserDefaults.standard.removeObject(forKey:"receive") }
        let m = try await model("vouched")
        m.openPeople()
        for _ in 0..<200 where m.people.book.list.isEmpty { try await Task.sleep(for:.milliseconds(10)) }
        guard let jamie = m.people.book.list.first(where:{ $0.name == "Jamie Rivera" }) else { throw Failed(message:"no Jamie") }
        _ = await m.renamePerson(jamie.id,"Jay")
        m.closePeople()
        m.receive(DemoSharing.incoming!)
        for _ in 0..<400 where m.sheet != .received { try await Task.sleep(for:.milliseconds(10)) }
        guard let got = m.people.received, case .update? = got.cardCheck else { throw Failed(message:"the share said \(String(describing:m.people.received?.cardCheck)), \(String(describing:m.notice))") }
        try expect(m.sheet == .received && got.known,"the update page is \(String(describing:m.sheet))")
        await m.loadPeople()
        let after = m.people.book.people[jamie.id]
        try expect(after?.name == "Jay" && after?.cardName == "Jamie Rivera" && after?.devices.count == 3,"Jamie is \(String(describing:after))")
    }
    await test("T-538 a share from someone new adds the account as before and offers nothing about People, and no 6 words appear") {
        defer { UserDefaults.standard.removeObject(forKey:"receive") }
        let m = try await model("stranger")
        m.receive(DemoSharing.incoming!)
        for _ in 0..<400 where m.sheet != .received { try await Task.sleep(for:.milliseconds(10)) }
        guard let got = m.people.received, got.card?.name == "Riley Chen", got.cardCheck == .new, !got.known else { throw Failed(message:"the share is \(String(describing:m.people.received))") }
        try expect(m.people.checking == nil && m.people.checkWords.isEmpty,"words were prepared for a share")
        await m.addReceived()
        try await Task.sleep(for:.milliseconds(800))
        try expect(m.accounts.contains { $0.site == "Maple Library" },"the account was not added")
        try expect(m.sheet == nil && m.people.received == nil && m.people.checking == nil && m.people.checkWords.isEmpty,"a page or words followed the add: \(String(describing:m.sheet))")
        await m.loadPeople()
        try expect(!m.people.book.list.contains { $0.name == "Riley Chen" } && m.people.book.list.count == 2,"adding the account changed People")
    }
    await test("T-540 a card from a distance can be answered with the owner's card, which the page hands to the share sheet and shows both cards' words for") {
        defer { UserDefaults.standard.removeObject(forKey:"receive") }
        let m = try await model("card")
        m.receive(DemoSharing.incoming!)
        for _ in 0..<400 where m.people.checkWords.isEmpty { try await Task.sleep(for:.milliseconds(10)) }
        guard let original = m.people.checking else { throw Failed(message:"no card on the page") }
        try expect(m.sheet == .card && m.people.canReply && !m.people.isReply,"Send Your Card Back is not offered")
        await m.sendCardBack()
        guard let reply = m.people.replyCard, let file = m.people.cardFile else { throw Failed(message:"no reply: \(m.people.problem ?? "")") }
        try expect(reply.answers == original.digest && FileManager.default.fileExists(atPath:file.path) && file.pathExtension == ShareRules.cardExtension,"the reply does not name the card or is not a file")
        try expect(!m.people.canReply && m.people.checkWords == (try reply.words(answering:original)) && m.people.checkWords != (try original.words),"the page shows the words of one card")
        await m.cardWordsMatch(true)
        try expect(!FileManager.default.fileExists(atPath:file.path),"the reply file was left behind")
        await m.loadPeople()
        try expect(m.people.book.list.contains { $0.name == "Riley Chen" },"the confirmed card was not saved")
    }
    await test("T-566 a card file is erased 5 minutes after it was made at the latest, while its page stays, and an old timer never erases a newer one") {
        defer { UserDefaults.standard.removeObject(forKey:"receive") }
        let m = try await model("card")
        func there(_ url: URL) -> Bool { FileManager.default.fileExists(atPath:url.path) }
        func until(_ time: Date) async throws { while Date() < time { try await Task.sleep(for:.milliseconds(20)) } }
        @MainActor func sending() async throws -> URL {
            for _ in 0..<600 where m.people.cardFile == nil { try await Task.sleep(for:.milliseconds(5)) }
            guard let file = m.people.cardFile, there(file) else { throw Failed(message:"no card file: \(m.people.problem ?? "")") }
            return file
        }
        m.shareLife = 2
        // Send My Card, and Send Again halfway.
        m.openPeople()
        for _ in 0..<200 where m.people.book.list.isEmpty { try await Task.sleep(for:.milliseconds(10)) }
        m.go(.sendCard)
        let first = try await sending(), began = Date()
        try await until(began+1)
        m.go(.sendCard)
        let second = try await sending(), again = Date()
        try expect(!there(first) && second != first,"Send Again did not make a new file")
        try await until(began+2.3)
        try expect(there(second) && m.people.cardFile == second,"the first file's timer erased the second")
        try await until(again+2.4)
        try expect(!there(second) && m.people.cardFile == nil,"the file is still here after its time")
        try expect(m.people.step == .sendCard && m.people.cardWords.count == 6 && m.people.problem == nil,"the page did not stay: \(m.people.step)")
        // Send Your Card Back takes over from a card file that is still here, and has 5 minutes of its own.
        m.go(.sendCard)
        let left = try await sending()
        m.receive(DemoSharing.incoming!)
        for _ in 0..<400 where !(m.sheet == .card && !m.people.checkWords.isEmpty) { try await Task.sleep(for:.milliseconds(5)) }
        await m.sendCardBack()
        let back = try await sending(), sent = Date()
        try await until(sent+2.4)
        try expect(!there(left),"a file whose page went with another file coming in was left behind")
        try expect(!there(back) && m.people.cardFile == nil,"the reply is still here after its time")
        try expect(m.sheet == .card && m.people.checkWords.count == 6 && m.people.replyCard != nil,"the words page did not stay")
        m.sendReplyAgain()
        let last = try await sending()
        try expect(last != back,"Send Again did not make a new file")
        m.lock()
        try expect(!there(last),"the lock did not erase it")
    }
    await test("T-568 a card sent back is on its way only once the share sheet said it was sent") {
        defer { UserDefaults.standard.removeObject(forKey:"receive") }
        let m = try await model("card"), message = "com.apple.UIKit.activity.Message"
        m.receive(DemoSharing.incoming!)
        for _ in 0..<400 where m.people.checkWords.isEmpty { try await Task.sleep(for:.milliseconds(10)) }
        await m.sendCardBack()
        guard let file = m.people.cardFile else { throw Failed(message:"no reply: \(m.people.problem ?? "")") }
        @MainActor func says(_ sent: Bool,_ when: String) throws {
            try expect(m.people.checkNote == (sent ? PeopleWords.sentBackNote("Riley Chen") : PeopleWords.unsentBackNote("Riley Chen")),"\(when): \(m.people.checkNote)")
            try expect(m.people.checkNote.contains("on its way") == sent,"\(when), the words: \(m.people.checkNote)")
        }
        try says(false,"before a way to send was chosen")
        m.cardSheetReported(activity:message,completed:false)       // Messages was canceled, the sheet is still up
        try says(false,"after Messages was canceled")
        try expect(FileManager.default.fileExists(atPath:file.path),"an activity that came back erased the file")
        m.cardSheetReported(activity:nil,completed:false)
        try says(false,"after the sheet was closed")
        try expect(!FileManager.default.fileExists(atPath:file.path) && m.people.cardFile == nil,"closing did not erase the file")
        m.sendReplyAgain()
        try says(false,"after Send Again")
        m.cardSheetReported(activity:message,completed:true)
        try says(true,"after it was sent")
        try expect(m.people.cardFile == nil,"sending did not erase the file")
        m.sendReplyAgain()
        try says(false,"after Send Again of a sent card")
        m.cardSheetReported(activity:"com.apple.DocumentManagerUICore.SaveToFiles",completed:true)
        try says(false,"after Save to Files")
        try expect(m.people.cardFile == nil,"saving did not erase the file")
        m.sendReplyAgain()
        m.cardSheetReported(activity:message,completed:true)
        await m.cardWordsMatch(true)
        m.receive(DemoSharing.file("reply")!)
        for _ in 0..<400 where m.people.checking == nil && m.banner == nil { try await Task.sleep(for:.milliseconds(10)) }
        try expect(!m.people.cardSent && !m.people.checkNote.contains("on its way"),"a new page starts as sent: \(m.people.checkNote)")
    }
    await test("T-540 the words of the card's own derivation never replace the reply's, however late they finish") {
        defer { UserDefaults.standard.removeObject(forKey:"receive") }
        let m = try await model("card")
        m.receive(DemoSharing.incoming!)
        for _ in 0..<400 where !(m.sheet == .card && m.people.checking != nil) { try await Task.sleep(for:.milliseconds(1)) }
        // Sent while the card's own words are still being found (the page disables the button, the model must hold anyway).
        await m.sendCardBack()
        guard let original = m.people.checking, let reply = m.people.replyCard else { throw Failed(message:"no reply: \(m.people.problem ?? "")") }
        try await Task.sleep(for:.seconds(3))           // long enough for the slower derivation to land
        try expect(m.people.checkWords == (try reply.words(answering:original)),"the page shows the words of one card: \(m.people.checkWords)")
        // A card whose page has closed never sets words on the next one.
        let stale = m.people.startWords()
        _ = m.people.startWords()
        try expect(m.people.wordsTurn != stale,"an older derivation would still count")
    }
    await test("T-542 a reply to the owner's own card shows the words of both cards, and confirming them adds the person") {
        defer { UserDefaults.standard.removeObject(forKey:"receive") }
        let m = try await model("reply")
        m.receive(DemoSharing.incoming!)
        for _ in 0..<400 where m.people.checkWords.isEmpty { try await Task.sleep(for:.milliseconds(10)) }
        guard let reply = m.people.checking else { throw Failed(message:"no reply on the page: \(String(describing:m.notice))") }
        try expect(m.sheet == .card && m.people.isReply && !m.people.canReply,"the reply is shown as a plain card")
        try expect(m.people.checkWords == (try reply.words(answering:DemoSharing.sent)) && m.people.checkWords != (try reply.words),"the words are not from both cards")
        await m.cardWordsMatch(true)
        await m.loadPeople()
        try expect(m.people.book.list.contains { $0.name == "Riley Chen" },"the confirmed reply was not saved")
    }
    await test("T-538 a second file that arrives while the first waits goes behind it, and a file too large for a card is refused unread") {
        defer { UserDefaults.standard.removeObject(forKey:"receive") }
        let m = try await model("stranger")
        let stranger = try Data(contentsOf:DemoSharing.incoming!)
        m.sheet = .add(link:nil); m.holdsWork = true            // a form holds work, so both files wait
        m.inbox = [stranger]
        let other = try Data(contentsOf:DemoSharing.file("card")!)
        m.inbox.append(other)
        m.holdsWork = false; m.sheet = nil
        for _ in 0..<400 where m.sheet != .received { try await Task.sleep(for:.milliseconds(10)) }
        try expect(m.people.received?.card?.name == "Riley Chen" && m.inbox.count == 1,"the first file did not open first")
        m.closeReceived()
        for _ in 0..<400 where m.sheet != .card { try await Task.sleep(for:.milliseconds(10)) }
        try expect(m.sheet == .card && m.inbox.isEmpty,"the second file did not follow: \(String(describing:m.sheet))")
        // Too large: refused from its size, never read.
        let repo = URL(fileURLWithPath:ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? FileManager.default.currentDirectoryPath)
        let folder = repo.appendingPathComponent(".build/Downloads \(UUID().uuidString)",isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        let big = folder.appendingPathComponent("Big.touchotp-share")
        try Data(count:ShareRules.fileLimit+1).write(to:big)
        var refused = false
        do { _ = try AppModel.readShare(big) } catch { refused = true }
        try expect(refused,"a file over the limit was read")
        m.sheet = nil; m.people.clear()
        m.receive(big)
        for _ in 0..<400 where m.notice == nil { try await Task.sleep(for:.milliseconds(10)) }
        try expect(m.notice?.title == "This file could not be opened" && m.sheet == nil,"a large file said \(String(describing:m.notice))")
    }
    // Settings stays through a lock. A file that waits, or is still being read, at the unlock goes before it.
    await test("T-551 no kept page shows between the unlock and the page of a file, and one with typed work stays") {
        defer { UserDefaults.standard.removeObject(forKey:"receive") }
        var before: String?
        @MainActor func until(_ what: String,_ done: () -> Bool) async throws {
            for _ in 0..<2000 { if done() { return }; try await Task.sleep(for:.milliseconds(5)) }
            throw Failed(message:"never happened: \(what)")
        }
        // From the unlock to the page of the file: only the plain screen, with no alert over it.
        @MainActor func onlyOpening(_ m: AppModel) async throws {
            try await until("the unlock") { m.isOpen }
            try await until("the page of the file") {
                if m.sheet == .received { return true }
                before = before ?? (m.sheet == nil && m.opensFile && m.noticeInFront == nil ? nil : "\(String(describing:m.sheet)), plain screen \(m.opensFile), alert \(String(describing:m.noticeInFront?.title))")
                return false
            }
            try expect(before == nil,"between the unlock and the page there was \(before ?? "")")
            try expect(!m.opensFile && m.people.received?.account.site == "Maple Library","the page is not the one of the file")
        }
        let files = URL(fileURLWithPath:"/usr/Share.touchotp-share")        // as from Files: read where it is, never erased
        // Waiting: Settings with People over it, a lock, then a file. The page goes behind the lock screen, before Face ID.
        for page in [Sheet.settings,.add(link:nil),.trash] {                // Add account may have its camera or the photo picker up
            before = nil
            let m = try await model("share")
            m.sheet = page
            if page == .settings { m.settingsPage = .people }
            m.notice = Notice(title:"Kept",text:"An alert that a lock keeps.")
            m.moved(to:.background)
            try expect(m.sheet == page,"the lock alone closed \(page)")
            m.receive(DemoSharing.incoming!)
            try expect(!m.isOpen && m.sheet == nil && m.settingsPage == nil,"\(String(describing:m.sheet)) is still there behind the lock screen")
            m.moved(to:.active)
            try await onlyOpening(m)
            try expect(m.noticeInFront?.title == "Kept","the alert that waited is gone")
        }
        // Still being read, from before the lock and from after it, and long after the unlock.
        for early in [true,false] {
            before = nil
            let m = try await model("share"), bytes = try Data(contentsOf:DemoSharing.incoming!), hold = DispatchSemaphore(value:0)
            m.readFile = { _ in hold.wait(); return bytes }
            m.sheet = .settings
            if early { m.receive(files); try expect(m.sheet == .settings,"Settings closed in the open app before the file was there") }
            m.moved(to:.background)
            if !early { m.receive(files) }
            m.moved(to:.active)
            try await until("the unlock") { m.isOpen }
            try expect(m.reading == 1 && m.sheet == nil && m.opensFile,"while the file is read there was \(String(describing:m.sheet)), plain screen \(m.opensFile)")
            hold.signal()
            try await onlyOpening(m)
        }
        // Typed work stays in front, says so, and the file comes after it.
        let form = try await model("share")
        form.sheet = .add(link:nil); form.holdsWork = true
        form.moved(to:.background)
        form.receive(DemoSharing.incoming!)
        form.moved(to:.active)
        try await until("the notice") { form.isOpen && form.notice != nil }
        try expect(form.sheet == .add(link:nil) && !form.opensFile && form.inbox.count == 1 && form.noticeInFront?.title == "Finish this page first","the form was hidden or lost: \(String(describing:form.sheet))")
        form.notice = nil; form.holdsWork = false; form.sheet = nil
        try await until("the file after the form") { form.sheet == .received }
        // Without a file Settings comes back, with its page.
        let plain = try await model("share")
        plain.sheet = .settings; plain.settingsPage = .people
        plain.moved(to:.background); plain.moved(to:.active)
        try await until("the unlock") { plain.isOpen && !plain.refreshing }
        try expect(plain.sheet == .settings && plain.settingsPage == .people && !plain.opensFile,"Settings did not come back: \(String(describing:plain.sheet))")
        // A setup link never had this fault: Settings goes at once, behind the lock screen, and the form comes after it.
        plain.moved(to:.background)
        let link = "otpauth://totp/Demo:a?secret=GEZDGNBVGY3TQOJQ"
        plain.openLink(URL(string:link)!)
        try expect(!plain.isOpen && plain.sheet == nil,"Settings is still there for a link")
        plain.moved(to:.active)
        try await until("the form of the link") { plain.isOpen && plain.sheet == .add(link:link) }
        // The alert on the screen is this one.
        let root = try String(contentsOfFile:(ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? "")+"/iOS/App/RootView.swift",encoding:.utf8)
        try expect(root.contains("let notice = front ? model.noticeInFront : nil"),"the screens show an alert over the plain screen")
    }
    await test("T-538 two files that arrive together while the vault is open are both handled, in order, none replacing the other") {
        defer { UserDefaults.standard.removeObject(forKey:"receive") }
        let m = try await model("stranger")
        let first = DemoSharing.file("stranger")!, second = DemoSharing.file("reply")!
        m.receive(first); m.receive(second)             // no page is up, so both are taken at once
        for _ in 0..<400 where m.sheet != .received { try await Task.sleep(for:.milliseconds(10)) }
        try expect(m.sheet == .received && m.people.received?.card?.name == "Riley Chen","the first file is not in front: \(String(describing:m.sheet))")
        try await Task.sleep(for:.seconds(2))           // time enough for a second file to take its place, if it could
        try expect(m.sheet == .received && m.people.received != nil && m.inbox.count == 1,"the second file replaced the first or was lost: \(String(describing:m.sheet)), \(m.inbox.count) waiting")
        m.closeReceived()
        for _ in 0..<400 where m.sheet != .card { try await Task.sleep(for:.milliseconds(10)) }
        try expect(m.sheet == .card && m.people.isReply && m.inbox.isEmpty,"the second file did not open after the first closed: \(String(describing:m.sheet))")
    }
    await test("T-545 the words of the new texts are plain American English: no dash, no red, the name in the button") {
        let name = "Riley Chen"
        let all = [PeopleWords.fingerprint("AB12 CD34"),PeopleWords.updatedBy(name),PeopleWords.sendBack,
                   PeopleWords.backNote,PeopleWords.needName,PeopleWords.unsentBackNote(name),PeopleWords.sentBackNote(name),PeopleWords.replyNote(name)]
        for text in all { try expect(!text.contains("\u{2014}") && !text.contains("\u{2013}") && !text.isEmpty,"a text has a dash: \(text)") }
        try expect(PeopleWords.sendBack == "Send Your Card Back","a button's words changed")
    }
    await test("T-547 no 6-words screen ever comes from a share: not for a new sender, not for a trusted one, not after the account is added") {
        defer { UserDefaults.standard.removeObject(forKey:"receive") }
        for kind in ["stranger","vouched","share"] {
            let m = try await model(kind)
            m.receive(DemoSharing.incoming!)
            for _ in 0..<400 where m.sheet != .received { try await Task.sleep(for:.milliseconds(10)) }
            try expect(m.sheet == .received,"the \(kind) share did not open")
            await m.addReceived()
            try await Task.sleep(for:.seconds(2))       // time enough for any screen to come up late
            try expect(m.sheet != .card && m.people.checking == nil && m.people.checkWords.isEmpty && !m.people.canReply,"a \(kind) share brought words: \(String(describing:m.sheet))")
        }
        // And the model has no way to turn a share's card into a words page: only a card or the QR code does.
        let source = try String(contentsOf:URL(fileURLWithPath:(ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? FileManager.default.currentDirectoryPath)+"/iOS/App/Logic/AppModel.swift"),encoding:.utf8)
        try expect(!source.contains("addSenderToPeople") && !source.contains("received?.card") && !source.contains("received.card"),"AppModel reads the card of a share")

    }
}
}
