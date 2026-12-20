#if DEBUG
import CryptoKit
import Foundation

// Stand-ins for the Access PIN in tests and in the simulator. Never in a release build.

// A chip in memory: each key it made works only with its own PIN, and only in this chip. `asked` counts every try that reached it.
final class DemoChip: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [Data:(pin: String,key: P256.KeyAgreement.PrivateKey)] = [:]
    private var tries = 0
    struct Refused: Error {}
    var chip: PinChip {
        PinChip(make:{ pin in
            let key = P256.KeyAgreement.PrivateKey(), handle = Data((0..<16).map { _ in UInt8.random(in:0...255) })
            self.lock.withLock { self.keys[handle] = (pin,key) }
            return (handle,key.publicKey)
        },agree:{ handle,pin,peer in
            guard let held = self.lock.withLock({ self.tries += 1; return self.keys[handle] }), held.pin == pin else { throw Refused() }
            return try held.key.sharedSecretFromKeyAgreement(with:peer)
        })
    }
    var asked: Int { lock.withLock { tries } }
}

// A Keychain in memory, which outlives a visit as the real one does. `now` is its clock.
final class DemoPinStore: @unchecked Sendable {
    private let lock = NSLock()
    private var held: PinSeal?, count = PinTries(), time: TimeInterval = 1000, broken = false
    var seal: PinSeal? { get { lock.withLock { held } } set { lock.withLock { held = newValue } } }
    var tries: PinTries { get { lock.withLock { count } } set { lock.withLock { count = newValue } } }
    var now: TimeInterval { get { lock.withLock { time } } set { lock.withLock { time = newValue } } }
    // The count cannot be read, as when the Keychain gives no answer.
    var unreadable: Bool { get { lock.withLock { broken } } set { lock.withLock { broken = newValue } } }
    struct NoAnswer: Error {}
    var store: PinStore {
        PinStore(load:{ self.seal },save:{ self.seal = $0 },erase:{ self.seal = nil },tries:{
            if self.unreadable { throw NoAnswer() }
            return self.tries
        },keep:{ self.tries = $0 },clock:{ self.now })
    }
}

extension Demo {
    // -pin YES: an Access PIN is set, and this is it.
    static var pin: Bool { UserDefaults.standard.bool(forKey:"pin") }
    static let accessPin = "246810"
}
#endif
