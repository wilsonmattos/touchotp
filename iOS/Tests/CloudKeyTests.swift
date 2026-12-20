import Foundation

// A Keychain that lives in a dictionary, so no test reaches the real one.
private final class Shelf: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String:(label: String,data: Data)] = [:]
    var failsToAdd = false
    private func name(_ service: String,_ account: String) -> String { service+"/"+account }
    var shelf: KeyShelf {
        KeyShelf(read:{ service,account in self.lock.withLock { self.items[self.name(service,account)]?.data } },
                 add:{ service,account,label,data in self.lock.withLock {
                    guard !self.failsToAdd, self.items[self.name(service,account)] == nil else { return false }
                    self.items[self.name(service,account)] = (label,data)
                    return true
                 } },
                 delete:{ service,account in self.lock.withLock { self.items[self.name(service,account)] = nil } })
    }
    func has(_ service: String,_ account: String) -> Bool { lock.withLock { items[name(service,account)] != nil } }
    func data(_ service: String,_ account: String) -> Data? { lock.withLock { items[name(service,account)]?.data } }
    func label(_ service: String,_ account: String) -> String? { lock.withLock { items[name(service,account)]?.label } }
    func put(_ service: String,_ account: String,_ key: CloudKey) throws {
        lock.withLock { items[name(service,account)] = ("planted",(try? JSONEncoder().encode(key)) ?? Data()) }
    }
}

enum CloudKeyTests { @MainActor static func run() async {
    let key = CloudKey(password:"demo-recovery-key-one",salt:Data(repeating:7,count:32))
    let other = CloudKey(password:"demo-recovery-key-two",salt:Data(repeating:9,count:32))
    let service = CloudKey.service, oldService = CloudKey.oldService, account = CloudKey.account, oldAccount = CloudKey.oldAccount
    let saved = CloudKey.shelf
    func use(_ shelf: Shelf) { CloudKey.shelf = shelf.shelf }
    func state(_ key: CloudKey) -> SyncState { SyncState(password:key.password,salt:key.salt) }

    await test("T-431 the Recovery Key is read under its new names, copied there from the old ones, and the old item is kept") {
        defer { CloudKey.shelf = saved }
        // Only the new names.
        let new = Shelf(); use(new)
        try new.put(service,account,key)
        try expect(CloudKey.load() == key,"the new item was not read")
        try expect(!new.has(oldService,oldAccount),"reading made an old item")
        // Only the old names: read, copied with the new label, kept.
        let old = Shelf(); use(old)
        try old.put(oldService,oldAccount,key)
        let before = old.data(oldService,oldAccount)
        try expect(CloudKey.load() == key,"the old item was not read")
        try expect(old.has(service,account),"the old item was not copied")
        try expect(old.label(service,account) == "TouchOTP recovery key","label is \(old.label(service,account) ?? "none")")
        try expect(old.data(service,account) == before,"the copy is not the same item")
        try expect(old.data(oldService,oldAccount) == before,"reading changed or removed the old item")
        // Both: the new one wins, and the old one is left alone.
        let both = Shelf(); use(both)
        try both.put(oldService,oldAccount,other); try both.put(service,account,key)
        try expect(CloudKey.load() == key,"the old item won")
        try expect(both.has(oldService,oldAccount),"the old item went")
        // A copy that fails still returns the key, and keeps the old item.
        let broken = Shelf(); use(broken)
        try broken.put(oldService,oldAccount,key)
        broken.failsToAdd = true
        try expect(CloudKey.load() == key,"a failed copy lost the key")
        try expect(!broken.has(service,account) && broken.has(oldService,oldAccount),"a failed copy changed the shelf")
        // Nothing at all.
        let none = Shelf(); use(none)
        try expect(CloudKey.load() == nil,"found a key out of nothing")
        // New writes go only to the new names, and a key under either name counts as shared.
        try expect(CloudKey.share(state(key)),"nothing was shared")
        try expect(none.has(service,account) && !none.has(oldService,oldAccount),"written under \(none.has(oldService,oldAccount) ? "the old names" : "no names")")
        try expect(none.label(service,account) == "TouchOTP recovery key","label is \(none.label(service,account) ?? "none")")
        let again = Shelf(); use(again)
        try again.put(oldService,oldAccount,key)
        try expect(CloudKey.share(state(key)),"a key under the old names did not count as shared")
        try expect(again.data(oldService,oldAccount) != nil,"the old item went")
        let different = Shelf(); use(different)
        try different.put(oldService,oldAccount,key)
        try expect(!CloudKey.share(state(other)),"another key replaced the shared one")
        try expect(CloudKey.load() == key,"the shared key changed")
        let newer = Shelf(); use(newer)
        try newer.put(service,account,key)
        try expect(!CloudKey.share(state(other)) && CloudKey.load() == key,"another key replaced the key under the new names")
    }
    await test("T-432 forgetting the Recovery Key removes it under both names") {
        defer { CloudKey.shelf = saved }
        let shelf = Shelf(); use(shelf)
        try shelf.put(oldService,oldAccount,key); try shelf.put(service,account,key)
        CloudKey.forget()
        try expect(!shelf.has(service,account) && !shelf.has(oldService,oldAccount),"an item is left")
        try expect(CloudKey.load() == nil,"a key is left")
        let old = Shelf(); use(old)
        try old.put(oldService,oldAccount,key)
        CloudKey.forget()
        try expect(!old.has(oldService,oldAccount),"the old item is left")
        // The names the tests use are never the real ones.
        try expect(service.hasSuffix(".test") && oldService.hasSuffix("test-old"),"test names are \(service) and \(oldService)")
    }
} }
