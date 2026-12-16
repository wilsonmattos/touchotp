import AppKit
import CryptoKit
import SwiftUI

// The shared folder in iCloud Drive. iCloud only ever sees encrypted files.
// Nothing here may stop the vault from opening or saving: problems are noted
// for Settings and tried again at the next unlock or change.
enum Cloud {
    private static let on = "cloudOn", last = "cloudLast", trouble = "cloudTrouble"
    private static let drive = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs",isDirectory:true)
    // TouchOTP's own iCloud space, which every TouchOTP app of this developer can
    // open by itself. It shows up in iCloud Drive as a TouchOTP folder. Builds
    // without Apple's profile have no such space and use a plain folder instead.
    private static let lock = NSLock()
    private static var space: URL?
    private static func container() -> URL? {
        lock.lock()
        defer { lock.unlock() }
        if space == nil {
            space = FileManager.default.url(forUbiquityContainerIdentifier:"iCloud.com.rapidcrush.touchotp")?.appendingPathComponent("Documents",isDirectory:true)
        }
        return space
    }
    static var folder: SyncFolder { SyncFolder(url:container() ?? drive.appendingPathComponent("TouchOTP",isDirectory:true)) }
    static var available: Bool { container() != nil || FileManager.default.fileExists(atPath:drive.path) }
    static func hasOwnFile(_ state: SyncState) -> Bool { FileManager.default.fileExists(atPath:folder.file(state.device).path) }
    // Only for Settings, which cannot look inside the locked vault.
    static var enabled: Bool { UserDefaults.standard.bool(forKey:on) }
    static var updated: Date? { UserDefaults.standard.object(forKey:last) as? Date }
    static var problem: String? { UserDefaults.standard.string(forKey:trouble) }
    // This Mac is not connected, but another one has left something to connect to.
    static var found: Bool { !enabled && available && (CloudKey.load() != nil || !folder.files().isEmpty) }
    static func note(enabled: Bool) {
        UserDefaults.standard.set(enabled,forKey:on)
        if !enabled { for k in [last,trouble] { UserDefaults.standard.removeObject(forKey:k) } }
    }

    private static func key(_ state: SyncState,_ salt: Data) throws -> SymmetricKey {
        if salt == state.salt, let saved = state.key { return SymmetricKey(data:saved) }
        return try Backup.derive(state.password,salt:salt)
    }
    // iCloud downloads on demand, usually in under a second. Ask for anything that
    // is missing or out of date, and say whether the newest copy is here.
    private static func ready(_ url: URL) -> Bool {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let status = try? fresh.resourceValues(forKeys:[.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
        guard let status = status, status != .current else { return true }
        try? FileManager.default.startDownloadingUbiquitousItem(at:url)
        return false
    }
    @discardableResult static func prepare() -> Bool { folder.files().map(ready).allSatisfy { $0 } }
    // Ask ahead of time, so changes are already here when the vault opens.
    static func keepReady() {
        let work = DispatchQueue(label:"com.rapidcrush.touchotp.icloud",qos:.utility)
        let check: () -> Void = { work.async { if enabled { prepare() } } }
        check()
        Timer.scheduledTimer(withTimeInterval:30,repeats:true) { _ in check() }
        NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main) { _ in check() }
    }
    static func others(_ state: SyncState) -> [SharedBody] {
        let mine = folder.file(state.device).lastPathComponent
        // Give a late file two seconds. After that the vault opens without it.
        let limit = Date().addingTimeInterval(2)
        while !prepare() && Date() < limit { usleep(100_000) }
        return folder.files().filter { $0.lastPathComponent != mine && FileManager.default.isReadableFile(atPath:$0.path) && !missing($0) }.compactMap { url in
            guard let data = try? readLimited(url), let salt = Backup.salt(of:data), let k = try? key(state,salt) else { return nil }
            return try? Backup.openShared(data,key:k)
        }
    }
    // An older local copy is still worth reading; a placeholder is not.
    private static func missing(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys:[.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus) == .notDownloaded
    }
    static func push(_ accounts: [Account],_ state: SyncState) {
        do {
            let body = SharedBody(accounts:accounts,marks:state.marks,gone:state.gone)
            let data = try Backup.sealShared(body,key:key(state,state.salt),salt:state.salt)
            try FileManager.default.createDirectory(at:folder.url,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let target = folder.file(state.device)
            try data.write(to:target,options:.atomic)
            guard try readLimited(target) == data else { throw Problem("The iCloud copy could not be verified.") }
            try folder.keepDaily(data,state.device)
            UserDefaults.standard.set(Date(),forKey:last)
            UserDefaults.standard.removeObject(forKey:trouble)
        } catch { UserDefaults.standard.set(error.localizedDescription,forKey:trouble) }
    }
    // False means wrong password. Files still downloading are a different problem.
    static func matches(_ password: String) throws -> Bool {
        guard folder.files().allSatisfy({ ready($0) }) else { throw Problem("iCloud is still downloading your TouchOTP files. Try again in a minute.") }
        return (try? unlock(password)) != nil
    }
    // Find what this password opens. Used once, when a Mac joins.
    static func unlock(_ password: String) throws -> (salt: Data,key: Data,bodies: [SharedBody]) {
        let files = folder.files()
        guard files.allSatisfy({ ready($0) }) else { throw Problem("iCloud is still downloading your TouchOTP files. Try again in a minute.") }
        var found: (Data,Data)?, bodies: [SharedBody] = []
        for url in files {
            guard let data = try? readLimited(url), let salt = Backup.salt(of:data) else { continue }
            let k = try Backup.derive(password,salt:salt)
            guard let body = try? Backup.openShared(data,key:k) else { continue }
            bodies.append(body)
            found = found ?? (salt,k.withUnsafeBytes { Data($0) })
        }
        guard let match = found else { throw Problem("That password does not open the files in iCloud Drive → TouchOTP. Nothing was changed.") }
        return (match.0,match.1,bodies)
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
}

@MainActor func showCloudPassword() throws {
    guard let state = try Session(reason:"Show your TouchOTP backup password").sync else { Cloud.note(enabled:false); return }
    let form = Form("Backup password","This locks your TouchOTP files in iCloud Drive. It is not your Apple password. Your other Macs get it through iCloud Keychain, or you can type it there. Keep a copy in your password manager in case you ever lose access to your Apple account. Copy clears from the clipboard after 30 seconds.","Copy")
    let field = form.field("Backup password",value:state.password)
    (field as NSTextField).isEditable = false
    defer { field.stringValue = "" }
    if form.ask() { try Paste.put(state.password) }
}

@MainActor func turnOffCloud() throws {
    guard confirm("Turn off iCloud on this Mac?","Your accounts stay on this Mac. The encrypted files stay in iCloud Drive, but changes here no longer update them. You can connect again from Settings.","Turn Off") else { return }
    try Session(reason:"Turn off iCloud for your TouchOTP vault").stopSync()
}
