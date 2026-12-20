import CryptoKit
import Foundation
import LocalAuthentication
import Security

// Somebody who has the phone and knows its passcode can add their own face in
// Settings, and the vault's key opens for every enrolled face. So the app
// remembers which enrollment it trusts, and asks for the Recovery Key when
// it changes. This check is in the app. It is not part of the key.

// What is remembered. Two separate things, because a new vault belongs to
// whoever makes it, and what is in iCloud does not.
struct FaceRecord: Codable, Equatable, Sendable {
    struct Shared: Codable, Equatable, Sendable {
        var face: Data
        var password: Data? = nil       // a fingerprint. nil: any password, as on first use
    }
    struct Wait: Codable, Equatable, Sendable { var face: Data, since: TimeInterval }
    var vault: Data                     // the enrollment that opens the vault on this phone
    var shared: Shared                  // the one that may take the password from iCloud Keychain untyped
    var wait: Wait? = nil               // a changed enrollment, without iCloud
    // What cannot be read is no first use. No enrollment fits it, so the password is asked for.
    static func read(_ saved: Data) -> FaceRecord {
        (try? JSONDecoder().decode(FaceRecord.self,from:saved)) ?? FaceRecord(vault:Data([0]),shared:Shared(face:Data([0])))
    }
}

// Where it comes from and where it is kept. Tests put their own in, so they
// never ask about a face and never touch the Keychain.
struct FaceStore: Sendable {
    // Changes whenever a face is added, removed or set up again. Asks nobody.
    // Empty when iOS gives none. Throws when Face ID cannot be used right now.
    var enrolled: @Sendable () throws -> Data
    var load: @Sendable () throws -> FaceRecord?
    var save: @Sendable (FaceRecord) -> Bool
    // Seconds, also while the phone sleeps. Starts again with the phone, and no setting moves it.
    var clock: @Sendable () -> TimeInterval = { TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW))/1e9 }
    // The same as enrolled, also while Face ID cannot be used, as after too many tries. nil: the system gives none.
    // Without it, enrolled. Only the Access PIN asks this, because it opens while Face ID is locked out.
    var glimpse: (@Sendable () -> Data?)? = nil
    #if TESTING
    static let live = FaceStore(enrolled:{ Data("the only face".utf8) },load:{ nil },save:{ _ in true })
    #else
    static let live = FaceStore(enrolled:{
        let ctx = LAContext()
        defer { ctx.invalidate() }
        var problem: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:&problem) else {
            throw problem.flatMap { LockProblem($0) } ?? .faceUnread
        }
        return ctx.domainState.biometry.stateHash ?? Data()     // only the faces, not a paired watch
    },load:FaceItem.load,save:FaceItem.save,glimpse:{
        let ctx = LAContext()
        defer { ctx.invalidate() }
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:nil)       // the state is empty before this, whatever it answers
        return ctx.domainState.biometry.stateHash
    })
    #endif
}

#if !TESTING
// In this phone's own Keychain: not in iCloud, not on a new phone. As far as is
// known it outlives the app when that is deleted. Apple does not promise it.
// There is no way to delete it here, because without it every face is trusted.
private enum FaceItem {
    private static let base: [CFString:Any] = [kSecClass:kSecClassGenericPassword,kSecAttrService:"com.rapidcrush.touchotp.face",
                                               kSecAttrAccount:"enrollment",kSecAttrSynchronizable:false,kSecUseDataProtectionKeychain:true]
    static let load: @Sendable () throws -> FaceRecord? = {
        var query = base, result: CFTypeRef?
        query[kSecReturnData] = true
        switch SecItemCopyMatching(query as CFDictionary,&result) {
        case errSecSuccess: return FaceRecord.read(result as? Data ?? Data())
        case errSecItemNotFound: return nil
        case let code: throw NSError(domain:NSOSStatusErrorDomain,code:Int(code))     // no answer is not "nothing"
        }
    }
    static let save: @Sendable (FaceRecord) -> Bool = { record in
        guard let data = try? JSONEncoder().encode(record) else { return false }
        var values: [CFString:Any] = [kSecValueData:data]
        values[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let code = SecItemUpdate(base as CFDictionary,values as CFDictionary)
        guard code == errSecItemNotFound else { return code == errSecSuccess }
        return SecItemAdd(base.merging(values) { $1 } as CFDictionary,nil) == errSecSuccess
    }
}
#endif

// The rules. Only a typed password moves a trust to another enrollment. The one
// exception is the hour for a vault without iCloud, which has no password.
final class FaceGuard: @unchecked Sendable {
    enum Verdict: Equatable { case known, asksPassword, waits(TimeInterval) }
    static let delay: TimeInterval = 3600
    static let wrong = "That is not the Recovery Key of these accounts. Nothing was changed."
    static let live = FaceGuard(.live)
    private let store: FaceStore, lock = NSLock()
    private var unsaved: FaceRecord?        // the Keychain refused it, so it holds until the app ends
    init(_ store: FaceStore) { self.store = store }

    // Right after Face ID said yes, with the vault open but not handed out.
    func opened(existed: Bool,syncs: Bool) throws -> Verdict {
        try lock.withLock {
            let now = try store.enrolled()
            guard var known = try record() else {       // the first use, or the first since an update
                if !now.isEmpty { keep(FaceRecord(vault:now,shared:.init(face:now))) }
                return .known
            }
            if !existed || known.vault == now {         // a new vault belongs to whoever makes it
                if known.vault != now || known.wait != nil { (known.vault,known.wait) = (now,nil); keep(known) }
                return .known
            }
            if syncs { return .asksPassword }
            // A clock behind the start means that the phone was restarted. Then the hour begins again.
            let time = store.clock()
            if let wait = known.wait, wait.face == now, wait.since <= time {
                let left = wait.since+Self.delay-time
                if left > 0 { return .waits(left) }
                (known.vault,known.wait) = (now,nil)
                keep(known)
                return .known
            }
            known.wait = .init(face:now,since:time)
            keep(known)
            return .waits(Self.delay)
        }
    }
    // Right after the Access PIN opened the vault. The PIN opens only after Face ID said no or could not ask, so
    // asking for the Recovery Key after it would protect nothing more: with iCloud a right PIN trusts the new faces,
    // as the Recovery Key does, but only for this vault, never for taking the Recovery Key from iCloud Keychain
    // untyped. Without iCloud the hour stays as it is, and the PIN moves nothing: the next Face ID after the hour does.
    // When the faces cannot be read at all, nothing is known to have changed, and the PIN alone opens. A record
    // that cannot be read throws, as it does after Face ID: that is no first use, and it opens nothing.
    func openedByPin(syncs: Bool) throws -> Verdict {
        try lock.withLock {
            // The record first: one that cannot be read stops the PIN as it stops Face ID, also when the faces cannot be read.
            let saved = try record()
            guard let now = store.glimpse.map({ $0() }) ?? (try? store.enrolled()), !now.isEmpty else {
                // The faces cannot be read now, as during a lockout. An hour that already began without iCloud still runs.
                guard !syncs, var known = saved, let wait = known.wait else { return .known }
                let time = store.clock()
                if wait.since <= time { let left = wait.since+Self.delay-time; return left > 0 ? .waits(left) : .known }
                known.wait = .init(face:wait.face,since:time)        // a restart: the hour begins again
                keep(known)
                return .waits(Self.delay)
            }
            guard var known = saved, known.vault != now else { return .known }
            if syncs {
                (known.vault,known.wait) = (now,nil)
                keep(known)
                return .known
            }
            let time = store.clock()
            if let wait = known.wait, wait.face == now, wait.since <= time {
                let left = wait.since+Self.delay-time
                return left > 0 ? .waits(left) : .known
            }
            known.wait = .init(face:now,since:time)
            keep(known)
            return .waits(Self.delay)
        }
    }
    // During a visit, before a sensitive page.
    func stillKnown() throws -> Bool {
        try lock.withLock { try record().map { try $0.vault == store.enrolled() } ?? true }
    }
    // Somebody typed the password of the vault on this phone.
    func proved(_ password: String) {
        lock.withLock {
            guard let now = try? store.enrolled() else { return }       // the next time asks again
            // Without an answer about what was trusted before, only this password is proven.
            var known = (try? record()) ?? FaceRecord(vault:now,shared:.init(face:now,password:Self.print(password)))
            (known.vault,known.wait) = (now,nil)
            trust(now,password,in:&known)
            keep(known)
        }
    }
    // May this password be taken from iCloud Keychain without anybody typing it?
    func mayTake(_ password: String) throws -> Bool {
        try lock.withLock { try record().map { try fits($0.shared,store.enrolled(),password) } ?? true }
    }
    // Somebody typed a password that opens files in iCloud. The same person may have put
    // those there, so this counts for that password and for no other.
    func typed(_ password: String) {
        lock.withLock {
            guard let now = try? store.enrolled(), var known = try? record(), !fits(known.shared,now,password) else { return }
            trust(now,password,in:&known)
            keep(known)
        }
    }

    private func fits(_ shared: FaceRecord.Shared,_ now: Data,_ password: String) -> Bool {
        shared.face == now && (shared.password == nil || shared.password == Self.print(password))
    }
    private func trust(_ now: Data,_ password: String,in known: inout FaceRecord) {
        if !fits(known.shared,now,password) { known.shared = .init(face:now,password:Self.print(password)) }
    }
    private static func print(_ password: String) -> Data { Data(SHA256.hash(data:Data(("TouchOTP/face/1"+password).utf8))) }
    private func record() throws -> FaceRecord? {
        if let waiting = unsaved { keep(waiting); return waiting }
        return try store.load()
    }
    private func keep(_ record: FaceRecord) { unsaved = store.save(record) ? nil : record }
}
