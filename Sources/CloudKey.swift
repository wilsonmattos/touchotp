import Foundation
import Security

// One item of the Keychain, by service and account. Tests bring their own.
struct KeyShelf: Sendable {
    var read: @Sendable (_ service: String,_ account: String) -> Data?
    var add: @Sendable (_ service: String,_ account: String,_ label: String,_ data: Data) -> Bool
    var delete: @Sendable (_ service: String,_ account: String) -> Void
    // The accounts under one service. Only for the keys of Change Recovery Key, see CloudKey.all.
    var accounts: @Sendable (_ service: String) -> [String] = { _ in [] }
    // For Delete the iCloud Copy, which must know that a key is gone, not only that none was found. A Keychain that
    // gives no answer is no answer: `failed`, nil and false. Without these, read, delete and accounts stand in.
    var look: (@Sendable (_ service: String,_ account: String) -> KeyLook)? = nil
    var remove: (@Sendable (_ service: String,_ account: String) -> Bool)? = nil         // gone, or was never there
    var listing: (@Sendable (_ service: String) -> [String]?)? = nil
}
enum KeyLook: Equatable, Sendable { case found(Data), none, failed }
extension KeyShelf {
    func lookUp(_ service: String,_ account: String) -> KeyLook { look?(service,account) ?? (read(service,account).map { .found($0) } ?? .none) }
    func erase(_ service: String,_ account: String) -> Bool { if let remove { return remove(service,account) }; delete(service,account); return true }
    func list(_ service: String) -> [String]? { if let listing { return listing(service) }; return accounts(service) }
}

// The Recovery Key, shared with this person's other Macs by iCloud Keychain,
// which Apple encrypts end to end. Only TouchOTP signed by the same developer
// can read it. Builds without that signature get nil here and ask for the
// Recovery Key instead.
//
// Up to 2.0.32 it was kept under names from the time it was called the backup
// password. Devices that still run such a build read only those names, so an
// old item is copied to the new names, never moved or deleted by reading.
struct CloudKey: Codable, Equatable {
    var password: String
    var salt: Data
    #if TESTING
    static var service = "com.rapidcrush.touchotp.test"          // tests never see the real one
    static var oldService = "com.rapidcrush.touchotp.test-old"
    static var shelf = KeyShelf(read:{ _,_ in nil },add:{ _,_,_,_ in false },delete:{ _,_ in })   // tests bring a shelf of their own
    #else
    static var service = "com.rapidcrush.touchotp.recovery"
    static var oldService = "com.rapidcrush.touchotp.backup"
    static var shelf = KeyShelf.live
    #endif
    static let account = "recovery-key", oldAccount = "backup-password", label = "TouchOTP recovery key"

    // Searching "works" without the right signature and just finds nothing, so
    // ask for the entitlement itself.
    static var supported: Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task,"keychain-access-groups" as CFString,nil) != nil
        #else
        return true   // every iPhone build is signed for the group
        #endif
    }
    // The new names first. A key that is only under the old names is copied to
    // the new ones (a failed copy still returns it, and the old item stays).
    static func load() -> CloudKey? {
        if let data = shelf.read(service,account) { return try? JSONDecoder().decode(CloudKey.self,from:data) }
        guard let data = shelf.read(oldService,oldAccount), let key = try? JSONDecoder().decode(CloudKey.self,from:data) else { return nil }
        _ = shelf.add(service,account,label,data)
        return key
    }
    // Never replaces a key that is already shared, under either name: other Macs depend on it.
    // New items go to the new names only.
    @discardableResult static func share(_ state: SyncState) -> Bool {
        if let now = load() { return now.password == state.password }
        guard let data = try? JSONEncoder().encode(CloudKey(password:state.password,salt:state.salt)) else { return false }
        return shelf.add(service,account,label,data)
    }
    // Removes the key under both names.
    static func forget() {
        shelf.delete(service,account)
        shelf.delete(oldService,oldAccount)
    }
}

#if !TESTING
extension KeyShelf {
    // Synchronized with iCloud Keychain, readable while the device is unlocked, as the key always was.
    private static func place(_ service: String,_ account: String) -> [CFString:Any] {
        [kSecClass:kSecClassGenericPassword,kSecAttrService:service,kSecAttrAccount:account,
         kSecAttrSynchronizable:true,kSecUseDataProtectionKeychain:true]
    }
    // A Keychain that gives another answer than found or not found, such as errSecNotAvailable, gave none.
    private static func looking(_ service: String,_ account: String) -> KeyLook {
        var query = place(service,account), result: CFTypeRef?
        query[kSecReturnData] = true
        switch SecItemCopyMatching(query as CFDictionary,&result) {
        case errSecSuccess: return (result as? Data).map { .found($0) } ?? .failed
        case errSecItemNotFound: return .none
        default: return .failed
        }
    }
    static let live = KeyShelf(read:{ service,account in
        var query = place(service,account), result: CFTypeRef?
        query[kSecReturnData] = true
        return SecItemCopyMatching(query as CFDictionary,&result) == errSecSuccess ? result as? Data : nil
    },add:{ service,account,label,data in
        var item = place(service,account)
        item[kSecValueData] = data
        item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlocked
        item[kSecAttrLabel] = label
        return SecItemAdd(item as CFDictionary,nil) == errSecSuccess
    },delete:{ service,account in
        SecItemDelete(place(service,account) as CFDictionary)
    },accounts:{ service in
        let query: [CFString:Any] = [kSecClass:kSecClassGenericPassword,kSecAttrService:service,kSecAttrSynchronizable:true,
                                     kSecUseDataProtectionKeychain:true,kSecReturnAttributes:true,kSecMatchLimit:kSecMatchLimitAll]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary,&result) == errSecSuccess, let found = result as? [[String:Any]] else { return [] }
        return found.compactMap { $0[kSecAttrAccount as String] as? String }
    },look:{ service,account in looking(service,account)
    },remove:{ service,account in
        [errSecSuccess,errSecItemNotFound].contains(SecItemDelete(place(service,account) as CFDictionary))
    },listing:{ service in
        let query: [CFString:Any] = [kSecClass:kSecClassGenericPassword,kSecAttrService:service,kSecAttrSynchronizable:true,
                                     kSecUseDataProtectionKeychain:true,kSecReturnAttributes:true,kSecMatchLimit:kSecMatchLimitAll]
        var result: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary,&result) {
        case errSecSuccess: return (result as? [[String:Any]])?.compactMap { $0[kSecAttrAccount as String] as? String }
        case errSecItemNotFound: return []
        default: return nil
        }
    })
}
#endif

// Change Recovery Key and Start Over in iCloud make a new key while the old one may still be shared. Each new
// one gets an entry of its own under the new service, account recovery-key-<first 8 bytes of its salt>, so none
// replaces another: files somewhere may still need the old one, and a device that has it learns of the new one
// from a note in iCloud. Delete the iCloud Copy removes them all, under old and new names.
extension CloudKey {
    static let changedPrefix = account+"-"
    private static func entry(_ salt: Data) -> String { changedPrefix+salt.prefix(8).map { String(format:"%02x",$0) }.joined() }
    private static var changed: [String] { shelf.accounts(service).filter { $0.hasPrefix(changedPrefix) }.sorted() }
    // Every Recovery Key shared under this app's name, the first one first.
    static func all() -> [CloudKey] {
        let more = changed.compactMap { shelf.read(service,$0).flatMap { try? JSONDecoder().decode(CloudKey.self,from:$0) } }
        return (load().map { [$0] } ?? [])+more.filter { key in load()?.salt != key.salt }
    }
    static func find(salt: Data) -> CloudKey? { all().first { $0.salt == salt } }
    // A Recovery Key that came after another one. Nothing is replaced.
    @discardableResult static func shareChanged(_ state: SyncState) -> Bool {
        if all().contains(where:{ $0.password == state.password && $0.salt == state.salt }) { return true }
        guard let data = try? JSONEncoder().encode(CloudKey(password:state.password,salt:state.salt)) else { return false }
        return shelf.add(service,entry(state.salt),label,data)
    }
    // Only for Delete the iCloud Copy, once no file in iCloud is left that one of them locks: every entry goes,
    // the first one under both names. The number removed, and the number that is still there. An entry is gone only
    // when the Keychain says so: one it cannot read or remove, or a list it cannot give, counts as left, so that
    // Delete the Rest stays offered.
    static func forgetAll() -> (removed: Int,left: Int) {
        guard let names = shelf.list(service) else { return (0,1) }
        let entries = names.filter { $0.hasPrefix(changedPrefix) }.map { (service,$0) }+[(service,account),(oldService,oldAccount)]
        func key(_ entry: (String,String)) -> KeyLook { shelf.lookUp(entry.0,entry.1) }
        func salt(_ look: KeyLook) -> Data? { if case .found(let data) = look { return (try? JSONDecoder().decode(CloudKey.self,from:data))?.salt }; return nil }
        let before = entries.map { ($0,key($0)) }.filter { $0.1 != .none }
        for (entry,_) in before { _ = shelf.erase(entry.0,entry.1) }
        let still = entries.map(key).filter { $0 != .none }
        // Keys, not entries: the first one can be under both names.
        let removed = Set(before.compactMap { salt($0.1) }).subtracting(still.compactMap(salt)).count
        return (removed,still.count+(shelf.list(service) == nil ? 1 : 0))
    }
}
