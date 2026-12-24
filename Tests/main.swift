import Foundation
#if os(macOS)
import AppKit
import CryptoKit
import CoreImage
#else
import Crypto
#endif

var checks = 0
func expect(_ test: Bool,_ message: String) {
    if !test { fatalError("FAILED \(message)") }
    checks += 1
}
func rejects(_ body: () throws -> Void) {
    do { try body(); fatalError("Expected rejection") } catch { checks += 1 }
}
// Every name starts with a fixed test number, such as T-161. With a number on the command
// line only its checks run, and it is a failure when there are none.
let wanted = CommandLine.arguments.dropFirst().first { $0.hasPrefix("T-") }
func group(_ name: String,_ body: () throws -> Void) rethrows {
    if let wanted = wanted, !name.hasPrefix(wanted+" ") { return }
    let before = checks
    try body()
    expect(checks > before,"\(name): checks nothing")
    if wanted != nil { print("ok    ",name) }
}
func runSyncTests(_ merged: [Account],_ k: SymmetricKey,_ header: Data) throws {
    // Several Macs sharing one folder.
    func record(_ name: String,_ byte: UInt8) -> Account { Account(site:name,username:"u",url:"",tags:"",notes:"",token:Token(key:Data(repeating:byte,count:20))) }
    func shared(_ a: [Account],_ s: SyncState) -> SharedBody { SharedBody(accounts:a,marks:s.marks,gone:s.gone) }
    // Without a trash the rules give exactly what earlier versions give.
    func merge2(_ a: [Account],_ s: SyncState,with others: [SharedBody]) throws -> ([Account],SyncState) {
        let now = try Sync.merge(VaultBody(accounts:a,sync:s),with:others,now:Trash.began), then = try Earlier.merge(a,s,with:others)
        expect(now.accounts == then.0 && now.sync == then.1,"same result as earlier versions")
        return (now.accounts,now.sync!)
    }
    let secret = Sync.newPassword(), salt = Sync.newSalt()
    try Backup.checkRecoveryKey(secret)
    expect(secret.count == 35 && secret != Sync.newPassword(),"generated password")
    var a1 = [record("One",1),record("Two",2)]
    var s1 = Sync.record(a1,over:[],in:SyncState(password:secret,salt:salt))
    var (a2,s2) = try merge2([],SyncState(password:secret,salt:salt),with:[shared(a1,s1)])
    expect(Set(a2) == Set(a1) && s2.marks == s1.marks,"second Mac receives everything")
    expect(try merge2(a1,s1,with:[shared(a2,s2)]) == (a1,s1),"nothing new, nothing changes")
    // Remove on one Mac, edit and add on the other.
    let removed = a1[0].id, edited = a1[1].id
    var next = a1.filter { $0.id != removed }
    s1 = Sync.record(next,over:a1,in:s1); a1 = next
    next = a2; next[next.firstIndex { $0.id == edited }!].tags = "new"; next.append(record("Three",3))
    s2 = Sync.record(next,over:a2,in:s2); a2 = next
    let m1 = try merge2(a1,s1,with:[shared(a2,s2)]), m2 = try merge2(a2,s2,with:[shared(a1,s1)])
    let sameList = Set(m1.0) == Set(m2.0), sameMarks = m1.1.marks == m2.1.marks && m1.1.gone == m2.1.gone
    expect(sameList && sameMarks,"both Macs agree")
    let goneOne = !m1.0.contains { $0.id == removed }, tag = m1.0.first { $0.id == edited }?.tags
    expect(m1.0.count == 2 && goneOne && tag == "new","removal and edit both arrive")
    expect(try merge2(m1.0,m1.1,with:[shared([record("One",1)],SyncState(password:"",salt:salt)),shared(a2,s2)]) == m1,"an old file cannot undo newer changes")
    // An edit made after seeing more changes outranks a stale removal.
    var s3 = m1.1, a3 = m1.0
    a3[0].notes = "later"; s3 = Sync.record(a3,over:m1.0,in:s3)
    var stale = m2.1; stale.gone[a3[0].id] = Mark(count:1,device:UUID()); stale.marks[a3[0].id] = nil
    expect(try merge2(a3,s3,with:[shared(m2.0.filter { $0.id != a3[0].id },stale)]).0.contains(a3[0]),"newer edit survives older removal")
    // The same account imported separately on each Mac becomes one entry.
    let twinA = record("Twin",9), twinB: Account = { var x = twinA; x.id = UUID(); x.icon = Data([1]); return x }()
    let tA = Sync.record([twinA],over:[],in:SyncState(password:secret,salt:salt)), tB = Sync.record([twinB],over:[],in:SyncState(password:secret,salt:salt))
    let wA = try merge2([twinA],tA,with:[shared([twinB],tB)]), wB = try merge2([twinB],tB,with:[shared([twinA],tA)])
    expect(wA.0.count == 1 && wA.0 == wB.0 && wA.0[0].icon == Data([1]),"twins collapse the same way on both")
    let again = try merge2(wA.0,wA.1,with:[shared(wB.0,wB.1)]).0, old = try merge2(wA.0,wA.1,with:[shared([twinA],tA),shared([twinB],tB)]).0
    expect(again == wA.0 && old == wA.0,"twins stay collapsed")
    // Random edits on three Macs always settle on the same answer.
    var seed: UInt64 = 42
    func roll(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
    var macs: [([Account],SyncState)] = (0..<3).map { _ in ([],SyncState(password:secret,salt:salt)) }
    for step in 0..<400 {
        let i = roll(3)
        if roll(3) == 0 { macs[i] = try merge2(macs[i].0,macs[i].1,with:macs.enumerated().filter { $0.offset != i && roll(4) > 0 }.map { shared($0.element.0,$0.element.1) }); continue }
        var list = macs[i].0
        switch roll(3) {
        case 0: var r = record("S\(step)",UInt8(step % 251)); r.notes = "\(step)"; list.append(r)
        case 1: if !list.isEmpty { list[roll(list.count)].tags = "t\(step)" }
        default: if !list.isEmpty { list.remove(at:roll(list.count)) }
        }
        macs[i].1 = Sync.record(list,over:macs[i].0,in:macs[i].1); macs[i].0 = list
    }
    for _ in 0..<2 { for i in 0..<3 { macs[i] = try merge2(macs[i].0,macs[i].1,with:macs.enumerated().filter { $0.offset != i }.map { shared($0.element.0,$0.element.1) }) } }
    let sets = macs.map { Set($0.0) }
    expect(!sets[0].isEmpty && sets[0] == sets[1] && sets[1] == sets[2],"three Macs settle")
    expect(macs[0].1.marks == macs[2].1.marks,"three Macs agree on changes")
    // Files: sealed like backups, readable by Import, refused when altered.
    let shareKey = try Backup.derive(secret,salt:salt)
    let sealedShare = try Backup.sealShared(shared(m1.0,m1.1),key:shareKey,salt:salt)
    let reopenedShare = try Backup.openShared(sealedShare,key:shareKey)
    expect(Backup.salt(of:sealedShare) == salt && reopenedShare == shared(m1.0,m1.1),"shared file")
    expect(try Backup.open(sealedShare,password:secret) == m1.0,"Import reads a shared file")
    expect(sealedShare.range(of:Data("Three".utf8)) == nil && sealedShare.range(of:Data(secret.utf8)) == nil,"nothing readable in a shared file")
    var bent = sealedShare; bent[bent.count-3] ^= 1
    rejects { _ = try Backup.openShared(bent,key:shareKey) }
    // Daily copies: one per day, the newest 30, and never another Mac's files.
    let place = FileManager.default.temporaryDirectory.appendingPathComponent("touchotp-history-"+UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:place) }
    let box = SyncFolder(url:place), macA = UUID(), macB = UUID()
    try box.keepDaily(sealedShare,macB,day:"2020-01-01")
    for n in 1...40 { try box.keepDaily(sealedShare,macA,day:String(format:"2026-%02d-%02d",n <= 28 ? 1 : 2,n <= 28 ? n : n-28)) }
    try box.keepDaily(Data("newer".utf8),macA,day:"2026-02-12")
    let kept = try FileManager.default.contentsOfDirectory(atPath:box.history.path).sorted()
    let own = kept.filter { $0.contains(macA.uuidString.prefix(8)) }
    expect(own.count == 30 && own.first!.contains("2026-01-11") && own.last!.contains("2026-02-12"),"keep the newest 30 days")
    expect(kept.count == 31,"leave the other Mac's copies alone")
    expect(try Data(contentsOf:box.history.appendingPathComponent(own.last!)) == Data("newer".utf8),"one copy per day, the latest")
    expect(box.files().isEmpty && SyncFolder.day(Date(timeIntervalSince1970:86400*200)).hasPrefix("1970-07-"),"history is not read as another Mac")
    // Bringing a removed account back from a copy also brings it back elsewhere.
    let lost = record("Lost",4), full = Sync.record([lost],over:[],in:SyncState(password:secret,salt:salt)), emptied = Sync.record([],over:[lost],in:full)
    let restored = try merge([lost],into:[]), after = Sync.record(restored,over:[],in:emptied)
    expect(try merge2([],emptied,with:[shared(restored,after)]).0 == [lost],"restore wins over the earlier removal")
    // Vaults: the plain list is unchanged until sync is on.
    let synced = VaultBody(accounts:m1.0,sync:m1.1)
    expect(try decodeBody(encodeBody(synced,key:k,aad:header),key:k,aad:header) == synced,"vault keeps sync state")
    expect(try decodeBody(encodeVault(merged,key:k,aad:header),key:k,aad:header) == VaultBody(accounts:merged,sync:nil),"earlier vault opens")
    expect(try decodeVault(encodeBody(VaultBody(accounts:merged,sync:nil),key:k,aad:header),key:k,aad:header) == merged,"unsynced vault still a plain list")
}

// The rules of 1.4.22 and of the first iPhone builds, word for word. They play the
// devices without an update in the tests below. They never change.
enum Earlier {
    struct Body: Codable, Equatable {
        var accounts: [Account]
        var marks: [UUID:Mark]
        var gone: [UUID:Mark]
    }
    static func record(_ entries: [Account],over old: [Account],in state: SyncState) -> SyncState {
        var next = state
        let mark = Mark(count:state.highest+1,device:state.device)
        let before = Dictionary(old.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
        for e in entries where before[e.id] != e || next.marks[e.id] == nil {
            next.marks[e.id] = mark
            next.gone[e.id] = nil
        }
        let kept = Set(entries.map(\.id))
        for id in Set(before.keys).union(next.marks.keys) where !kept.contains(id) {
            next.marks[id] = nil
            next.gone[id] = mark
        }
        return next
    }
    static func merge(_ accounts: [Account],_ state: SyncState,with others: [SharedBody]) throws -> ([Account],SyncState) {
        var live: [UUID:(Account,Mark)] = [:], gone = state.gone
        func offer(_ a: Account,_ m: Mark) {
            if let now = live[a.id], now.1 >= m { return }
            live[a.id] = (a,m)
        }
        let zero = Mark(count:0,device:state.device)
        for a in accounts { offer(a,state.marks[a.id] ?? zero) }
        for body in others {
            for a in body.accounts { if let m = body.marks[a.id] { offer(a,m) } }
            for (id,m) in body.gone where gone[id].map({ $0 < m }) ?? true { gone[id] = m }
        }
        // An account is removed only by a removal newer than its last change.
        for (id,m) in gone { if let now = live[id] { if now.1 < m { live[id] = nil } else { gone[id] = nil } } }
        // Macs that imported the same backup have twins with different IDs. Keep one.
        var seen: [Account:UUID] = [:]
        for id in live.keys.sorted(by:{ $0.uuidString < $1.uuidString }) {
            var plain = live[id]!.0
            plain.id = zeroID
            plain.icon = nil
            if let first = seen[plain] {
                if live[first]!.0.icon == nil, let icon = live[id]!.0.icon { live[first]!.0.icon = icon }
                gone[id] = live[id]!.1
                live[id] = nil
            } else { seen[plain] = id }
        }
        // Keep this Mac's order, then add what is new.
        let mine = Set(accounts.map(\.id))
        let order = accounts.map(\.id).filter { live[$0] != nil } + live.keys.filter { !mine.contains($0) }.sorted { $0.uuidString < $1.uuidString }
        var next = state
        next.marks = live.mapValues { $0.1 }
        next.gone = gone
        return (try checked(order.map { live[$0]!.0 }),next)
    }
    private static let zeroID = UUID(uuid:(0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0))
}

// One pretend device. It sees the others only through the bytes of their files.
struct Device {
    var body: VaultBody
    var updated = true
    var note: ClockNote? = nil
    // What the rules get as the time, as DeviceVault.time does it.
    mutating func time(_ clock: Int) -> TrashTime { let all = TrashTime.judge(clock,note); note = all.note; return all.time }
    var file: Data {
        guard !updated, let s = body.sync else { return try! JSONEncoder().encode(body.shared!) }
        return try! JSONEncoder().encode(Earlier.Body(accounts:body.accounts,marks:s.marks,gone:s.gone))
    }
    // As both apps do it. Returns the time that the rules got, for what is done in the same visit.
    @discardableResult mutating func visit(_ files: [Data],_ clock: Int) throws -> Int {
        guard updated else { try open(files,clock); return clock }
        let all = time(clock)
        try open(files,all.now,opened:all.opened)
        return all.now
    }
    // What unlocking does. An earlier version leaves the trash file beside its vault alone.
    mutating func open(_ files: [Data],_ now: Int,opened: Int = 0) throws {
        if updated { body = try Sync.merge(body,with:files.map { try JSONDecoder().decode(SharedBody.self,from:$0) },now:now,opened:opened); return }
        let seen = try files.map { try JSONDecoder().decode(Earlier.Body.self,from:$0) }.map { SharedBody(accounts:$0.accounts,marks:$0.marks,gone:$0.gone) }
        (body.accounts,body.sync) = try Earlier.merge(body.accounts,body.sync!,with:seen)
    }
    mutating func save(_ accounts: [Account],_ now: Int) {
        if updated { body = Sync.change(body,to:accounts,now:now); return }
        body.sync = Earlier.record(accounts,over:body.accounts,in:body.sync!)
        body.accounts = accounts
    }
}

func runTrashTests() throws {
    let day = Trash.day, today = Trash.began+100*day, salt = Data(repeating:9,count:32)
    func account(_ name: String) -> Account { Account(site:name,username:"u",url:"",tags:"",notes:"",token:Token(key:Data(SHA256.hash(data:Data(name.utf8))))) }
    func state() -> SyncState { SyncState(password:"DEMO2-ONLY3-NOT45-REAL6-PASS7-WORD8",salt:salt) }
    func connected(_ accounts: [Account],trash: [UUID:Trashed] = [:],_ now: Int? = nil) throws -> VaultBody {      // as Session.startSync does
        try Sync.merge(VaultBody(accounts:accounts,sync:Sync.record(accounts,over:[],in:state()),trash:trash),with:[],now:now ?? today,joining:true)
    }
    // Turning iCloud on, as a Mac does it (marks from 1) and as a phone does it (no marks yet).
    func join(_ body: VaultBody,_ files: [VaultBody],_ now: Int,phone: Bool = false) throws -> VaultBody {
        let read = try files.map { try JSONDecoder().decode(SharedBody.self,from:Device(body:$0).file) }
        return try Sync.merge(VaultBody(accounts:body.accounts,sync:phone ? state() : Sync.record(body.accounts,over:[],in:state()),trash:body.trash),with:read,now:now,joining:true)
    }
    func see(_ body: VaultBody,_ others: [VaultBody],_ now: Int? = nil,opened: Int = 0) throws -> VaultBody {
        var device = Device(body:body)
        try device.open(others.map { Device(body:$0).file },now ?? today,opened:opened)
        return device.body
    }
    func earlier(_ body: VaultBody) -> VaultBody { var b = body; b.trash = [:]; return b }      // the file of a device without an update
    func without(_ body: VaultBody,_ a: Account,_ now: Int? = nil) -> VaultBody { Sync.change(body,to:body.accounts.filter { $0.id != a.id },now:now ?? today) }
    func tagged(_ body: VaultBody,_ a: Account,_ tag: String) -> VaultBody { Sync.change(body,to:body.accounts.map { var b = $0; if b.id == a.id { b.tags = tag }; return b },now:today) }
    func live(_ body: VaultBody,_ a: Account) -> Bool { body.accounts.contains { $0.id == a.id } }
    func copy(_ body: VaultBody,_ a: Account) -> Account? { body.trash[a.id]?.account }
    var x = account("Demo X"), y = account("Demo Y")
    x.icon = Data(repeating:3,count:500); x.notes = "kept"; y.username = "other"
    let both = try connected([x,y]), deleted = without(both,x), second = try see(connected([]),[both])

    try group("T-161 deleting moves an account to the trash") {
        expect(deleted.accounts == [y] && copy(deleted,x) == x && deleted.trash[x.id]?.at == today && deleted.trash.count == 1,"in the trash, not in the list")
        expect(deleted.trash[x.id]?.mark == deleted.sync?.gone[x.id] && deleted.trash[x.id]?.was == both.sync?.marks[x.id],"the record belongs to the removal")
        expect(Sync.items(deleted,now:today).map(\.id) == [x.id] && Sync.items(deleted,now:today)[0].daysLeft == 30,"the screens get it")
        let all = Sync.change(both,to:[],now:today)
        expect(all.accounts.isEmpty && Set(all.trash.keys) == [x.id,y.id],"several at once")
        let file = try JSONDecoder().decode(Earlier.Body.self,from:Device(body:deleted).file)
        expect(file.accounts == [y] && file.gone[x.id] != nil,"an earlier version sees an ordinary removal")
    }
    try group("T-162 an account that was put back equals the deleted one") {
        let back = try Sync.putBack(x.id,in:deleted,now:today)
        expect(back.accounts == [y,x] && back.trash.isEmpty && back.sync?.gone[x.id] == nil,"every field, the icon and the ID")
        expect(back.sync!.marks[x.id]! > deleted.sync!.gone[x.id]!,"it beats the removal")
        rejects { _ = try Sync.putBack(x.id,in:back,now:today) }
        rejects { _ = try Sync.putBack(UUID(),in:deleted,now:today) }
        do { _ = try Sync.putBack(x.id,in:both,now:today) } catch { expect(error.localizedDescription == "This account is no longer in the Trash.","the words") }
    }
    try group("T-163 a trashed account can be put back on day 29") {
        for body in [deleted,Sync.change(VaultBody(accounts:[x,y]),to:[y],now:today)] {
            let late = try Sync.merge(body,with:[],now:today+29*day)
            expect(Sync.items(late,now:today+29*day).map(\.daysLeft) == [1],"one day left")
            expect(try Sync.putBack(x.id,in:late,now:today+30*day-1).accounts == [y,x],"up to the last second")
        }
    }
    try group("T-164 a trashed account is erased at the first unlock after 30 days") {
        for body in [deleted,Sync.change(VaultBody(accounts:[x,y]),to:[y],now:today)] {
            expect(try copy(Sync.merge(body,with:[],now:today+30*day-1),x) == x,"not a second early")
            let after = try Sync.merge(body,with:[],now:today+30*day)
            expect(copy(after,x) == nil && Sync.items(after,now:today+30*day).isEmpty && after.accounts == [y],"the copy is gone")
            expect((after.trash[x.id] != nil) == (body.sync != nil),"the note stays only where others need it")
            expect(Sync.items(body,now:today+30*day).isEmpty,"no screen offers it, even before the file was written")
            rejects { _ = try Sync.putBack(x.id,in:body,now:today+30*day) }
        }
    }
    try group("T-165 a device that was off for weeks does not start 30 new days") {
        let expired = try Sync.merge(deleted,with:[],now:today+31*day)
        expect(try copy(see(second,[deleted],today+day),x) == x,"after a day it takes the copy")
        let back = try see(second,[expired],today+35*day)
        expect(live(second,x) && !live(back,x) && copy(back,x) == nil && back.trash[x.id]?.at == today,"live there, deleted elsewhere five weeks ago")
        let off = try see(second,[deleted],today+day)
        expect(try copy(Sync.merge(off,with:[],now:today+36*day),x) == nil,"in its own trash, nobody else around")
        expect(try copy(see(expired,[off],today+36*day),x) == nil,"its old file brings nothing back")
    }
    try group("T-166 a clock far ahead does not empty the trash of the others") {
        let ahead = try see(second,[deleted],today+3*365*day)
        expect(ahead.trash[x.id] != nil && copy(ahead,x) == nil && !ahead.trash[x.id]!.erased,"it empties its own")
        let other = try see(deleted,[ahead],today+day)
        expect(copy(other,x) == x && other.trash[x.id]?.at == today,"the others keep theirs, with the date")
        expect(try copy(see(ahead,[other],today+day),x) == x,"and give it back once the clock is right")
    }
    try group("T-167 a deletion on a clock that was reset keeps its 30 days") {
        let reset = without(both,x,1_450_000_000)
        expect(copy(reset,x) == x && reset.trash[x.id]?.at == 0,"no date from a wrong clock")
        expect(Sync.items(reset,now:1_450_000_000).map(\.daysLeft) == [30],"30 days while nobody knows")
        let dated = try Sync.merge(reset,with:[],now:today)
        expect(dated.trash[x.id]?.at == today && copy(dated,x) == x,"its own clock, once it is right")
        expect(try see(second,[reset],today+3*day).trash[x.id]?.at == today+3*day,"or another device sets the date")
        let later = try see(second,[reset],today+3*day)
        expect(try see(dated,[later],today+3*day).trash[x.id]?.at == today+3*day && see(later,[dated],today+3*day).trash[x.id]?.at == today+3*day,"two devices set one: the later counts on both")
        let behind = try Sync.merge(deleted,with:[],now:0)
        expect(behind == deleted,"a reset clock changes no date and erases nothing")
        // A clock that is slow, yet later than the day this feature began. Only what the device
        // remembers can tell.
        let before = TrashTime.judge(today-day,TrashTime.judge(today-3*day,nil).note)
        expect(before.time == TrashTime(now:today-day,opened:today-3*day) && before.note == ClockNote(newest:today-day,earlier:today-3*day),"open three days ago and yesterday")
        for slow in [2,10,40,60,90] {
            let then = TrashTime.judge(today-slow*day,before.note)
            expect(then.time.now == 0 && then.note?.behind == today-slow*day && then.note?.newest == today-day,"\(slow) days slow: it decides nothing")
            expect(TrashTime.judge(today-slow*day+20*day-1,then.note).time.now == (slow == 2 || slow == 10 ? today-slow*day+20*day-1 : 0),"nor some days later")
            let right = TrashTime.judge(today,then.note)
            expect(right.time == TrashTime(now:today,opened:today-3*day) && right.note == before.note,"once it is right everything is as before")
            // Alone: one visit on that clock, then a deletion on it.
            let visited = try Sync.merge(Sync.change(VaultBody(accounts:[x,y]),to:[y],now:today),with:[],now:then.time.now)
            expect(try Sync.merge(visited,with:[],now:today+day).trash[x.id]?.at == today,"a visit takes no day")
            let made = without(both,x,then.time.now), dated = try see(second,[made],today)
            expect(made.trash[x.id]?.at == 0 && dated.trash[x.id]?.at == today && copy(dated,x) == x,"another device sets the date")
            expect(try see(made,[],today).trash[x.id]?.at == today,"or this one, once its clock is right")
        }
        // It was ahead once and is right now. That looks the same, so nothing goes early. After 30 days it counts again.
        let ahead = TrashTime.judge(today,TrashTime.judge(today+400*day,nil).note)
        expect(ahead.time.now == 0 && TrashTime.judge(today+30*day-1,ahead.note).time.now == 0,"not believed at first")
        expect(TrashTime.judge(today+30*day,ahead.note).time == TrashTime(now:today+30*day,opened:0) && TrashTime.judge(today+30*day,ahead.note).note == ClockNote(newest:today+30*day),"and then for good")
        // A few hours back are nothing, and a day backwards is never more than two.
        expect(TrashTime.judge(today+day,ClockNote(newest:today)).note == ClockNote(newest:today) && TrashTime.judge(today-1,ClockNote(newest:today)).time.now == 0,"written every two days")
        expect(TrashTime.judge(1_450_000_000,before.note).time.now == 0 && TrashTime.judge(1_450_000_000,before.note).note == before.note && TrashTime.judge(0,nil).note == nil,"a reset clock leaves the note alone")
        for odd in [ClockNote(newest:.max),ClockNote(newest:.min),ClockNote(newest:0,earlier:.max,behind:.min)] { expect(TrashTime.judge(today,odd).time == TrashTime(now:today,opened:0),"a note that makes no sense is none") }
        expect(try JSONDecoder().decode(ClockNote.self,from:JSONEncoder().encode(ahead.note)) == ahead.note,"written and read")
    }
    try group("T-239 a deletion dated by a slow clock elsewhere costs no days") {
        // That device was off for 60 days with its clock, so it cannot know. This one had the account
        // in its list when it was open three days ago. They have shared accounts for longer than that.
        func long(_ body: VaultBody) -> VaultBody { var b = body; b.sync!.since = today-90*day; return b }
        let second = long(second), both = long(both)
        let made = without(both,x,today-60*day), spent = try Sync.merge(made,with:[],now:today)
        expect(made.trash[x.id]?.at == today-60*day && copy(made,x) == x && spent.trash[x.id]?.account == nil,"a date from then, and gone there once the clock is right")
        for file in [made,spent] {
            let here = try see(second,[file],today,opened:today-3*day)
            expect(copy(here,x) == x && here.trash[x.id]?.at == today,"kept, and counted from today")
            expect(try see(here,[file],today+day,opened:today-3*day) == here,"the same file again changes nothing")
            let there = try see(file,[here],today+day)
            expect(copy(there,x) == x && there.trash[x.id]?.at == today,"the other device gets it back")
            expect(try copy(see(here,[there],today+30*day,opened:today+20*day),x) == nil && copy(see(there,[here],today+30*day),x) == nil,"and it goes after 30 days")
            // This clock is not believed either. The last visit is the best that is known.
            expect(try see(second,[file],0,opened:today-3*day).trash[x.id]?.at == today-3*day,"no date of its own")
        }
        // The same when it was in the trash here, or never here at all.
        let later = try without(Sync.putBack(x.id,in:deleted,now:today-60*day),x,today-60*day), held = try long(see(second,[deleted],today-5*day))
        for file in [later,try Sync.merge(later,with:[],now:today)] {
            let here = try see(held,[file],today,opened:today-3*day)
            expect(copy(held,x) == x && copy(here,x) == x && here.trash[x.id]?.at == today && here.trash[x.id]?.mark == later.sync?.gone[x.id],"in the trash here, put back and deleted again there")
        }
        expect(try see(long(connected([y])),[made],today,opened:today-3*day).trash[x.id]?.at == today,"an account that was never here")
        // What this device could not have seen is believed. It was off, or not connected yet, or a person decided.
        expect(try copy(see(second,[spent],today,opened:today-61*day),x) == nil,"it was off for two months itself")
        var young = try connected([y])
        young.sync!.since = today-1
        let week = without(both,x,today-7*day), fresh = try see(young,[week],today,opened:today-3*day)
        expect(fresh.trash[x.id]?.at == today-7*day,"connected yesterday, and the file comes a little later: the days stay")
        expect(try see(fresh,[week],today+3*day,opened:today).trash[x.id]?.at == today-7*day && see(fresh,[spent],today+3*day,opened:today) == fresh,"also later on")
        expect(try copy(see(second,[Sync.erase([x.id],in:made)],today,opened:today-3*day),x) == nil,"deleted for good is deleted for good")
        let near = without(both,x,today-3*day)
        expect(try see(second,[near],today,opened:today-3*day).trash[x.id]?.at == today-3*day,"deleted after that visit, as always")
        // The other way round. It was deleted yesterday, with the right clock. A device that was off for 60 days
        // with its clock hears of it, still has the account, and takes that date for one in the future.
        let quick = without(both,x,today-day), other = try see(second,[quick],today-day)
        for files in [[quick],[quick,other]] {
            let asleep = try see(second,files,today-60*day)
            expect(!live(asleep,x) && copy(asleep,x) == x && asleep.sync?.gone[x.id] == quick.sync?.gone[x.id],"no new removal, because it has a date")
            for body in [quick,other] {
                let after = try see(body,[asleep,quick,other],today,opened:today-3*day)
                expect(copy(after,x) == x && after.trash[x.id]?.at == today-day,"the old time reaches nobody")
            }
            expect(try see(asleep,files,today).trash[x.id]?.at == today-day,"and it has the right date again itself")
        }
        // Even with a removal of its own, as when it turns iCloud on again.
        let woken = try join(Sync.alone(both),[quick,other],today-60*day)
        expect(woken.trash[x.id]!.at == today-60*day && woken.trash[x.id]!.mark > quick.trash[x.id]!.mark,"dated with the old time")
        for (body,file) in [(quick,woken),(other,woken),(quick,try Sync.merge(woken,with:[],now:today))] {
            let after = try see(body,[file],today,opened:today-3*day)
            expect(copy(after,x) == x && after.trash[x.id]?.at == today,"the others do not believe it, also when it is gone there")
        }
        try runClockWorlds()
    }
    try group("T-168 a date in the future counts from the day it is noticed") {
        let future = without(both,x,today+400*day)
        expect(try see(second,[future],today).trash[x.id]?.at == today,"on another device")
        expect(try Sync.merge(future,with:[],now:today).trash[x.id]?.at == today,"on the same one")
        let near = without(both,x,today+2*day)
        expect(try see(second,[near],today).trash[x.id]?.at == today+2*day && Sync.items(near,now:today)[0].daysLeft == 30,"two days of difference are normal")
    }
    try group("T-169 an account deleted on 1.4.22 lands in the trash of an updated device") {
        var old = Device(body:VaultBody(accounts:[],sync:state()),updated:false)
        try old.open([Device(body:both).file],today)
        old.save(old.body.accounts.filter { $0.id != x.id },today)
        let noticed = try see(both,[earlier(old.body)],today+5*day)
        expect(!live(noticed,x) && copy(noticed,x) == x && noticed.trash[x.id]?.at == today+5*day,"dated when it was noticed")
        expect(noticed.trash[x.id]?.mark == old.body.sync?.gone[x.id],"with the removal of the old version")
        expect(try see(noticed,[earlier(old.body)],today+9*day) == noticed,"the same file again changes nothing")
        // It was in our trash, somebody put it back, and an old version deleted it again.
        let again = try see(deleted,[earlier(Sync.change(Sync.putBack(x.id,in:deleted,now:today),to:[y],now:today))],today+20*day)
        expect(copy(again,x) == x && again.trash[x.id]?.at == today+20*day,"the copy in our own trash serves a later removal too")
    }
    try group("T-170 an account deleted before the update stays out of the trash") {
        var old = Device(body:VaultBody(accounts:[],sync:state()),updated:false)
        try old.open([Device(body:both).file],today)
        old.save(old.body.accounts.filter { $0.id != x.id },today)
        // This device was updated after it had taken in the removal. Another one was off and still has the account.
        let updated = VaultBody(accounts:old.body.accounts,sync:old.body.sync), result = try see(updated,[earlier(both)])
        expect(result.accounts == [y] && result.trash.isEmpty,"an old file brings nothing into the trash")
        expect(try copy(see(both,[updated]),x) == x,"only a device that had it in its own list keeps a copy")
    }
    try group("T-171 two copies that become one leave nothing in the trash") {
        // The lower ID stays, so try both orders.
        func fixed(_ n: UInt8) -> UUID { UUID(uuid:(n,0,0,0,0,0,0x40,0,0x80,0,0,0,0,0,0,n)) }
        for (own,other) in [(fixed(1),fixed(2)),(fixed(2),fixed(1))] {
            var first = y, twin = y
            (first.id,twin.id) = (own,other)
            let p = try connected([first]), q = try connected([twin])
            var a = try see(p,[q]), b = try see(q,[a])
            for _ in 0..<2 { a = try see(a,[b]); b = try see(b,[a]) }
            expect(a.accounts.map(\.id) == [fixed(1)] && a.accounts == b.accounts && Set(a.sync!.gone.keys) == [fixed(2)],"they became one")
            expect(a.trash.isEmpty && b.trash.isEmpty,"nothing in the trash")
            // A device that was off has the one that went, and the same account is live elsewhere.
            let late = tagged(try connected([first,twin]),y,"none"), gone = try see(late,[a,b])
            expect(gone.accounts.count == 1 && gone.trash.isEmpty,"nor on a device that comes later")
            // 1.4.22 deleted the one copy while the other was still live under its own ID.
            let pair = VaultBody(accounts:[first,twin],sync:Sync.record([first,twin],over:[],in:state()))
            let cut = earlier(Sync.change(pair,to:[twin],now:today)), here = try see(pair,[cut])
            expect(here.accounts == [twin] && here.trash.isEmpty,"nor when an old version removed the spare one")
            expect(copy(without(a,a.accounts[0]),a.accounts[0]) != nil,"deleting the one that is left does")
        }
    }
    try group("T-172 an account that was put back returns on every device") {
        let other = try see(second,[deleted]), back = try Sync.putBack(x.id,in:other,now:today)
        expect(try !live(other,x) && live(see(deleted,[back]),x) && (see(deleted,[back])).trash.isEmpty,"on the device that deleted it")
        expect(try see(deleted,[back]).accounts.contains(x),"exactly as it was")
        var old = Device(body:VaultBody(accounts:[],sync:state()),updated:false)
        try old.open([Device(body:deleted).file],today)
        expect(!live(old.body,x),"1.4.22 sees the removal")
        try old.open([Device(body:deleted).file,Device(body:back).file],today)
        expect(old.body.accounts.contains(x),"and the return")
    }
    try group("T-173 putting back wins over deleting for good") {
        let other = try see(second,[deleted]), erased = Sync.erase([x.id],in:deleted), back = try Sync.putBack(x.id,in:other,now:today)
        expect(erased.trash[x.id]?.erased == true && copy(erased,x) == nil,"deleted for good here")
        expect(try live(see(erased,[back]),x) && live(see(back,[erased]),x),"in either order")
        expect(try live(see(second,[erased,back]),x) && live(see(second,[back,erased]),x),"and on a third device")
    }
    try group("T-174 deleting for good reaches the trash of the others") {
        let other = try see(second,[deleted])
        expect(copy(other,x) == x,"the copy was there")
        let after = try see(other,[Sync.erase([x.id],in:deleted)])
        expect(copy(after,x) == nil && after.trash[x.id]?.erased == true && Sync.items(after,now:today).isEmpty,"and is gone")
        expect(Sync.erase([x.id],in:Sync.change(VaultBody(accounts:[x,y]),to:[y],now:today)).trash.isEmpty,"without iCloud nothing is left of it")
    }
    try group("T-175 an old file does not bring back what was deleted for good") {
        let erased = Sync.erase([x.id],in:deleted)
        for file in [both,earlier(both),deleted,second] {
            let after = try see(erased,[file])
            expect(!live(after,x) && copy(after,x) == nil && after.trash[x.id]?.erased == true,"live or in the trash there")
        }
        let off = try see(second,[erased])
        expect(!live(off,x) && copy(off,x) == nil,"nor on a device that still had it")
    }
    try group("T-176 the trash holds the newest edit") {
        // One device edits it, the other deletes it before it hears of that.
        let edited = tagged(second,x,"edited"), busy = without(tagged(tagged(both,y,"1"),y,"2"),x)
        expect(edited.sync!.marks[x.id]! < busy.sync!.gone[x.id]!,"the removal is the newer change")
        expect(try copy(see(edited,[busy]),x)?.tags == "edited","on the device that edited")
        expect(try copy(see(busy,[edited]),x)?.tags == "edited","and on the one that deleted")
        expect(try copy(see(busy,[see(edited,[busy])]),x)?.tags == "edited","also from the trash of the other")
        expect(try live(see(deleted,[tagged(edited,x,"again")]),x),"an edit that is newer than the removal keeps the account")
        expect(copy(without(tagged(both,x,"late"),x),x)?.tags == "late","an edit just before deleting")
    }
    try group("T-177 deleting with iCloud off goes to the trash too") {
        let off = Sync.change(VaultBody(accounts:[x,y]),to:[y],now:today)
        expect(off.sync == nil && copy(off,x) == x && off.trash[x.id]?.at == today && off.trash[x.id]?.mark.count == -1,"in the trash")
        expect(try Sync.putBack(x.id,in:off,now:today) == VaultBody(accounts:[y,x]),"and back, with nothing left behind")
        expect(Sync.tidied(off,now:today+day) == off,"and at rest")
    }
    try group("T-178 connecting deletes nothing elsewhere because of this device's trash") {
        let off = Sync.change(VaultBody(accounts:[x,y]),to:[y],now:today), joined = try connected(off.accounts,trash:off.trash)
        expect(copy(joined,x) == x && joined.sync?.gone[x.id]?.count == -1,"its trash is shared")
        expect(try live(see(both,[joined]),x) && live(see(joined,[both]),x) && (see(joined,[both])).trash.isEmpty,"an account that is live elsewhere stays")
        // A phone's accounts count as 0 at first. The device IDs decide a draw, so try many.
        for _ in 0..<40 {
            let again = try connected(off.accounts,trash:Sync.change(VaultBody(accounts:[x,y]),to:[y],now:today).trash)
            expect(try live(see(VaultBody(accounts:[x],sync:state()),[again]),x),"on an updated phone")
            var old = Device(body:VaultBody(accounts:[x],sync:state()),updated:false)
            try old.open([Device(body:again).file],today)
            expect(live(old.body,x),"on a phone without the update")
        }
        // 1.4.22 turned iCloud off on this Mac: its trash still has the marks from before.
        let left = Sync.tidied(VaultBody(accounts:deleted.accounts,sync:nil,trash:deleted.trash),now:today)
        expect(copy(left,x) == x && left.trash[x.id]?.mark.count == -1 && Sync.tidied(left,now:today) == left,"marks mean nothing without iCloud")
        expect(copy(Sync.alone(deleted),x) == x && Sync.alone(Sync.erase([x.id],in:deleted)).trash.isEmpty,"turning iCloud off keeps the copies only")
    }
    try group("T-179 importing a trashed account makes it live again") {
        let imported = Sync.change(deleted,to:try merge([x],into:deleted.accounts),now:today)
        expect(copy(deleted,x) == x && imported.accounts == [y,x] && imported.trash.isEmpty,"live, and out of the trash")
        expect(try see(see(second,[deleted]),[imported]).accounts.contains(x),"on the other devices too")
        // 1.4.22 imported it on this device and left the trash file as it was. The list is right.
        let left = VaultBody(accounts:[y,x],sync:nil,trash:deleted.trash), joined = try connected(left.accounts,trash:left.trash)
        let rest = Sync.tidied(left,now:today)
        expect(live(joined,x) && joined.trash.isEmpty && rest.accounts == [y,x] && copy(rest,x) == nil && Sync.items(rest,now:today).isEmpty,"a record never outranks an account that is live here")
    }
    try group("T-180 adding the same setup key again leaves the trash alone") {
        var again = x; again.id = UUID()
        let added = Sync.change(deleted,to:deleted.accounts+[again],now:today)
        expect(live(added,again) && copy(added,x) == x,"the old one is still there")
        expect(try copy(see(second,[added]),x) == x && copy(see(added,[second]),x) == x,"on every device")
        expect(try Sync.putBack(x.id,in:added,now:today).accounts.count == 3,"and can be put back beside it")
    }
    try group("T-181 a trash full of pictures never stops a deletion") {
        let many = (0..<120).map { n -> Account in var a = account("Picture \(n)"); a.icon = Data(repeating:UInt8(n),count:Account.iconLimit); return a }
        for sync in [false,true] {
            var body = VaultBody(accounts:many,sync:sync ? Sync.record(many,over:[],in:state()) : nil)
            for (n,a) in many.enumerated() { body = Sync.change(body,to:body.accounts.filter { $0.id != a.id },now:today+n) }
            let icons = body.trash.values.compactMap { $0.account?.icon?.count }.reduce(0,+)
            expect(body.accounts.isEmpty && many.allSatisfy { body.trash[$0.id]?.account?.token == $0.token && body.trash[$0.id]?.account?.site == $0.site },"every key and name is kept")
            expect(icons <= Trash.pictures && icons > Trash.pictures-Account.iconLimit,"pictures up to the limit")
            expect(copy(body,many[119])?.icon != nil && copy(body,many[0])?.icon == nil,"of the newest")
            expect(Sync.tidied(body,now:today+200) == body,"and at rest")
            let key = SymmetricKey(size:.bits256), file = try sealTrash(body.trash,key:key,aad:Data())
            expect(try file.count < 8 << 20 && openTrash(file,key:key,aad:Data()) == body.trash,"a small file")
        }
    }
    try group("T-182 any mix of old and new devices ends with the same accounts") { try runTrashWorlds(old:true) }
    try group("T-183 any mix of updated devices ends with the same trash") { try runTrashWorlds(old:false) }
    try group("T-184 a strange trash list never hides the accounts of a file") {
        func file(_ change: ([String:Any]) -> Any) throws -> SharedBody {
            var json = try JSONSerialization.jsonObject(with:Device(body:deleted).file) as! [String:Any]
            json["trash"] = change((json["trash"] as! [Any])[0] as! [String:Any])
            return try JSONDecoder().decode(SharedBody.self,from:JSONSerialization.data(withJSONObject:json))
        }
        expect(try file { [$0] } == deleted.shared,"as written")
        for strange in ["nonsense",NSNull(),7,[String:Any](),["x",5],[["id":"bad"]],[[String:Any]()]] as [Any] {
            let read = try file { _ in strange }
            expect(read.accounts == [y] && read.marks == deleted.sync!.marks && read.gone == deleted.sync!.gone && read.trash.isEmpty,"accounts, marks and removals stay")
        }
        expect(try file { ["x",$0,["id":"bad"]] }.trash == deleted.trash,"a strange record does not hide the others")
        // A copy that nothing can be done with is no copy. Its record still says that the account was deleted.
        for (name,value) in [("token",["key":"AAAA","algorithm":"SHA1","digits":6,"period":0]),("token",["key":"","algorithm":"NEW","digits":6,"period":30]),("id",UUID().uuidString)] as [(String,Any)] {
            let t = try file { r in var r = r, a = r["account"] as! [String:Any]; a[name] = value; r["account"] = a; return [r] }.trash[x.id]
            expect(t != nil && t!.account == nil && t!.mark == deleted.trash[x.id]!.mark,"a copy that cannot be used")
        }
        let unsafe = try file { r in var r = r, a = r["account"] as! [String:Any]; a["notes"] = "a\u{0007}b"; r["account"] = a; return [r] }
        expect(unsafe.trash[x.id]?.account?.notes == "ab","a copy is repaired like any account")
        // The same list in this device's own file.
        let key = SymmetricKey(size:.bits256), head = Data("header".utf8), sealed = try sealTrash(deleted.trash,key:key,aad:head)
        expect(try openTrash(sealed,key:key,aad:head) == deleted.trash,"sealed and opened")
        rejects { _ = try openTrash(sealed,key:key,aad:Data("other".utf8)) }
        rejects { _ = try openTrash(sealed,key:SymmetricKey(size:.bits256),aad:head) }
        rejects { _ = try openTrash(AES.GCM.seal(Data("[1,2]".utf8),using:key,authenticating:head).combined!,key:key,aad:head) }
        expect(try openTrash(sealTrash([:],key:key,aad:head),key:key,aad:head).isEmpty,"an empty one is fine")
        expect(!String(decoding:Device(body:both).file,as:UTF8.self).contains("trash"),"without deleted accounts a file looks as before")
    }
    try group("T-185 a screen never receives a setup key from the trash") {
        let shown = Sync.items(deleted,now:today)
        expect(shown.count == 1 && shown[0].account.token.key.isEmpty && shown[0].account.site == x.site && shown[0].account.username == x.username && shown[0].account.icon == x.icon,"name and picture only")
        expect(TrashItem(x,daysLeft:3).account.token.key.isEmpty && !String(reflecting:TrashItem(x,daysLeft:3)).contains(x.token.key.base64EncodedString()),"however it is made")
        let text = String(decoding:try JSONEncoder().encode(shown.map(\.account)),as:UTF8.self)
        expect(!text.contains(x.token.key.base64EncodedString()) && text.contains(x.site),"nowhere in it")
        let more = Sync.change(Sync.change(Sync.change(both,to:[x],now:today),to:[],now:today+day),to:[],now:today+day), order = Sync.items(more,now:today+day)
        expect(order.map(\.account.site) == [x.site,y.site] && order.map(\.daysLeft) == [30,29],"the newest deletion first")
        let same = Sync.change(try connected([account("b"),account("C"),account("a")]),to:[],now:today)
        expect(Sync.items(same,now:today).map(\.account.site) == ["a","b","C"],"then by name")
        // A device that stopped halfway has an account in both files for a moment.
        expect(Sync.items(VaultBody(accounts:[x],sync:nil,trash:deleted.trash),now:today).isEmpty,"never one that is live")
    }
    // Two devices share x and y. One turns iCloud off and keeps both. Then x is deleted on the other, where it
    // is still in the trash, or expired, or deleted for good.
    let back = Sync.alone(both), late = today+40*day
    let elsewhere = [deleted,Sync.tidied(deleted,now:late),Sync.erase([x.id],in:deleted)]
    try group("T-232 turning iCloud on never loses an account that is live here") {
        for (n,file) in elsewhere.enumerated() { for phone in [false,true] {
            let what = " (file \(n), phone \(phone))"
            let joined = try join(back,[file],late,phone:phone)
            expect(live(back,x) && !live(joined,x) && joined.accounts == [y],"the removal counts"+what)
            expect(Sync.moved(back,joined,now:late).map(\.id) == [x.id] && Sync.moved(joined,joined,now:late).isEmpty,"the app says so"+what)
            expect(copy(joined,x) == x && Sync.items(joined,now:late).map(\.daysLeft) == [30],"and the account is in the trash for 30 new days"+what)
            expect(joined.trash[x.id]?.mark == joined.sync?.gone[x.id],"with its removal"+what)
            expect(try see(joined,[file],late+day) == joined,"the same file again changes nothing"+what)
            // Everybody else gets it too, and it goes after its own 30 days.
            let other = try see(file,[joined],late+day)
            expect(copy(other,x) == x && Sync.items(other,now:late+day).map(\.daysLeft) == [29],"on the device that deleted it"+what)
            expect(try see(joined,[other],late+day) == joined && see(other,[joined],late+day) == other,"at rest"+what)
            expect(try copy(see(joined,[other],late+30*day),x) == nil && copy(see(other,[joined],late+30*day),x) == nil,"gone after 30 days"+what)
            let again = try Sync.putBack(x.id,in:other,now:late+5*day)
            expect(try see(joined,[again],late+5*day).accounts.contains(x) && see(again,[joined],late+5*day).accounts.contains(x),"put back everywhere"+what)
            // Off and on again does not start the 30 days once more, with the old files still there.
            let second = try join(Sync.alone(joined),[file,joined,other],late+10*day,phone:phone)
            expect(Sync.items(second,now:late+10*day).map(\.daysLeft) == [20] && copy(second,x) == x,"the second time"+what)
            expect(try copy(join(Sync.alone(second),[file,joined,other,second],late+31*day,phone:phone),x) == nil,"nor the third time"+what)
            // Deleted for good after that, it stays gone.
            let gone = Sync.erase([x.id],in:joined)
            expect(try copy(see(other,[gone],late+2*day),x) == nil && copy(join(Sync.alone(gone),[file,gone],late+2*day,phone:phone),x) == nil,"deleting for good"+what)
            // Earlier versions see an ordinary removal.
            var old = Device(body:VaultBody(accounts:[],sync:state()),updated:false)
            try old.open([Device(body:both).file,Device(body:joined).file],late)
            expect(old.body.accounts == [y],"1.4.22 does not show it"+what)
            // The same account is live there under another ID: nothing is lost, so nothing is kept.
            var twin = x; twin.id = UUID()
            let there = Sync.change(file,to:file.accounts+[twin],now:late)
            let pair = try join(back,[there],late,phone:phone)
            expect(live(pair,twin) && !live(pair,x) && copy(pair,x) == nil && pair.sync?.gone[x.id] == file.sync?.gone[x.id],"a twin makes no new entry"+what)
            expect(Sync.moved(back,pair,now:late).isEmpty,"and nothing to say"+what)
        } }
        // 1.4.22 deleted it: there is no record at all.
        let bare = try join(back,[earlier(deleted)],late)
        expect(copy(bare,x) == x && Sync.items(bare,now:late).map(\.daysLeft) == [30],"deleted by an old version")
    }
    // Put back on one device while another one connects and keeps its own copy. Both changes have the same
    // count, so the device IDs decide. Live or in the trash, but the same on both, and never lost.
    try group("T-232 nor when it is put back elsewhere at the same time") {
        var live_ = 0, kept = 0
        for _ in 0..<40 {
            let file = without(try connected([x,y]),x), returned = try Sync.putBack(x.id,in:file,now:today+2*day), joined = try join(back,[file],today+2*day)
            expect(returned.sync!.marks[x.id]!.count == joined.sync!.gone[x.id]!.count,"the same count")
            let a = try see(returned,[joined],today+2*day), b = try see(joined,[returned],today+2*day)
            expect(live(a,x) == live(b,x) && copy(a,x) == copy(b,x) && (live(a,x) || copy(a,x) == x),"both agree, and it is somewhere")
            if live(a,x) { live_ += 1 } else { kept += 1 }
        }
        expect(live_ > 0 && kept > 0,"both ways happened")
    }
    // Deleted here, iCloud off, put back here. Putting back was the last thing anybody did, so it counts.
    try group("T-237 an account that was put back with iCloud off stays after connecting") {
        let off = Sync.alone(deleted), put = try Sync.putBack(x.id,in:off,now:today+2*day)
        expect(put.accounts == [y,x] && copy(put,x) == nil && Sync.items(put,now:today+2*day).isEmpty && put.trash[x.id]?.undone == deleted.sync?.gone[x.id],"back, with nothing left but the removal it took back")
        expect(Sync.tidied(put,now:late) == put && Sync.alone(put) == put,"and at rest")
        let key = SymmetricKey(size:.bits256)
        expect(try openTrash(sealTrash(put.trash,key:key,aad:Data()),key:key,aad:Data()) == put.trash,"written and read")
        // Also after an edit, after deleting and putting back once more, and after it expired in the meantime elsewhere.
        let edited = Sync.change(put,to:put.accounts.map { var a = $0; if a.id == x.id { a.tags = "new" }; return a },now:today+3*day)
        let twice = try Sync.putBack(x.id,in:Sync.change(put,to:[y],now:today+3*day),now:today+4*day)
        for (n,file) in elsewhere.enumerated() { for body in [put,edited,twice] { for phone in [false,true] {
            let what = " (file \(n), phone \(phone))", joined = try join(body,[file],late,phone:phone)
            expect(Set(joined.accounts) == Set(body.accounts) && joined.trash.isEmpty && Sync.moved(body,joined,now:late).isEmpty,"it stays"+what)
            let other = try see(file,[joined],late+day)
            expect(Set(other.accounts) == Set(body.accounts) && other.trash.isEmpty,"and comes back everywhere"+what)
            expect(try see(joined,[other,file],late+day) == joined && see(other,[joined,file],late+day) == other,"at rest, also with the old file"+what)
            var old = Device(body:VaultBody(accounts:[],sync:state()),updated:false)
            try old.open([Device(body:file).file,Device(body:joined).file],late)
            expect(old.body.accounts.contains { $0.id == x.id },"1.4.22 has it, too"+what)
            // Nothing had arrived yet when it connected.
            let early = try join(body,[],late,phone:phone), then = try see(early,[file],late+day)
            expect(then.accounts == early.accounts && then.trash.isEmpty && then.sync?.marks[x.id] == early.sync?.marks[x.id],"nor can a late file take it"+what)
        } } }
        // Deleted once more elsewhere since: that is the newer change, and the app says so.
        let again = without(try Sync.putBack(x.id,in:deleted,now:today+day),x,today+5*day), joined = try join(put,[again],late)
        expect(!live(joined,x) && copy(joined,x) == x && Sync.moved(put,joined,now:late).map(\.id) == [x.id],"a later deletion counts")
        // Not put back, so nothing changes: it waits in the trash, and goes for good when somebody says so.
        expect(try !live(join(off,[deleted],today+5*day),x) && copy(join(off,[deleted],today+5*day),x) == x,"still in the trash")
        // 1.4.22 brought it back with Import, or deleted it after all. It leaves our file alone, and the list is right.
        let imported = VaultBody(accounts:[y,x],sync:nil,trash:off.trash), dropped = VaultBody(accounts:[y],sync:nil,trash:put.trash)
        expect(try live(join(Sync.tidied(imported,now:late),[deleted],late),x),"brought back by 1.4.22")
        expect(Sync.tidied(dropped,now:late) == VaultBody(accounts:[y]),"a note without its account is nothing")
        // With iCloud on there are real marks, and nobody else gets to see the note.
        expect(try !String(decoding:Device(body:join(put,[],late)).file,as:UTF8.self).contains("undone") && !String(decoding:Device(body:deleted).file,as:UTF8.self).contains("undone"),"never in iCloud")
    }
    // A wrong clock on the device that deleted it. Such a date is older than any connection, so it errs toward keeping.
    try group("T-233 also when the deletion has no date") {
        let joined = try join(back,[],late), file = without(both,x,1_450_000_000)
        for f in [file,Sync.erase([x.id],in:file)] {
            let after = try see(joined,[f],late+3600)
            expect(copy(after,x) == x && Sync.items(after,now:late+3600).map(\.daysLeft) == [30],"kept for 30 days")
            expect(try see(after,[f],late+day) == after && see(after,[see(f,[after],late+day)],late+day) == after,"and at rest")
        }
    }
    try group("T-233 nor when the other device's file arrives after connecting") {
        for (n,file) in elsewhere.enumerated() { for phone in [false,true] {
            let what = " (file \(n), phone \(phone))", joined = try join(back,[],late,phone:phone)
            expect(live(joined,x),"nothing has arrived yet"+what)
            let after = try see(joined,[file],late+3600)
            expect(!live(after,x) && copy(after,x) == x && Sync.items(after,now:late+3600).map(\.daysLeft) == [30],"in the trash for 30 new days"+what)
            expect(Sync.moved(joined,after,now:late+3600).map(\.id) == [x.id],"and the app says so"+what)
            expect(try see(after,[file],late+day) == after,"once"+what)
            // A deletion that was made after connecting is an ordinary one.
            let other = without(try see(earlier(try connected([y])),[joined],late+day),x,late+day)
            expect(try copy(see(joined,[other],late+2*day),x) == x && Sync.moved(joined,see(joined,[other],late+2*day),now:late+2*day).isEmpty,"in the trash as always, without a word"+what)
            expect(try copy(see(joined,[Sync.erase([x.id],in:other)],late+2*day),x) == nil,"deleted for good as always"+what)
            expect(try copy(see(joined,[Sync.tidied(other,now:late+35*day)],late+35*day),x) == nil,"over as always, also after weeks"+what)
        } }
        // Connected while the clock was a year ahead. Once it is right, that date means nothing.
        let ahead = try join(back,[],late+400*day), other = Sync.erase([x.id],in:without(try see(earlier(try connected([y])),[ahead],late+day),x,late+day))
        expect(try copy(see(ahead,[other],late+2*day),x) == nil,"a wrong clock keeps nothing for good")
    }
    try group("T-250 connecting on a clock that is not believed loses nothing") {
        for (n,file) in elsewhere.enumerated() { for phone in [false,true] {
            let what = " (file \(n), phone \(phone))", blind = try join(back,[],0,phone:phone), sure = try join(back,[],late,phone:phone)
            expect(live(blind,x) && blind.sync?.since == 0 && sure.sync?.since == late,"it remembers that nobody knows when"+what)
            expect(try see(blind,[],0) == blind,"and rests"+what)
            for (joined,now) in [(blind,late+3600),(blind,0),(sure,0)] {
                let after = try see(joined,[file],now)
                expect(!live(after,x) && copy(after,x) == x && Sync.moved(joined,after,now:now).map(\.id) == [x.id],"kept, and the app says so"+what)
                let right = try see(after,[file],late+3600)
                expect(Sync.items(right,now:late+3600).map(\.daysLeft) == [30] && copy(right,x) == x,"30 days once the clock is right"+what)
                expect(try see(right,[file,see(file,[right],late+day)],late+day) == right,"and at rest"+what)
            }
            // The first clock that is believed ends it. From then on a deletion elsewhere is an ordinary one.
            let settled = try see(blind,[],late), other = without(try see(earlier(connected([y])),[settled],late+day),x,late+day)
            expect(settled.sync?.since == late && live(settled,x),"connected now"+what)
            expect(try copy(see(settled,[Sync.erase([x.id],in:other)],late+2*day),x) == nil && Sync.moved(settled,see(settled,[other],late+2*day),now:late+2*day).isEmpty,"deleted for good as always"+what)
        } }
    }
    try group("T-253 a file is replaced only by one that knows as much") {
        func knows(_ a: VaultBody,_ b: VaultBody) -> Bool { Sync.covers(a.shared!,b.shared!) }
        let erased = Sync.erase([x.id],in:deleted), over = Sync.tidied(deleted,now:today+31*day), back = try Sync.putBack(x.id,in:deleted,now:today+day), again = without(back,x,today+2*day)
        // Everything that a person or the calendar can do may follow what was there before.
        for (a,b) in [(both,both),(deleted,both),(erased,both),(erased,deleted),(over,deleted),(erased,over),(back,deleted),(back,erased),(back,over),(again,back),(again,deleted),(again,erased),(tagged(both,y,"new"),both)] { expect(knows(a,b),"an ordinary change is sent") }
        // Not the other way round: a vault from an older copy.
        for (a,b) in [(both,deleted),(deleted,erased),(deleted,back),(back,again),(both,tagged(both,y,"new"))] { expect(!knows(a,b),"an older vault is not") }
        // The trash could not be read. Whatever else was changed, the file has the last copy, or the note that it is gone for good.
        for file in [deleted,erased,over] {
            let blind = earlier(file), more = without(tagged(blind,y,"new"),y)
            expect(!knows(blind,file) && !knows(more,file),"without its trash it is not sent")
            expect(try knows(Sync.merge(more,with:[file.shared!],now:today+3*day),file),"after reading that file it is")
        }
        // An edit that only the file has, of an account that both have in the trash.
        var edited = deleted
        edited.trash[x.id]!.was.count += 1
        expect(!knows(deleted,edited) && knows(edited,deleted),"the newest edit of a deleted account counts")
        // A draw: the same mark put it back here and deleted it there. Live wins when they are combined, and here too.
        var drawn = both
        drawn.sync!.marks[x.id] = deleted.trash[x.id]!.mark
        expect(try live(Sync.merge(drawn,with:[deleted.shared!],now:today),x) && knows(drawn,deleted),"a draw that live wins does not hold anything up")
        try runReadWorlds()
    }
    try group("T-234 an account deleted here with iCloud off keeps its 30 days") {
        // Deleted elsewhere on day 0, and here on day 25 with iCloud off.
        let here = Sync.change(VaultBody(accounts:[x,y]),to:[y],now:today+25*day), then = today+31*day
        for (n,file) in [Sync.tidied(deleted,now:then),Sync.erase([x.id],in:deleted)].enumerated() { for phone in [false,true] {
            let joined = try join(here,[file],then,phone:phone)
            expect(copy(joined,x) == x && Sync.items(joined,now:then).map(\.daysLeft) == [24],"file \(n), phone \(phone)")
            let other = try see(file,[joined],then)
            expect(try Sync.items(other,now:then).map(\.daysLeft) == [24] && see(joined,[other],then) == joined,"and on the other device, at rest")
            let slow = try see(join(here,[],then-day,phone:phone),[file],then)
            expect(Sync.items(slow,now:then).map(\.daysLeft) == [24],"also when the file comes later")
        } }
        // Both had iCloud off. Their removals have no real marks, so chance decides between them. Try many.
        for _ in 0..<40 {
            let first = try join(Sync.change(VaultBody(accounts:[x,y]),to:[y],now:today),[],today)
            for file in [first,Sync.tidied(first,now:then)] {
                let joined = try join(Sync.change(VaultBody(accounts:[x,y]),to:[y],now:today+25*day),[file],then)
                expect(Sync.items(joined,now:then).map(\.daysLeft) == [24],"the later deletion counts")
                let other = try see(file,[joined],then)
                expect(try Sync.items(other,now:then).map(\.daysLeft) == [24] && see(joined,[other],then) == joined,"on both, at rest")
                // Still no removal that deletes an account on a device that connects later.
                expect(try live(see(VaultBody(accounts:[x],sync:state()),[joined,other],then),x),"a live account elsewhere stays")
            }
            // The one that came first is the older one.
            let newer = try join(Sync.change(VaultBody(accounts:[x,y]),to:[y],now:today+25*day),[],then)
            let joined = try join(Sync.change(VaultBody(accounts:[x,y]),to:[y],now:today+2*day),[newer],then)
            let kept = try see(newer,[joined],then)
            expect(try Sync.items(kept,now:then).map(\.daysLeft) == [24] && Sync.items(see(joined,[kept],then),now:then).map(\.daysLeft) == [24],"whoever connects first")
        }
        // One whose 30 days are over changes nothing for the others.
        let file = Sync.tidied(deleted,now:today+60*day), spent = try join(here,[file],today+60*day)
        expect(spent.trash == file.trash && spent.sync?.gone == file.sync?.gone,"over is over")
        // Between devices that share already the removal mark decides, whatever their clocks say.
        let slower = without(tagged(tagged(both,y,"1"),y,"2"),x,today), quick = without(both,x,today+2*day)
        expect(slower.sync!.gone[x.id]! > quick.sync!.gone[x.id]!,"the later removal has the earlier date")
        expect(try see(quick,[slower]).trash == slower.trash && see(quick,[slower]).sync?.gone == slower.sync?.gone,"marks, not dates")
        // The same deletion, not a later one: what was deleted for good elsewhere stays gone.
        expect(try copy(join(Sync.alone(deleted),[Sync.erase([x.id],in:deleted)],today+5*day),x) == nil,"deleted for good elsewhere")
    }
    try group("T-235 turning iCloud off and on at any time ends with the same accounts") { try runJoinWorlds() }
}

// Many random lives of three or four devices: edits, deletions, returns, updates, steps back to
// the old version, late files and wrong clocks. The world number replays one exactly.
func runTrashWorlds(old: Bool) throws {
    let day = Trash.day, salt = Data(repeating:9,count:32)
    var seen = (updates:0,back:0,skewed:0,deleted:0,byOld:0,returned:0,erased:0,trashed:0)
    for world in 0..<300 {
        var seed = UInt64(world+1)
        func roll(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        func id() -> UUID { let b = (0..<16).map { _ in UInt8(roll(256)) }; return UUID(uuid:(b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15])) }
        func say(_ what: String) -> String { "\(what) (world \(world), \(old ? "old and new" : "new only"))" }
        let count = 3+roll(2)
        var devices = (0..<count).map { n in Device(body:VaultBody(accounts:[],sync:SyncState(device:id(),password:"demo",salt:salt)),updated:!old || n == 0 || (n != 1 && roll(2) == 0)) }
        // Right, three days off either way, reset to 2016, or more than a year ahead.
        let skew = (0..<count).map { _ in [0,0,0,0,3*day,-3*day,-3650*day,400*day][roll(8)] }
        if skew.contains(where:{ $0 != 0 }) { seen.skewed += 1 }
        var now = Trash.began+200*day, files = devices.map(\.file)
        var made: Set<UUID> = [], erased: Set<UUID> = [], lost: Set<UUID> = [], byOld: Set<UUID> = []
        func others(_ n: Int,_ all: Bool) -> [Data] { files.indices.filter { $0 != n && (all || roll(4) > 0) }.map { files[$0] } }
        for step in 0..<60 {
            now += roll(6)*3600
            let n = roll(count), clock = now+skew[n], time = devices[n].updated ? devices[n].time(clock).now : clock
            if roll(3) > 0 { try devices[n].visit(others(n,false),clock) }
            if roll(4) == 0 { files[n] = devices[n].file; continue }
            if old, roll(12) == 0 {
                if !devices[n].updated { devices[n].updated = true; seen.updates += 1 }
                else if devices.filter(\.updated).count > 1 {      // back to the old version. What it deletes is known to nobody else
                    lost.formUnion(byOld.intersection(devices[n].body.accounts.map(\.id)))
                    devices[n].updated = false; seen.back += 1
                }
                continue
            }
            let body = devices[n].body
            var list = body.accounts
            let copies = devices[n].updated ? body.trash.values.filter { t in t.account != nil && !list.contains { $0.id == t.id } && !Trash.over(t.at,time) }.sorted { $0.id.uuidString < $1.id.uuidString } : []
            switch roll(6) {
            case 0,1:
                let a = Account(id:id(),site:"W\(world)-\(step)",username:"u",url:"",tags:"",notes:"",token:Token(key:Data((0..<20).map { UInt8(truncatingIfNeeded:$0+step) })))
                made.insert(a.id); devices[n].save(list+[a],time)
            case 2: if !list.isEmpty { list[roll(list.count)].tags = "t\(step)"; devices[n].save(list,time) }
            case 3: if !list.isEmpty {
                let a = list.remove(at:roll(list.count))
                devices[n].save(list,time)
                if devices[n].updated { seen.deleted += 1 } else {
                    seen.byOld += 1; byOld.insert(a.id)
                    // Nobody can keep a copy of it when no updated device has one.
                    if !devices.contains(where:{ ($0.updated && $0.body.accounts.contains { $0.id == a.id }) || $0.body.trash[a.id]?.account != nil }) { lost.insert(a.id) }
                } }
            case 4: if !copies.isEmpty {
                let t = copies[roll(copies.count)]
                devices[n].body = try Sync.putBack(t.id,in:body,now:time); seen.returned += 1
                expect(devices[n].body.accounts.last == t.account,say("not exactly as it was")) }
            default: if !copies.isEmpty, roll(2) == 0 {
                let t = copies[roll(copies.count)]
                devices[n].body = Sync.erase([t.id],in:body); erased.insert(t.id); seen.erased += 1 }
            }
            if roll(5) > 0 { files[n] = devices[n].file }       // sometimes iCloud gets it only later
        }
        // Everybody is online for a while, and most have the update.
        for n in 0..<count where !devices[n].updated && roll(2) == 0 { devices[n].updated = true; seen.updates += 1 }
        for _ in 0..<3 { for n in 0..<count { try devices[n].visit(others(n,true),now+skew[n]); files[n] = devices[n].file } }
        let rested = devices.map(\.body)
        for n in 0..<count { try devices[n].visit(others(n,true),now+skew[n]) }
        func same(_ a: VaultBody,_ b: VaultBody) -> Bool { a.accounts == b.accounts && a.sync == b.sync && a.trash == b.trash }
        expect(zip(rested,devices).allSatisfy { !$1.updated || same($0,$1.body) },say("merging never comes to rest"))
        let list = Set(devices[0].body.accounts)
        expect(devices.allSatisfy { Set($0.body.accounts) == list },say("other accounts"))
        // A device that is more than a year ahead has emptied its own trash. Its date can differ, too.
        func plain(_ trash: [UUID:Trashed]) -> [UUID:Trashed] { trash.mapValues { var t = $0; t.at = 0; return t } }
        let judges = devices.indices.filter { devices[$0].updated && skew[$0] < 30*day }.map { devices[$0].body }
        if let first = judges.first {
            expect(judges.allSatisfy { plain($0.trash) == plain(first.trash) && $0.sync!.gone == first.sync!.gone && $0.sync!.marks == first.sync!.marks },say("another trash"))
            expect(first.trash.allSatisfy { $1.mark == first.sync!.gone[$0] && $1.id == $0 } && first.trash.keys.allSatisfy { k in !list.contains { $0.id == k } },say("a record without its removal"))
            for id in made where !list.contains(where:{ $0.id == id }) {
                if devices.contains(where:{ $0.body.trash[id]?.account != nil }) { seen.trashed += 1 }
                else { expect(erased.contains(id) || lost.contains(id),say("an account disappeared without a trace")) }
            }
        }
        // Forty days later every copy is gone, also from the files, and nothing live went with it.
        now += 40*day
        for _ in 0..<2 { for n in 0..<count { try devices[n].visit(others(n,true),now+skew[n]); files[n] = devices[n].file } }
        expect(devices.allSatisfy { Set($0.body.accounts) == list },say("the end of the 30 days changed the accounts"))
        for n in 0..<count where devices[n].updated && skew[n] > -365*day {
            expect(devices[n].body.trash.values.allSatisfy { $0.account == nil },say("a copy is left after 40 days"))
        }
    }
    expect(seen.deleted > 500 && seen.returned > 200 && seen.erased > 100 && seen.trashed > 300 && seen.skewed > 100,"too little happened: \(seen)")
    if old { expect(seen.updates > 200 && seen.back > 100 && seen.byOld > 200,"too little happened with old versions: \(seen)") }
    if wanted != nil { print("       \(seen)") }
}

// Two to four updated devices that turn iCloud off and on while the files of the others come late.
// In every other world one more device stays connected and has not been updated, and in every
// third one some clocks are wrong. Then nothing is promised about days, only that nothing is lost.
// Each connection makes a new device ID, so the file from before stays in iCloud as a stranger.
func runJoinWorlds() throws {
    let day = Trash.day, salt = Data(repeating:9,count:32)
    var seen = (joined:0,rescued:0,late:0,own:0,newer:0,stayed:0,sent:0)
    for world in 0..<400 {
        var seed = UInt64(world+1)
        func roll(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        func id() -> UUID { let b = (0..<16).map { _ in UInt8(roll(256)) }; return UUID(uuid:(b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15])) }
        func say(_ what: String) -> String { "\(what) (join world \(world))" }
        let count = 2+roll(3), old = world % 2 == 1
        var now = Trash.began+200*day, devices = (0..<count).map { _ in Device(body:VaultBody(accounts:[])) }
        if old { devices[count-1] = Device(body:VaultBody(accounts:[],sync:SyncState(device:id(),password:"demo",salt:salt)),updated:false) }
        let updated = old ? count-1 : count, wrong = world % 3 == 2
        let skew = (0..<count).map { _ in wrong ? [0,0,3*day,-3*day,-3650*day,400*day][roll(6)] : 0 }
        var files: [UUID:Data] = [:], since = [Int](repeating:0,count:count)
        var had = [Set<UUID>](repeating:[],count:count)       // live here when this device connected
        var deletedAt: [UUID:Int] = [:], erasedAt: [UUID:Int] = [:]      // the last time somebody did it, anywhere
        func others(_ n: Int,_ all: Bool) throws -> [SharedBody] {
            try files.keys.sorted { $0.uuidString < $1.uuidString }.filter { $0 != devices[n].body.sync?.device && (all || roll(4) > 0) }.map { try JSONDecoder().decode(SharedBody.self,from:files[$0]!) }
        }
        // Cloud.push writes over the own file only if the new one knows everything in it. That must always be so
        // in an ordinary life, or a device would stop sending.
        func send(_ n: Int) { if let s = devices[n].body.sync {
            if devices[n].updated, let last = files[s.device] { expect(Sync.covers(devices[n].body.shared!,try! JSONDecoder().decode(SharedBody.self,from:last)),say("a device would not send its own change")); seen.sent += 1 }
            files[s.device] = devices[n].file
        } }
        func twin(_ a: Account,in body: VaultBody) -> Bool { body.accounts.contains { $0.token == a.token } }
        // What was here before and may not vanish.
        func check(_ before: VaultBody,_ after: VaultBody,_ n: Int,joining: Bool) {
            for a in before.accounts where !after.accounts.contains(where:{ $0.id == a.id }) && !twin(a,in:after) {
                let left = Sync.items(after,now:now+skew[n]).first { $0.id == a.id }?.daysLeft ?? 0
                if joining {
                    expect(Sync.moved(before,after,now:now+skew[n]).contains { $0.id == a.id },say("nobody said that it moved"))
                    // Only a deletion that is newer than the one that was taken back here.
                    if let m = before.trash[a.id]?.undone { expect(after.sync!.gone[a.id]!.count > m.count+1,say("put back here, and connecting took it")); seen.newer += 1 }
                }
                if joining { expect(left == 30,say("live here, and connecting left \(left) days")); seen.rescued += 1 }
                // Another device may have kept it first. Its 30 days started after we connected, too.
                else if !wrong, had[n].contains(a.id), max(deletedAt[a.id] ?? 0,erasedAt[a.id] ?? 0) < since[n], now < since[n]+30*day {
                    expect(left > 0 && after.trash[a.id]!.at >= since[n],say("live here, and a late file left \(left) days")); seen.late += 1
                }
            }
            if joining, !wrong { for t in before.trash.values where t.account != nil && !Trash.over(t.at,now) && !after.accounts.contains(where:{ $0.id == t.id }) && t.at >= (deletedAt[t.id] ?? 0) {
                guard let r = after.trash[t.id], !r.erased else { continue }
                expect(r.account != nil && r.at >= t.at,say("deleted here, and connecting took days from it"))
                seen.own += 1
            } }
        }
        func open(_ n: Int,_ all: Bool) throws {
            let before = devices[n].body
            if !devices[n].updated { try devices[n].open(files.filter { $0.key != before.sync!.device && (all || roll(4) > 0) }.sorted { $0.key.uuidString < $1.key.uuidString }.map(\.value),now+skew[n]); return }
            let time = devices[n].time(now+skew[n])
            let read = before.sync == nil ? [] : try others(n,all)
            devices[n].body = try Sync.merge(before,with:read,now:time.now,opened:time.opened)
            for file in read { expect(Sync.covers(devices[n].body.shared!,file),say("it read a file and knows less than that")) }
            if before.sync != nil { check(before,devices[n].body,n,joining:false) }
        }
        func connect(_ n: Int,_ all: Bool) throws {
            let before = Sync.tidied(devices[n].body,now:now+skew[n]), new = SyncState(device:id(),password:"demo",salt:salt)
            let mine = VaultBody(accounts:before.accounts,sync:roll(2) == 0 ? new : Sync.record(before.accounts,over:[],in:new),trash:before.trash)
            devices[n].body = try Sync.merge(mine,with:others(n,all),now:now+skew[n],joining:true)
            (since[n],had[n]) = (now,Set(devices[n].body.accounts.map(\.id)))
            check(before,devices[n].body,n,joining:true)
            seen.stayed += before.accounts.filter { a in before.trash[a.id]?.undone != nil && devices[n].body.accounts.contains { $0.id == a.id } }.count
            seen.joined += 1
            send(n)
        }
        for step in 0..<60 {
            now += 60+roll(5)*day/2
            let n = roll(count)
            try open(n,false)
            let body = devices[n].body
            var list = body.accounts
            let copies = body.trash.values.filter { $0.account != nil && !Trash.over($0.at,now+skew[n]) }.sorted { $0.id.uuidString < $1.id.uuidString }
            switch roll(8) {
            case 0,1: devices[n].save(list+[Account(id:id(),site:"J\(world)-\(step)",username:"u",url:"",tags:"",notes:"",token:Token(key:Data("\(world)-\(step)-demo-key-only".utf8)))],now+skew[n])
            case 2: if !list.isEmpty { list[roll(list.count)].tags = "t\(step)"; devices[n].save(list,now+skew[n]) }
            case 3,4: if !list.isEmpty { deletedAt[list.remove(at:roll(list.count)).id] = now; devices[n].save(list,now+skew[n]) }
            case 5: if !copies.isEmpty { devices[n].body = try Sync.putBack(copies[roll(copies.count)].id,in:body,now:now+skew[n]) }
            case 6: if !copies.isEmpty, roll(2) == 0 { let t = copies[roll(copies.count)]; erasedAt[t.id] = now; devices[n].body = Sync.erase([t.id],in:body) }
            case 7 where !devices[n].updated: break
            default: if body.sync == nil { try connect(n,false) } else { devices[n].body = Sync.alone(body) }
            }
            if roll(5) > 0 { send(n) }
        }
        for n in 0..<count where devices[n].body.sync == nil { try connect(n,true) }
        for _ in 0..<5 { for n in 0..<count { try open(n,true); send(n) } }
        let rested = devices.map(\.body)
        for n in 0..<count { try open(n,true) }
        expect(zip(rested,devices).allSatisfy { $0 == $1.body || !$1.updated },say("merging never comes to rest"))
        // Each device ends the 30 days by its own clock. So with a wrong one a copy may be gone here and not there yet.
        func plain(_ body: VaultBody) -> [UUID:Trashed] { body.trash.mapValues { var t = $0; t.at = 0; if wrong { (t.account,t.was) = (nil,t.mark) }; return t } }
        expect(devices.allSatisfy { Set($0.body.accounts) == Set(rested[0].accounts) },say("other accounts"))
        let judges = devices.prefix(updated)
        expect(judges.allSatisfy { plain($0.body) == plain(judges[0].body) && $0.body.sync!.gone == judges[0].body.sync!.gone },say("another trash"))
        now += 31*day
        for _ in 0..<2 { for n in 0..<count { try open(n,true); send(n) } }
        expect(devices.allSatisfy { Set($0.body.accounts) == Set(rested[0].accounts) && (wrong || $0.body.trash.values.allSatisfy { $0.account == nil }) },say("after the 30 days"))
    }
    expect(seen.joined > 800 && seen.rescued > 100 && seen.late > 20 && seen.own > 100 && seen.stayed > 50 && seen.sent > 5000,"too little happened: \(seen)")
    if wanted != nil { print("       \(seen)") }
}

// Any two bodies, with few marks and few accounts, so that draws and copies of one account are common.
// Whatever a device had, after reading its own file it knows as much as that file. Otherwise it would
// never send again.
func runReadWorlds() throws {
    let day = Trash.day, now = Trash.began+200*day, salt = Data(repeating:9,count:32)
    var seen = (draws:0,copies:0)
    for world in 0..<20_000 {
        var seed = UInt64(world+1)
        func roll(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        func id(_ n: Int) -> UUID { UUID(uuid:(UInt8(n),0,0,0,0,0,0,0,0,0,0,0,0,0,0,1)) }
        func mark() -> Mark { Mark(count:1+roll(3),device:id(100+roll(2))) }
        func body() -> VaultBody {
            var b = VaultBody(accounts:[],sync:SyncState(device:id(100),password:"demo",salt:salt))
            for n in 0..<4 {
                let a = Account(id:id(n),site:"R\(n/2)",username:"u",url:"",tags:"",notes:"",token:Token(key:Data("read-\(n/2)-demo-key-only".utf8))), m = mark()
                switch roll(6) {
                case 0: break
                case 1,2: b.accounts.append(a); b.sync!.marks[a.id] = m
                case 3: b.sync!.gone[a.id] = m
                default:
                    b.sync!.gone[a.id] = m
                    let kind = roll(4), was = Mark(count:roll(m.count+1),device:m.device)
                    b.trash[a.id] = Trashed(id:a.id,mark:m,was:kind < 2 ? was : m,at:now-roll(40)*day,erased:kind == 2,account:kind < 2 ? a : nil)
                }
            }
            return b
        }
        let vault = body(), file = body().shared!
        for time in [now,0] {
            let read = try Sync.merge(vault,with:[file],now:time)
            expect(Sync.covers(read.shared!,file),"read its own file and still knows less (read world \(world))")
        }
        if vault.sync!.marks.contains(where:{ file.trash[$0.key]?.mark == $0.value }) { seen.draws += 1 }
        if Set(vault.accounts.map(\.token)).count < vault.accounts.count { seen.copies += 1 }
    }
    expect(seen.draws > 500 && seen.copies > 500,"too little happened: \(seen)")
    if wanted != nil { print("       \(seen)") }
}

// Two to four updated devices that share accounts for months. Their clocks are right, except that one
// of them at a time is days slow for a while: suddenly, or because it was off and its clock stood still.
// Whatever happens, an account that was deleted less than 30 real days ago is in the trash of all of
// them, unless somebody deleted it for good or no other device ever had it. Later it is in none.
func runClockWorlds() throws {
    let day = Trash.day, salt = Data(repeating:9,count:32)
    var seen = (slow:0,stood:0,deleted:0,wrong:0,back:0,kept:0,alone:0)
    for world in 0..<300 {
        var seed = UInt64(world+1)
        func roll(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        func id() -> UUID { let b = (0..<16).map { _ in UInt8(roll(256)) }; return UUID(uuid:(b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15])) }
        func say(_ what: String) -> String { "\(what) (clock world \(world))" }
        let count = 2+roll(3)
        var now = Trash.began+200*day
        // Half of them know since when they share accounts. The others were connected by 1.4.22.
        var devices = (0..<count).map { n in Device(body:VaultBody(accounts:[],sync:SyncState(device:id(),password:"demo",salt:salt,since:(world+n) % 2 == 0 ? now : nil))) }
        var files = devices.map(\.file)
        var skew = [Int](repeating:0,count:count), off: (device: Int,since: Int,until: Int)?
        var deletedAt: [UUID:Int] = [:], erased: Set<UUID> = [], cost: [UUID:Int] = [:]     // days that nobody could save
        func visit(_ n: Int,_ all: Bool) throws -> Int {
            let time = devices[n].time(now+skew[n])
            try devices[n].open(files.indices.filter { $0 != n && (all || roll(6) > 0) }.map { files[$0] },time.now,opened:time.opened)
            // It knew better than the date it was told, but its own clock is wrong as well. Then the
            // best it has is the time it was open before, a few days ago.
            if time.now == 0 { for (id,t) in devices[n].body.trash where t.at == time.opened { cost[id] = max(cost[id] ?? 0,(deletedAt[id] ?? t.at)-t.at) } }
            return time.now
        }
        func check(_ when: String) {
            for (id,then) in deletedAt where !erased.contains(id) && now < then+30*day-cost[id,default:0] {
                for n in 0..<count {
                    let left = Sync.items(devices[n].body,now:devices[n].time(now).now).first { $0.id == id }?.daysLeft ?? 0
                    expect(left >= (then+30*day-cost[id,default:0]-now)/day,say("\(when): deleted \((now-then)/day) days ago, and device \(n) has \(left) days left"))
                    seen.kept += 1
                }
            }
        }
        for step in 0..<80 {
            now += 3600+roll(3)*day/2
            // One device gets a slow clock, or is off for weeks and wakes up with the time of back then.
            if off == nil, skew.allSatisfy({ $0 == 0 }), roll(6) == 0 {
                let n = roll(count)
                if roll(2) == 0 { skew[n] = -(1+roll(90))*day; seen.slow += 1 }
                else { off = (n,now,now+(5+roll(80))*day) }
            } else if let n = skew.firstIndex(where:{ $0 != 0 }), roll(5) == 0 { skew[n] = 0 }
            var n = roll(count)
            if let asleep = off {
                if now >= asleep.until { (skew[asleep.device],off,n) = (asleep.since-now,nil,asleep.device); seen.stood += 1 }
                else if n == asleep.device { continue }
            }
            let time = try visit(n,false), body = devices[n].body
            var list = body.accounts
            let copies = Sync.items(body,now:time)
            switch roll(6) {
            case 0,1: devices[n].save(list+[Account(id:id(),site:"C\(world)-\(step)",username:"u",url:"",tags:"",notes:"",token:Token(key:Data("\(world)-\(step)-demo-key-only".utf8)))],time)
            case 2,3: if !list.isEmpty {
                let a = list.remove(at:roll(list.count))
                devices[n].save(list,time)
                // Another device may have deleted it before, unheard of here. Then either date can win.
                // And one that somebody ever deleted for good may stay gone, so nothing is claimed about it.
                if deletedAt[a.id] == nil { (deletedAt[a.id],cost[a.id]) = (now,nil) }
                seen.deleted += 1
                let at = devices[n].body.trash[a.id]!.at
                if at != 0 && at < now {
                    if at < now-2*day { seen.wrong += 1 }
                    // It cannot know that its clock is slow. So it takes another device that has the
                    // account and was open in the meantime, two days ago or more.
                    if !devices.indices.contains(where:{ k in k != n && devices[k].body.accounts.contains { $0.id == a.id } && (devices[k].note.map { $0.newest <= now-2*day ? $0.newest : $0.earlier } ?? 0) > at }) { cost[a.id] = max(cost[a.id] ?? 0,now-at); seen.alone += 1 }
                } }
            case 4: if !copies.isEmpty { let t = copies[roll(copies.count)]; devices[n].body = try Sync.putBack(t.id,in:body,now:time); deletedAt[t.id] = nil; seen.back += 1 }
            default: if !copies.isEmpty, roll(3) == 0 { let t = copies[roll(copies.count)]; erased.insert(t.id); devices[n].body = Sync.erase([t.id],in:body) }
            }
            if roll(5) > 0 {
                expect(Sync.covers(devices[n].body.shared!,try JSONDecoder().decode(SharedBody.self,from:files[n])),say("a device would not send its own change"))
                files[n] = devices[n].file
            }
        }
        // All clocks are right, and everybody is online.
        skew = skew.map { _ in 0 }
        for _ in 0..<3 { for n in 0..<count { _ = try visit(n,true); files[n] = devices[n].file } }
        let rested = devices.map(\.body), list = Set(rested[0].accounts)
        for n in 0..<count { _ = try visit(n,true) }
        expect(zip(rested,devices).allSatisfy { $0 == $1.body },say("merging never comes to rest"))
        expect(devices.allSatisfy { Set($0.body.accounts) == list && $0.body.trash == rested[0].trash && $0.body.sync!.gone == rested[0].sync!.gone },say("the devices differ"))
        for id in deletedAt.keys where list.contains(where:{ $0.id == id }) { deletedAt[id] = nil }       // a change elsewhere kept it
        check("at the end")
        now += 31*day
        for _ in 0..<2 { for n in 0..<count { _ = try visit(n,true); files[n] = devices[n].file } }
        expect(devices.allSatisfy { Set($0.body.accounts) == list && $0.body.trash.values.allSatisfy { $0.account == nil } },say("a copy is left after 30 more days, or an account went with it"))
    }
    expect(seen.slow > 300 && seen.stood > 100 && seen.deleted > 3000 && seen.wrong > 20 && seen.back > 500 && seen.kept > 1000,"too little happened: \(seen)")
    if wanted != nil { print("       \(seen)") }
}

func runTests() throws {
    let s = "12345678901234567890"
    let key = Data(s.utf8)
    let example = Account(site:"GitHub",username:"wil+dev@example.com",url:"https://github.com/team",
        tags:"work, ops",notes:"café",token:Token(key:key))
    if CommandLine.arguments.contains("--tty") {
        let copied = try terminalPicker([example,example],lifetime:4) { _,_ in print("COPY_CALLED") }
        print(copied ? "confirmed" : "dismissed")
        return
    }
    let times: [TimeInterval] = [59,1111111109,1111111111,1234567890,2000000000,20000000000]
    let expected = [
        ["94287082","07081804","14050471","89005924","69279037","65353130"],
        ["46119246","68084774","67062674","91819424","90698825","77737706"],
        ["90693936","25091201","99943326","93441116","38618901","47863826"]]
    for (j,a) in Algorithm.allCases.enumerated() {
        let bytes = Data(String(repeating:s,count:4).utf8.prefix([20,32,64][j]))
        let t = Token(key:bytes,algorithm:a,digits:8)
        for (i,time) in times.enumerated() { expect(t.current(time).code == expected[j][i],"RFC 6238") }
    }
    let token = example.token
    expect(token.current(59.99).left == 1 && token.current(60).left == 30,"timer")
    expect(token.current(59.99).code != token.current(60).code,"rollover")
    expect(token.current(59).code == "287082","six digits")
    let base = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
    expect(QRCodec.base32(key) == base,"standard Base32 encoding")
    let output = try QRCodec.provisioningURI(example)
    expect(output == "otpauth://totp/GitHub:wil%2Bdev%40example.com?secret=\(base)&issuer=GitHub&algorithm=SHA1&digits=6&period=30","only setup fields")
    expect(try QRCodec.validatedLink([output]) == output,"valid scan")
    for bad in [[String?](),[nil],[output,nil],[output,output],["https://example.org"],["otpauth://hotp/test?secret=\(base)"],["otpauth://totp/test?secret=BAD"],["otpauth://totp/A%0AB?secret=\(base)"]] {
        rejects { _ = try QRCodec.validatedLink(bad) }
    }
    for (index,algorithm) in Algorithm.allCases.enumerated() {
        for count in [10,11,12,13,14,15,16,19,20,32,64,128,512] {
            var item = example
            item.site = "A & B/São + #1"
            item.username = "wil+test%?\(count)@example.org"
            item.token = Token(key:Data((0..<count).map{ UInt8(truncatingIfNeeded:$0*191+5) }),
                               algorithm:algorithm,digits:index+6,period:[30,20,60][index])
            let uri = try QRCodec.provisioningURI(item)
            let decoded = try Token.enroll(uri,algorithm:.SHA1,digits:6,period:30)
            expect(decoded.0 == item.token && decoded.1 == item.site && decoded.2 == item.username,"round trip")
            expect(decoded.0.current(123456).code == item.token.current(123456).code,"same code")
        }
    }
    var spare = example
    spare.username = ""
    spare.site = "Test: Team"
    let clean = try Token.enroll(QRCodec.provisioningURI(spare),algorithm:.SHA1,digits:6,period:30)
    expect(clean.1 == "Test- Team" && clean.2 == "Account","empty and colon handling")
    spare.site = String(repeating:"&",count:1000)
    rejects { _ = try QRCodec.provisioningURI(spare) }
    #if os(macOS)
    // Public RFC vector only. Never require or load a user's vault.
    let rendered = try QRCodec.render(example)
    let scanned = try QRCodec.detect(CIImage(cgImage:rendered))
    expect(scanned == output,"Core Image rendering and Vision decoding")
    #endif
    let link = "otpauth://totp/Example%3Awil%2Bwork?secret=\(base)&issuer=Example&algorithm=SHA256&digits=8&period=45"
    let (t,n,u) = try Token.enroll(link,algorithm:.SHA1,digits:6,period:30)
    expect(t.key == key && t.digits == 8 && t.period == 45 && t.algorithm == .SHA256,"link settings")
    expect(n == "Example" && u == "wil+work","label")
    expect(try Token.decodeKey(base.lowercased()) == key,"base32")
    // Real sites vary in how they write the issuer. The issuer setting wins.
    for (label,issuer,wanted) in [("Rapid%20Crush","Rapid+Crush","Rapid Crush"),("acme","Acme","Acme"),
                                  ("Acme%20Inc","Acme","Acme"),("Acme","","Acme"),("A+B","A+B","A+B"),("A%2BB","A%2BB","A+B")] {
        let r = try Token.enroll("otpauth://totp/\(label):me?secret=\(base)&issuer=\(issuer)",algorithm:.SHA1,digits:6,period:30)
        expect(r.1 == wanted && r.2 == "me" && r.0.key == key,"issuer variant \(label) / \(issuer)")
    }
    expect(try Token.decodeKey("GEZDGNBVGY3TQOJQGEZDGNBVGZ") == Token.decodeKey("GEZDGNBVGY3TQOJQGEZDGNBVGY"),"ignore leftover bits")
    for bad in ["ABC", "A==========", "xyz!", "123456", "AB","",link+"&secret="+base,link+"&counter=1",
                link.replacingOccurrences(of:"totp/",with:"hotp/"),link.replacingOccurrences(of:"SHA256",with:"MD5")] {
        rejects { _ = try Token.enroll(bad,algorithm:.SHA1,digits:6,period:30) }
    }
    for bad in ["github.com.example.org","notgithub.com","evilgithUb.com","github.com.evil"] {
        expect(matches([example],host:bad).isEmpty,"host suffix")
    }
    for good in ["github.com","login.github.com"] { expect(matches([example],host:good) == [example],"site") }
    expect(webHost("https://GITHUB.COM./x?test=1",requireScheme:true) == "github.com","normalize")
    for bad in ["data:text/plain,hello","https://github.com@evil.com","file:///tmp/a","about:blank","chrome://settings"] {
        expect(webHost(bad,requireScheme:true) == nil,"reject non-web or ambiguous")
    }
    // The captured browser context and any full URL entered as a correction
    // each pass through the same host-only policy before saving.
    let sso = "https://Login.EU.Example.co.uk:8443/oauth/private-account?state=PRIVATE&return=https://elsewhere.org#session"
    let captured = webHost(sso,requireScheme:true)
    expect(captured == "login.eu.example.co.uk","preserve all hostname labels")
    let firstSite = EnrollmentSite(host:captured,accounts:[])
    expect(firstSite.title == "Add code","first enrollment in an empty vault")
    let newSite = EnrollmentSite(host:captured,accounts:[example])
    expect(newSite.title == "Add code","unrelated site")
    expect(try newSite.savedHost(sso) == captured,"strip path, port, parameters and fragment on correction")
    expect(try newSite.savedHost("Accounts.Example.co.uk/login?redirect=https://example.net") == "accounts.example.co.uk","schemeless correction")
    expect(webHost("HTTPS://LOGIN.Example.COM?redirect=" + String(repeating:"a",count:8192),requireScheme:true) == "login.example.com","long login URL")
    expect(webHost("http://sub.example.org#fragment",requireScheme:true) == "sub.example.org","fragment without path")
    expect(webHost("https://app.example.org:443/a;b?x=1#y",requireScheme:true) == "app.example.org","path parameters")
    expect(webHost("https://localhost:3000/setup",requireScheme:true) == "localhost","local dev host")
    expect(webHost("https://192.0.2.3:8080/?x=y",requireScheme:true) == "192.0.2.3","IP host")
    let unknown = EnrollmentSite(host:nil,accounts:[example])
    expect(unknown.host == nil && unknown.title == "Add code","no fabricated site")
    expect(try unknown.savedHost("") == "","allow no host in fallback")
    rejects { _ = try newSite.savedHost("") }
    for unsafe in ["https://user:pw@example.org","https://good.example%2F@bad.example",
                   "https://good.example\\@evil.test/path","chrome://settings","about:blank","file:///Users/demo","https://a..b/path","https://:443/"] {
        expect(webHost(unsafe,requireScheme:true) == nil,"reject ambiguous browser address")
    }
    let github = EnrollmentSite(host:"github.com",accounts:[example])
    expect(github.title == "Add another code","already saved account with a legacy URL")
    expect(EnrollmentSite(host:"sso.github.com",accounts:[example]).hasAccounts,"parent domain match")
    expect(!EnrollmentSite(host:"github.com.other.net",accounts:[example]).hasAccounts,"lookalike hostname")
    var saved = example
    saved.url = try newSite.savedHost(sso)
    let dataString = String(decoding:try JSONEncoder().encode(saved),as:UTF8.self)
    expect(!["PRIVATE","private-account","elsewhere.org","#session",":8443"].contains(where:{ dataString.contains($0) }),"stored record omits URL details")
    var other = saved
    other.id = UUID()
    other.username = "second account"
    other.token.key[0] ^= 1
    let both = [saved,other]
    expect(matches(both,host:captured).count == 2,"multiple codes for a single hostname")
    expect(matches(both,query:"absent",host:captured).isEmpty && EnrollmentSite(host:captured,accounts:both).hasAccounts,"filter does not change add label")
    expect(example.url == "https://github.com/team","preserve legacy metadata")
    for term in ["gitHUB","wil+","team","WORK","cafe","ops wil team"] {
        expect(matches([example],query:term) == [example],"metadata search")
    }
    // Matching hints never alter the QR or browser enrollment host.
    var team = example
    team.customLoginURL = try LoginMatch.fromField("https://SSO.Example.NET:8443/Org/Blue/?ticket=sensitive#debug")
    expect(team.customLoginURL == "sso.example.net/Org/Blue","sanitize custom login URL")
    expect(try LoginMatch.fromField("  ") == nil,"optional match")
    try team.validate()
    expect(try QRCodec.provisioningURI(team) == output,"no login hint in setup QR")
    expect(try JSONDecoder().decode(Account.self,from:JSONEncoder().encode(example)).customLoginURL == nil,"legacy account")
    expect(!String(decoding:try JSONEncoder().encode(team),as:UTF8.self).contains("sensitive"),"no query in record")
    let alias = "sso.example.net"
    expect(matches([team],host:alias,path:"/Org/Blue") == [team],"alternate sign-in domain")
    expect(matches([team],host:alias,path:"/Org/Blue/mfa") == [team],"descendant path")
    expect(matches([team],host:alias,path:"/Org/Blueberry").isEmpty,"path segment boundary")
    expect(matches([team],host:alias,path:"/org/blue").isEmpty,"case-sensitive path")
    expect(matches([team],host:"evil.sso.example.net",path:"/Org/Blue").isEmpty,"no custom subdomain expansion")
    expect(matches([team],host:"sso.example.net.evil.example",path:"/Org/Blue").isEmpty,"no lookalike domain")
    expect(matches([team],host:"github.com") == [team],"primary hostname preserved")
    expect(matches([team],query:"sso.example blue") == [team],"text search includes hint")
    expect(EnrollmentSite(host:alias,accounts:[team],path:"/Org/Blue").hasAccounts,"add-another label includes custom match")
    expect(!EnrollmentSite(host:alias,accounts:[team],path:"/Org/Red").hasAccounts,"different alias path")
    var rootMatch = example
    rootMatch.id = UUID()
    rootMatch.customLoginURL = try LoginMatch.fromField("sso.example.net/")
    var parentMatch = example
    parentMatch.id = UUID()
    parentMatch.customLoginURL = "sso.example.net/Org"
    var normal = example
    normal.id = UUID()
    normal.url = alias
    let choices = [normal,rootMatch,parentMatch,team]
    let preferred = [team,parentMatch,rootMatch,normal]
    expect(matches(choices,host:alias,path:"/Org/Blue") == preferred,"exact path ranks highest")
    expect(matches(choices,host:alias,path:"/Org/Blue/mfa") == preferred,"longest matching path wins")
    expect(matches(choices,host:alias,path:"/unrelated") == [rootMatch,normal],"host-only fallback")
    for invalid in ["file:///tmp/x","javascript:alert(1)","https://user:pass@host.example/log","https://host.example/../admin","example.org/%2e%2e/admin","host.example/one%2ftwo","example.org/path%0a","https://a..b/login"] {
        rejects { _ = try LoginMatch.fromField(invalid) }
    }
    var second = example
    second.username = "other"
    second.url = "login.github.com"
    // T-613: an account whose setup key is here is not imported a second time, whatever was edited.
    expect(try merge([example,second],into:[example]) == [example],"the same setup key is the same account")
    var renewed = second
    renewed.token = Token(key:Data(repeating:8,count:20))
    let apart = try merge([renewed],into:[example])
    expect(apart.count == 2 && apart[1].token == renewed.token && apart[1].id != example.id,"another key under the same ID is another account")
    second.id = UUID()
    let merged = [example,second]
    expect(try merge([example,second],into:[]).count == 2 && merge([second],into:merged) == merged,"two versions of a file both come, once")
    expect(matches(merged,host:"login.github.com").first?.username == "other","rank exact")
    expect(matches(merged,host:"example.org").isEmpty,"no fallback leak")
    var invalid = example
    invalid.site = "evil\u{001b}[3J"
    rejects { try invalid.validate() }
    let p = "sample-Pass-92840.++-NeverUseMe!"
    rejects { try Backup.checkRecoveryKey("123") }      // the Recovery Key keeps its rule
    rejects { try Backup.checkRecoveryKey(String(repeating:"a",count:54)) }
    // A File Password is the person's own choice: TouchOTP recommends 12 characters or more and enforces nothing but
    // that there is one and that it fits (1,024 bytes).
    let short = try Backup.seal(merged,password:"abc")
    expect(try Backup.open(short,password:"abc") == merged,"a short File Password opens its file")
    rejects { _ = try Backup.open(short,password:"abd") }
    rejects { _ = try Backup.seal(merged,password:"") }
    rejects { _ = try Backup.seal(merged,password:"   ") }
    rejects { _ = try Backup.seal(merged,password:String(repeating:"a",count:1025)) }
    let data = try Backup.seal(merged,password:p)
    expect(try Backup.open(data,password:p) == merged,"backup")
    expect(data.range(of:key) == nil && data.range(of:Data(example.username.utf8)) == nil,"no cleartext")
    rejects { _ = try Backup.open(data,password:p+"!") }
    var tampered = data
    tampered[tampered.count-1] ^= 1
    rejects { _ = try Backup.open(tampered,password:p) }
    rejects { _ = try Backup.open(Data(data.prefix(50)),password:p) }
    let result = try Backup.derive(p,salt:Data(repeating:0,count:32)).withUnsafeBytes { $0.map { String(format:"%02x",$0) }.joined() }
    expect(result == "752105ae64c0712f91b945ca871ad7eaf2fcc0b826f4ceb763e364b8ae352c46","PBKDF2 interoperability")
    let x = P256.KeyAgreement.PrivateKey(), y = P256.KeyAgreement.PrivateKey()
    let shared = try x.sharedSecretFromKeyAgreement(with:y.publicKey)
    let k = vaultKey(shared,peer:y.publicKey.x963Representation)
    let header = Data("test context".utf8)
    let sealed = try encodeVault(merged,key:k,aad:header)
    expect(try decodeVault(sealed,key:k,aad:header) == merged,"local encryption")
    rejects { _ = try decodeVault(sealed,key:k,aad:Data()) }
    // One odd record must never lock out the others, locally or in a backup.
    var odd = example
    odd.id = UUID()
    odd.url = "not a host"
    odd.customLoginURL = "../bad"
    rejects { try odd.validate() }
    let mixed = [example,odd]
    expect(try decodeVault(encodeVault(mixed,key:k,aad:header),key:k,aad:header) == mixed,"odd URL keeps vault open")
    expect(try Backup.open(Backup.seal(mixed,password:p),password:p) == mixed,"odd URL keeps backup open")
    expect(odd.host == nil && matches([odd],host:"github.com").isEmpty,"odd URL never matches a site")
    var hostile = odd
    hostile.site = "evil\u{001b}[3J"
    hostile.username = "\u{0007}"
    hostile.notes = String(repeating:"é",count:2000)
    func rawBox(_ list: [Account]) throws -> Data {
        try AES.GCM.seal(JSONEncoder().encode(list),using:k,authenticating:header).combined!
    }
    let opened = try decodeVault(rawBox([example,hostile]),key:k,aad:header)
    expect(opened.count == 2 && opened[0] == example && opened[1].site == "evil[3J" && opened[1].username.isEmpty
           && opened[1].notes.utf8.count == 1024 && opened[1].token == hostile.token,"repair unsafe text")
    expect(try decodeVault(encodeVault(opened,key:k,aad:header),key:k,aad:header) == opened,"repaired vault can be saved")
    hostile.token.period = 0
    rejects { _ = try decodeVault(rawBox([hostile]),key:k,aad:header) }
    // Icons travel with the account but never make it a different one.
    var pictured = example
    pictured.icon = Data(repeating:7,count:900)
    expect(try Backup.open(Backup.seal([pictured],password:p),password:p) == [pictured],"icon in backup")
    expect(try merge([pictured],into:[example]) == [example],"icon alone is not a new account")
    expect(try QRCodec.provisioningURI(pictured) == output,"no icon in setup QR")
    pictured.icon = Data(count:Account.iconLimit+1)
    expect(pictured.repaired().icon == nil && pictured.repaired().token == pictured.token,"drop an oversized icon only")
    try runSyncTests(merged,k,header)
    try runTrashTests()
    try runSiteTests()
    try runSettingsTests()
    try runSaveTests()
    try runPlacementTests()
    print("PASS \(checks) checks")
}

// The site that the shortcut and the screen scan find, and how a typed address matches it.
// Mac Settings: one Touch ID check per visit, and exactly ten steps that ask again (SettingsUnlock.swift).
func runSettingsTests() throws {
    // A pretend vault: its number tells which Touch ID check opened it. Reading it again keeps the number.
    struct Opened: Equatable { let check: Int; var reads = 0 }
    final class Mac { var checks: [String] = []; var replaced = false; var cancel = false }
    func step(_ s: SettingsStep,_ u: inout SettingsUnlock<Opened>,_ mac: Mac) throws -> Opened {
        try u.vault(for:s,reopen:{ v in
            if mac.replaced { throw NSError(domain:"replaced",code:1) }
            var again = v; again.reads += 1; return again
        },open:{
            mac.checks.append(s.reason)
            if mac.cancel { throw NSError(domain:"cancel",code:-2) }
            return Opened(check:mac.checks.count)
        })
    }
    let pages: [SettingsStep] = [.devices,.dailyBackups,.people,.addPerson,.openShare,.turnOnCloud,.newRecoveryKey,.importFile,.eraseCheck]
    // The ten actions. Change Access PIN covers a first PIN (setPin), Delete the iCloud Copy covers Delete the Rest.
    let ten: [SettingsStep] = [.showRecoveryKey,.copyRecoveryKey,.changeRecoveryKey,.setPin,.changePin,.turnOffPin,.export,.removeDevice,.startOver,.deleteCloud,.deleteRest,.turnOffCloud]
    try group("T-553 Settings asks for Touch ID once when it opens, never from an unlocked vault, and its pages never ask again") {
        // From the shield: one check, then every page on the same unlock, read again from its file each time.
        var u = SettingsUnlock<Opened>(), mac = Mac()
        let first = try step(.open,&u,mac)
        expect(mac.checks == ["open Settings"] && u.holds,"opening Settings asks once")
        for p in pages { let v = try step(p,&u,mac); expect(v.check == first.check && v.reads > 0,"\(p) uses the unlock of the visit") }
        expect(mac.checks.count == 1,"no page asks again (\(mac.checks))")
        // From the vault's gear: its unlock is handed over, so nothing asks at all.
        var g = SettingsUnlock<Opened>(), gm = Mac()
        g.handed(Opened(check:99))
        for p in pages { expect(try step(p,&g,gm).check == 99,"\(p) uses the vault's unlock") }
        expect(gm.checks.isEmpty,"Settings from an open vault asks nothing")
        // Closed (or the screen gone, or another app in front) and opened again: one check again.
        u.end()
        expect(!u.holds,"closing drops the unlock")
        _ = try step(.open,&u,mac); _ = try step(.devices,&u,mac)
        expect(mac.checks.count == 2,"reopened Settings asks once more, then not for a page")
        // A vault made again since: the page asks once and holds the new one.
        mac.replaced = true
        let after = try step(.people,&u,mac)
        mac.replaced = false
        expect(mac.checks.count == 3 && after.check == 3 && u.held?.check == 3,"a replaced vault is asked for once")
        _ = try step(.dailyBackups,&u,mac)
        expect(mac.checks.count == 3,"and then held again")
        // Touch ID canceled when Settings opens: Settings still opens, and the first page asks.
        var c = SettingsUnlock<Opened>(), cm = Mac()
        cm.cancel = true
        rejects { _ = try step(.open,&c,cm) }
        cm.cancel = false
        expect(!c.holds,"a canceled check holds nothing")
        _ = try step(.devices,&c,cm); _ = try step(.people,&c,cm)
        expect(cm.checks == ["open Settings","show your devices"],"the first page asks once, the next none")
        // The gear's hand-over is taken only at once.
        expect(SettingsUnlock<Opened>.handOverFresh(givenAt:500,now:500.2),"a hand-over taken at once")
        expect(!SettingsUnlock<Opened>.handOverFresh(givenAt:500,now:500+SettingsUnlock<Opened>.handOverLimit),"a stale hand-over is not taken")
        expect(!SettingsUnlock<Opened>.handOverFresh(givenAt:500,now:499),"a hand-over from the future is not taken")
    }
    try group("T-556 Mac Settings closes after 180 seconds without use, like the vault, never while a step is at work") {
        expect(SettingsIdle.limit == 180,"three minutes")
        expect(!SettingsIdle.closes(lastUse:100,now:279.9,working:false),"used less than three minutes ago")
        expect(SettingsIdle.closes(lastUse:100,now:280,working:false),"three minutes without use")
        expect(!SettingsIdle.closes(lastUse:100,now:900,working:true),"a Touch ID check or a file panel is never idle")
        expect(SettingsIdle.closes(lastUse:0,now:2,working:false,limit:2),"a shorter limit for the windows test")
    }
    try group("T-554 exactly the ten actions in Mac Settings ask for Touch ID again, once each time, naming the step") {
        expect(Set(SettingsStep.allCases.filter(\.asksAgain)) == Set(ten),"the ten: \(SettingsStep.allCases.filter(\.asksAgain))")
        var u = SettingsUnlock<Opened>(), mac = Mac()
        _ = try step(.open,&u,mac)
        for s in ten {
            let before = mac.checks.count
            _ = try step(s,&u,mac)
            expect(mac.checks.count == before+1 && mac.checks.last == s.reason,"\(s) asks once")
            _ = try step(s,&u,mac)
            expect(mac.checks.count == before+2,"\(s) asks again the next time")
            _ = try step(.devices,&u,mac)
            expect(mac.checks.count == before+2,"a page after \(s) asks nothing")
        }
        // A canceled check of one of the ten keeps the unlock of the visit.
        let held = u.held
        mac.cancel = true
        rejects { _ = try step(.export,&u,mac) }
        mac.cancel = false
        expect(u.held == held,"canceling Export keeps Settings open as it was")
        let reasons = SettingsStep.allCases.map(\.reason)
        expect(Set(reasons).count == reasons.count && !reasons.contains { $0.isEmpty },"every step has its own words")
        expect(ten.allSatisfy { !$0.reason.contains("\u{2014}") },"no em dash")
        expect(SettingsStep.allCases.filter(\.creates) == [.turnOnCloud,.startOver,.importFile],"only these may make a vault")
    }
}

// Save as File… in the Mac's share menu (SaveFile.swift), with a stand-in for the save panel: nothing opens.
func runSaveTests() throws {
    #if os(macOS)
    try MainActor.assumeIsolated {
        NSApplication.shared.setActivationPolicy(.prohibited)      // no Dock icon, never in front
        let real = FileSave.ask, files = FileManager.default
        let place = files.temporaryDirectory.appendingPathComponent("TouchOTP save test "+UUID().uuidString,isDirectory:true)
        try files.createDirectory(at:place,withIntermediateDirectories:true)
        // Never the outbox of a TouchOTP that runs on this Mac.
        let outboxFolder = Outbox.folder, kept = SafeCopy.store, suite = place.appendingPathComponent("copies").path
        Outbox.folder = place.appendingPathComponent("Sharing",isDirectory:true)
        SafeCopy.store = UserDefaults(suiteName:suite)!          // never the preferences of the app
        defer { FileSave.ask = real; Outbox.folder = outboxFolder; SafeCopy.store.removePersistentDomain(forName:suite); SafeCopy.store = kept; try? files.removeItem(at:place) }
        // The panel that is open: what it was asked, its answer, and how often it was told to close.
        final class Panel { var file: URL?; var note = ""; var answer: (@MainActor (URL?) -> Void)?; var closed = 0; var asked = 0 }
        let panel = Panel()
        FileSave.ask = { file,note,_,chosen in
            (panel.file,panel.note,panel.answer) = (file,note,chosen)
            panel.asked += 1
            return { panel.closed += 1; chosen(nil) }       // as the real one: closing it answers "nothing"
        }
        let sealed = Data((0..<4000).map { UInt8(truncatingIfNeeded:$0 &* 31) })
        func outbox(_ name: String = ShareRules.shareFileName) throws -> URL { try Outbox.keep(sealed,named:name) }
        func there(_ url: URL) -> Bool { files.fileExists(atPath:url.path) }
        @MainActor func save(_ file: URL) -> () -> [SendEnd] {
            var ends: [SendEnd] = []
            FileSave.start(file,note:"note",over:nil) { ends.append($0) }
            return { ends }
        }
        // The copy ends beside the main thread: waited for here, never longer than it takes.
        @MainActor func ended(_ ends: () -> [SendEnd]) -> [SendEnd] {
            let limit = Date()+20
            while ends().isEmpty && Date() < limit { RunLoop.main.run(until:Date()+0.02) }
            return ends()
        }
        try group("T-560 Save as File… writes the sealed file, byte for byte, where the person chose, and says what is true for a save") {
            for name in [ShareRules.shareFileName,"Alex Morgan."+ShareRules.cardExtension] {
                let file = try outbox(name), copy = place.appendingPathComponent(name), ends = save(file)
                expect(panel.file?.lastPathComponent == name && panel.note == "note" && FileSave.choosing,"the panel gets the plain name of \(name)")
                expect(ends().isEmpty,"nothing is reported while the panel is open")
                panel.answer?(copy)
                expect(ended(ends) == [.saved] && !FileSave.choosing,"saved, once: \(ends())")
                expect(try Data(contentsOf:copy) == sealed,"the same bytes")
                Outbox.erase(file)
                expect(!there(file) && there(copy),"the outbox copy goes, the saved one stays")
                // Saved again over it: the panel asked first, so it is replaced.
                try Data("older".utf8).write(to:copy)
                let next = try outbox(name), again = save(next)
                panel.answer?(copy)
                expect(try ended(again) == [.saved] && Data(contentsOf:copy) == sealed,"an existing file is replaced")
                Outbox.erase(next)
            }
            let canceled = try outbox(), ends = save(canceled)
            panel.answer?(nil)
            expect(ends() == [.closed] && !FileSave.choosing,"Cancel is as closing the share menu without a choice")
            // A save that fails says so, and leaves a file already there as it was.
            let nowhere = save(canceled)
            panel.answer?(place.appendingPathComponent("no such folder/"+ShareRules.shareFileName))
            guard case .failed(let why)? = ended(nowhere).first else { fatalError("FAILED a save into a missing folder: \(nowhere())") }
            expect(why.hasPrefix("The file was not saved.") && nowhere().count == 1,"a plain message: \(why)")
            let other = place.appendingPathComponent("Notes.txt"), wrong = save(canceled)
            try Data("mine".utf8).write(to:other)
            panel.answer?(other)
            expect(try wrong() == [.failed("The file was not saved. Its name must end in .touchotp-share.")] && Data(contentsOf:other) == Data("mine".utf8),"never without the ending that opens it")
            Outbox.erase(canceled)
            // The words.
            let share = MacPeopleWords.saveShareNote("Dana")
            expect(ShareRules.life == 24*3600 && share.contains("Only Dana can open it, and only for 24 hours"),"a share says how long it opens: \(share)")
            for words in [MacPeopleWords.saveCardNote,MacPeopleWords.cardSaved,MacPeopleWords.savedBackNote] { expect(!words.contains("hour") && !words.contains("minute"),"a card has no limit: \(words)") }
            for words in [share,MacPeopleWords.saveAsFile,MacPeopleWords.saveCardNote,MacPeopleWords.cardSaved,MacPeopleWords.savedBackNote] { expect(!words.contains("\u{2014}"),"no em dash") }
        }
        try group("T-561 a save panel closes and writes nothing once the outbox file is erased or the screen goes away") {
            // `ending`: one way the sending ends while the panel is open.
            @MainActor func ends(_ what: String,_ ending: @MainActor (URL) -> Void) throws {
                let file = try outbox(), copy = place.appendingPathComponent(UUID().uuidString+".touchotp-share"), said = save(file)
                let (answer,closed) = (panel.answer,panel.closed)
                ending(file)
                expect(panel.closed == closed+1 && !FileSave.choosing,"\(what): the panel closes")
                expect(said() == [.closed],"\(what): reported once, as closed: \(said())")
                answer?(copy)
                expect(!there(copy) && said() == [.closed],"\(what): a late answer writes nothing")
                Outbox.erase(file)
            }
            try ends("the outbox file is erased") { Outbox.erase($0) }
            try ends("Settings closes after another app came to the front") { Outbox.keepUntilSent($0); Outbox.dropKeptUntilSent() }
            for moment in ScreenLock.workspace { try ends(moment.rawValue) { _ in NSWorkspace.shared.notificationCenter.post(name:moment,object:nil) } }
            // Another app in front only: the file is kept for the panel, and the save still works.
            let kept = try outbox(), copy = place.appendingPathComponent("kept.touchotp-share"), said = save(kept), closed = panel.closed
            Outbox.keepUntilSent(kept)
            expect(FileSave.choosing && panel.closed == closed,"another app in front leaves the panel open")
            panel.answer?(copy)
            expect(try ended(said) == [.saved] && Data(contentsOf:copy) == sealed && Outbox.sendingOver(kept) && !there(kept),"saved, and then the outbox file goes")
            // The menu was still open when the sending ended: no panel at all. A second one for the same file neither.
            let asked = panel.asked, gone = save(kept)
            expect(gone() == [.closed] && panel.asked == asked,"no panel for an erased file")
            let file = try outbox(), first = save(file), second = save(file)
            expect(second() == [.closed] && first().isEmpty && panel.asked == asked+1,"one panel for each file")
            Outbox.erase(file)
            // The screen went away during a vault visit that has not unwound yet.
            let late = try outbox()
            VisitLock.enter()
            NSWorkspace.shared.notificationCenter.post(name:NSWorkspace.willSleepNotification,object:nil)
            let locked = save(late)
            VisitLock.leave()
            expect(locked() == [.closed] && panel.asked == asked+1,"no panel opens after the lock")
            Outbox.erase(late)
        }
        try group("T-566 a card file is erased 5 minutes after it was made at the latest, and an old timer never erases a newer one") {
            expect(ShareRules.copyKept == 300 && Outbox.cardLife == 300,"a card file is kept \(Outbox.cardLife) s")
            let life = Outbox.cardLife, me = ShareDevice(chip:.software(seed:Data("card".utf8)),store:.memory())
            Outbox.cardLife = 2
            defer { Outbox.cardLife = life }
            guard let keys = try me.handles(create:true).map({ DeviceKeys(agree:$0.agreeKey,sign:$0.signKey) }) else { fatalError("FAILED no keys") }
            let card = try Card.make(name:"Alex Morgan",devices:[keys],signer:keys,made:Int(Date().timeIntervalSince1970)) { try me.sign($0) }
            var over: [URL] = []
            let began = Date()
            func at(_ seconds: Double) { while Date() < began+seconds { RunLoop.main.run(until:min(began+seconds,Date()+0.05)) } }
            // Kept after its page went (another app in front), one with its save panel open, and one made later (Send Again).
            let kept = try Outbox.keepCard(card) { over.append($0) }
            Outbox.keepUntilSent(kept)
            let saving = try Outbox.keepCard(card) { over.append($0) }, said = save(saving), (answer,closed) = (panel.answer,panel.closed)
            expect(try saving.lastPathComponent == "Alex Morgan.touchotp-card" && Data(contentsOf:saving) == card.file,"the file holds the card")
            at(1)
            let next = try Outbox.keepCard(card) { over.append($0) }
            expect(there(kept) && there(saving) && there(next) && over.isEmpty,"none goes before its time")
            at(2.3)
            expect(!there(kept) && !Outbox.keptUntilSent.contains(kept),"also one that waits for its sending goes")
            expect(!there(saving) && said() == [.closed] && panel.closed == closed+1 && !FileSave.choosing,"its save panel closes: \(said())")
            let copy = place.appendingPathComponent("late.touchotp-card")
            answer?(copy)
            expect(!there(copy),"a late answer writes nothing")
            expect(there(next) && over == [kept,saving],"the newer file stays, and each is reported once: \(over.count)")
            at(3.3)
            expect(!there(next) && over == [kept,saving,next],"the newer one goes at its own time")
        }
        try group("T-567 the words about the 24 hours count from when the share was made, never from when they are read") {
            for words in [MacPeopleWords.saveShareNote("Dana"),MacPeopleWords.shareNote("Dana")] {
                expect(words.contains("Only Dana can open it, and only for 24 hours after it was made."),"the words are: \(words)")
                expect(!words.contains("from now") && !words.contains("next 24"),"counted from now: \(words)")
            }
        }
        try group("T-568 only the words for a card that was sent say it is on its way") {
            expect(MacPeopleWords.sentBackNote.contains("on its way"),"the words after sending")
            for words in [MacPeopleWords.savedBackNote,MacPeopleWords.cardSaved,MacPeopleWords.saveCardNote,MacPeopleWords.sendNote,MacPeopleWords.answersNote] { expect(!words.contains("on its way"),"said too early: \(words)") }
        }
    }
    #endif
}

// Where windows open (Placement.swift), on made-up displays. No window is made.
func runPlacementTests() throws {
    #if os(macOS)
    let settings = CGSize(width:560,height:720), vault = CGSize(width:640,height:500)
    // A display, and what a menu bar on top and a Dock on one side leave of it.
    func display(_ x: CGFloat,_ y: CGFloat,_ w: CGFloat,_ h: CGFloat,bar: CGFloat = 25,left: CGFloat = 0,right: CGFloat = 0,dock: CGFloat = 0) -> ScreenArea {
        ScreenArea(frame:CGRect(x:x,y:y,width:w,height:h),visible:CGRect(x:x+left,y:y+dock,width:w-left-right,height:h-dock-bar))
    }
    let main = display(0,0,1512,982,bar:33,dock:53), left = display(-2560,100,2560,1440), above = display(-538,982,2560,1440)
    let all: [(String,ScreenArea)] = [
        ("the main display, Dock at the bottom",main),("left of the main display",left),("above it",above),("below it",display(200,-1080,1920,1080,dock:80)),
        ("Dock on the left",display(0,0,1512,982,left:70)),("Dock on the right",display(0,0,1512,982,right:70)),
        ("menu bar and Dock hidden",display(0,0,1512,982,bar:0)),("turned on its side",display(1512,-300,1080,1920)),
        ("an odd width",display(3,7,1367,769,left:61)),("a short screen",display(0,0,1024,640,bar:30,dock:130))]
    try group("T-564 a window opens in the middle, right under the menu bar, on every shape of display") {
        for (name,area) in all { for size in [settings,vault,CGSize(width:420,height:130)] {
            let f = Placement.frame(size,in:area.visible)
            expect(abs(f.midX-area.visible.midX) <= 0.5 && f.maxY == area.visible.maxY,"middle and top, (name): (f)")
            expect(f.width == size.width && f.height == min(size.height,area.visible.height),"its own size, or as tall as fits, (name): (f)")
        } }
        expect(Placement.frame(settings,in:main.visible) == CGRect(x:476,y:229,width:560,height:720),"Settings on a 14-inch MacBook Pro")
        // The next window of a visit: the same middle and top edge as the one before it, whatever the two sizes.
        let before = CGRect(x:200,y:300,width:640,height:500)
        expect(Placement.frame(CGSize(width:440,height:400),in:main.visible,top:CGPoint(x:before.midX,y:before.maxY)) == CGRect(x:300,y:400,width:440,height:400),"in the place of the last one")
        // Which display: the one under the point. The very top row of a screen is still that screen, not the one above it.
        let areas = [main,left,above]
        expect(Placement.area(at:CGPoint(x:700,y:500),of:areas) == main && Placement.area(at:CGPoint(x:-1000,y:500),of:areas) == left,"main and left")
        expect(Placement.area(at:CGPoint(x:700,y:1500),of:areas) == above && Placement.area(at:CGPoint(x:700,y:982),of:areas) == main,"above, and the top row of the main one")
        expect(Placement.area(at:CGPoint(x:700,y:1500),of:[main,left]) == main && Placement.area(at:CGPoint(x:-4000,y:0),of:areas) == left,"unplugged: the nearest")
        expect(Placement.area(at:.zero,of:[]) == nil,"no display at all")
    }
    try group("T-565 a window is never off the screen, and one that is open does not jump") {
        for (name,area) in all { for size in [settings,vault] {
            expect(area.visible.contains(Placement.frame(size,in:area.visible)),"clear of the menu bar and the Dock, (name)")
            // From every place that the person can have moved a window to, also past an edge.
            for x in stride(from:area.frame.minX-900,through:area.frame.maxX+900,by:150) { for y in stride(from:area.frame.minY-900,through:area.frame.maxY+900,by:150) {
                let f = Placement.frame(size,in:area.visible,top:CGPoint(x:x,y:y))
                expect(area.visible.contains(f) && f.width == size.width,"next window from (x) (y), (name): (f)")
                let kept = Placement.kept(CGRect(origin:CGPoint(x:x,y:y),size:size),full:size,in:[main,area])
                expect(Placement.covers([main,area],kept) || main.visible.contains(kept) || area.visible.contains(kept),"displays changed, from \(x) \(y), \(name): \(kept)")
            } }
        } }
        let mine = CGRect(x:40,y:90,width:560,height:720), big = CGRect(x:100,y:80,width:1000,height:800)
        expect(Placement.kept(mine,full:settings,in:[main]) == mine && Placement.kept(big,full:vault,in:[main]) == big,"on the screen: it stays, at the size the person gave it")
        let short = display(0,0,1024,640,bar:30,dock:130), less = Placement.kept(mine,full:settings,in:[short])
        expect(less == CGRect(x:40,y:130,width:560,height:480) && Placement.kept(less,full:settings,in:[short]) == less,"a short screen: as tall as fits, once")
        expect(Placement.kept(less,full:settings,in:[main]).size == settings,"and its own size again when there is room")
        expect(Placement.kept(mine,full:settings,in:[]) == mine,"no display at all")
    }
    try group("T-612 a window has its size and place again when there is room, and stays across two displays") {
        let across = CGRect(x:-400,y:200,width:900,height:600), size = across.size
        expect(Placement.covers([main,left],across) && !Placement.covers([main],across) && !Placement.covers([],across),"whole on the two together")
        expect(Placement.kept(across,full:size,in:[main,left]) == across,"it stays")
        let home = CGRect(x:-2300,y:200,width:2000,height:1200), small = CGRect(x:0,y:53,width:1512,height:896)
        expect(Placement.kept(small,full:home.size,home:home,in:[main,left]) == home,"back where it was")
        expect(Placement.kept(small,full:home.size,home:home,in:[main]) == small,"not while that display is away")
        expect(Placement.kept(home,full:home.size,home:small,in:[main,left]) == home,"one that was not made smaller stays")
    }
    try group("T-569 the size the person gives the vault is remembered, and nothing else") {
        // Preferences of their own, in a file of a scratch folder: never those of the app.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TouchOTP size test "+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let suite = folder.appendingPathComponent("sizes").path, real = WindowSize.store
        WindowSize.store = UserDefaults(suiteName:suite)!
        defer { WindowSize.store.removePersistentDomain(forName:suite); WindowSize.store = real; try? FileManager.default.removeItem(at:folder) }
        let mine = CGSize(width:900,height:640)
        expect(WindowSize.vault.kept(least:vault) == nil,"nothing yet: the built-in size")
        WindowSize.vault.keep(mine)
        WindowSize.store = UserDefaults(suiteName:suite)!
        expect(WindowSize.vault.kept(least:vault) == mine && WindowSize.picker.kept(least:vault) == nil,"kept for the vault, not for the picker")
        expect((WindowSize.store.persistentDomain(forName:suite) ?? [:]).mapValues { $0 as? [Double] } == ["windowSize.vault":[900,640]],"two numbers, and nothing else")
        let wrong: [Any] = [[Double.nan,640],[900,Double.infinity],[-900.0,640],[0.0,640],[639.0,640],[900.0,499],[900.0],[900.0,640,1],"900 640",[String]()]
        for value in wrong {
            WindowSize.store.set(value,forKey:"windowSize.vault")
            expect(WindowSize.vault.kept(least:vault) == nil,"not a size: \(value)")
        }
        // Dragged: an edge, a corner, both sides at once with Option.
        let at = CGRect(x:400,y:300,width:640,height:500)
        func drag(_ from: CGRect,_ to: CGRect,_ full: CGSize) -> CGSize? { Placement.chosen(from:from,to:to,full:full,least:vault) }
        expect(drag(at,CGRect(x:400,y:200,width:800,height:600),vault) == CGSize(width:800,height:600),"the lower right corner")
        expect(drag(at,CGRect(x:300,y:300,width:740,height:500),vault) == CGSize(width:740,height:500),"the left edge")
        expect(drag(at,at.insetBy(dx:-50,dy:0),vault) == CGSize(width:740,height:500),"both sides")
        expect(drag(at,at,vault) == nil && drag(at,at.offsetBy(dx:90,dy:-40),vault) == nil,"clicked or moved: nothing to remember")
        expect(drag(at,CGRect(x:900,y:20,width:800,height:600),vault) == nil,"moved and resized at once: not by hand")
        // On a short screen: the height it forced is not the person's, the width they dragged is.
        let forced = Placement.frame(mine,in:display(0,0,1024,640,bar:30,dock:130).visible)
        expect(forced.size == CGSize(width:900,height:480),"smaller there")
        expect(drag(forced,CGRect(x:forced.minX,y:forced.minY,width:950,height:480),mine) == CGSize(width:950,height:640),"only the width changes")
        expect(Placement.kept(forced,full:mine,in:[main]).size == mine && Placement.frame(mine,in:main.visible).size == mine,"and its size comes back on a larger screen")
        expect(Placement.frame(mine,in:main.visible).maxY == main.visible.maxY && Placement.frame(mine,in:main.visible).midX == main.visible.midX,"still in the middle, under the menu bar")
    }
    #endif
}

func runSiteTests() throws {
    func typed(_ url: String,login: String? = nil) throws -> Account {
        var a = Account(site:"Example",username:"dan",url:url,tags:"",notes:"",token:Token(key:Data(repeating:9,count:20)))
        a.customLoginURL = try LoginMatch.fromField(login ?? "")
        try a.validate()
        return a
    }
    let names = ["example.com","www.example.com","login.example.com","accounts.example.com"]
    let lookalikes = ["example.com.evil.net","notexample.com","wwwexample.com","evil-example.com","example.org","www.example.net"]
    try group("T-300 an address typed with www matches the site's other names") {
        for url in ["www.example.com","https://www.example.com","https://WWW.Example.com/login","www.example.com/"] {
            let a = try typed(url)
            for host in names { expect(!matches([a],host:host).isEmpty,"\(url) on \(host)") }
            for host in lookalikes { expect(matches([a],host:host).isEmpty,"\(url) not on \(host)") }
        }
        expect(siteRoot("www.com") == "www.com" && siteRoot("www.example.com") == "example.com" && siteRoot("wwwx.com") == "wwwx.com","only a whole www label")
        expect(matches([try typed("www.com")],host:"other.com").isEmpty,"www.com stays a name of its own")
        let team = try typed("",login:"www.example.com/team")
        expect(matches([team],host:"example.com",path:"/team") == [team],"login path typed with www")
        expect(matches([team],host:"evil.example.com",path:"/team").isEmpty,"login path keeps its exact host")
        expect(EnrollmentSite(host:"login.example.com",accounts:[try typed("www.example.com")]).hasAccounts,"add another code")
    }
    try group("T-301 an address typed in any common form matches the site") {
        for url in ["example.com","Example.com","EXAMPLE.COM/path"," example.com ","https://example.com/","http://example.com",
                    "https://example.com/login?next=/home","example.com:443"] {
            let a = try typed(url)
            for host in names { expect(!matches([a],host:host).isEmpty,"\(url) on \(host)") }
            for host in lookalikes { expect(matches([a],host:host).isEmpty,"\(url) not on \(host)") }
        }
        let exact = try typed("login.example.com")
        expect(matches([exact],host:"login.example.com") == [exact] && matches([exact],host:"example.com") == [exact],"a sign-in name matches the site's other names")
        let both = [try typed("www.example.com"),try typed("login.example.com")]
        expect(matches(both,host:"login.example.com").first == both[1],"the closer address comes first")
    }
    // Names sort the other way round from the expected order, and the accounts go in
    // shuffled, so neither the name order nor the input order can pass for the rank.
    func walk(_ hosts: [String],on site: String,path: String = "",login: [String: String] = [:]) throws -> [String] {
        var accounts: [Account] = []
        for (i,host) in hosts.enumerated() {
            var a = Account(site:"Site \(String(format:"%02d",hosts.count - i))",username:"",url:host,tags:"",notes:"",
                            token:Token(key:Data(repeating:UInt8(i + 1),count:20)))
            a.customLoginURL = try LoginMatch.fromField(login[host] ?? "")
            try a.validate()
            accounts.append(a)
        }
        var rng = SystemRandomNumberGenerator()
        return matches(accounts.shuffled(using:&rng),host:site,path:path).map(\.url)
    }
    try group("T-343 on a website the exact address comes first, then the domain above it, then other names of the domain") {
        let google = ["mail.google.com","google.com","myaccount.google.com"]
        for _ in 0..<20 { expect(try walk(google,on:"mail.google.com") == google,"mail.google.com, google.com, myaccount.google.com") }
        expect(try walk(["myaccount.google.com"],on:"mail.google.com") == ["myaccount.google.com"],"a sibling is listed")
        let sibling = Account(site:"Google",username:"",url:"myaccount.google.com",tags:"",notes:"",token:Token(key:Data(repeating:7,count:20)))
        expect(EnrollmentSite(host:"mail.google.com",accounts:[sibling]).hasAccounts,"a sibling counts as a saved code for the add label")
        expect(try walk(["myaccount.google.com"],on:"google.com") == ["myaccount.google.com"],"a name under the website is listed")
    }
    try group("T-344 deeper names walk up one domain at a time, nearest first") {
        // The other names of the domain share one rank, so their names decide: Site 01 first.
        let deep = ["a.b.google.com","b.google.com","google.com","c.a.b.google.com","x.b.google.com","y.google.com"]
        let wanted = ["a.b.google.com","b.google.com","google.com","y.google.com","x.b.google.com","c.a.b.google.com"]
        for _ in 0..<20 { expect(try walk(deep,on:"a.b.google.com") == wanted,"\(wanted)") }
        let console = "760912193236-vbncloci.us-east-1.console.aws.amazon.com"
        expect(PublicSuffix.site(console) == "amazon.com","no part of console.aws.amazon.com is a public suffix")
        let aws = ["aws.amazon.com","amazon.com","signin.aws.amazon.com"]
        for _ in 0..<20 { expect(try walk(aws,on:console) == aws,"aws.amazon.com, amazon.com, signin.aws.amazon.com") }
        expect(try walk(["amazonaws.com","aws.amazon.com.evil.net"],on:console).isEmpty,"amazonaws.com is another site")
    }
    try group("T-345 a custom login URL still ranks above every plain address and matches only its own host") {
        let login = ["mail.google.com": "mail.google.com/u/1","google.com": "mail.google.com"]
        let ranked = try walk(["mail.google.com","google.com","mail.google.com/x","myaccount.google.com"],on:"mail.google.com",path:"/u/1/inbox",login:login)
        expect(ranked == ["mail.google.com","google.com","mail.google.com/x","myaccount.google.com"],"path, login host, address, sibling: \(ranked)")
        var only = Account(site:"Login",username:"",url:"",tags:"",notes:"",token:Token(key:Data(repeating:3,count:20)))
        only.customLoginURL = try LoginMatch.fromField("accounts.google.com")
        for host in ["mail.google.com","google.com","x.accounts.google.com"] { expect(matches([only],host:host).isEmpty,"a login URL never walks up or across: \(host)") }
        expect(matches([only],host:"accounts.google.com") == [only],"its own host")
    }
    try group("T-346 sites under a public suffix of several parts never meet across it") {
        expect(try walk(["other.co.uk","co.uk","www.co.uk","shop.other.co.uk"],on:"example.co.uk").isEmpty,"nothing else under co.uk on example.co.uk")
        expect(try walk(["mail.google.co.uk","google.co.uk","accounts.google.co.uk"],on:"google.com").isEmpty,"google.co.uk names never on google.com")
        expect(try walk(["mail.google.co.uk","google.co.uk"],on:"mail.google.com").isEmpty,"nor under it")
        expect(try walk(["google.com","mail.google.com"],on:"mail.google.co.uk").isEmpty,"google.com names never on google.co.uk")
        expect(try walk(["google.com"],on:"google.co.uk").isEmpty,"nor on google.co.uk itself")
        let uk = ["mail.google.co.uk","google.co.uk","accounts.google.co.uk"]
        for _ in 0..<20 { expect(try walk(uk,on:"mail.google.co.uk") == uk,"the walk inside google.co.uk") }
        expect(try walk(["example.com.au","login.example.com.au","other.com.au","com.au"],on:"shop.example.com.au") == ["example.com.au","login.example.com.au"],"com.au")
        expect(try walk(["city.example.ak.us","example.ak.us","other.k12.ak.us"],on:"test.k12.ak.us").isEmpty,"k12.ak.us")
    }
    try group("T-347 pages of different people on one hosting domain never match each other") {
        for suffix in ["github.io","herokuapp.com","blogspot.com","pages.dev","netlify.app"] {
            expect(try walk(["bob.\(suffix)",suffix,"www.\(suffix)","x.bob.\(suffix)"],on:"alice.\(suffix)").isEmpty,"nothing across \(suffix)")
            let own = ["alice.\(suffix)","docs.alice.\(suffix)"]
            expect(try walk(own,on:"alice.\(suffix)") == own,"one person's names still walk on \(suffix)")
        }
        expect(try walk(["d.c.mm","c.mm"],on:"b.c.mm").isEmpty,"a wildcard rule")
        expect(try walk(["www.ck","x.www.ck"],on:"a.www.ck") == ["www.ck","x.www.ck"],"an exception rule")
        expect(try walk(["test.ck","b.test.ck"],on:"a.test.ck").isEmpty,"the wildcard beside the exception")
    }
    try group("T-348 an IP address or a single name matches only itself") {
        expect(try walk(["10.9.2.3","2.3","0.2.3","192.0.2.3"],on:"192.0.2.3") == ["192.0.2.3"],"IPv4")
        expect(try walk(["127.0.0.1","0x7f.1","1"],on:"127.1").isEmpty,"short IPv4 forms")
        expect(try walk(["https://[::1]:8080","https://[::2]"],on:"::1") == ["https://[::1]:8080"],"IPv6")
        expect(try walk(["localhost","app.localhost","b.localhost"],on:"localhost") == ["localhost"],"localhost")
        expect(try walk(["b.localhost","localhost"],on:"a.localhost").isEmpty,"a single name is an ending of its own, like com")
        expect(try walk(["intranet","wiki.intranet"],on:"intranet") == ["intranet"],"a single name")
        for host in ["192.0.2.3","127.1","::1","localhost","intranet","com","co.uk","github.io"] { expect(PublicSuffix.site(host) == nil,"no site around \(host)") }
    }
    try group("T-349 www still names the same site at every step of the walk") {
        for _ in 0..<20 { expect(try walk(["www.google.com","google.com","accounts.google.com"],on:"www.google.com") == ["www.google.com","google.com","accounts.google.com"],"on www") }
        expect(try walk(["https://www.google.com","myaccount.google.com"],on:"mail.google.com") == ["https://www.google.com","myaccount.google.com"],"www.google.com acts as google.com")
        expect(try walk(["www.co.uk","www.github.io"],on:"www.example.co.uk").isEmpty,"www on a public suffix")
        expect(try walk(["www.github.io"],on:"alice.github.io").isEmpty,"www on a hosting domain")
    }
    try group("T-350 a lookalike address never matches, at any step of the walk") {
        let saved = ["google.com","mail.google.com","myaccount.google.com","www.google.com"]
        for host in ["google.com.evil.com","mail.google.com.evil.com","notgoogle.com","evilgoogle.com","google.co","google.comm",
                     "google.com-evil.net","goog1e.com","google.evil.com","xn--ggle-0nda.com"] {
            expect(try walk(saved,on:host).isEmpty,"nothing on \(host)")
        }
        expect(try walk(["google.com.evil.com","notgoogle.com","evil.com"],on:"mail.google.com").isEmpty,"no lookalike on the real site")
    }
    try group("T-351 where a site ends follows the bundled Public Suffix List") {
        // From the list's own tests (tests/test_psl.txt, public domain), in the A-label form a browser reports.
        let vectors: [(String,String?)] = [
            ("com",nil),("example.com","example.com"),("b.example.com","example.com"),("a.b.example.com","example.com"),
            ("uk.com",nil),("example.uk.com","example.uk.com"),("b.example.uk.com","example.uk.com"),("a.b.example.uk.com","example.uk.com"),
            ("test.ac","test.ac"),("mm",nil),("c.mm",nil),("b.c.mm","b.c.mm"),("a.b.c.mm","b.c.mm"),
            ("jp",nil),("test.jp","test.jp"),("www.test.jp","test.jp"),("ac.jp",nil),("test.ac.jp","test.ac.jp"),("www.test.ac.jp","test.ac.jp"),
            ("kyoto.jp",nil),("test.kyoto.jp","test.kyoto.jp"),("ide.kyoto.jp",nil),("b.ide.kyoto.jp","b.ide.kyoto.jp"),("a.b.ide.kyoto.jp","b.ide.kyoto.jp"),
            ("c.kobe.jp",nil),("b.c.kobe.jp","b.c.kobe.jp"),("a.b.c.kobe.jp","b.c.kobe.jp"),("city.kobe.jp","city.kobe.jp"),("www.city.kobe.jp","city.kobe.jp"),
            ("ck",nil),("test.ck",nil),("b.test.ck","b.test.ck"),("a.b.test.ck","b.test.ck"),("www.ck","www.ck"),("www.www.ck","www.ck"),
            ("us",nil),("test.us","test.us"),("www.test.us","test.us"),("ak.us",nil),("test.ak.us","test.ak.us"),("www.test.ak.us","test.ak.us"),
            ("k12.ak.us",nil),("test.k12.ak.us","test.k12.ak.us"),("www.test.k12.ak.us","test.k12.ak.us"),
            ("xn--85x722f.com.cn","xn--85x722f.com.cn"),("xn--85x722f.xn--55qx5d.cn","xn--85x722f.xn--55qx5d.cn"),
            ("www.xn--85x722f.xn--55qx5d.cn","xn--85x722f.xn--55qx5d.cn"),("shishi.xn--55qx5d.cn","shishi.xn--55qx5d.cn"),("xn--55qx5d.cn",nil),
            ("xn--85x722f.xn--fiqs8s","xn--85x722f.xn--fiqs8s"),("www.xn--85x722f.xn--fiqs8s","xn--85x722f.xn--fiqs8s"),
            ("shishi.xn--fiqs8s","shishi.xn--fiqs8s"),("xn--fiqs8s",nil),
            ("example",nil),("example.example","example.example"),("b.example.example","example.example"),("a.b.example.example","example.example"),
            ("biz",nil),("domain.biz","domain.biz"),("b.domain.biz","domain.biz"),("a.b.domain.biz","domain.biz"),
            ("WwW.example.COM","example.com"),(".com",nil),(".example.com",nil),
        ]
        for (host,site) in vectors { expect(PublicSuffix.site(host) == site,"\(host) → \(site ?? "none"), not \(PublicSuffix.site(host) ?? "none")") }
        expect(try walk(["splitter.lan","nova.lan","b.splitter.lan"],on:"a.splitter.lan") == ["splitter.lan","b.splitter.lan"],"a name outside the list ends at its last label")
        // Browsers report A-labels. A name typed in Unicode is either refused by this
        // Foundation or turned into A-labels, never compared in its Unicode form.
        let typedIDN = webHost("https://食狮.公司.cn/x")
        expect(typedIDN == nil || PublicSuffix.site(typedIDN!) == "xn--85x722f.xn--55qx5d.cn","a typed IDN name meets the list in A-label form: \(typedIDN ?? "refused")")
        expect(PublicSuffix.hash("") == 0xcbf29ce484222325 && PublicSuffix.hash("a") == 0xaf63dc4c8601ec8c && PublicSuffix.hash("foobar") == 0x85944171f73967e8,"FNV-1a")
        let hashed = suffixRuleHashes.split(separator:"\n")
        expect(hashed.allSatisfy { $0.count == 16 && UInt64($0,radix:16) != nil },"every kept hash reads back")
        let rules = suffixRules.split(separator:"\n")
        expect(rules.count > 9000 && rules.allSatisfy { $0.allSatisfy(\.isASCII) && $0 == $0.lowercased() && !$0.contains(" ") },"rules are plain lower-case ASCII")
    }
    #if os(macOS)
    try group("T-302 a tab that cannot be read says why in plain words") {
        expect(SiteProblem(status:-1743) == .accessOff && SiteProblem(status:-1743).line.contains("Privacy & Security → Automation"),"Automation off")
        expect(SiteProblem(status:-1744) == .askingAccess && SiteProblem(status:-1744).line.contains("Choose Allow, then try again"),"first request")
        expect(SiteProblem(status:-1712) == .noAnswer && SiteProblem(status:-1712).line.contains("Try again"),"no answer in time")
        for status in [-1728,-1719] { expect(SiteProblem(status:status) == .noWindow,"no window \(status)") }
        for status in [-600,-609] { expect(SiteProblem(status:status) == .browserQuit,"browser quit \(status)") }
        expect(SiteProblem(status:-10004).line.contains("error -10004"),"other errors carry their number")
        expect(SiteProblem.noBrowser.line == "No supported browser in front · All accounts","not a browser")
        expect(SiteProblem.notWebsite.line == "This tab is not a website · Search all accounts","not a website")
        expect(SiteProblem.accessOff.sentence == "The site was not filled in. Browser access is off. Allow TouchOTP in System Settings → Privacy & Security → Automation.","scan form sentence")
        let all: [SiteProblem] = [.noBrowser,.accessOff,.askingAccess,.noAnswer,.noWindow,.notWebsite,.browserQuit,.unknownWindow,.other(-1)]
        for p in all { expect(!(p.line + p.sentence).contains("\u{2014}") && !p.reason.isEmpty,"plain words: \(p)") }
    }
    try group("T-303 every Chromium browser and Safari can be asked for its tab") {
        for id in ["com.google.Chrome","com.google.Chrome.beta","com.google.Chrome.dev","com.google.Chrome.canary","com.brave.Browser",
                   "com.microsoft.edgemac","com.microsoft.edgemac.Beta","org.chromium.Chromium","com.vivaldi.Vivaldi","company.thebrowser.Browser"] {
            expect(BrowserScript.codes(id).map { $0.tab == "acTa" && $0.url == "URL " } == true,"chromium \(id)")
        }
        expect(BrowserScript.codes("com.apple.Safari").map { $0.tab == "cTab" && $0.url == "pURL" } == true,"safari")
        for id in ["org.mozilla.firefox","com.apple.finder",""] { expect(BrowserScript.codes(id) == nil,"not asked: \(id)") }
    }
    try group("T-304 the window meant is found by its frame among several profiles") {
        let front = CGRect(x:0,y:25,width:1200,height:800), back = CGRect(x:300,y:100,width:1000,height:700)
        expect(WindowChoice.index(frames:[front,back],target:back,point:nil) == 2,"by frame")
        expect(WindowChoice.index(frames:[front,back],target:back.offsetBy(dx:2,dy:-3),point:nil) == 2,"a few points off")
        expect(WindowChoice.index(frames:[nil,back],target:nil,point:CGPoint(x:1200,y:750)) == 2,"by point, front to back")
        expect(WindowChoice.index(frames:[front,back],target:nil,point:CGPoint(x:600,y:400)) == 1,"overlap picks the front one")
        expect(WindowChoice.index(frames:[front,back],target:CGRect(x:5000,y:0,width:100,height:100),point:CGPoint(x:-9,y:-9)) == nil,"nothing found")
        expect(WindowChoice.index(frames:[],target:front,point:nil) == nil,"no windows")
        expect(WindowChoice.frame([300,100,1300,800]) == back,"bounds are left, top, right, bottom")
        expect(WindowChoice.frame([10,10,5,20]) == nil && WindowChoice.frame([1,2,3]) == nil,"odd bounds")
    }
    try group("T-305 the browser window under the QR code is the one asked") {
        let own: Int32 = 10
        let list = [ScreenWindow(pid:own,layer:0,bounds:CGRect(x:0,y:0,width:3000,height:2000)),
                    ScreenWindow(pid:20,layer:25,bounds:CGRect(x:0,y:0,width:3000,height:30)),
                    ScreenWindow(pid:30,layer:0,bounds:CGRect(x:100,y:100,width:30,height:30)),
                    ScreenWindow(pid:30,layer:0,bounds:CGRect(x:0,y:0,width:800,height:600)),
                    ScreenWindow(pid:40,layer:0,bounds:CGRect(x:500,y:0,width:900,height:900))]
        expect(ScreenWindow.topmost(list,at:CGPoint(x:110,y:110),excluding:own)?.bounds.width == 800,"skips TouchOTP, menus and helper windows")
        expect(ScreenWindow.topmost(list,at:CGPoint(x:1000,y:500),excluding:own)?.pid == 40,"a window further back")
        expect(ScreenWindow.topmost(list,at:CGPoint(x:2000,y:1500),excluding:own) == nil,"desktop")
        expect(ScreenWindow.front(list,of:30)?.bounds.width == 800,"front window of one app")
        let info: [String:Any] = ["kCGWindowOwnerPID":Int32(7),"kCGWindowLayer":0,
                                  "kCGWindowBounds":CGRect(x:2022,y:-1410,width:1679,height:1226).dictionaryRepresentation]
        expect(ScreenWindow(info).map { $0.pid == 7 && $0.bounds.minY == -1410 && $0.isDocument } == true,"window list entry")
        expect(ScreenWindow(["kCGWindowLayer":0]) == nil,"incomplete entry")
        let main = CGRect(x:0,y:0,width:1512,height:982), above = CGRect(x:2022,y:982,width:2560,height:1440)
        expect(ScreenPoint.inList(CGPoint(x:10,y:20),screen:main,main:main) == CGPoint(x:10,y:20),"main display")
        expect(ScreenPoint.inList(CGPoint(x:10,y:20),screen:above,main:main) == CGPoint(x:2032,y:-1420),"display above the main one")
    }
    #endif
}

if let wanted = wanted {
    try runTrashTests()
    try runSiteTests()
    try runSettingsTests()
    try runSaveTests()
    try runPlacementTests()
    if checks == 0 { print("FAILED no check is called \(wanted)"); exit(1) }
} else { try runTests() }
