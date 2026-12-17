import CryptoKit
import Foundation

// The shared folder in iCloud Drive. iCloud only ever sees encrypted files.
// Nothing here may stop the vault from opening or saving: problems are noted
// for Settings and tried again at the next unlock or change.
enum Cloud {
    private static let on = "cloudOn", last = "cloudLast", trouble = "cloudTrouble"
    #if os(macOS) && !TESTING
    private static let drive = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs",isDirectory:true)
    #endif
    // TouchOTP's own iCloud space, which every TouchOTP app of this developer can
    // open by itself. It shows up in iCloud Drive as a TouchOTP folder. Builds
    // without Apple's profile have no such space and use a plain folder instead.
    #if !TESTING
    private static let lock = NSLock()
    private static var space: URL?
    #endif
    private static func container() -> URL? {
        #if TESTING
        guard let scratch = scratch else { fatalError("Set Cloud.scratch before using Cloud in a test.") }
        return scratchIsMissing ? nil : scratch
        #else
        lock.lock()
        defer { lock.unlock() }
        if space == nil {
            space = FileManager.default.url(forUbiquityContainerIdentifier:"iCloud.com.rapidcrush.touchotp")?.appendingPathComponent("Documents",isDirectory:true)
        }
        return space
        #endif
    }
    #if TESTING
    // Tests never see the real folder. Not compiled into any app.
    static var scratch: URL?
    static var scratchIsMissing = false
    #endif
    #if os(macOS) && !TESTING
    static var folder: SyncFolder { SyncFolder(url:container() ?? drive.appendingPathComponent("TouchOTP",isDirectory:true)) }
    static var available: Bool { container() != nil || FileManager.default.fileExists(atPath:drive.path) }
    #else
    // An iPhone has no second place to use. Without the container nothing is
    // listed and a write fails, so a backup that never left is never reported.
    static var folder: SyncFolder { SyncFolder(url:container() ?? URL(fileURLWithPath:"/dev/null/TouchOTP",isDirectory:true)) }
    static var available: Bool { container() != nil }
    #endif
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

    // A finished update clears it.
    static func note(problem: String) { UserDefaults.standard.set(problem,forKey:trouble) }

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
    // What iCloud has, this device's own file included. That one is newer than the vault when the vault
    // came back from an older copy, or when the trash beside it cannot be read.
    static func others(_ state: SyncState) -> [SharedBody] {
        // Give a late file two seconds. After that the vault opens without it.
        let limit = Date().addingTimeInterval(2)
        while !prepare() || away(folder.file(state.device)), Date() < limit { usleep(100_000) }
        return folder.files().filter { FileManager.default.isReadableFile(atPath:$0.path) && !missing($0) }.compactMap { url in
            guard let data = try? readLimited(url), let salt = Backup.salt(of:data), let k = try? key(state,salt) else { return nil }
            return try? Backup.openShared(data,key:k)
        }
    }
    // An older local copy is still worth reading; a placeholder is not.
    private static func missing(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys:[.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus) == .notDownloaded
    }
    // iCloud has this device's own file, but not here. Asks for it. Older systems leave a placeholder.
    static func away(_ own: URL) -> Bool {
        let files = FileManager.default, hidden = own.deletingLastPathComponent().appendingPathComponent("."+own.lastPathComponent+".icloud")
        guard missing(own) || !files.fileExists(atPath:own.path) && files.fileExists(atPath:hidden.path) else { return false }
        try? files.startDownloadingUbiquitousItem(at:own)
        return true
    }
    static let waiting = "iCloud is still downloading this device's own TouchOTP file. Your changes are saved here and are sent after that."
    static let behind = "iCloud has newer changes from this device. They are combined with your accounts the next time you unlock TouchOTP."
    private static func own(_ state: SyncState) -> SharedBody? {
        let mine = folder.file(state.device)
        guard !missing(mine), let data = try? readLimited(mine), Backup.salt(of:data) == state.salt, let secret = try? key(state,state.salt) else { return nil }
        return try? Backup.openShared(data,key:secret)
    }
    // Whether this device's own file has exactly this. One that cannot be read right now proves
    // nothing, so the answer is no and it is written again.
    static func holds(_ vault: VaultBody) -> Bool { vault.sync.flatMap(own).map { $0 == vault.shared } ?? false }
    // Does nothing without sync.
    //
    // Never writes over a file of its own that knows more than this vault: it may be the last place
    // that has a deleted account. The next visit reads it, combines both and sends the result. A file
    // that is not there, or that nobody can open, holds nothing up.
    static func push(_ vault: VaultBody) {
        guard let state = vault.sync, let body = vault.shared else { return }
        if away(folder.file(state.device)) { note(problem:waiting); return }
        if let there = own(state), !Sync.covers(body,there) { note(problem:behind); return }
        do {
            let secret = try key(state,state.salt)
            let data = try Backup.sealShared(body,key:secret,salt:state.salt)
            // The daily copies leave the trash out. In one made on day 30 a deleted key would stay for another month.
            let daily = body.trash.isEmpty ? data : try Backup.sealShared(SharedBody(accounts:body.accounts,marks:body.marks,gone:body.gone),key:secret,salt:state.salt)
            try FileManager.default.createDirectory(at:folder.url,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let target = folder.file(state.device)
            try data.write(to:target,options:.atomic)
            guard try readLimited(target) == data else { throw Problem("The iCloud copy could not be verified.") }
            try folder.keepDaily(daily,state.device)
            UserDefaults.standard.set(Date(),forKey:last)
            UserDefaults.standard.removeObject(forKey:trouble)
        } catch { note(problem:error.localizedDescription) }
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
