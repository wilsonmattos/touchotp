import AppKit
import CryptoKit
import SwiftUI

extension Cloud {
    // Ask ahead of time, so changes are already here when the vault opens.
    static func keepReady() {
        let work = DispatchQueue(label:"com.rapidcrush.touchotp.icloud",qos:.utility)
        let check: () -> Void = { work.async { if enabled { prepare() } } }
        check()
        Timer.scheduledTimer(withTimeInterval:30,repeats:true) { _ in check() }
        NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main) { _ in check() }
    }
}

private struct WaitingView: View {
    var body: some View {
        VStack(spacing:0) {
            WindowHeader(name:"iCloud",gear:false)
            HStack(spacing:14) {
                ProgressView().controlSize(.small)
                Text("Getting your accounts from iCloud…").font(.system(size:14))
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }.frame(width:420,height:130)
    }
}
// Shows a small window while iCloud catches up. False if the user closed it.
@MainActor func waitForCloud() throws -> Bool {
    if Cloud.prepare() && !Cloud.early(0) { return true }
    var done = false
    let start = Date()
    let poll = Timer(timeInterval:0.3,repeats:true) { _ in
        MainActor.assumeIsolated { if Cloud.prepare() && !Cloud.early(Date().timeIntervalSince(start)) { done = true; NSApp.stopModal() } }
    }
    RunLoop.main.add(poll,forMode:.modalPanel)
    runWindow(WaitingView(),NSSize(width:420,height:130),title:"iCloud",lifetime:90,secret:false,resizable:false) { event in
        if event.keyCode == 53 { NSApp.stopModal(); return nil }
        return event
    }
    poll.invalidate()
    if !done && Date().timeIntervalSince(start) >= 90 { throw Problem("iCloud is taking longer than usual. Check that this Mac is online, then try again.") }
    return done
}

// What turning iCloud on finds, once iCloud has caught up. Shared by Settings and by an empty vault.
enum CloudFinding: Equatable {
    case looking                    // iCloud is still bringing the files
    case driveOff                   // iCloud Drive is off on this Mac
    case slow                       // still bringing them after 90 seconds
    case fresh                      // nothing there yet: a new Recovery Key, shared through iCloud Keychain
    case choose                     // nothing there, and no iCloud Keychain: the person keeps the new key
    case shared                     // another Mac shared a Recovery Key that fits the files there
    case needsKey                   // files are there, and only a typed Recovery Key opens them
}
extension Cloud {
    static let driveOff = "Turn on iCloud Drive in System Settings → Apple Account → iCloud, then try again."
    static let slow = "iCloud is taking longer than usual. Check that this Mac is online, then try again."
    // Call once prepare() says the files are here.
    static func finding() throws -> CloudFinding {
        guard available else { return .driveOff }
        let empty = folder.files().isEmpty
        switch choose(CloudKey.all()).choice {
        case .take(let found): if try folder.files().allSatisfy({ salt($0) != found.salt }) || matches(found.password) { return .shared }
        case .wait, .ask: return .needsKey      // after waiting long enough, see early
        case .none, .replaced: break
        }
        if empty { return CloudKey.supported ? .fresh : .choose }
        return .needsKey
    }
    // Another Mac already shared the key. One click and a fingerprint is enough.
    static func sharedState() throws -> SyncState {
        guard let shared = sharedKey() else { throw Problem(CloudText.notNew) }
        var state = SyncState(password:shared.password,salt:shared.salt)
        state.key = try Backup.derive(shared.password,salt:shared.salt).withUnsafeBytes { Data($0) }
        return state
    }
    // A new Recovery Key: made here, or chosen by the person where iCloud Keychain cannot carry it.
    static func newState(_ password: String = Sync.newPassword()) throws -> SyncState {
        try Backup.checkRecoveryKey(password)
        let salt = Sync.newSalt()
        var state = SyncState(password:password,salt:salt)
        state.key = try Backup.derive(password,salt:salt).withUnsafeBytes { Data($0) }
        return state
    }
    // The Recovery Key typed on this Mac, checked against the files in iCloud. Throws an OldKey when it opens files and was
    // replaced. With no file that proves it, the person's word counts for one that iCloud Keychain has, see Cloud.answer.
    static func typedState(_ typed: String) throws -> SyncState {
        let password = typed.trimmed
        let match = try unlock(password)
        var state = SyncState(password:password,salt:match.salt)
        state.key = match.key
        return state
    }
}

// Get My Accounts from an empty vault: the question, Touch ID as Import asks, one save, and what came.
@MainActor private func offerAccounts(_ old: OldKey) {
    VisitLock.enter()
    defer { VisitLock.leave() }
    let born = VisitLock.epoch
    guard confirm(old.title,old.text("Mac",now:Date()),old.go,no:OldKey.stay), born == VisitLock.epoch else { return }
    do {
        let session = try Session(create:true,reason:"import accounts")
        guard born == VisitLock.epoch else { return }
        let result = try session.getOldAccounts(old).result
        notice(result.title,result.words("Mac"))
    } catch { if !isCancellation(error) { notice("TouchOTP",error.localizedDescription) } }
}

// From an empty vault. Settings has its own page for this (SettingsPages.swift).
@MainActor func setUpCloud() throws {
    guard Cloud.available else { throw Problem(Cloud.driveOff) }
    guard try waitForCloud() else { return }
    var state: SyncState?
    let finding = try Cloud.finding()
    switch finding {
    case .shared: state = try Cloud.sharedState()
    case .fresh: state = try Cloud.newState()
    case .choose:
        let form = Form("iCloud backup","This Recovery Key locks your files before they reach iCloud. It is not your Apple password. Save it in your password manager now. You need it on your other Macs, or if you ever lose this one. Nobody can reset it.","Turn On")
        let password = form.field("Recovery Key",value:Sync.newPassword())
        defer { password.stringValue = "" }
        while form.ask() {
            do { state = try Cloud.newState(password.stringValue); break }
            catch { notice("Choose a stronger Recovery Key",error.localizedDescription) }
        }
    case .needsKey:
        let form = Form("Connect to iCloud","Another Mac already keeps TouchOTP in your iCloud Drive. Enter the TouchOTP Recovery Key from that Mac: Settings → iCloud → Recovery Key. Accounts on both Macs are combined.","Connect")
        let password = form.field("Recovery Key",secret:true)
        defer { password.stringValue = "" }
        while form.ask() {
            do {
                // Empty, with a key that arrived meanwhile: the question's "choose Cancel and then Connect".
                let empty = password.stringValue.trimmed.isEmpty && Cloud.sharedKey() != nil
                state = try empty ? Cloud.sharedState() : Cloud.typedState(password.stringValue)
                break
            } catch let old as OldKey {
                // A key that was replaced does not connect. The form stays for the newer one.
                password.stringValue = ""
                offerAccounts(old)
            } catch { notice("Could not connect",error.localizedDescription) }
        }
    case .looking, .slow: throw Problem(Cloud.slow)
    case .driveOff: throw Problem(Cloud.driveOff)
    }
    guard let ready = state else { return }
    try Session(create:true,reason:"turn on iCloud").startSync(ready)
    if finding == .fresh || finding == .choose { CloudKey.shareChanged(ready) }        // beside one that was replaced
    // A key made here has not been saved anywhere yet. Settings says so until the person says it is.
    KeySaved.note(finding != .fresh && finding != .choose)
    try tellMoved(inside:true)
}
