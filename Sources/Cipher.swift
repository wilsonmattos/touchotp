import Foundation
#if os(macOS)
import CryptoKit
import CommonCrypto
#else
import Crypto
// Linux test harness only. The C shim calls OpenSSL.
@_silgen_name("check_pbkdf")
private func checkPBKDF(_ pw: UnsafePointer<CChar>, _ count: Int32,
    _ salt: UnsafePointer<UInt8>, _ n: Int32, _ rounds: Int32, _ result: UnsafeMutablePointer<UInt8>) -> Int32
#endif

let sizeLimit = 48 * 1024 * 1024

func encodeVault(_ accounts: [Account], key: SymmetricKey, aad: Data) throws -> Data {
    var clear = try JSONEncoder().encode(checked(accounts))
    defer { clear.resetBytes(in: 0..<clear.count) }
    guard clear.count <= sizeLimit - 65536,
          let box = try AES.GCM.seal(clear, using:key, authenticating:aad).combined else {
        throw Problem("Vault too large to save safely.")
    }
    return box
}
private func decrypt(_ bytes: Data, key: SymmetricKey, aad: Data) throws -> Data {
    guard bytes.count <= sizeLimit else { throw Problem("File is too large.") }
    return try AES.GCM.open(AES.GCM.SealedBox(combined:bytes), using:key, authenticating:aad)
}
// The bytes are authenticated by now. Repair odd metadata instead of refusing,
// so that one record can never lock every other account out.
private func parse(_ clear: Data) throws -> [Account] {
    try checked(JSONDecoder().decode([Account].self, from:clear).map { $0.repaired() })
}
func decodeVault(_ bytes: Data, key: SymmetricKey, aad: Data) throws -> [Account] {
    var clear = try decrypt(bytes,key:key,aad:aad)
    defer { clear.resetBytes(in: 0..<clear.count) }
    return try parse(clear)
}

enum Backup {
    // Version fixes cipher, iteration count and salt length. No attacker-supplied cost.
    static let magic = Data("TouchOTP/backup/1\n".utf8)
    static let rounds = 1_200_000
    static func checkPassword(_ s: String) throws {
        let p = s.precomposedStringWithCanonicalMapping
        guard p.trimmed.count >= 24, Set(p.trimmed).count >= 10, p.utf8.count <= 1024 else {
            throw Problem("Use at least 24 characters and 10 distinct characters. Choose a unique, randomly generated password.")
        }
    }
    static func derive(_ password: String, salt: Data) throws -> SymmetricKey {
        let pw = password.precomposedStringWithCanonicalMapping
        guard !pw.isEmpty, pw.utf8.count <= 1024, salt.count == 32 else { throw Problem("Invalid password or salt.") }
        var out = [UInt8](repeating:0,count:32)
        defer { _ = out.withUnsafeMutableBytes { $0.initializeMemory(as:UInt8.self,repeating:0) } }
        let bytes = [UInt8](salt)
        let ok = pw.withCString { ptr -> Bool in
            #if os(macOS)
            return CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), ptr, pw.utf8.count,
                bytes, bytes.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), &out, 32) == kCCSuccess
            #else
            return checkPBKDF(ptr,Int32(pw.utf8.count),bytes,32,Int32(rounds),&out) == 1
            #endif
        }
        guard ok else { throw Problem("Key derivation failed.") }
        return SymmetricKey(data:out)
    }
    static func seal(_ accounts: [Account], password: String) throws -> Data {
        try checkPassword(password)
        let salt = SymmetricKey(size:.bits256).withUnsafeBytes { Data($0) }
        let header = magic + salt
        let ciphertext = try encodeVault(accounts,key:derive(password,salt:salt),aad:header)
        let file = header + ciphertext
        guard try open(file,password:password) == accounts else { throw Problem("Backup verification failed.") }
        return file
    }
    static func open(_ file: Data, password: String) throws -> [Account] {
        let offset = magic.count + 32
        guard file.count <= sizeLimit, file.count >= offset + 28, file.starts(with:magic) else {
            throw Problem("Expected a TouchOTP v1 encrypted backup.")
        }
        let header = Data(file.prefix(offset))
        let k = try derive(password,salt:Data(header.suffix(32)))
        var clear: Data
        do { clear = try decrypt(Data(file.dropFirst(offset)),key:k,aad:header) }
        catch { throw Problem("Incorrect password or damaged backup. Nothing was imported.") }
        defer { clear.resetBytes(in: 0..<clear.count) }
        do { return try parse(clear) }
        catch { throw Problem("The password is correct, but this version cannot read the backup contents. Nothing was imported. Keep the file.") }
    }
}

func vaultKey(_ shared: SharedSecret, peer: Data) -> SymmetricKey {
    shared.hkdfDerivedSymmetricKey(using:SHA256.self,salt:peer,
        sharedInfo:Data("TouchOTP/device/1".utf8),outputByteCount:32)
}
