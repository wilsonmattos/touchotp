import CryptoKit
import Foundation
import LocalAuthentication

// The questions only the phone can ask. Tests put their own answers here, so no
// Face ID prompt ever appears on somebody's screen.
struct DeviceCheck: Sendable {
    // Opens the vault file with the answer that was just given, without asking again.
    typealias Opener = @Sendable (URL) throws -> (bytes: Data?,envelope: DeviceFile,key: SymmetricKey)
    var name: @Sendable () -> String
    var face: @Sendable (_ reason: String) async throws -> Opener
    var passcode: @Sendable (_ reason: String) async throws -> Void

    static let live = DeviceCheck(name:{
        let ctx = LAContext()
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:nil)     // biometryType is empty before this
        return Device.unlockName(ctx.biometryType)
    },face:{ reason in
        let ctx = LAContext()
        ctx.localizedFallbackTitle = ""         // the key does not open with a passcode, so do not offer it
        ctx.touchIDAuthenticationAllowableReuseDuration = 0
        try await ask(ctx,.deviceOwnerAuthenticationWithBiometrics,reason)
        return { file in
            defer { ctx.invalidate() }
            return try DeviceVault.open(file,create:true,context:ctx)
        }
    },passcode:{ reason in
        let ctx = LAContext()
        defer { ctx.invalidate() }
        try await ask(ctx,.deviceOwnerAuthentication,reason)
    })
    private static func ask(_ ctx: LAContext,_ policy: LAPolicy,_ reason: String) async throws {
        var problem: NSError?
        guard ctx.canEvaluatePolicy(policy,error:&problem) else { throw problem ?? Problem("This \(Device.name) cannot check who is using it.") }
        // Canceled at a lock (AppModel.untilLock): the question leaves the screen, and whoever waits for it goes on at once.
        nonisolated(unsafe) let asking = ctx
        guard try await withTaskCancellationHandler(operation:{ try await ctx.evaluatePolicy(policy,localizedReason:reason) },onCancel:{ asking.invalidate() }) else { throw LockProblem.failed }
        if Task.isCancelled { throw LockProblem.canceled }
    }
}

extension LockProblem {
    // What iOS said, in our words. nil when it is about something else. The answer
    // can be wrapped inside an error of the key.
    init?(_ error: Error) {
        if let known = error as? LockProblem { self = known; return }
        if isCancellation(error) { self = .canceled; return }
        let e = error as NSError
        if e.domain == LAError.errorDomain, let code = LAError.Code(rawValue:e.code) {
            switch code {
            case .authenticationFailed: self = .failed; return
            case .biometryLockout: self = .lockedOut; return
            case .biometryNotEnrolled: self = .notEnrolled; return
            case .biometryNotAvailable: self = .turnedOff; return
            case .passcodeNotSet: self = .noPasscode; return
            // iOS could not ask, for example because the app was just leaving.
            case .userFallback, .notInteractive, .invalidContext: self = .canceled; return
            default: break
            }
        }
        // The phone was locked in that moment, so its keys were out of reach.
        if e.domain == NSOSStatusErrorDomain, e.code == Int(errSecInteractionNotAllowed) { self = .canceled; return }
        guard let inner = e.userInfo[NSUnderlyingErrorKey] as? Error else { return nil }
        self.init(inner)
    }
}

// The vault file on this phone, and the question that opens it.
final class DeviceVaultService: VaultService, @unchecked Sendable {
    static var usualFolder: URL { URL.applicationSupportDirectory.appendingPathComponent("TouchOTP",isDirectory:true) }
    let unlockName: String
    private let cloud: any CloudService, folder: URL, check: DeviceCheck, faces: FaceGuard
    private let pins: PinGuard?                 // nil: no Access PIN on this device
    private let share: ShareDevice?             // this device's sharing keys, which go with the vault. nil: no sharing here
    private let queue = DispatchQueue(label:"com.rapidcrush.touchotp.open",qos:.userInitiated)
    private let lock = NSLock()
    private weak var latest: PhoneVault?        // weak: dropping a visit has to drop its key
    init(cloud: any CloudService,folder: URL = DeviceVaultService.usualFolder,check: DeviceCheck = .live,faces: FaceGuard = .live,pins: PinGuard? = .live,
         share: ShareDevice? = ShareDevice.live) {
        self.faces = faces
        self.pins = pins
        self.share = share
        self.cloud = cloud; self.folder = folder; self.check = check
        unlockName = check.name()
    }
    private var file: URL { folder.appendingPathComponent("vault.v1") }
    var exists: Bool { FileManager.default.fileExists(atPath:file.path) }
    var canShare: Bool { share != nil }

    func open(_ reason: String) async throws -> any VaultSession {
        let opener: DeviceCheck.Opener
        do { opener = try await check.face(reason) } catch { throw LockProblem(error) ?? error }
        // The visit before this one may still wait for iCloud. It must not write
        // after the file has been read here.
        let earlier = await lock.withLock({ latest })?.retire()
        let (vault,existed) = try await away { () -> (PhoneVault,Bool) in
            let existed = self.exists
            return (try self.read(opener,after:earlier),existed)
        }
        lock.withLock { latest = vault }
        let syncs = await vault.syncing()
        return try handOut(vault,await ask({ try $0.opened(existed:existed,syncs:syncs) }))
    }
    private func handOut(_ vault: PhoneVault,_ verdict: FaceGuard.Verdict) throws -> PhoneVault {
        switch verdict {
        case .known: pins?.opened(); return vault
        case .asksPassword: throw FaceChanged(gate:PhoneGate(vault:vault,faces:faces,pins:pins))
        case .waits(let left): throw LockProblem.newFaceWaits(max(1,Int((left/60).rounded(.up))))
        }
    }

    // The Access PIN. Every guess goes through the chip of this device, and is counted before it does.
    var hasPin: Bool { pins != nil }
    func pinState() async -> PinState {
        guard let pins else { return .off }
        return (try? await away { pins.state(self.header()) }) ?? .off
    }
    func open(pin: String) async throws -> any VaultSession {
        guard let pins else { throw PinProblem.off }
        let (header,key) = try await away { () -> (Data,SymmetricKey) in
            guard let header = self.header() else { throw PinProblem.off }
            return (header,try pins.open(pin,header:header))
        }
        let earlier = await lock.withLock({ latest })?.retire()
        // The file is read again after the visit before was retired. It has to be the same vault.
        let vault: PhoneVault
        do {
            vault = try await away { try self.read({ file in
                let raw = try readLimited(file), envelope = try JSONDecoder().decode(DeviceFile.self,from:raw)
                guard envelope.header == header else { throw LockProblem.notNow }
                return (raw,envelope,key)
            },after:earlier) }
        } catch LockProblem.unopenable { throw LockProblem.notNow }        // never an offer to start again after a right PIN
        lock.withLock { latest = vault }
        // After the faces changed the PIN opens as the Recovery Key does, see FaceGuard.openedByPin. The hour without iCloud stays.
        let syncs = await vault.syncing()
        return try handOut(vault,await ask({ try $0.openedByPin(syncs:syncs) }))
    }
    func setPin(_ pin: String,for session: any VaultSession,while pass: StepPass = StepPass()) async throws {
        guard let pins else { throw Problem("An Access PIN is not available on this \(Device.name).") }
        if let problem = PinGuard.problem(pin) { throw Problem(problem) }
        guard let vault = session as? PhoneVault, lock.withLock({ latest === vault }) else { throw LockProblem.canceled }
        guard exists else { throw Problem("Add an account first. Then you can set an Access PIN.") }
        // The face or finger once more, so that whoever finds the app open cannot give it a PIN of their own.
        let opener: DeviceCheck.Opener
        do { opener = try await check.face("Set your Access PIN") } catch { throw LockProblem(error) ?? error }
        guard try await ask({ try $0.stillKnown() }) else { throw LockProblem.newFace }
        guard pass.holds else { throw LockProblem.canceled }        // locked while Face ID was asking: the key is not even read
        try await away {
            guard self.exists else { throw LockProblem.notNow }
            let (_,envelope,key) = try opener(self.file)
            try pass.run { try pins.set(pin,key:key,header:envelope.header) }
        }
    }
    func turnOffPin(while pass: StepPass = StepPass()) async throws {
        guard let pins else { return }
        try await away { try pass.run { try pins.turnOff() } }
    }
    // Of the vault file on the disk, read without a key. nil: there is none, or it cannot be read now.
    private func header() -> Data? { (try? readLimited(file)).flatMap { try? JSONDecoder().decode(DeviceFile.self,from:$0).header } }
    // The Keychain can be slow, and an odd answer from it must not open anything. It
    // says nothing about the vault either, so it must not offer to start again.
    private func ask<T>(_ question: @escaping (FaceGuard) throws -> T) async throws -> T {
        do { return try await away { try question(self.faces) } } catch { throw LockProblem(error) ?? .faceUnread }
    }
    func confirm(_ reason: String) async throws {
        do { _ = try await check.face(reason) } catch { throw LockProblem(error) ?? error }
        guard try await ask({ try $0.stillKnown() }) else { throw LockProblem.newFace }
    }
    func clearLockout() async throws {
        do { try await check.passcode("Make \(unlockName) work again") } catch { throw LockProblem(error) ?? error }
    }
    func setAside() async throws {
        _ = await lock.withLock({ latest })?.retire()
        try await away { try self.rename() }
        try? await away { try self.pins?.turnOff() }      // its PIN belongs to the vault that was set aside
        try? await away { try self.share?.forget() }      // and its sharing keys; a new vault forgets them in any case (read)
    }

    private func read(_ opener: DeviceCheck.Opener,after earlier: Task<Void,Never>?) throws -> PhoneVault {
        try offMain()
        try prepare()
        let existed = exists
        do {
            // A vault made where none was never takes the sharing keys that a vault before it left in the Keychain.
            if !existed { try share?.forget() }
            let (bytes,envelope,key) = try opener(file)
            return try PhoneVault(file:file,envelope:envelope,key:key,disk:bytes,cloud:cloud,after:earlier,share:share)
        } catch {
            if let problem = LockProblem(error) { throw problem }
            guard existed else { throw error }
            // A file that cannot be read right now is not a file of another phone.
            // Offering to start again would put good accounts out of reach.
            do { _ = try readLimited(file) } catch let trouble where !(trouble is Problem) {
                throw Problem("The saved accounts could not be read just now. Nothing was changed. Try again.")
            }
            throw Self.provesForeign(error) ? LockProblem.unopenable : .notNow
        }
    }
    // The file or its key is damaged, or belongs to another phone. Everything else
    // may be a moment's trouble with the key, and is never called hopeless.
    // Which of these a real iPhone gives is not known, so both offer the same ways out.
    private static func provesForeign(_ error: Error) -> Bool {
        if error is Problem || error is DecodingError { return true }
        if let crypto = error as? CryptoKitError {
            if case .underlyingCoreCryptoError = crypto { return false } else { return true }
        }
        let e = error as NSError
        switch e.domain {
        case "CryptoTokenKit": return [-3,-6,-8,-10].contains(e.code)       // damaged, not found, bad parameter, key invalidated
        case NSOSStatusErrorDomain: return [errSecParam,errSecItemNotFound,errSecDecode].contains(OSStatus(truncatingIfNeeded:e.code))
        default: return (e.userInfo[NSUnderlyingErrorKey] as? Error).map(provesForeign) ?? false
        }
    }
    private func prepare() throws {
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        // Only this phone can open the file, so a copy in a phone backup helps nobody.
        // Failing here must not stand between a person and the codes. The next visit tries again.
        var values = URLResourceValues(), marked = folder
        values.isExcludedFromBackup = true
        try? marked.setResourceValues(values)
    }
    private func rename() throws {
        try offMain()
        guard exists else { return }
        let files = FileManager.default
        var time = Int(Date().timeIntervalSince1970)
        func old(_ end: String = "") -> URL { folder.appendingPathComponent("vault.old-\(time)"+end) }
        while files.fileExists(atPath:old().path) { time += 1 }
        try files.moveItem(at:file,to:old())
        // The copy from before the last update and the deleted accounts belong to it, and the new vault has another key.
        for (name,end) in [("vault.previous","-previous"),("trash.v1","-trash"),("people.v1","-people")] {
            let each = folder.appendingPathComponent(name)
            if files.fileExists(atPath:each.path) { try? files.moveItem(at:each,to:old(end)) }
        }
    }
    private func away<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { next in queue.async { next.resume(with:Result(catching:work)) } }
    }
}

// The vault is open in here, and nobody gets it without its own password.
private struct PhoneGate: VaultGate {
    let vault: PhoneVault, faces: FaceGuard, pins: PinGuard?
    func enter(_ password: String) async throws -> any VaultSession {
        guard let own = await vault.backupPassword(), samePassword(password,own) else { throw Problem(FaceGuard.wrong) }
        faces.proved(own)
        pins?.opened()
        return vault
    }
}
