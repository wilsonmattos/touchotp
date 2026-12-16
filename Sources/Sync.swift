import Foundation
#if os(macOS)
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
    var highest: Int { max(marks.values.map(\.count).max() ?? 0,gone.values.map(\.count).max() ?? 0) }
}

// What a vault or a shared file holds. Without sync it is written as the plain
// account list that earlier versions read.
struct VaultBody: Equatable {
    var accounts: [Account]
    var sync: SyncState?
}

struct SharedBody: Codable, Equatable {
    var accounts: [Account]
    var marks: [UUID:Mark]
    var gone: [UUID:Mark]
}

enum Sync {
    private static let letters = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
    // 30 characters from 31, about 148 bits. No look-alikes such as 0 and O.
    static func newPassword() -> String {
        (0..<6).map { _ in String((0..<5).map { _ in letters.randomElement()! }) }.joined(separator:"-")
    }
    static func newSalt() -> Data { SymmetricKey(size:.bits256).withUnsafeBytes { Data($0) } }

    // Record a local change: mark what is new or different, and remember removals.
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

    // The same inputs give the same result on every Mac, in any order.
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

// One folder of files named by device. The folder is passed in, so tests never
// touch the real one.
struct SyncFolder {
    let url: URL
    static let suffix = ".touchotp"
    func file(_ device: UUID) -> URL { url.appendingPathComponent("TouchOTP-"+device.uuidString.prefix(8)+Self.suffix) }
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
}
