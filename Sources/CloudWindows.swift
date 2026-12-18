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
@MainActor private func waitForCloud() throws -> Bool {
    if Cloud.prepare() { return true }
    var done = false
    let poll = Timer(timeInterval:0.3,repeats:true) { _ in
        MainActor.assumeIsolated { if Cloud.prepare() { done = true; NSApp.stopModal() } }
    }
    RunLoop.main.add(poll,forMode:.modalPanel)
    let start = Date()
    runWindow(WaitingView(),NSSize(width:420,height:130),title:"iCloud",lifetime:90,secret:false,resizable:false) { event in
        if event.keyCode == 53 { NSApp.stopModal(); return nil }
        return event
    }
    poll.invalidate()
    if !done && Date().timeIntervalSince(start) >= 90 { throw Problem("iCloud is taking longer than usual. Check that this Mac is online, then try again.") }
    return done
}

@MainActor func setUpCloud() throws {
    guard Cloud.available else { throw Problem("Turn on iCloud Drive in System Settings → Apple Account → iCloud, then try again.") }
    guard try waitForCloud() else { return }
    var state: SyncState?
    let empty = Cloud.folder.files().isEmpty
    var shared = CloudKey.load()
    if let found = shared, !empty, try !Cloud.matches(found.password) { shared = nil }
    if let shared = shared {
        // Another Mac already shared the key. One click and a fingerprint is enough.
        let salt = empty ? shared.salt : try Cloud.unlock(shared.password).salt
        state = SyncState(password:shared.password,salt:salt)
        state?.key = try Backup.derive(shared.password,salt:salt).withUnsafeBytes { Data($0) }
    } else if empty && CloudKey.supported {
        let password = Sync.newPassword(), salt = Sync.newSalt()
        state = SyncState(password:password,salt:salt)
        state?.key = try Backup.derive(password,salt:salt).withUnsafeBytes { Data($0) }
    } else if empty {
        let form = Form("iCloud backup","This backup password locks your files before they reach iCloud. It is not your Apple password. Save it in your password manager now. You need it on your other Macs, or if you ever lose this one. Nobody can reset it.","Turn On")
        let password = form.field("Backup password",value:Sync.newPassword())
        defer { password.stringValue = "" }
        while form.ask() {
            do {
                try Backup.checkPassword(password.stringValue)
                let salt = Sync.newSalt()
                state = SyncState(password:password.stringValue,salt:salt)
                state?.key = try Backup.derive(password.stringValue,salt:salt).withUnsafeBytes { Data($0) }
                break
            } catch { notice("Choose a stronger password",error.localizedDescription) }
        }
    } else {
        let form = Form("Connect to iCloud","Another Mac already keeps TouchOTP in your iCloud Drive. Enter the TouchOTP backup password from that Mac: Settings → iCloud Backup & Sync → Show Backup Password. Accounts on both Macs are combined.","Connect")
        let password = form.field("Backup password",secret:true)
        defer { password.stringValue = "" }
        while form.ask() {
            do {
                let typed = password.stringValue.trimmed
                let match = try Cloud.unlock(typed)
                state = SyncState(password:typed,salt:match.salt)
                state?.key = match.key
                break
            } catch { notice("Could not connect",error.localizedDescription) }
        }
    }
    guard let ready = state else { return }
    try Session(create:true,reason:"Turn on iCloud for your TouchOTP vault").startSync(ready)
    try tellMoved(inside:true)
}

@MainActor func showCloudPassword() throws {
    guard let state = try Session(reason:"Show your TouchOTP backup password").sync else { Cloud.note(enabled:false); return }
    let form = Form("Backup password","This locks your TouchOTP files in iCloud Drive. It is not your Apple password. Your other Macs get it through iCloud Keychain, or you can type it there. Keep a copy in your password manager in case you ever lose access to your Apple account. Copy clears from the clipboard after 30 seconds.","Copy")
    let field = form.field("Backup password",value:state.password)
    (field as NSTextField).isEditable = false
    defer { field.stringValue = "" }
    if form.ask() { try Paste.put(state.password,.thisMac) }
}

@MainActor func turnOffCloud() throws {
    guard confirm("Turn off iCloud on this Mac?","Your accounts stay on this Mac. The encrypted files stay in iCloud Drive, but changes here no longer update them. You can connect again from Settings.","Turn Off") else { return }
    try Session(reason:"Turn off iCloud for your TouchOTP vault").stopSync()
}
