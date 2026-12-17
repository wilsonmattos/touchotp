import Foundation
import Security

// The backup password, shared with this person's other Macs by iCloud Keychain,
// which Apple encrypts end to end. Only TouchOTP signed by the same developer
// can read it. Builds without that signature get nil here and ask for the
// password instead.
struct CloudKey: Codable, Equatable {
    var password: String
    var salt: Data
    #if TESTING
    static var service = "com.rapidcrush.touchotp.test"   // tests never see the real one
    #else
    static var service = "com.rapidcrush.touchotp.backup"
    #endif
    private static var base: [CFString:Any] {
        [kSecClass:kSecClassGenericPassword,kSecAttrService:service,kSecAttrAccount:"backup-password",
         kSecAttrSynchronizable:true,kSecUseDataProtectionKeychain:true]
    }
    private static func find() -> Data? {
        var query = base, result: CFTypeRef?
        query[kSecReturnData] = true
        return SecItemCopyMatching(query as CFDictionary,&result) == errSecSuccess ? result as? Data : nil
    }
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
    static func load() -> CloudKey? { find().flatMap { try? JSONDecoder().decode(CloudKey.self,from:$0) } }
    // Never replaces a key that is already shared: other Macs depend on it.
    @discardableResult static func share(_ state: SyncState) -> Bool {
        if let now = load() { return now.password == state.password }
        guard let data = try? JSONEncoder().encode(CloudKey(password:state.password,salt:state.salt)) else { return false }
        var item = base
        item[kSecValueData] = data
        item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlocked
        item[kSecAttrLabel] = "TouchOTP backup password"
        return SecItemAdd(item as CFDictionary,nil) == errSecSuccess
    }
    static func forget() { SecItemDelete(base as CFDictionary) }
}
