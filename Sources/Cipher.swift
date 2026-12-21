import Foundation
#if canImport(CryptoKit)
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
    try sealBytes(JSONEncoder().encode(checked(accounts)),key:key,aad:aad)
}
// The plain list unless this vault syncs, so nothing changes for anyone else.
// The trash is not in here. DeviceVault writes it beside the vault: earlier
// versions would drop it with their next save.
private struct SyncedVault: Codable { var accounts: [Account]; var sync: SyncState }
func encodeBody(_ body: VaultBody, key: SymmetricKey, aad: Data) throws -> Data {
    guard let sync = body.sync else { return try encodeVault(body.accounts,key:key,aad:aad) }
    return try sealBytes(JSONEncoder().encode(SyncedVault(accounts:checked(body.accounts),sync:sync)),key:key,aad:aad)
}
func decodeBody(_ bytes: Data, key: SymmetricKey, aad: Data) throws -> VaultBody {
    var clear = try decrypt(bytes,key:key,aad:aad)
    defer { clear.resetBytes(in: 0..<clear.count) }
    let accounts = try parse(clear)
    return VaultBody(accounts:accounts,sync:clear.first == UInt8(ascii:"{") ? try JSONDecoder().decode(SyncedVault.self,from:clear).sync : nil)
}
// The deleted accounts of one device, for trash.v1. The caller's `aad` differs from the vault's.
func sealTrash(_ trash: [UUID:Trashed], key: SymmetricKey, aad: Data) throws -> Data {
    try sealBytes(JSONEncoder().encode(TrashList(trash)),key:key,aad:aad)
}
// Throws only when nothing can be read.
func openTrash(_ bytes: Data, key: SymmetricKey, aad: Data) throws -> [UUID:Trashed] {
    var clear = try decrypt(bytes,key:key,aad:aad)
    defer { clear.resetBytes(in: 0..<clear.count) }
    return try JSONDecoder().decode(TrashList.self,from:clear).trash
}
private func sealBytes(_ plain: Data, key: SymmetricKey, aad: Data) throws -> Data {
    var clear = plain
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
private struct AnyBody: Decodable { var accounts: [Account] }
private func parse(_ clear: Data) throws -> [Account] {
    let list = clear.first == UInt8(ascii:"{") ? try JSONDecoder().decode(AnyBody.self,from:clear).accounts
                                               : try JSONDecoder().decode([Account].self,from:clear)
    return try checked(list.map { $0.repaired() })
}
func decodeVault(_ bytes: Data, key: SymmetricKey, aad: Data) throws -> [Account] {
    var clear = try decrypt(bytes,key:key,aad:aad)
    defer { clear.resetBytes(in: 0..<clear.count) }
    return try parse(clear)
}

// What every export says about the File Password, on the Mac, in otp and on the iPhone and iPad.
enum FileWords {
    static let advice = "Choose a strong File Password of 12 or more characters. It protects this backup."
    static let keep = "Keep this File Password somewhere safe outside TouchOTP. Without it nobody can open the file, not even you."
}

enum Backup {
    // Version fixes cipher, iteration count and salt length. No attacker-supplied cost.
    static let magic = Data("TouchOTP/backup/1\n".utf8)
    static let rounds = 1_200_000
    // A Recovery Key the person types in place of the one TouchOTP makes. It opens everything in iCloud, so it must be strong.
    static func checkRecoveryKey(_ s: String) throws {
        let p = s.precomposedStringWithCanonicalMapping
        guard p.trimmed.count >= 24, Set(p.trimmed).count >= 10, p.utf8.count <= 1024 else {
            throw Problem("Use at least 24 characters and 10 distinct characters. Choose a unique, randomly generated password.")
        }
    }
    // A File Password is the person's own choice. The app recommends 12 characters or more (FileWords) and enforces no
    // strength rule: only that there is one, and that it fits the key derivation.
    static func checkFilePassword(_ s: String) throws {
        let p = s.precomposedStringWithCanonicalMapping
        guard !p.trimmed.isEmpty else { throw Problem("Enter a File Password.") }
        guard p.utf8.count <= 1024 else { throw Problem("This File Password is too long. Use a shorter one.") }
    }
    static func derive(_ password: String, salt: Data) throws -> SymmetricKey {
        let pw = password.precomposedStringWithCanonicalMapping
        guard !pw.isEmpty, pw.utf8.count <= 1024, salt.count == 32 else { throw Problem("Invalid password or salt.") }
        var out = [UInt8](repeating:0,count:32)
        defer { _ = out.withUnsafeMutableBytes { $0.initializeMemory(as:UInt8.self,repeating:0) } }
        let bytes = [UInt8](salt)
        let ok = pw.withCString { ptr -> Bool in
            #if canImport(CommonCrypto)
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
        try checkFilePassword(password)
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
        catch { throw Problem("Incorrect File Password or damaged backup. Nothing was imported.") }
        defer { clear.resetBytes(in: 0..<clear.count) }
        do { return try parse(clear) }
        catch { throw Problem("The File Password is correct, but this version cannot read the backup contents. Nothing was imported. Keep the file.") }
    }
}

// Shared files are password backups whose contents also carry change marks.
extension Backup {
    static func salt(of file: Data) -> Data? {
        file.count >= magic.count + 60 && file.starts(with:magic) ? Data(file.dropFirst(magic.count).prefix(32)) : nil
    }
    static func sealShared(_ body: SharedBody,key: SymmetricKey,salt: Data) throws -> Data {
        let header = magic + salt
        return header + (try sealBytes(JSONEncoder().encode(body),key:key,aad:header))
    }
    static func openShared(_ file: Data,key: SymmetricKey) throws -> SharedBody {
        var clear = try decrypt(Data(file.dropFirst(magic.count+32)),key:key,aad:Data(file.prefix(magic.count+32)))
        defer { clear.resetBytes(in: 0..<clear.count) }
        var body = try JSONDecoder().decode(SharedBody.self,from:clear)
        body.accounts = try checked(body.accounts.map { $0.repaired() })
        return body
    }
}

func vaultKey(_ shared: SharedSecret, peer: Data) -> SymmetricKey {
    shared.hkdfDerivedSymmetricKey(using:SHA256.self,salt:peer,
        sharedInfo:Data("TouchOTP/device/1".utf8),outputByteCount:32)
}
