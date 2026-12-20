import Foundation

// The Keychain entries of the Recovery Keys, in a dictionary: no test reaches the real Keychain.
private final class Entries: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String:[String:Data]] = [:], _failing = false
    // The Keychain gives no answer, as errSecNotAvailable does: nothing is read, listed or deleted.
    var failing: Bool { get { lock.withLock { _failing } } set { lock.withLock { _failing = newValue } } }
    var shelf: KeyShelf {
        KeyShelf(read:{ s,a in self.lock.withLock { self._failing ? nil : self.items[s]?[a] } },
                 add:{ s,a,_,d in self.lock.withLock { guard !self._failing, self.items[s]?[a] == nil else { return false }; self.items[s,default:[:]][a] = d; return true } },
                 delete:{ s,a in self.lock.withLock { if !self._failing { self.items[s]?[a] = nil } } },
                 accounts:{ s in self.lock.withLock { self._failing ? [] : Array((self.items[s] ?? [:]).keys) } },
                 look:{ s,a in self.lock.withLock { self._failing ? .failed : self.items[s]?[a].map { .found($0) } ?? KeyLook.none } },
                 remove:{ s,a in self.lock.withLock { guard !self._failing else { return false }; self.items[s]?[a] = nil; return true } },
                 listing:{ s in self.lock.withLock { self._failing ? nil : Array((self.items[s] ?? [:]).keys) } })
    }
    func put(_ s: String,_ a: String,_ key: CloudKey) { lock.withLock { items[s,default:[:]][a] = try? JSONEncoder().encode(key) } }
    func names() -> [String] { lock.withLock { items.flatMap { s in s.value.keys.map { s.key+"/"+$0 } }.sorted() } }
}

enum CloudKeyEntriesTests { @MainActor static func run() async {
    let first = CloudKey(password:"demo-recovery-key-one",salt:Data(repeating:7,count:32))
    let next = SyncState(password:"demo-recovery-key-two",salt:Data(repeating:9,count:32))
    let saved = CloudKey.shelf
    await test("T-460 a changed Recovery Key gets an entry of its own under the new names, and the first one stays") {
        defer { CloudKey.shelf = saved }
        let entries = Entries(); CloudKey.shelf = entries.shelf
        entries.put(CloudKey.oldService,CloudKey.oldAccount,first)     // as a device of 2.0 left it
        try expect(CloudKey.shareChanged(next),"not kept")
        try expect(CloudKey.all().map(\.password) == [first.password,next.password],"\(CloudKey.all().map(\.password))")
        try expect(CloudKey.find(salt:next.salt)?.password == next.password && CloudKey.load() == first,"the first one was replaced")
        try expect(Set(entries.names()) == [CloudKey.service+"/"+CloudKey.account,CloudKey.service+"/"+CloudKey.account+"-0909090909090909",CloudKey.oldService+"/"+CloudKey.oldAccount],"\(entries.names())")
        try expect(CloudKey.shareChanged(next) && CloudKey.all().count == 2,"shared twice")
    }
    await test("T-466 after Delete the iCloud Copy no Recovery Key is left, under old or new names") {
        defer { CloudKey.shelf = saved }
        let entries = Entries(); CloudKey.shelf = entries.shelf
        entries.put(CloudKey.oldService,CloudKey.oldAccount,first)
        CloudKey.shareChanged(next)
        let gone = CloudKey.forgetAll()
        try expect(gone.removed == 2 && gone.left == 0 && entries.names().isEmpty,"\(gone), left \(entries.names())")
    }
    await test("T-466 a Keychain that gives no answer leaves Delete the Rest offered, never counts its keys as gone") {
        defer { CloudKey.shelf = saved; Cloud.note(erasing:false); Cloud.scratch = nil }
        let entries = Entries(); CloudKey.shelf = entries.shelf
        entries.put(CloudKey.oldService,CloudKey.oldAccount,first)
        CloudKey.shareChanged(next)
        entries.failing = true
        let gone = CloudKey.forgetAll()
        try expect(gone.left > 0,"keys that could not be read or removed were counted as gone: \(gone)")
        // All files are erased, and only the Keychain fails: Delete the Rest must stay offered.
        Cloud.scratch = try scratchFolder(); Cloud.scratchIsMissing = false
        Cloud.note(erasing:true)
        let erased = Cloud.eraseAll(forget:CloudKey.forgetAll)
        try expect(erased.left == 0 && !erased.finished && Cloud.erasing,"Delete the Rest is no longer offered although keys remain: \(erased)")
        // Once the Keychain answers again, Delete the Rest finishes.
        entries.failing = false
        let rest = Cloud.eraseAll(forget:CloudKey.forgetAll)
        try expect(rest.finished && !Cloud.erasing && entries.names().isEmpty,"\(rest), left \(entries.names())")
    }
    await test("T-460 on the Mac a copied new Recovery Key stays on the Mac, like the Recovery Key itself") {
        let repo = ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? ""
        let tools = try String(contentsOfFile:repo+"/Sources/CloudTools.swift",encoding:.utf8), windows = try String(contentsOfFile:repo+"/Sources/CloudWindows.swift",encoding:.utf8)
        try expect(windows.contains("try Paste.put(state.password,.thisMac)"),"Show Recovery Key changed, so this proves nothing")
        try expect(!tools.contains(".nearbyDevices"),"a new Recovery Key reaches nearby devices")
        try expect(tools.contains("Paste.put(password,.thisMac)"),"the new Recovery Key is not copied for this Mac only")
    }
} }
