import CryptoKit
import Foundation
import Security

// This device's sharing keys for real: the Secure Enclave and this device's own Keychain. Kept apart from Sharing.swift,
// which is pure and is also compiled into the Mac's offline checks. Tests bring software keys (ShareChip.software).
extension ShareDevice {
    #if TESTING
    // A test that forgets to bring its own gets none. The way to the Secure Enclave and the Keychain is not even compiled.
    static let live: ShareDevice? = nil
    #else
    static let live: ShareDevice? = ShareKeyStore.supported && SecureEnclave.isAvailable ? ShareDevice(chip:.live,store:.live) : nil
    #endif
}

#if !TESTING
extension ShareChip {
    // Both keys in the Secure Enclave, with the rule in DeviceVault.shareAccess(): this device only, while it is unlocked,
    // and no Face ID or Touch ID each time. Opening and making a share happen inside a vault that is open already.
    static let live = ShareChip(make:{
        let agree = try DeviceVault.shareAgreeKey(), sign = try DeviceVault.shareSignKey()
        return ShareHandles(agree:agree.dataRepresentation,sign:sign.dataRepresentation,agreeKey:agree.publicKey.x963Representation,signKey:sign.publicKey.x963Representation)
    },agree:{ handle,peer in try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation:handle).sharedSecretFromKeyAgreement(with:peer) },
      sign:{ handle,message in try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation:handle).signature(for:message).rawRepresentation })
}
// In this device's own Keychain, beside the Access PIN: not in iCloud, not on a new device.
extension ShareKeyStore {
    static var supported: Bool { CloudKey.supported }
    private static let place: [CFString:Any] = [kSecClass:kSecClassGenericPassword,kSecAttrService:"com.rapidcrush.touchotp.share",kSecAttrAccount:"keys",
                                                kSecAttrSynchronizable:false,kSecUseDataProtectionKeychain:true]
    static let live = ShareKeyStore(load:{
        var found: CFTypeRef?
        switch SecItemCopyMatching(place.merging([kSecReturnData:true,kSecMatchLimit:kSecMatchLimitOne]) { $1 } as CFDictionary,&found) {
        case errSecSuccess:
            guard let data = found as? Data, let handles = try? JSONDecoder().decode(ShareHandles.self,from:data) else { throw Problem("The sharing keys of this device could not be read.") }
            return handles
        case errSecItemNotFound: return nil
        case let code: throw NSError(domain:NSOSStatusErrorDomain,code:Int(code))
        }
    },save:{ handles in
        let new = place.merging([kSecValueData:try JSONEncoder().encode(handles),kSecAttrAccessible:kSecAttrAccessibleWhenUnlockedThisDeviceOnly,kSecAttrLabel:"TouchOTP sharing keys"]) { $1 }
        guard SecItemAdd(new as CFDictionary,nil) == errSecSuccess else { throw Problem("The sharing keys could not be kept on this device. Nothing was changed.") }
    },remove:{
        let status = SecItemDelete(place as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw NSError(domain:NSOSStatusErrorDomain,code:Int(status)) }
    })
}
#endif
