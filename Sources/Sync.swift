import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

// Keeping several Macs in step through a shared folder. Design notes: Design/SYNC.md
//
// Every Mac writes one file of its own and reads the others, so two Macs never
// write the same file. Files use the ordinary password backup format, which
// also makes each one a complete backup that Import can read.

// Which change to an account is newer. A counter rather than a clock, because
// clocks on two Macs can disagree. The device ID settles a draw the same way everywhere.
struct Mark: Codable, Equatable, Comparable {
    var count: Int
    var device: UUID
    static func < (a: Mark,b: Mark) -> Bool {
        a.count != b.count ? a.count < b.count : a.device.uuidString < b.device.uuidString
    }
}

// Lives inside the encrypted vault. The password is here so saving can update
// the shared copy without asking, and so it can be shown again after Touch ID.
struct SyncState: Codable, Equatable {
    var device = UUID()
    var password: String
    var salt: Data
    var key: Data? = nil   // derived from the password once, to keep saving quick
    var marks: [UUID:Mark] = [:]
    var gone: [UUID:Mark] = [:]
    var since: Int? = nil  // when iCloud was turned on here. 0: no believed clock has said so yet. Earlier versions drop it
    var earlier: [EarlierKey]? = nil    // Recovery Keys this one replaced, while a file in iCloud may still be locked with one. In their order
    var over: [EarlierKey]? = nil       // and those before them, for good: they only read, see Sync.adding. Earlier versions drop them
    var name: String? = nil             // what the person called this device, see DeviceName. nil: DeviceName.standard
    var highest: Int { max(marks.values.map(\.count).max() ?? 0,gone.values.map(\.count).max() ?? 0) }
}

// A Recovery Key that this device used before the one it has now. In `earlier` it counts in full: every file it locks says as
// much as any other, so a change of the key can stop at any moment. Once the change is settled, or a Start Over set the key
// aside, it is in `over`: a file that comes late can still be read with it, and only adds what is missing here. It never
// leaves the device. See "Changing the Recovery Key" in Design/SYNC.md.
struct EarlierKey: Codable, Equatable {
    var password: String
    var salt: Data
    var key: Data
    var changedHere: Bool? = nil        // the person changed it on this device: a note in iCloud tells the others
}
extension SyncState {
    // Whether a file with this salt says as much as any other: locked with the Recovery Key of this vault or one it replaced.
    func counts(_ salt: Data) -> Bool { salt == self.salt || earlier?.contains { $0.salt == salt } == true }
    // Whether this vault can open it at all, also with a key that is over.
    func knows(_ salt: Data) -> Bool { counts(salt) || over?.contains { $0.salt == salt } == true }
    var earlierSalts: Set<Data> { Set((earlier ?? []).map(\.salt)) }
    var before: [EarlierKey] { (over ?? [])+(earlier ?? []) }
    // The unbroken row of changes that a person made on this device, up to the key it has now, the first one first. Only these
    // can have lost to a change on another device, see Cloud.lost. A vault of an earlier version can still have marks from
    // before a key that came from elsewhere, so it is counted from the end.
    var run: [EarlierKey] { (earlier ?? []).reversed().prefix { $0.changedHere == true }.reversed() }
    // Another Recovery Key takes the place of this one, which is kept as an earlier one. Nothing else changes: the device, its
    // marks and its removals stay. One without a derived key cannot be kept. A key that was not made here ends the run: what was
    // changed here before never speaks again, so no change that a person makes later is undone for it.
    func taking(password: String,salt: Data,key: Data,changedHere: Bool) -> SyncState {
        var next = self
        var kept = (earlier ?? []).filter { $0.salt != salt && $0.salt != self.salt }
        if salt != self.salt, let old = self.key { kept.append(EarlierKey(password:self.password,salt:self.salt,key:old,changedHere:changedHere ? true : nil)) }
        if salt != self.salt, !changedHere { for i in kept.indices { kept[i].changedHere = nil } }
        let over = (self.over ?? []).filter { $0.salt != salt && $0.salt != self.salt }
        (next.password,next.salt,next.key,next.earlier,next.over) = (password,salt,key,kept.isEmpty ? nil : kept,over.isEmpty ? nil : over)
        return next
    }
    // These of the earlier keys are over.
    func retiring(_ salts: Set<Data>) -> SyncState {
        var next = self
        let gone = (earlier ?? []).filter { salts.contains($0.salt) }, kept = (earlier ?? []).filter { !salts.contains($0.salt) }
        guard !gone.isEmpty else { return self }
        next.earlier = kept.isEmpty ? nil : kept
        next.over = (over ?? [])+gone.map { var old = $0; old.changedHere = nil; return old }
        return next
    }
    // Once no file in iCloud needs any of them in full, see Cloud.settled.
    var settled: SyncState { retiring(earlierSalts) }
    // The keys of `other`, which began as this vault's own state. What was saved here meanwhile stays.
    func with(keysOf other: SyncState) -> SyncState {
        var next = self
        (next.password,next.salt,next.key,next.earlier,next.over) = (other.password,other.salt,other.key,other.earlier,other.over)
        return next
    }
}

// The note that a Recovery Key was changed, in iCloud as Keys/<salt of the old key>. It is sealed with the
// old key, so only who has that key learns the salt of the new one, never its password: that comes only
// through iCloud Keychain or typed. Its own header, so that Import never takes it for a backup.
enum KeyNote {
    static let magic = Data("TouchOTP/key-note/1\n".utf8)
    static func seal(next: Data,key: SymmetricKey,salt: Data) throws -> Data {
        let header = magic+salt
        guard let box = try AES.GCM.seal(next,using:key,authenticating:header).combined else { throw Problem("The note for iCloud could not be sealed.") }
        return header+box
    }
    // The salt of the key that came after, or nil when this key does not open it.
    static func open(_ file: Data,key: SymmetricKey) -> Data? {
        let cut = magic.count+32
        guard file.count > cut+28, file.starts(with:magic), let box = try? AES.GCM.SealedBox(combined:Data(file.dropFirst(cut))),
              let next = try? AES.GCM.open(box,using:key,authenticating:Data(file.prefix(cut))), next.count == 32 else { return nil }
        return next
    }
}

// How long a deleted account can be put back. Only `now` reads the clock. The
// rules get the time passed in, so a test can be any day it likes.
enum Trash {
    static let days = 30, day = 86_400
    static let began = 1_797_465_600                // 2026-12-17 UTC. No deletion can be older
    static let pictures = 4 << 20                   // bytes of icons kept for deleted accounts
    static var now: Int { Int(Date().timeIntervalSince1970) }
    // A clock from before this feature existed is wrong. It decides nothing.
    static func sensible(_ now: Int) -> Bool { now >= began }
    // Two days of room for clocks that differ. Any other date counts as unknown.
    static func known(_ at: Int,_ now: Int) -> Bool { at >= began && at <= now+2*day }
    static func over(_ at: Int,_ now: Int) -> Bool { sensible(now) && known(at,now) && now >= at+days*day }
}

// What a device remembers about its own clock, in a small file beside the vault. A clock that is
// behind a time it has shown before is slow now, or was ahead then. Nobody can say which, so it
// decides nothing until it has passed that time again or has run on for 30 days.
struct ClockNote: Codable, Equatable {
    var newest: Int                 // a time this clock has shown. It moves on every two days
    var earlier = 0                 // the one before that, so at least two days older
    var behind: Int? = nil          // the first time it showed while it was behind `newest`
}
// What the rules get in place of the clock: the time, or 0 when it is not to be believed, and
// a time at least two days ago when this device was open. 0 when there is none.
struct TrashTime: Equatable {
    var now: Int, opened: Int
    static func judge(_ clock: Int,_ note: ClockNote?) -> (time: TrashTime,note: ClockNote?) {
        guard Trash.sensible(clock) else { return (TrashTime(now:0,opened:note?.earlier ?? 0),note) }
        // A note that makes no sense is no note. The upper end is in the year 36812.
        guard let old = note, (Trash.began..<1 << 40).contains(old.newest) else { return (TrashTime(now:clock,opened:0),ClockNote(newest:clock)) }
        if clock >= old.newest {
            if clock < old.newest+2*Trash.day { return (TrashTime(now:clock,opened:old.earlier),ClockNote(newest:old.newest,earlier:old.earlier)) }
            return (TrashTime(now:clock,opened:old.newest),ClockNote(newest:clock,earlier:old.newest))
        }
        let first = min(old.behind ?? clock,clock)
        if clock >= first+Trash.days*Trash.day { return (TrashTime(now:clock,opened:0),ClockNote(newest:clock)) }
        return (TrashTime(now:0,opened:old.earlier),ClockNote(newest:old.newest,earlier:old.earlier,behind:first))
    }
}

// A deleted account. The copy stays for 30 days. The rest stays as long as the
// removal mark does: it keeps a device that was off for weeks from starting over.
struct Trashed: Codable, Equatable {
    var id: UUID
    var mark: Mark          // the removal it belongs to: always equal to gone[id]
    var was: Mark           // the last change of the copy. Equal to mark when there is no copy
    var at: Int             // when it was deleted, in seconds since 1970. 0: no sensible clock has said so yet
    var erased = false      // deleted for good by a person. No copy may come back for this mark
    var account: Account?   // nil: erased, or the 30 days are over
    // With iCloud off: the removal mark it had in iCloud. It stays behind without a copy when the
    // account is put back, so that iCloud does not delete it once more when it is turned on.
    var undone: Mark? = nil
}

// What a screen may know. The key is taken out here, so no screen can make a code.
struct TrashItem: Identifiable, Equatable, Sendable {
    let account: Account, daysLeft: Int             // 1...30, rounded up. 30 while the date is unknown
    var id: UUID { account.id }
    init(_ account: Account,daysLeft: Int) {
        var plain = account
        plain.token = Token(key:Data())
        self.account = plain
        self.daysLeft = daysLeft
    }
}

// The trash as it is written: a list, read record by record. A strange record
// never hides the others, and a copy that cannot be used is no copy.
struct TrashList: Codable {
    var trash: [UUID:Trashed]
    init(_ trash: [UUID:Trashed]) { self.trash = trash }
    private struct Record: Decodable {
        private enum Key: String, CodingKey { case id, mark, was, at, erased }
        var value: Trashed?
        init(from d: Decoder) {
            if var whole = try? Trashed(from:d) {
                let copy = whole.account?.repaired()
                whole.account = copy?.id == whole.id && (try? copy?.validateStored()) != nil ? copy : nil
                value = whole
            } else if let c = try? d.container(keyedBy:Key.self), let id = try? c.decode(UUID.self,forKey:.id), let mark = try? c.decode(Mark.self,forKey:.mark),
                      let was = try? c.decode(Mark.self,forKey:.was), let at = try? c.decode(Int.self,forKey:.at), let erased = try? c.decode(Bool.self,forKey:.erased) {
                value = Trashed(id:id,mark:mark,was:was,at:at,erased:erased,account:nil)
            }
        }
    }
    // Throws only when nothing can be read.
    init(from d: Decoder) throws {
        let found = try d.singleValueContainer().decode([Record].self), records = found.compactMap(\.value)
        guard !records.isEmpty || found.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath:d.codingPath,debugDescription:"No readable record"))
        }
        trash = Dictionary(records.map { ($0.id,$0) },uniquingKeysWith:{ Sync.together($0,$1,now:0) })
    }
    func encode(to e: Encoder) throws {
        var c = e.singleValueContainer()
        try c.encode(trash.values.sorted { $0.id.uuidString < $1.id.uuidString })
    }
}

// What a device keeps. Without sync the vault is written as the plain account
// list that earlier versions read. The trash has a file of its own there, see
// DeviceVault. Deleted accounts are never in `accounts`, in any file: earlier
// versions show a code for everything they find in it.
struct VaultBody: Equatable {
    var accounts: [Account]
    var sync: SyncState?
    var trash: [UUID:Trashed] = [:]
    var sharing = SharingBook()         // People and this device's sharing keys, see Sharing.swift. In people.v1 beside the vault
    // What the other devices get to read. Nothing without sync. The name always goes along, so the others can list this device.
    var shared: SharedBody? { sync.map { SharedBody(accounts:accounts,marks:$0.marks,gone:$0.gone,trash:trash,name:$0.name ?? DeviceName.standard,
                                                   sharing:sharing.sent) } }
}

struct SharedBody: Equatable {
    var accounts: [Account]
    var marks: [UUID:Mark]
    var gone: [UUID:Mark]
    var trash: [UUID:Trashed] = [:]
    var off = false         // the last word of a device that turned iCloud off. Only for Delete the iCloud Copy
    var name: String? = nil // what the device that wrote it is called, for the Devices page. Nothing secret, see DeviceName
    var sharing: SharingBook? = nil     // this device's public sharing keys, the owner's name on cards, People and the shares taken
    var late = false        // never written: it was locked with a key that is over, so it only adds, see Sync.adding
}
// Earlier versions skip the trash, `off`, the name and sharing. Without them the file looks as they write it.
extension SharedBody: Codable {
    private enum Key: String, CodingKey { case accounts, marks, gone, trash, off, name, sharing }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy:Key.self)
        accounts = try c.decode([Account].self,forKey:.accounts)
        marks = try c.decode([UUID:Mark].self,forKey:.marks)
        gone = try c.decode([UUID:Mark].self,forKey:.gone)
        trash = (try? c.decode(TrashList.self,forKey:.trash))?.trash ?? [:]     // a strange one never costs the accounts
        off = (try? c.decode(Bool.self,forKey:.off)) ?? false
        name = (try? c.decode(String.self,forKey:.name)).flatMap(DeviceName.tidy)    // nor does a strange name
        sharing = try? c.decode(SharingBook.self,forKey:.sharing)                   // nor anything about sharing
    }
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy:Key.self)
        try c.encode(accounts,forKey:.accounts)
        try c.encode(marks,forKey:.marks)
        try c.encode(gone,forKey:.gone)
        if !trash.isEmpty { try c.encode(TrashList(trash),forKey:.trash) }
        if off { try c.encode(true,forKey:.off) }
        if let name = name { try c.encode(name,forKey:.name) }
        if let sharing = sharing { try c.encode(sharing,forKey:.sharing) }
    }
}

// What a device is called on the Devices page of the others. It travels inside the device's own iCloud file, which is
// encrypted like everything there. The person chooses it; it is never made from an account, a key or a password.
enum DeviceName {
    static let longest = 40
    static let problem = "Give it a name of 1 to \(longest) characters."
    // Without a name of its own: the Mac's own computer name, read without any permission, or what the device is.
    // The iPhone app sets "iPhone" or "iPad" once, before its first screen (Device.isPad).
    #if os(macOS) && !TESTING
    nonisolated(unsafe) static var standard: String = Host.current().localizedName.flatMap(tidy) ?? "Mac"
    #else
    nonisolated(unsafe) static var standard = "iPhone"         // also in the tests of the iPhone's logic, which run on a Mac
    #endif
    // One line of 1 to 40 characters, without control or layout characters. nil when nothing is left, or it is too long.
    static func tidy(_ typed: String) -> String? {
        let one = typed.split(whereSeparator:\.isNewline).joined(separator:" ").displaySafe.trimmingCharacters(in:.whitespaces)
        return one.isEmpty || one.count > longest ? nil : one
    }
}

enum Sync {
    private static let letters = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
    // 30 characters from 31, about 148 bits. No look-alikes such as 0 and O.
    static func newPassword() -> String {
        (0..<6).map { _ in String((0..<5).map { _ in letters.randomElement()! }) }.joined(separator:"-")
    }
    static func newSalt() -> Data { SymmetricKey(size:.bits256).withUnsafeBytes { Data($0) } }

    // Record a local change: mark what is new or different, and remember removals.
    // The marks start at `first`. Only the phone asks for more than 1.
    static func record(_ entries: [Account],over old: [Account],in state: SyncState,from first: Int = 1) -> SyncState {
        var next = state
        let mark = Mark(count:max(state.highest+1,first),device:state.device)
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

    // The same inputs lead to the same result on every device, in any order.
    //
    // A file that was locked with a key that is over has no say here. What it still has to add comes last, see adding.
    //
    // `joining`: iCloud is being turned on here. What is live on this device must not vanish
    // because it was deleted elsewhere in the meantime, however long ago or for good. It goes
    // to the trash with 30 days of its own.
    // `opened`: this device was open then, at least two days ago. See TrashTime.
    static func merge(_ body: VaultBody,with files: [SharedBody],now time: Int,opened: Int = 0,joining first: Bool = false) throws -> VaultBody {
        guard let state = body.sync else { return tidied(body,now:time) }
        let others = files.filter { !$0.late }
        // People merge on their own, by stamp. Accounts never depend on them.
        let sharing = body.sharing.merged(with:others.compactMap(\.sharing),now:time)
        // Turned on with a clock that is not believed. Nobody can say what is older than that, so it
        // is still being turned on until a clock is believed.
        let joining = first || state.since == 0
        let accounts = body.accounts, mine = Set(accounts.map(\.id))
        var live: [UUID:(Account,Mark)] = [:], gone = state.gone
        func offer(_ a: Account,_ m: Mark) {
            if let now = live[a.id], now.1 >= m { return }
            live[a.id] = (a,m)
        }
        let zero = Mark(count:0,device:state.device)
        for a in accounts {
            let own = state.marks[a.id] ?? zero
            // Put back here while iCloud was off. That is newer than the deletion it took back.
            offer(a,body.trash[a.id]?.undone.map { max(own,Mark(count:$0.count+1,device:state.device)) } ?? own)
        }
        for body in others {
            for a in body.accounts { if let m = body.marks[a.id] { offer(a,m) } }
            for (id,m) in body.gone where gone[id].map({ $0 < m }) ?? true { gone[id] = m }
        }
        // The newest record of each deletion. The vault is right about what is live here.
        let held = body.trash.filter { !mine.contains($0.key) }
        var records = held
        for body in others { for (id,t) in body.trash { records[id] = records[id].map { together($0,t,now:time) } ?? t } }
        for (id,t) in records where gone[id].map({ $0 < t.mark }) ?? true { gone[id] = t.mark }
        // An account is removed only by a removal newer than its last change.
        var dropped: [UUID:(Account,Mark)] = [:]
        for (id,m) in gone { if let now = live[id] { if now.1 < m { live[id] = nil; dropped[id] = now } else { gone[id] = nil } } }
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
        // When iCloud was turned on here. A date from a wrong clock means nothing. If it is this clock
        // that is wrong, the date still counts.
        let since = state.since.flatMap { !Trash.sensible(time) || Trash.known($0,time) ? $0 : nil } ?? 0
        // Every deletion that counts has its record. A twin that went just now has none.
        var trash: [UUID:Trashed] = [:]
        for (id,m) in gone {
            if var t = records[id], t.mark == m {
                // Edited on one device and deleted on another: keep the edited version.
                if let last = dropped[id], t.account == nil || t.was < last.1 { (t.account,t.was) = last }
                // News of a deletion that is dated before this device was open, two days ago or more, although
                // it shared accounts even then. So the clock over there was slow, or its file took that
                // long. Then it counts from now. What is older than the connection comes further down.
                if !joining, opened >= since, state.gone[id] != m, !t.erased, t.at < opened, t.at >= (mine.contains(id) ? max(Trash.began,since) : Trash.began) {
                    if t.account == nil, let old = held[id], old.account != nil { (t.account,t.was) = (old.account,old.was) }
                    if t.account != nil { t.at = max(time,opened) }
                }
                trash[id] = t
            } else if let last = mine.contains(id) ? dropped[id] : held[id].flatMap({ t in t.account.map { ($0,t.was) } }) {
                // No record: an earlier version deleted it. Keep what this device had, and only
                // that. Files of others may still hold accounts that were deleted long ago.
                var plain = last.0
                plain.id = zeroID
                plain.icon = nil
                if seen[plain] == nil { trash[id] = Trashed(id:id,mark:m,was:last.1,at:Trash.sensible(time) ? time : 0,account:last.0) }
            }
        }
        // Deleted once more, as a change of this device. The new removal outranks only the one it
        // replaces. Without real marks it stays below every real one: see unshared().
        func renew(_ id: UUID,_ copy: Account,_ was: Mark,_ at: Int) {
            let m = gone[id]!, mark = m.count < 0 ? Mark(count:-1,device:lastID) : Mark(count:m.count+1,device:state.device)
            gone[id] = mark
            trash[id] = Trashed(id:id,mark:mark,was:was,at:at,account:copy)
        }
        // A file that arrives only after connecting counts as well, if the deletion in it is older.
        for id in mine {
            guard let last = dropped[id], joining || trash[id].map({ $0.at < since }) ?? false else { continue }
            var plain = last.0
            plain.id = zeroID
            plain.icon = nil
            if seen[plain] == nil { renew(id,last.0,last.1,Trash.sensible(time) ? time : 0) }
        }
        // Deleted here while iCloud was off, and elsewhere before that: the later one counts.
        for (id,t) in held where t.mark.count < 0 && !Trash.over(t.at,time) {
            guard let copy = t.account, let now = trash[id], now.mark != t.mark, t.at > now.at || (now.account == nil && !now.erased) else { continue }
            renew(id,copy,t.was,t.at)
        }
        // Keep this Mac's order, then add what is new.
        let order = accounts.map(\.id).filter { live[$0] != nil } + live.keys.filter { !mine.contains($0) }.sorted { $0.uuidString < $1.uuidString }
        var next = state
        next.marks = live.mapValues { $0.1 }
        next.gone = gone
        if joining { next.since = Trash.sensible(time) ? time : 0 }
        let all = VaultBody(accounts:try checked(order.map { live[$0]!.0 }),sync:next,trash:trash,sharing:sharing)
        return tidied(try adding(files.filter(\.late),to:all),now:time)
    }
    // What a file has that is missing here, by its ID and by its setup key: not in the list, not in the Trash, and not deleted
    // here, however long ago. One of each setup key.
    static func missing(in body: VaultBody,from file: SharedBody) -> [Account] {
        let ids = Set(body.accounts.map(\.id)).union(body.trash.keys).union(body.sync.map { Set($0.gone.keys) } ?? [])
        var keys = Set(body.accounts.map(\.token.key)).union(body.trash.values.compactMap { $0.account?.token.key })
        return file.accounts.filter { !ids.contains($0.id) && keys.insert($0.token.key).inserted }
    }
    // Files that were locked with a key that is over. Somebody may have seen such a key, and nobody writes with it anymore, so
    // they delete, change and remove nothing: they only add the accounts that are missing here. Each keeps the mark it has in
    // its file, so what a device has done to it since still counts when that device's file arrives.
    static func adding(_ files: [SharedBody],to body: VaultBody) throws -> VaultBody {
        guard let state = body.sync else { return body }
        var next = body
        for file in files {
            let new = missing(in:next,from:file)
            next.accounts += new
            for a in new { next.sync!.marks[a.id] = file.marks[a.id] ?? Mark(count:0,device:state.device) }
        }
        next.accounts = try checked(next.accounts)
        return next
    }
    // Whether `body` knows everything that `file` does, so that it may take its place. A device whose vault
    // was restored, or whose trash cannot be read, knows less than its own file in iCloud. No clock is asked.
    static func covers(_ body: SharedBody,_ file: SharedBody) -> Bool {
        func last(_ b: SharedBody,_ id: UUID) -> Mark? { [b.marks[id],b.gone[id]].compactMap { $0 }.max() }
        for id in Set(file.marks.keys).union(file.gone.keys) {
            guard let here = last(body,id), here >= last(file,id)! else { return false }
        }
        return file.trash.values.allSatisfy { t in
            // Put back, or deleted once more. With equal marks live wins, as in merge.
            if let here = last(body,t.id), here > t.mark || body.marks[t.id] == here { return true }
            guard let own = body.trash[t.id], own.erased || !t.erased else { return false }
            return own.account == nil || t.account == nil || own.was >= t.was
        }
    }
    // What was live here before a merge and is in the trash now, although nobody deleted it here:
    // another device did, before iCloud was turned on. Nobody would look for it there, so the app
    // has to say so. Only such a removal has the mark that `renew` makes.
    static func moved(_ before: VaultBody,_ after: VaultBody,now: Int) -> [TrashItem] {
        let had = Set(before.accounts.map(\.id))
        return items(after,now:now).filter { item in
            guard had.contains(item.id), let mark = after.trash[item.id]?.mark else { return false }
            return mark.count < 0 || mark.device == after.sync?.device
        }
    }
    // Two records of one account, in any order. Each device judges the dates by its own clock.
    static func together(_ a: Trashed,_ b: Trashed,now: Int) -> Trashed {
        if a.mark != b.mark { return a.mark < b.mark ? b : a }
        var t = a
        if b.account != nil, a.account == nil || a.was < b.was { (t.account,t.was) = (b.account,b.was) }
        t.erased = a.erased || b.erased
        if t.erased { t.account = nil }
        // A date that this clock does not believe is still a date. It may be this clock that is wrong.
        let dates = [a.at,b.at], known = Trash.sensible(now) ? dates.filter { Trash.known($0,now) } : []
        t.at = (known.isEmpty ? dates : known).max()!
        return t
    }

    // A change somebody made here. Deleting is leaving an account out, so every
    // way of saving ends in the trash. An account that is live has no record.
    static func change(_ body: VaultBody,to accounts: [Account],now: Int,from first: Int = 1) -> VaultBody {
        var next = VaultBody(accounts:accounts,sync:body.sync.map { record(accounts,over:body.accounts,in:$0,from:first) },trash:body.trash,sharing:body.sharing)
        let kept = Set(accounts.map(\.id))
        for a in body.accounts where !kept.contains(a.id) {
            let none = unshared()
            next.trash[a.id] = Trashed(id:a.id,mark:next.sync?.gone[a.id] ?? none,was:body.sync.map { $0.marks[a.id] ?? Mark(count:0,device:$0.device) } ?? none,
                                       at:Trash.sensible(now) ? now : 0,account:a,undone:body.sync == nil ? body.trash[a.id]?.undone : nil)
        }
        return tidied(next,now:now)
    }
    // An ordinary add of the copy with its old ID. The new mark beats the removal on
    // every device, also one that knows no trash, and a deletion for good.
    static func putBack(_ id: UUID,in body: VaultBody,now: Int,from first: Int = 1) throws -> VaultBody {
        guard let t = body.trash[id], let copy = t.account, !Trash.over(t.at,now), !body.accounts.contains(where:{ $0.id == id }) else {
            throw Problem("This account is no longer in the Trash.")
        }
        return change(body,to:try checked(body.accounts+[copy]),now:now,from:first)
    }
    // The mark stays as it is. So an account that was put back somewhere stays, whichever came first.
    static func erase(_ ids: Set<UUID>,in body: VaultBody) -> VaultBody {
        var next = body
        for id in ids {
            guard var t = body.trash[id] else { continue }
            (t.erased,t.account,t.was) = (true,nil,t.mark)
            next.trash[id] = body.sync == nil ? nil : t     // nobody else has to hear of it
        }
        return next
    }
    // iCloud is off: there are no marks to compare with. This one loses to every
    // real one, so connecting never deletes an account on another device.
    private static func unshared() -> Mark { Mark(count:-1,device:UUID()) }
    static func alone(_ body: VaultBody) -> VaultBody {
        let live = Set(body.accounts.map(\.id))
        return VaultBody(accounts:body.accounts,sync:nil,trash:body.trash.compactMapValues { old in
            var t = old
            if t.mark.count >= 0 { (t.undone,t.mark) = (t.mark,unshared()); t.was = t.mark }
            guard live.contains(t.id) else { return t.account == nil ? nil : t }
            // Live again: only the removal that was taken back is worth remembering.
            (t.account,t.was,t.at,t.erased) = (nil,t.mark,0,false)
            return t.undone == nil ? nil : t
        },sharing:body.sharing)
    }
    // What the list and the clock decide: no copy of a live account is in the trash, and
    // a copy goes after 30 days. Doing it twice changes nothing more.
    static func tidied(_ body: VaultBody,now: Int) -> VaultBody {
        var next = body.sync == nil ? alone(body) : body
        let live = Set(body.accounts.map(\.id))
        if body.sync != nil { for id in live { next.trash[id] = nil } }
        for var t in next.trash.values where !live.contains(t.id) {
            if body.sync != nil { t.undone = nil }
            if Trash.sensible(now), !Trash.known(t.at,now) { t.at = now }
            if t.erased || Trash.over(t.at,now) { t.account = nil }
            if t.account == nil { t.was = t.mark }
            next.trash[t.id] = t.account == nil && body.sync == nil ? nil : t
        }
        // Keys and text always stay. Pictures can be fetched again, and many of them would make the files slow.
        var room = Trash.pictures
        for t in next.trash.values.sorted(by:newer) {
            guard let size = t.account?.icon?.count else { continue }
            room -= size
            if room < 0 { next.trash[t.id]!.account!.icon = nil }
        }
        return next
    }
    // The newest deletion first. One without a date was made just now, on a wrong clock.
    private static func age(_ t: Trashed) -> Int { t.at == 0 ? Int.max : t.at }
    private static func newer(_ a: Trashed,_ b: Trashed) -> Bool {
        age(a) != age(b) ? age(a) > age(b) : a.id.uuidString < b.id.uuidString
    }
    // For the screens: copies that can still be put back, the newest deletion first, then by name.
    static func items(_ body: VaultBody,now: Int) -> [TrashItem] {
        let live = Set(body.accounts.map(\.id))
        return body.trash.values.filter { !live.contains($0.id) && !Trash.over($0.at,now) }.sorted { a,b in
            let names = (a.account?.label ?? "").localizedStandardCompare(b.account?.label ?? "")
            return age(a) != age(b) || names == .orderedSame ? newer(a,b) : names == .orderedAscending
        }.compactMap { t in
            let known = Trash.sensible(now) && Trash.known(t.at,now), left = known ? t.at+Trash.days*Trash.day-now : Int.max
            return t.account.map { TrashItem($0,daysLeft:left < Trash.days*Trash.day ? (left+Trash.day-1)/Trash.day : Trash.days) }
        }
    }
    private static let zeroID = UUID(uuid:(0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0))
    private static let lastID = UUID(uuid:(255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255))
}

// One folder of files named by device. The folder is passed in, so tests never
// touch the real one.
struct SyncFolder {
    let url: URL
    static let suffix = ".touchotp"
    func file(_ device: UUID) -> URL { url.appendingPathComponent(Self.name(device)) }
    static func name(_ device: UUID) -> String { "TouchOTP-"+device.uuidString.prefix(8)+suffix }
    func files() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at:url,includingPropertiesForKeys:nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("TouchOTP-") && $0.pathExtension == "touchotp" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    // One dated copy for each day with changes. Each Mac prunes only its own.
    var history: URL { url.appendingPathComponent("History",isDirectory:true) }
    static func day(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier:"en_US_POSIX")
        f.calendar = Calendar(identifier:.gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from:date)
    }
    func keepDaily(_ data: Data,_ device: UUID,day: String = SyncFolder.day(),limit: Int = 30) throws {
        let fm = FileManager.default, prefix = "TouchOTP-"+device.uuidString.prefix(8)+"-"
        try fm.createDirectory(at:history,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try data.write(to:history.appendingPathComponent(prefix+day+Self.suffix),options:.atomic)
        let mine = try fm.contentsOfDirectory(atPath:history.path).filter {
            $0.hasPrefix(prefix) && $0.hasSuffix(Self.suffix) && $0.count == prefix.count + 10 + Self.suffix.count
        }.sorted()
        for old in mine.dropLast(limit) { try fm.removeItem(at:history.appendingPathComponent(old)) }
    }
    // This device's own daily copies.
    func copies(_ device: UUID) -> [URL] {
        let prefix = "TouchOTP-"+device.uuidString.prefix(8)+"-"
        return ((try? FileManager.default.contentsOfDirectory(atPath:history.path)) ?? [])
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(Self.suffix) && $0.count == prefix.count + 10 + Self.suffix.count }
            .sorted().map { history.appendingPathComponent($0) }
    }
    // The name of a device file, also while an older system keeps only a hidden placeholder
    // (.TouchOTP-1A2B3C4D.touchotp.icloud). nil for everything else, such as a daily copy.
    static func deviceFile(_ name: String) -> String? {
        let plain = plain(name)
        guard plain.hasPrefix("TouchOTP-"), plain.hasSuffix(suffix) else { return nil }
        let device = plain.dropFirst(9).dropLast(suffix.count)
        return device.count == 8 && device.allSatisfy(\.isHexDigit) ? plain : nil
    }
    static func plain(_ name: String) -> String { name.hasPrefix(".") && name.hasSuffix(".icloud") ? String(name.dropFirst().dropLast(7)) : name }
    // Everything at the top of the folder, hidden names too.
    func top() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath:url.path)) ?? [] }

    // Change Recovery Key. The note that names the key after this one, see KeyNote.
    var keys: URL { url.appendingPathComponent("Keys",isDirectory:true) }
    func note(_ salt: Data) -> URL { keys.appendingPathComponent(Self.noteName(salt)) }
    static func noteName(_ salt: Data) -> String { salt.map { String(format:"%02x",$0) }.joined() }
    // nil: no note, such as a double that iCloud made of one.
    static func noteSalt(_ name: String) -> Data? {
        let hex = Array(name.utf8)
        guard hex.count == 64 else { return nil }
        let bytes = stride(from:0,to:64,by:2).compactMap { UInt8(String(decoding:hex[$0..<$0+2],as:UTF8.self),radix:16) }
        return bytes.count == 32 && noteName(Data(bytes)) == name ? Data(bytes) : nil
    }

    // Start Over in iCloud moves everything into a folder of its own, such as "Set Aside 2026-12-20 15.30.12".
    // Nothing in there is read as anybody's iCloud again, written or erased, except by Delete the iCloud Copy.
    static let asidePrefix = "Set Aside "
    static func asideName(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier:"en_US_POSIX")
        f.calendar = Calendar(identifier:.gregorian)
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return asidePrefix+f.string(from:date)
    }
    // What could not go back after a Start Over that did not finish, see Cloud.putBack.
    static let leftPrefix = "Not Put Back "
    func leftFolders() -> [URL] { top().filter { $0.hasPrefix(Self.leftPrefix) }.sorted().map { url.appendingPathComponent($0,isDirectory:true) } }
    func asideFolders() -> [URL] { top().filter { $0.hasPrefix(Self.asidePrefix) }.sorted().map { url.appendingPathComponent($0,isDirectory:true) } }

    // Written as a new file outside the folder first, read back, and then put in the place of the old one in one
    // step. So an end at any moment leaves the old file or the new one, never neither and never half of one.
    func replace(_ data: Data,at target: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let aside = try fm.url(for:.itemReplacementDirectory,in:.userDomainMask,appropriateFor:target,create:true)
        defer { try? fm.removeItem(at:aside) }
        let new = aside.appendingPathComponent(target.lastPathComponent)
        try data.write(to:new)
        guard try Data(contentsOf:new) == data else { throw Problem("A file for iCloud could not be checked. Nothing was replaced.") }
        if fm.fileExists(atPath:target.path) { _ = try fm.replaceItemAt(target,withItemAt:new) } else { try fm.moveItem(at:new,to:target) }
        guard try Data(contentsOf:target) == data else { throw Problem("The iCloud copy could not be verified.") }
    }
}
