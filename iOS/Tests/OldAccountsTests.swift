import CryptoKit
import Foundation

private let writer = UUID(uuidString:"00000000-0000-0000-0000-000000000001")!
private func mark(_ count: Int) -> Mark { Mark(count:count,device:writer) }
// A device file: each account with the number of its last change.
private func file(_ rows: [(Account,Int)],gone: [UUID:Int] = [:]) -> SharedBody {
    var marks: [UUID:Mark] = [:]
    for row in rows { marks[row.0.id] = mark(row.1) }
    return SharedBody(accounts:rows.map { $0.0 },marks:marks,gone:gone.mapValues(mark))
}
private func here(_ accounts: [Account],trash: [Trashed] = []) -> VaultBody {
    var records: [UUID:Trashed] = [:]
    for record in trash { records[record.id] = record }
    return VaultBody(accounts:accounts,sync:nil,trash:records)
}
private func deleted(_ account: Account,copy: Bool,erased: Bool = false) -> Trashed {
    Trashed(id:account.id,mark:mark(1),was:mark(1),at:Trash.began,erased:erased,account:copy ? account : nil)
}
// The same account after a change on a device.
private func noted(_ account: Account,_ words: String) -> Account { var next = account; next.notes = words; return next }
// The same setup key under another ID, as after two imports of one backup.
private func twin(_ account: Account,_ site: String) -> Account { var next = account; next.id = UUID(); next.site = site; return next }
private func sites(_ body: VaultBody) -> [String] { body.accounts.map(\.site).sorted() }
// A device that has a Recovery Key, and what it writes for the others after a change.
private func device() -> VaultBody { VaultBody(accounts:[],sync:SyncState(password:"demo",salt:Data(count:32))) }
private func saved(_ body: VaultBody,_ accounts: [Account]) -> VaultBody { Sync.change(body,to:accounts,now:Trash.began) }
private func question(certain: Bool = true,connects: Bool = false,others: Int = 0,newest: Date? = nil,unread: Unread = Unread()) -> OldKey {
    OldKey(certain:certain,connects:connects,bodies:[],others:others,newest:newest,unread:unread)
}
private func said(_ text: String,_ wanted: String) throws { try expect(text == wanted,"it says:\n\(text)\nwanted:\n\(wanted)") }
private func paragraphs(_ text: String) -> [String] { text.components(separatedBy:"\n\n") }

// A clock that a test moves, and what Face ID trusts on this device.
private final class Room: @unchecked Sendable {
    private let lock = NSLock()
    private var _time: TimeInterval = 0, _record: FaceRecord?
    var time: TimeInterval { get { lock.withLock { _time } } set { lock.withLock { _time = newValue } } }
    var record: FaceRecord? { get { lock.withLock { _record } } set { lock.withLock { _record = newValue } } }
}
private func everything(_ folder: URL) throws -> [String:Data] {
    var all: [String:Data] = [:]
    for path in try FileManager.default.subpathsOfDirectory(atPath:folder.path) { all[path] = (try? Data(contentsOf:folder.appendingPathComponent(path))) ?? Data() }
    return all
}

enum OldAccountsTests { @MainActor static func run() async {
    let alder = demoAccount("Alder"), birch = demoAccount("Birch"), cedar = demoAccount("Cedar")

    await test("T-594 Get My Accounts adds every account of the old files that is missing here, one for each that several files hold, in its newest version and with its ID, in any order of the files") {
        let body = here([alder]), newer = noted(birch,"newer"), other = twin(cedar,"Cedar again")
        let one = file([(alder,1),(noted(birch,"older"),2),(cedar,1)]), two = file([(newer,5),(other,4)])
        for files in [[one,two],[two,one],[one,two,one]] {
            let (next,result) = try body.gaining(files)
            try expect(next.accounts.first == alder && next.accounts.count == 3,"\(sites(next))")
            try expect(next.accounts.contains(newer),"not the newest version of Birch")
            try expect(next.accounts.contains(other) && !next.accounts.contains(cedar),"not one Cedar, the newest: \(sites(next))")
            try expect(result.accounts == ["Birch","Cedar again"] && result.left.isEmpty,"\(result)")
        }
    }

    await test("T-594 the one account that comes for two IDs with one setup key keeps the picture that only the older one had") {
        var pictured = cedar; pictured.icon = Data([1])
        let other = twin(cedar,"Cedar again")
        var wanted = other; wanted.icon = Data([1])
        let next = try here([]).gaining([file([(pictured,1)]),file([(other,4)])]).body
        try expect(next.accounts == [wanted],"\(sites(next)), picture \(next.accounts.first?.icon != nil)")
    }

    await test("T-594 two accounts that stand side by side in one old file with one setup key both come, unless that key is here already") {
        let other = twin(cedar,"Cedar work"), old = [file([(cedar,1),(other,1)]),file([(cedar,1)])]
        let (next,_) = try here([]).gaining(old)
        try expect(sites(next) == ["Cedar","Cedar work"],"\(sites(next))")
        let mine = twin(cedar,"Mine"), kept = try here([mine]).gaining(old).body
        try expect(kept.accounts == [mine],"\(sites(kept))")
    }

    await test("T-594 an account does not come when its ID or its setup key is in the list or in the Trash here, also when its record there has no copy") {
        let elm = demoAccount("Elm"), dogwood = demoAccount("Dogwood")
        var rekeyed = alder; rekeyed.token = birch.token
        let body = here([alder],trash:[deleted(cedar,copy:true),deleted(dogwood,copy:false,erased:true)])
        var same = elm; same.id = dogwood.id
        let old = file([(twin(alder,"Alder by key"),3),(noted(cedar,"old"),3),(twin(cedar,"Cedar by key"),3),(same,3),(birch,1)])
        let (next,result) = try body.gaining([old,file([(rekeyed,9)])])
        try expect(next.accounts == [alder,birch] && next.trash == body.trash,"\(sites(next))")
        try expect(result.accounts == ["Birch"],"\(result)")
    }

    await test("T-594 what lies in the Trash of an old file or was removed there since does not come, and an account that was put back there since does") {
        let first = saved(device(),[alder,birch,cedar]), stale = first.shared!
        let later = saved(first,[cedar]).shared!
        var removed = later; removed.trash = [:]
        for files in [[stale,later],[later,stale],[stale,removed]] {
            let next = try here([]).gaining(files).body
            try expect(sites(next) == ["Cedar"],"\(sites(next))")
        }
        let back = saved(saved(first,[cedar]),[birch,cedar]).shared!
        let next = try here([]).gaining([stale,later,back]).body
        try expect(sites(next) == ["Birch","Cedar"],"\(sites(next))")
    }

    await test("T-594 nothing missing leaves the vault as it is, and a list that cannot be taken is refused whole") {
        let body = here([alder],trash:[deleted(birch,copy:true)])
        let nothing: [[SharedBody]] = [[],[file([])],[file([(alder,1),(birch,1)])]]
        for files in nothing {
            let (next,result) = try body.gaining(files)
            try expect(next == body && result.accounts.isEmpty,"\(sites(next)) \(result)")
        }
        var broken = cedar; broken.token = Token(key:Data(count:2))
        try await refuses("it took an account without a usable key") { _ = try body.gaining([file([(birch,1),(broken,1)])]) }
        let many: [(Account,Int)] = (0..<5000).map { (demoAccount("Many \($0)"),1) }
        try await refuses("it took more accounts than a vault holds") { _ = try body.gaining([file(many)]) }
    }

    await test("T-594 the question says which key to type, that the accounts can still come, and that a change made before connecting can be lost") {
        let asked = question()
        try said(asked.title,"A newer Recovery Key replaced this one")
        try said(question(certain:false).title,"A newer Recovery Key may have replaced this one")
        try said(asked.go,"Get My Accounts"); try said(OldKey.stay,"Cancel")
        let last = "You can still get the accounts that this one opens. It will not connect this iPad, and accounts you deleted since may come back. People are not brought. If you change one of them before you connect, the version in iCloud can replace your change."
        try said(asked.text("iPad",now:Date()),"If another device has it, type that one: it is in Settings, under Recovery Key.\n\n"+last)
        try said(question(connects:true).text("iPad",now:Date()),"The newer one is in iCloud Keychain on this iPad. To connect, choose Cancel and then Connect.\n\n"+last)
    }

    await test("T-594 the question counts the other files that this key does not open and says when the newest was changed") {
        let calendar = Calendar.current, now = calendar.date(bySettingHour:12,minute:0,second:0,of:Date())!
        func ago(_ days: Int) -> Date { calendar.date(byAdding:.day,value:-days,to:now)! }
        let first = "If another device has it, type that one: it is in Settings, under Recovery Key."
        func opening(_ key: OldKey) -> String { paragraphs(key.text("Mac",now:now))[0] }
        try said(opening(question(others:1,newest:ago(0))),first+" This key does not open the file of 1 other device. The newest was changed today.")
        try said(opening(question(others:2,newest:ago(1))),first+" This key does not open the files of 2 other devices. The newest was changed yesterday.")
        try said(opening(question(others:3,newest:ago(5))),first+" This key does not open the files of 3 other devices. The newest was changed 5 days ago.")
        try said(opening(question(others:2)),first+" This key does not open the files of 2 other devices.")
        try said(opening(question(newest:ago(1))),first)
    }

    await test("T-595 the question and the result say how many files were damaged, late or from a newer version, and name Start Over only while it is offered") {
        let one = question(others:1,unread:Unread(away:1,broken:1,newer:1))
        try said(one.go,"Go On Without Them")
        try said(question(unread:Unread(away:1)).go,"Go On Without It")
        try said(question(unread:Unread(broken:2)).go,"Go On Without Them")
        try said(paragraphs(one.text("iPhone",now:Date())).dropLast().joined(separator:"\n\n"),
            "If another device has it, type that one: it is in Settings, under Recovery Key.\n\niCloud has not brought the file of 1 other device. This key may open it too. Check that this iPhone is online and try again later.\n\nThis key does not open the file of 1 other device.\n\nThe file of 1 device in iCloud is damaged and could not be read. It may hold more accounts. Start Over sets it aside unread.\n\nThe file of 1 device in iCloud is from a newer version of TouchOTP. Update the app on this iPhone to get what it holds. Start Over sets it aside unread.")
        let both = question(connects:true,unread:Unread(away:2,broken:2,newer:2))
        try said(paragraphs(both.text("Mac",now:Date())).dropFirst().dropLast().joined(separator:"\n\n"),
            "iCloud has not brought the files of 2 other devices. This key may open them too. Check that this Mac is online and try again later.\n\nThe files of 2 devices in iCloud are damaged and could not be read. They may hold more accounts.\n\nThe files of 2 devices in iCloud are from a newer version of TouchOTP. Update the app on this Mac to get what they hold.")
        var result = OldAccounts(); result.unread = Unread(away:1,broken:1,newer:1)
        try said(result.words("iPhone"),"This key opens no accounts that are missing here.\n\nThe file of 1 device in iCloud is damaged and could not be read. It may hold more accounts. Start Over sets it aside unread.\n\niCloud has not brought the file of 1 device. It may hold more accounts. Try again later. Start Over sets it aside unread.\n\nThe file of 1 device in iCloud is from a newer version of TouchOTP. Update the app on this iPhone to get what it holds. Start Over sets it aside unread.\n\nDaily backups and People were not read.")
        result.unread = Unread(away:2,broken:2,newer:2); result.connects = true
        try said(result.words("iPad"),"This key opens no accounts that are missing here.\n\nThe files of 2 devices in iCloud are damaged and could not be read. They may hold more accounts.\n\niCloud has not brought the files of 2 devices. They may hold more accounts. Try again later.\n\nThe files of 2 devices in iCloud are from a newer version of TouchOTP. Update the app on this iPad to get what they hold.\n\nDaily backups and People were not read.")
    }

    await test("T-595 the result says how many accounts came and names those that are here in another version, which stay as they are") {
        let body = here([alder],trash:[deleted(cedar,copy:true)])
        var icon = alder; icon.icon = Data([1])
        let (same,quiet) = try body.gaining([file([(noted(alder,"before"),1),(cedar,1)]),file([(icon,2),(birch,1)])])
        try expect(quiet.left.isEmpty && same.accounts == [alder,birch],"a picture or an older version was named: \(quiet)")
        try said(quiet.title,"Your accounts are here")
        try said(quiet.words("iPhone"),"1 account came.\n\nDaily backups and People were not read.")
        let (next,result) = try body.gaining([file([(noted(alder,"other"),1),(noted(cedar,"other"),1),(birch,1),(demoAccount("Dogwood"),1)])])
        try expect(next.accounts.first == alder && next.trash == body.trash && result.left == ["Alder","Cedar"],"\(result)")
        try said(result.words("iPhone"),"2 accounts came.\n\nNot brought, because the accounts are here already: Alder, Cedar.\n\nDaily backups and People were not read.")
        let (_,one) = try body.gaining([file([(twin(alder,"Alder work"),1)])])
        try said(one.title,"No accounts are missing here")
        try said(one.words("iPhone"),"This key opens no accounts that are missing here.\n\nNot brought, because the account is here already: Alder.\n\nDaily backups and People were not read.")
    }

    await test("T-595 the result names five accounts at most and counts the rest, and tells two of one site apart by their user names") {
        let mine = ["A","B","C","D","E","F","G"].map { demoAccount($0) }
        let (_,result) = try here(mine).gaining([file(mine.map { (noted($0,"other"),1) })])
        try said(paragraphs(result.words("Mac")).dropFirst().first ?? "","Not brought, because the accounts are here already: A, B, C, D, E and 2 more.")
        var work = demoAccount("Work"), home = demoAccount("Home")
        work.username = "a@example.com"; home.username = "b@example.com"; home.site = "Work"
        let (_,two) = try here([work,home]).gaining([file([(noted(work,"other"),1),(noted(home,"other"),1)])])
        try expect(two.left == ["Work (a@example.com)","Work (b@example.com)"],"\(two.left)")
    }

    await test("T-596 Get My Accounts adds accounts and nothing else: iCloud stays off here, and no deletion, Trash, People or sharing of the old files come along") {
        var mine = here([alder],trash:[deleted(cedar,copy:true)]); mine.sharing.cards = ["mine":1]
        var old = saved(saved(device(),[alder,birch,demoAccount("Dogwood")]),[alder,birch]).shared!
        var book = SharingBook(); book.cards = ["theirs":2]; old.sharing = book
        old.gone[alder.id] = mark(99)
        let (next,result) = try mine.gaining([old])
        try expect(result.accounts == ["Birch"],"\(result)")
        try expect(next.sync == nil && next.shared == nil,"iCloud is on here now")
        try expect(next.trash == mine.trash && next.sharing == mine.sharing,"something besides accounts came along")
        try expect(next.accounts == [alder,birch],"\(sites(next))")
    }

    await test("T-596 on a real page a replaced key that opens a lost device's file gives its accounts, and iCloud, iCloud Keychain and what Face ID trusts stay as they were; while iCloud still brings a file the page says so and holds nobody") {
        // K0 was changed to K1 on one device. Another one was lost before it heard of it, and a third file never arrives.
        let words = ["RPLCA-RPLCB-RPLCC-RPLCD-RPLCE-RPLCF","NEWRA-NEWRB-NEWRC-NEWRD-NEWRE-NEWRF"], salts = [Data(repeating:1,count:32),Data(repeating:2,count:32)]
        let keys = try zip(words,salts).map { try Backup.derive($0.0,salt:$0.1) }, folder = try scratchFolder(), away = SyncFolder.name(UUID())
        Cloud.scratch = folder; Cloud.scratchIsMissing = false
        for k in ["cloudOn","cloudLast","cloudTrouble","cloudGone","cloudErasing","cloudAsks","passwordAdvice"] { UserDefaults.standard.removeObject(forKey:k) }
        try Backup.sealShared(file([(birch,1)]),key:keys[0],salt:salts[0]).write(to:Cloud.folder.file(UUID()))
        try Backup.sealShared(file([(cedar,1)]),key:keys[1],salt:salts[1]).write(to:Cloud.folder.file(UUID()))
        try FileManager.default.createDirectory(at:Cloud.folder.note(salts[0]).deletingLastPathComponent(),withIntermediateDirectories:true)
        try KeyNote.seal(next:salts[1],key:keys[0],salt:salts[0]).write(to:Cloud.folder.note(salts[0]))
        let before = try everything(folder), room = Room(), wrote = Room()
        let faces = FaceGuard(FaceStore(enrolled:{ Data("owner".utf8) },load:{ room.record },save:{ room.record = $0; return true }))
        let cloud = PhoneCloud(keys:CloudKeys(load:{ nil },share:{ _ in wrote.time += 1; return true },shareChanged:{ _ in wrote.time += 1; return true }),
                               sight:CloudSight(signedIn:{ true },watch:{ queue,report in queue.async { report([away],true) }; return {} }),clock:{ room.time += 0.001; return room.time },pace:0.005,limit:0.3,faces:faces)
        let secret = SymmetricKey(size:.bits256), place = try scratchFolder().appendingPathComponent("TouchOTP",isDirectory:true)
        let service = DeviceVaultService(cloud:cloud,folder:place,check:DeviceCheck(name:{ "Face ID" },face:{ _ in { url in
            guard FileManager.default.fileExists(atPath:url.path) else { return (nil,DeviceFile(version:1,wrapped:Data("not a real key".utf8),peer:Data(repeating:4,count:65),box:Data()),secret) }
            let raw = try readLimited(url)
            return (raw,try JSONDecoder().decode(DeviceFile.self,from:raw),secret)
        } },passcode:{ _ in }),faces:faces,pins:nil,share:DemoSharing.own())
        let model = AppModel(Services(vault:service,cloud:cloud))
        await model.start(); model.moved(to:.active)
        try await model.add(alder)
        let trusted = room.record
        // The page is open the whole time, as on a device.
        final class Page { var says: CloudFinding? }
        let page = Page(), reader = Task { for await each in model.searchCloud() { page.says = each } }
        defer { reader.cancel() }
        @MainActor func until(_ what: String,_ ok: () -> Bool) async throws {
            for _ in 0..<2000 { if ok() { return }; try await Task.sleep(for:.milliseconds(5)) }
            throw Failed(message:"never: \(what), the page says \(String(describing:page.says))")
        }
        @MainActor func typed() async throws -> Error {
            model.typedKey = words[0]
            do { try await model.connect(password:model.typedKey) } catch { return error }
            throw Failed(message:"a replaced key connected")
        }
        try await until("a page that waits") { page.says?.waits == true && page.says != .looking }
        let early = try await typed()
        try expect(early.localizedDescription == CloudWords.downloading && model.typedKey == words[0] && model.question == nil,"while a file is on its way: \(early.localizedDescription)")
        // Two minutes, in steps that count as time in which the app was open.
        for _ in 0..<14 { room.time += 10; await model.refreshStatus(); _ = try? await cloud.join(password:"not a key") }
        try await until("a page that asks for a key") { page.says == .missing(3) }      // nothing here tells yet that one of the keys was replaced
        guard let old = try await typed() as? OldKey else { throw Failed(message:"the replaced key is no way on") }
        try expect(old.certain && !old.connects && old.others == 1 && old.unread == Unread(away:1) && old.bodies.flatMap(\.accounts) == [birch],"\(old.others) others, \(old.unread)")
        let found = try await model.getOldAccounts(old)
        try expect(found.accounts == ["Birch"] && Set(model.accounts.map(\.site)) == ["Alder","Birch"],"\(found)")
        // Nothing else: no byte in iCloud, no key anywhere, and nothing is connected.
        try expect(try everything(folder) == before,"iCloud changed")
        try expect(wrote.time == 0 && room.record == trusted && trusted?.shared.password == nil,"iCloud Keychain or Face ID learned of the key")
        try expect(!model.syncing && !Cloud.enabled && UserDefaults.standard.string(forKey:"cloudTrouble") == nil,"iCloud is on here")
        let saved = try JSONDecoder().decode(DeviceFile.self,from:Data(contentsOf:place.appendingPathComponent("vault.v1")))
        let body = try DeviceVault.read(place.appendingPathComponent("vault.v1"),envelope:saved,key:secret)
        try expect(body.sync == nil && !String(reflecting:body).contains(words[0]),"the vault keeps the key")
        // The newer key, typed after it, still connects.
        try await model.connect(password:words[1])
        try expect(model.syncing && Set(model.accounts.map(\.site)) == ["Alder","Birch","Cedar"],"\(model.accounts.map(\.site))")
        model.lock()
        for k in ["cloudOn","cloudLast","cloudTrouble","cloudGone","cloudErasing","cloudAsks","passwordAdvice","cloudExpecting"] { UserDefaults.standard.removeObject(forKey:k) }
        try expect(DemoSharing.isWhole,"the demo iPhone of the other tests lost its sharing keys")
    }

    await test("T-596 a vault where iCloud is on is refused, so nothing is added that a visit would send") {
        let connected = saved(device(),[alder])
        try await refuses("it added accounts to a connected vault") { _ = try connected.gaining([file([(birch,1)])]) }
    }
}
}
