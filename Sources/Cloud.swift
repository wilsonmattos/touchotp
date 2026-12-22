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
    static var found: Bool { !enabled && available && (!folder.files().isEmpty || ![.none,.replaced].contains(choose(CloudKey.all()).choice)) }
    static func note(enabled: Bool) {
        UserDefaults.standard.set(enabled,forKey:on)
        if !enabled { for k in [last,trouble] { UserDefaults.standard.removeObject(forKey:k) } }
        note(asks:nil)
        UserDefaults.standard.removeObject(forKey:emptyKey)
        if enabled { note(gone:false); note(erasing:false) }
    }

    // A finished update clears it.
    static func note(problem: String) { UserDefaults.standard.set(problem,forKey:trouble) }

    // A file with an earlier salt may be locked with a Recovery Key that this one replaced.
    static func key(_ state: SyncState,_ salt: Data) throws -> SymmetricKey {
        if salt == state.salt, let saved = state.key { return SymmetricKey(data:saved) }
        if let old = state.earlier?.first(where:{ $0.salt == salt }) { return SymmetricKey(data:old.key) }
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
    // Also while it is still locked with a Recovery Key that this one replaced: it may know more all the same.
    private static func own(_ state: SyncState) -> (body: SharedBody,salt: Data)? {
        let mine = folder.file(state.device)
        guard !missing(mine), let data = try? readLimited(mine), let salt = Backup.salt(of:data), state.knows(salt), let secret = try? key(state,salt),
              let body = try? Backup.openShared(data,key:secret) else { return nil }
        return (body,salt)
    }
    // Whether this device's own file has exactly this, locked with the Recovery Key it has now. One that
    // cannot be read right now proves nothing, so the answer is no and it is written again.
    static func holds(_ vault: VaultBody) -> Bool { vault.sync.flatMap { state in own(state).map { $0.salt == state.salt && $0.body == vault.shared } } ?? false }
    // Does nothing without sync.
    //
    // Never writes over a file of its own that knows more than this vault: it may be the last place
    // that has a deleted account. The next visit reads it, combines both and sends the result. A file
    // that is not there, or that nobody can open, holds nothing up.
    //
    // `leaving`: Turn Off. The file says, as its last word, that iCloud is off here, and no daily copy is made.
    static func push(_ vault: VaultBody,leaving: Bool = false) {
        guard let state = vault.sync, var body = vault.shared else { return }
        if away(folder.file(state.device)) { note(problem:waiting); return }
        if let stop = held(state) { note(problem:stop); return }
        if let there = own(state), !Sync.covers(body,there.body) { note(problem:behind); return }
        do {
            let secret = try key(state,state.salt)
            try FileManager.default.createDirectory(at:folder.url,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let target = folder.file(state.device), before = (try? readLimited(target)).flatMap(Backup.salt)
            // After a change of the Recovery Key: the note for the other devices first, then this device's daily
            // copies, then its own file. The vault holds both keys, so every file stays readable here throughout.
            try noteChanges(state)
            try reseal(state,secret)
            body.off = leaving
            let data = try Backup.sealShared(body,key:secret,salt:state.salt)
            // The daily copies leave the trash out. In one made on day 30 a deleted key would stay for another month.
            let daily = body.trash.isEmpty && !leaving ? data : try Backup.sealShared(SharedBody(accounts:body.accounts,marks:body.marks,gone:body.gone),key:secret,salt:state.salt)
            if before == nil || before == state.salt {
                try data.write(to:target,options:.atomic)
                guard try readLimited(target) == data else { throw Problem("The iCloud copy could not be verified.") }
            } else { try folder.replace(data,at:target) }       // it is locked with an earlier key: never neither
            if !leaving { try folder.keepDaily(daily,state.device) }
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
        let aside = setAside().salts         // a late file with a key that a Start Over set aside is no key to connect to
        let past = past(CloudKey.all())
        var old = false                      // it opens only what was locked with a key that was replaced
        for url in files {
            guard let data = try? readLimited(url), let salt = Backup.salt(of:data), !aside.contains(salt) else { continue }
            let k = try Backup.derive(password,salt:salt)
            guard let body = try? Backup.openShared(data,key:k) else { continue }
            if replaced(salt,past,key:{ k }) == true { old = true; continue }
            bodies.append(body)
            found = found ?? (salt,k.withUnsafeBytes { Data($0) })
        }
        guard let match = found else {
            if try old || wasReplaced(password,past) { throw Problem(CloudText.replaced) }
            throw Problem("That Recovery Key does not open the files in iCloud Drive → TouchOTP. Nothing was changed.")
        }
        return (match.0,match.1,bodies)
    }
}

// MARK: Change Recovery Key, Start Over in iCloud and Delete the iCloud Copy. Design/SYNC.md says why each step is where it is.

// A device file in iCloud, for the screens: its name and when it last changed, never what is in it.
struct CloudDevice: Identifiable, Equatable, Sendable {
    var file: String                    // TouchOTP-1A2B3C4D.touchotp
    var changed: Date?                  // nil: not on this device yet
    var name: String? = nil             // from its own file. nil: an earlier version wrote it, or this device cannot open it
    var off = false                     // its file says that it turned iCloud off
    var isThis = false
    var id: String { file }
    var short: String { String(file.dropFirst(9).prefix(8)) }
    var shownName: String { name ?? "Another device" }
}
// One of this device's daily copies in iCloud, by its day. Names only: what is in it is read when it is opened.
struct DailyCopy: Identifiable, Equatable, Sendable {
    var file: String                    // TouchOTP-1A2B3C4D-2026-12-20.touchotp
    var day: String                     // 2026-12-20, the day on the device that wrote it
    var id: String { file }
    // The day as a date at midnight UTC, so it is shown as the same day in every time zone. Show it with a UTC formatter.
    var date: Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier:"en_US_POSIX")
        f.calendar = Calendar(identifier:.gregorian)
        f.timeZone = TimeZone(identifier:"UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from:day)
    }
    var shown: String {
        guard let date = date else { return day }
        let f = DateFormatter()
        f.locale = Locale(identifier:"en_US")
        f.timeZone = TimeZone(identifier:"UTC")
        f.dateStyle = .long
        f.timeStyle = .none
        return f.string(from:date)
    }
}
// Before Delete the iCloud Copy: what still needs it. Delete waits until nothing does.
struct EraseCheck: Equatable, Sendable {
    var devices: [CloudDevice] = []     // other devices that may still use iCloud
    var problem: String? = nil          // iCloud cannot tell right now
    var mayErase: Bool { devices.isEmpty && problem == nil }
}
// What Delete the iCloud Copy erased, and what it could not.
struct Erased: Equatable, Sendable {
    var devices = 0, copies = 0, folders = 0, others = 0
    var left = 0                        // entries still in iCloud. Then the Recovery Key stays in iCloud Keychain too
    var keys = 0, keysLeft = 0          // Recovery Keys removed from iCloud Keychain, and those that could not be
    // Nothing is left in iCloud, and no Recovery Key in iCloud Keychain. Until then Settings offers Delete the Rest.
    var finished: Bool { left == 0 && keysLeft == 0 }
    var words: String {
        func count(_ n: Int,_ one: String,_ many: String) -> String? { n == 0 ? nil : n == 1 ? "1 \(one)" : "\(n) \(many)" }
        let parts = [count(devices,"device file","device files"),count(copies,"daily copy","daily copies"),
                     count(folders,"Set Aside folder","Set Aside folders"),count(others,"other file","other files")].compactMap { $0 }
        var said = parts.isEmpty ? "There was nothing in iCloud to erase." : "Erased from iCloud: "+(parts.count == 1 ? parts[0] : parts.dropLast().joined(separator:", ")+" and "+parts.last!)+"."
        if left > 0 { said += left == 1 ? " 1 entry could not be erased." : " \(left) entries could not be erased." }
        if keys > 0 { said += keys == 1 ? " The Recovery Key was removed from iCloud Keychain." : " \(keys) Recovery Keys were removed from iCloud Keychain." }
        if keysLeft > 0 { said += " The Recovery Key could not be removed from iCloud Keychain." }
        return said
    }
}

enum CloudText {
    static let startedOver = "TouchOTP in iCloud was started over on another device, with a new Recovery Key. Nothing was erased. Enter the new Recovery Key to connect. Until then your changes stay on this device."
    static let asideWaits = "iCloud is still downloading this device's file that was set aside. Your changes are saved here and are sent after that."
    static let gathering = "iCloud is still bringing the files of your other devices. Your changes are saved here and are sent after that."
    static let changed = "The Recovery Key was changed on another device. Enter the new one to share accounts with it again. Your accounts here are kept."
    static let stillOld = "A device still uses the Recovery Key that was set aside. Open TouchOTP there and enter the new Recovery Key."
    static let stillUsed = "Another device still uses iCloud. Turn iCloud off there first, or remove it here. Nothing was erased."
    static let downloading = "iCloud is still downloading your TouchOTP files. Try again in a minute."
    static let notAside = "Some TouchOTP files in iCloud could not be set aside. Nothing was erased. Try again."
    // After a Start Over that did not finish. `folder`: where the files are that could not go back, see Cloud.putBack.
    static func notPutBack(_ folder: String) -> String {
        "Some TouchOTP files had to stay in the folder “\(folder)” in iCloud: leave it there, nothing was erased, and try Start Over again."
    }
    static let unreachable = "iCloud could not be reached. Check that this device is online and that iCloud Drive is on."
    static let both = "Your Recovery Key was also changed on another device at the same time. TouchOTP uses that one now, on every device. Show it and save it."
    static let replaced = "This Recovery Key was replaced by a newer one. Enter the newer one. Nothing was changed."
    static let notNew = "That Recovery Key does not open the newest TouchOTP files in iCloud. Enter the new one. Nothing was changed."
}

extension Cloud {
    private static let goneKey = "cloudGone", erasingKey = "cloudErasing", asksKey = "cloudAsks"
    // Off: the iCloud copy was deleted elsewhere, so iCloud was turned off here and the accounts were kept.
    static var gone: Bool { UserDefaults.standard.bool(forKey:goneKey) }
    // Off: Delete the iCloud Copy turned iCloud off here and has not erased everything yet.
    static var erasing: Bool { UserDefaults.standard.bool(forKey:erasingKey) }
    // On: the person is asked for a new Recovery Key. "changed" after Change Recovery Key on another device,
    // "over" after Start Over in iCloud there. Only for Settings, which cannot look inside the locked vault.
    static var asks: String? { UserDefaults.standard.string(forKey:asksKey) }
    static func note(gone: Bool) { UserDefaults.standard.set(gone ? true : nil,forKey:goneKey) }
    static func note(erasing: Bool) { UserDefaults.standard.set(erasing ? true : nil,forKey:erasingKey) }
    static func note(asks: String?) { UserDefaults.standard.set(asks,forKey:asksKey) }

    // The salt at the start of a file, without reading the rest. nil for a file that is not here or no file of ours.
    static func salt(_ url: URL) -> Data? {
        guard !missing(url), let handle = try? FileHandle(forReadingFrom:url) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount:Backup.magic.count+60)).flatMap(Backup.salt)
    }
    private static func here(_ url: URL) -> Bool { FileManager.default.fileExists(atPath:url.path) && !missing(url) }
    private static func fetch(_ url: URL) { try? FileManager.default.startDownloadingUbiquitousItem(at:url) }

    // What a Start Over set aside: the salts of the device files in there, and those of its device files
    // that are not on this device yet, by name.
    static func setAside() -> (salts: Set<Data>,waiting: Set<String>) {
        var salts: Set<Data> = [], waiting: Set<String> = []
        for folder in folder.asideFolders() {
            for raw in (try? FileManager.default.contentsOfDirectory(atPath:folder.path)) ?? [] {
                guard let name = SyncFolder.deviceFile(raw) else { continue }
                let url = folder.appendingPathComponent(name)
                guard here(url) else { fetch(url); waiting.insert(name); continue }
                if let salt = salt(url) { salts.insert(salt) }      // a file here that is no file of ours has none, and never will
            }
        }
        return (salts,waiting)
    }
    // Why this device must not read or write in iCloud right now. nil: it may.
    // - A Start Over on another device set its Recovery Key aside. The new iCloud belongs to a new key, and the
    //   two must never mix. The person enters the new key; until then the accounts here stay as they are.
    // - Its own file in such a folder is still on its way, so it cannot tell yet.
    // - It had sent its file, the file is gone, and no file of another device can be read: iCloud may still
    //   list files that were just erased with the iCloud copy. A removed device joins again once one can be read.
    static func held(_ state: SyncState) -> String? {
        let aside = setAside(), mine = folder.file(state.device)
        if aside.salts.contains(state.salt) { return CloudText.startedOver }
        // The same for a device that was away while its key was changed and then set aside: the note went along.
        if !aside.salts.isEmpty || !aside.waiting.isEmpty, let key = try? key(state,state.salt) {
            switch replaced(state.salt,past(CloudKey.all()),in:folder.asideFolders(),key:{ key }) {
            case true?: return CloudText.startedOver
            case nil: return CloudText.asideWaits
            case false?: break
            }
        }
        if aside.waiting.contains(mine.lastPathComponent) { return CloudText.asideWaits }
        guard updated != nil, !FileManager.default.fileExists(atPath:mine.path), !away(mine) else { return nil }
        let others = folder.files().filter { $0 != mine && here($0) }
        return others.contains { salt($0).map(state.knows) ?? false } ? nil : CloudText.gathering
    }
    // Whether the iCloud copy was deleted, with Delete the iCloud Copy on another device or in the iCloud
    // settings: this device had sent its file there, and no file of any device is left, not even in a folder
    // that was set aside. Never while iCloud cannot be reached or has not given its whole list.
    //
    // `listed`: iCloud's own whole list, as the iPhone has it. The Mac has none, and its folder can look empty for a
    // while right after signing in to iCloud again or while iCloud Drive is still listing. So on the Mac only the same
    // answer at a second look, at least ten minutes after the first, is believed. Until then nothing is written there.
    static let emptyWait = 600
    private static let emptyKey = "cloudEmptySince"
    static func copyGone(listed: Set<String>? = nil,complete: Bool = true,now: Int = Trash.now) -> Bool {
        guard available, complete, updated != nil else { return false }
        let top = folder.top()
        let empty = !top.contains { SyncFolder.deviceFile($0) != nil || $0.hasPrefix(SyncFolder.asidePrefix) } && !(listed ?? []).contains { SyncFolder.deviceFile($0) != nil }
        guard empty else { UserDefaults.standard.removeObject(forKey:emptyKey); return false }
        if listed != nil { return true }
        guard let first = UserDefaults.standard.object(forKey:emptyKey) as? Int, first <= now else { UserDefaults.standard.set(now,forKey:emptyKey); return false }
        return now-first >= emptyWait
    }

    // What the note of one Recovery Key says, from one look at it. `next`: the salt of the key that came after it. `sure`:
    // the note here is iCloud's newest, has left this device, and iCloud made no double of it. Only a sure note lets a
    // device forget the key before it, see settled.
    //
    // A note that is here and is not iCloud's newest is fetched and not read: it may be this device's own, which iCloud is
    // about to replace with another device's. Two devices that wrote it before iCloud had either one: iCloud keeps one in
    // its place and renames the other, such as "Keys/<salt> 2". The one in its place wins, on every device, because a
    // device that sees no double trusts it. So a double is never read, and is removed by a device whose note in the place
    // is iCloud's newest and has left it. `notes`: what iCloud's own list names in Keys, as the iPhone has it.
    struct NoteLook: Equatable { var next: Data?, sure = false }
    static func note(_ salt: Data,key: SymmetricKey,notes: Set<String> = []) -> NoteLook {
        let url = folder.note(salt), name = "Keys/"+url.lastPathComponent, fm = FileManager.default
        let doubles = self.doubles(name,notes)
        guard fm.fileExists(atPath:url.path), !missing(url) else {
            if notes.contains(name) || fm.fileExists(atPath:url.deletingLastPathComponent().appendingPathComponent("."+url.lastPathComponent+".icloud").path) { fetch(url) }
            return NoteLook()
        }
        let copy = noteCopy(url)
        guard copy != .older else { fetch(url); return NoteLook() }
        guard let data = try? readLimited(url), let next = KeyNote.open(data,key:key) else { return NoteLook() }
        // Sure only on iCloud's own word that it is the newest and has left. When iCloud says nothing of either, the note is
        // still read and followed, and is not sure: nothing is forgotten on it, and its doubles stay.
        let left = copy == .newest && sent(url) == true
        if left { for double in doubles { try? fm.removeItem(at:folder.url.appendingPathComponent(double)) } }
        return NoteLook(next:next,sure:left && doubles.isEmpty)
    }
    // The doubles that iCloud made of a note, here, hidden, or only in its list.
    private static func doubles(_ name: String,_ notes: Set<String>) -> [String] {
        var all = notes
        for each in (try? FileManager.default.contentsOfDirectory(atPath:folder.keys.path)) ?? [] {
            var plain = each[...]
            if plain.hasPrefix("."), plain.hasSuffix(".icloud") { plain = plain.dropFirst().dropLast(7) }
            if !plain.hasPrefix(".") { all.insert("Keys/"+plain) }
        }
        return all.filter { $0.count > name.count && $0.hasPrefix(name) }.sorted()
    }
    // What iCloud says of this copy of a note: its newest, an older one, or nothing. A folder that is not in iCloud at all,
    // such as a test's, has no other copy, so its files are the newest.
    private enum NoteCopy { case newest, older, unknown }
    private static func noteCopy(_ url: URL) -> NoteCopy {
        #if TESTING
        if let facts = noteFacts { return facts(url).current.map { $0 ? .newest : .older } ?? .unknown }
        #endif
        guard FileManager.default.isUbiquitousItem(at:url) else { return .newest }
        var fresh = url
        fresh.removeAllCachedResourceValues()
        switch try? fresh.resourceValues(forKeys:[.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus {
        case .some(.current): return .newest
        case .some(.downloaded), .some(.notDownloaded): return .older
        default: return .unknown
        }
    }
    // Whether a note written here has left this device. nil: iCloud does not say. Outside iCloud there is nothing to send.
    private static func sent(_ url: URL) -> Bool? {
        #if TESTING
        if let facts = noteFacts { return facts(url).sent }
        #endif
        guard FileManager.default.isUbiquitousItem(at:url) else { return true }
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let values = try? fresh.resourceValues(forKeys:[.ubiquitousItemIsUploadedKey,.ubiquitousItemIsUploadingKey])
        guard let uploaded = values?.ubiquitousItemIsUploaded else { return nil }
        return uploaded && values?.ubiquitousItemIsUploading != true
    }
    // Change Recovery Key, on another device: the salt of the key after this one, as the note sealed with this one says.
    // nil when there is no such note, or it is not here yet.
    static func next(_ state: SyncState,notes: Set<String> = []) -> Data? {
        guard let key = try? key(state,state.salt) else { return nil }
        if let next = note(state.salt,key:key,notes:notes).next { return next == state.salt ? nil : next }
        // Its folder can be one that did not go back after a Start Over.
        return folder.leftFolders().lazy.compactMap { try? readLimited($0.appendingPathComponent("Keys/"+SyncFolder.noteName(state.salt))) }
            .compactMap { KeyNote.open($0,key:key) }.first { $0 != state.salt }
    }
    // Two devices changed the same key at about the same time, and iCloud kept the note of the other one in its place. The
    // salt of that key, which this device takes in place of its own, so that both end with one. nil: no such note.
    static func lost(_ state: SyncState,notes: Set<String> = []) -> Data? {
        for old in state.earlier ?? [] where old.changedHere == true {
            if let next = note(old.salt,key:SymmetricKey(data:old.key),notes:notes).next, !state.knows(next) { return next }
        }
        return nil
    }
    // On the device that changed it, at every send until the old key goes: one note for each key it replaced.
    #if TESTING
    // Tests: another device writes its note between this device's look and its write.
    nonisolated(unsafe) static var beforeNote: ((URL) -> Void)?
    // Tests: what iCloud says about a key note here, which a scratch folder cannot say: whether this copy is iCloud's
    // newest, and whether it has left this device. See T-470.
    nonisolated(unsafe) static var noteFacts: ((URL) -> (current: Bool?,sent: Bool?))?      // nil: iCloud says nothing
    #endif
    private static func noteChanges(_ state: SyncState) throws {
        for old in state.earlier ?? [] where old.changedHere == true {
            let url = folder.note(old.salt), key = SymmetricKey(data:old.key)
            // A note that names another key is never overwritten: that one came first, and this device takes it, see lost.
            if let data = try? readLimited(url), KeyNote.open(data,key:key) != nil { continue }
            if FileManager.default.fileExists(atPath:url.deletingLastPathComponent().appendingPathComponent("."+url.lastPathComponent+".icloud").path) { fetch(url); continue }
            // Nor where iCloud already made a double of one: then a note is on its way to this place.
            let doubles = doubles("Keys/"+url.lastPathComponent,[])
            if !doubles.isEmpty { doubles.forEach { fetch(folder.url.appendingPathComponent($0)) }; continue }
            try FileManager.default.createDirectory(at:folder.keys,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            #if TESTING
            beforeNote?(url)
            #endif
            try place(KeyNote.seal(next:state.salt,key:key,salt:old.salt),at:url)
        }
    }
    // A new file that never replaces one that is there: written beside it under a name of its own, then renamed into
    // place in one step that fails when the place is taken (RENAME_EXCL). Then the one that is there wins, see lost.
    private static func place(_ data: Data,at url: URL) throws {
        let fm = FileManager.default, temporary = url.deletingLastPathComponent().appendingPathComponent(".new-"+UUID().uuidString)
        try data.write(to:temporary)
        defer { try? fm.removeItem(at:temporary) }
        guard renamex_np(temporary.path,url.path,UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { return }
            throw Problem("The note for your other devices could not be written.")
        }
    }
    // This device's daily copies that are locked with a key it replaced, each sealed again with this one.
    private static func reseal(_ state: SyncState,_ secret: SymmetricKey) throws {
        for url in folder.copies(state.device) {
            guard here(url) else { fetch(url); continue }
            guard let salt = salt(url), salt != state.salt, let old = state.earlier?.first(where:{ $0.salt == salt }),
                  let data = try? readLimited(url), let body = try? Backup.openShared(data,key:SymmetricKey(data:old.key)) else { continue }
            try folder.replace(Backup.sealShared(body,key:secret,salt:state.salt),at:url)
        }
    }
    // Whether the keys this one replaced are needed no more: this device's own file and daily copies are locked
    // with this one, and no device file in iCloud, also none that is still on its way, with one of them.
    static func settled(_ state: SyncState,listed: Set<String> = [],notes: Set<String> = []) -> Bool {
        let old = state.earlierSalts
        guard !old.isEmpty else { return true }
        guard salt(folder.file(state.device)) == state.salt else { return false }
        // A key changed here is settled only once its note names this key and is sure of itself (iCloud's newest, sent, no
        // double): another device may have changed it at the same time, iCloud may still put that device's note in the place,
        // and then this one has to take that key (lost) and needs the old one to read the note.
        for old in state.earlier ?? [] where old.changedHere == true {
            let look = note(old.salt,key:SymmetricKey(data:old.key),notes:notes)
            guard look.sure, look.next == state.salt else { return false }
        }
        for url in folder.copies(state.device) {
            guard here(url) else { return false }
            if let salt = salt(url), old.contains(salt) { return false }
        }
        // And only when every device file that iCloud lists, this device's own included and one only in iCloud's list too,
        // is here, opens, and is sealed with this device's key. A file sealed with a key that is not this device's shows
        // that another device changed the same key and may have won, whatever this device's note says: iCloud can call a
        // note sent and single before its rename reaches this device. Only the files prove that the two keys became one.
        guard let current = try? key(state,state.salt) else { return false }
        for name in Set(folder.top().compactMap(SyncFolder.deviceFile)).union(listed) {
            let url = folder.url.appendingPathComponent(name)
            guard here(url), salt(url) == state.salt, let data = try? readLimited(url), (try? Backup.openShared(data,key:current)) != nil else { return false }
        }
        return true
    }

    // Delete the iCloud Copy: the other devices that may still use iCloud. A device does not when its own file,
    // read just now, says that it turned iCloud off. One whose file is not here, or cannot be read with this
    // device's keys, still counts. So does one that is only in iCloud's list.
    static func eraseCheck(_ state: SyncState,listed: Set<String> = []) -> EraseCheck {
        guard available else { return EraseCheck(problem:CloudText.unreachable) }
        if let stop = held(state) { return EraseCheck(problem:stop) }
        let mine = folder.file(state.device).lastPathComponent
        var devices: [CloudDevice] = []
        for name in Set(folder.top().compactMap(SyncFolder.deviceFile)).union(listed).subtracting([mine]).sorted() {
            let url = folder.url.appendingPathComponent(name)
            guard here(url) else { fetch(url); devices.append(CloudDevice(file:name,changed:nil)); continue }
            if let data = try? readLimited(url), let salt = Backup.salt(of:data), let key = try? key(state,salt),
               let body = try? Backup.openShared(data,key:key), body.off { continue }
            devices.append(CloudDevice(file:name,changed:(try? FileManager.default.attributesOfItem(atPath:url.path))?[.modificationDate] as? Date))
        }
        return EraseCheck(devices:devices)
    }
    // Its file and its daily copies go from iCloud. What is on that device stays there, and it sends its
    // file again when it is used.
    static func remove(_ device: CloudDevice) throws {
        guard SyncFolder.deviceFile(device.file) == device.file, !device.file.hasPrefix(".") else { throw Problem("This is no TouchOTP device file.") }
        let fm = FileManager.default, url = folder.url.appendingPathComponent(device.file)
        for each in [url,folder.url.appendingPathComponent("."+device.file+".icloud")] where fm.fileExists(atPath:each.path) { try fm.removeItem(at:each) }
        let prefix = "TouchOTP-"+device.short+"-"
        for name in (try? fm.contentsOfDirectory(atPath:folder.history.path)) ?? [] where name.hasPrefix(prefix) || name.hasPrefix("."+prefix) {
            try fm.removeItem(at:folder.history.appendingPathComponent(name))
        }
    }
    // Everything in TouchOTP's folder in iCloud, also what a Start Over set aside and what this version does not
    // know. Only after this device turned iCloud off and the check before it found no other device that uses iCloud.
    // The device files go first, so that a device that comes back meanwhile finds no file of any device and stops.
    // Then the daily copies and the notes, the folders that were set aside, and the rest. Only when nothing is left,
    // the Recovery Keys in iCloud Keychain. Delete the Rest is the same, for whatever is left.
    static func eraseAll(forget: () -> (removed: Int,left: Int)) -> Erased {
        let fm = FileManager.default
        func rank(_ top: String) -> Int {
            SyncFolder.deviceFile(top) != nil ? 0 : ["History","Keys"].contains(top) ? 1 : top.hasPrefix(SyncFolder.asidePrefix) ? 2 : 3
        }
        func files(_ url: URL) -> Int {
            var folder: ObjCBool = false
            guard fm.fileExists(atPath:url.path,isDirectory:&folder), folder.boolValue else { return 1 }
            return (fm.enumerator(at:url,includingPropertiesForKeys:[.isDirectoryKey])?.allObjects as? [URL] ?? [])
                .filter { (try? $0.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) != true }.count
        }
        var erased = Erased()
        guard available else { erased.left = 1; return erased }
        for top in folder.top().sorted(by:{ (rank($0),$0) < (rank($1),$1) }) {
            let url = folder.url.appendingPathComponent(top)
            // A folder that could not be erased whole may have lost some of its files all the same. They count.
            let inside = files(url), whole = (try? fm.removeItem(at:url)) != nil
            let gone = whole ? inside : inside-(fm.fileExists(atPath:url.path) ? files(url) : 0)
            switch rank(top) {
            case 0: erased.devices += gone
            case 1 where top == "History": erased.copies += gone
            case 2: erased.folders += whole ? 1 : 0
            default: erased.others += gone
            }
        }
        erased.left = folder.top().count
        if erased.left == 0 { (erased.keys,erased.keysLeft) = forget() }
        // A Recovery Key that iCloud Keychain kept is not finished either: Delete the Rest tries again, also after a restart.
        if erased.finished { note(erasing:false) }
        return erased
    }
    // Start Over in iCloud: every device file at the top, the daily copies and the notes are moved, byte for
    // byte, into a folder of their own, the device files first. Only when every device file is here, so that
    // none arrives later at the top. When something cannot be moved, everything goes back (putBack) and it throws.
    @discardableResult static func setAsideAll() throws -> String? {
        guard available else { throw Problem(CloudText.unreachable) }
        let fm = FileManager.default, top = folder.top(), devices = top.filter { SyncFolder.deviceFile($0) != nil }
        guard !devices.contains(where:{ $0.hasPrefix(".") || !here(folder.url.appendingPathComponent($0)) }) else {
            devices.forEach { fetch(folder.url.appendingPathComponent(SyncFolder.deviceFile($0)!)) }
            throw Problem(CloudText.downloading)
        }
        let moving = devices.sorted()+["History","Keys"].filter(top.contains)
        guard !moving.isEmpty else { return nil }
        var name = SyncFolder.asideName(), n = 2
        while fm.fileExists(atPath:folder.url.appendingPathComponent(name).path) { name = SyncFolder.asideName()+" \(n)"; n += 1 }
        let aside = folder.url.appendingPathComponent(name,isDirectory:true)
        try fm.createDirectory(at:aside,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        do {
            for each in moving {
                try fm.moveItem(at:folder.url.appendingPathComponent(each),to:aside.appendingPathComponent(each))
                #if TESTING
                movedAside?(each)
                #endif
            }
        } catch { throw undone(Problem(CloudText.notAside),left:putBack(name)) }
        return name
    }
    #if TESTING
    // Tests: something happens right after this one was moved.
    nonisolated(unsafe) static var movedAside: ((String) -> Void)?
    nonisolated(unsafe) static var movedBack: ((String) -> Void)?         // and right after it was tried to go back
    #endif
    // A Start Over that did not finish: everything in its folder goes back to where it was, and the empty folder goes.
    // Never over a file that came to the top meanwhile: each move is one step that fails when the place is taken. What
    // cannot go back stays in the folder, byte for byte, and only the folder's name changes. Under its "Set Aside" name
    // every device of the old key would stop and ask for a new key that nobody has. If that fails too, the folder keeps
    // its name, and Start Over (or Turn On, with no device file at the top) is offered again.
    // The device files go last: a device that sees its own back goes on at once, and would make a new History or Keys in
    // the place of the one that is still to come.
    // Returns the name of the folder that something stayed in, nil when everything went back.
    @discardableResult static func putBack(_ name: String) -> String? {
        let aside = folder.url.appendingPathComponent(name,isDirectory:true)
        func move(_ from: URL,_ to: String) -> Bool { renamex_np(from.path,folder.url.appendingPathComponent(to).path,UInt32(RENAME_EXCL)) == 0 }
        let inside = (try? FileManager.default.contentsOfDirectory(atPath:aside.path)) ?? [], devices = inside.filter { SyncFolder.deviceFile($0) != nil }
        for each in inside.filter({ !devices.contains($0) }).sorted()+devices.sorted() {
            _ = move(aside.appendingPathComponent(each),each)
            #if TESTING
            movedBack?(each)
            #endif
        }
        if rmdir(aside.path) == 0 { return nil }
        let left = SyncFolder.leftPrefix+name.dropFirst(SyncFolder.asidePrefix.count)
        return move(aside,left) ? left : name
    }
    // What a Start Over that did not finish says: why, and also where files stayed, when some did.
    static func undone(_ why: Error,left: String?) -> Error {
        guard let left else { return why }
        // A cancel or a lock has no words of its own.
        let words = why is Problem || (why as NSError).domain == NSCocoaErrorDomain ? why.localizedDescription+" " : ""
        return Problem(words+CloudText.notPutBack(left))
    }
}

// MARK: A Recovery Key that was replaced never connects a device again. iCloud Keychain keeps every key, the first one first,
// and none has a date. So what iCloud Drive holds decides: the device files, and the notes of Change Recovery Key.
extension Cloud {
    // What iCloud shows of earlier keys, from one look.
    struct Past {
        var aside: Set<Data> = []       // locked a device file that a Start Over set aside: replaced
        var seen: Set<Data> = []        // keys that are known to exist: they lock a device file, or iCloud Keychain has them
        var stayed = false              // a device file could not go back after a Start Over
        var waiting = 0                 // set-aside device files that are not here yet
        var listed: Set<String> = []    // what iCloud's own list names of all this, as the iPhone has it
        var any = false                 // a note, or a folder of a Start Over: this iCloud had another key before
    }
    // `listed`: device files that were set aside, and notes, such as "Set Aside …/TouchOTP-….touchotp" and "Keys/…".
    static func past(_ shared: [CloudKey],listed: Set<String> = []) -> Past {
        let aside = setAside()
        let away = listed.filter { SyncFolder.deviceFile(($0 as NSString).lastPathComponent) != nil && $0.hasPrefix(SyncFolder.asidePrefix) && !here(folder.url.appendingPathComponent($0)) }
        away.forEach { fetch(folder.url.appendingPathComponent($0)) }
        let left = folder.leftFolders(), folders = folder.asideFolders()+left
        let stayed = left.flatMap { each in ((try? FileManager.default.contentsOfDirectory(atPath:each.path)) ?? []).filter { SyncFolder.deviceFile($0) == $0 }.compactMap { salt(each.appendingPathComponent($0)) } }
        let notes = (try? FileManager.default.contentsOfDirectory(atPath:folder.keys.path)) ?? []
        return Past(aside:aside.salts,seen:aside.salts.union(folder.files().compactMap(salt)).union(stayed).union(shared.map(\.salt)),
                    stayed:!stayed.isEmpty,waiting:max(aside.waiting.count,away.count),listed:listed,any:!folders.isEmpty || !listed.isEmpty || !notes.isEmpty)
    }
    // Whether another key took the place of the one with this salt: a Start Over set a file of it aside, or a note says so and
    // names a key that is known to exist. A note alone does not count: the device that wrote it may be lost, and with it the
    // only copy of the new key. nil: a note is there and not here yet. `key` is asked for only when there is a note.
    static func replaced(_ salt: Data,_ past: Past,in folders: [URL]? = nil,key: () throws -> SymmetricKey) -> Bool? {
        if past.aside.contains(salt) { return true }
        let name = SyncFolder.noteName(salt), fm = FileManager.default
        var late = false
        for each in folders ?? [folder.url]+folder.asideFolders()+folder.leftFolders() {
            let url = each.appendingPathComponent("Keys/"+name)
            guard here(url) else {
                if missing(url) || fm.fileExists(atPath:each.appendingPathComponent("Keys/."+name+".icloud").path) { fetch(url); late = true }
                continue
            }
            guard let data = try? readLimited(url) else { late = true; continue }
            if let next = successor(data,key), next != salt, past.seen.contains(next) { return true }
        }
        for name in past.listed where name.hasSuffix("Keys/"+SyncFolder.noteName(salt)) && !here(folder.url.appendingPathComponent(name)) {
            fetch(folder.url.appendingPathComponent(name))
            late = true
        }
        return late ? nil : false
    }
    // The key that a note names. Deriving a key takes a moment and Settings looks often, so each note is opened once.
    // Only salts are kept, never a key.
    private static let opened = NSLock()
    nonisolated(unsafe) private static var successors: [Data:Data] = [:]
    private static func successor(_ note: Data,_ key: () throws -> SymmetricKey) -> Data? {
        let mark = Data(SHA256.hash(data:note))
        if let known = opened.withLock({ successors[mark] }) { return known }
        guard let next = (try? key()).flatMap({ KeyNote.open(note,key:$0) }) else { return nil }
        opened.withLock { successors[mark] = next }
        return next
    }
    // A typed key that opens nothing at the top: whether it is one that was replaced, to say so.
    static func wasReplaced(_ password: String,_ past: Past) throws -> Bool {
        let aside = folder.asideFolders(), fm = FileManager.default
        for each in aside {
            for name in (try? fm.contentsOfDirectory(atPath:each.path)) ?? [] where SyncFolder.deviceFile(name) == name {
                guard let data = try? readLimited(each.appendingPathComponent(name)), let salt = Backup.salt(of:data) else { continue }
                if (try? Backup.openShared(data,key:Backup.derive(password,salt:salt))) != nil { return true }
            }
        }
        for each in [folder.url]+aside+folder.leftFolders() {
            for name in (try? fm.contentsOfDirectory(atPath:each.appendingPathComponent("Keys").path)) ?? [] {
                guard let data = try? readLimited(each.appendingPathComponent("Keys/"+name)), data.starts(with:KeyNote.magic) else { continue }
                let salt = Data(data.dropFirst(KeyNote.magic.count).prefix(32)), key = try Backup.derive(password,salt:salt)
                if KeyNote.open(data,key:key) != nil, replaced(salt,past,key:{ key }) == true { return true }
            }
        }
        return false
    }

    enum KeyChoice: Equatable {
        case none                       // iCloud Keychain has no key that fits the files at the top, or none at all
        case replaced                   // no device file at the top, and only keys that were replaced: a new copy may begin
        case wait                       // a set-aside file or a note is still on its way
        case ask                        // a key is there that no file proves, and this iCloud had another one before. Or its files stayed in a "Not Put Back" folder
        case take(CloudKey)
    }
    // Which Recovery Key from iCloud Keychain connects this device. One that opens a device file at the top, or, with no such
    // file, the only one there is in an iCloud that never had another. Everything else waits for a file or for the person.
    // `top`: the device files that count, the ones of this device left out. `good`: every key that was not replaced.
    static func choose(_ shared: [CloudKey],top: [URL] = folder.files(),listed: Set<String> = []) -> (choice: KeyChoice,good: [CloudKey]) {
        let past = past(shared,listed:listed)
        var good: [CloudKey] = [], late = past.waiting > 0
        for each in shared {
            switch replaced(each.salt,past,key:{ try Backup.derive(each.password,salt:each.salt) }) {
            case true?: continue
            case nil: late = true
            case false?: break
            }
            good.append(each)
        }
        if late { return (.wait,good) }
        let salts = top.map(salt), old = Set(shared.map(\.salt)).subtracting(good.map(\.salt)).union(past.aside)
        if let fits = good.first(where:{ salts.contains($0.salt) }) { return (.take(fits),good) }
        if salts.contains(where:{ $0.map { !old.contains($0) } ?? true }) { return (.none,good) }
        if salts.isEmpty, past.stayed { return (.ask,good) }        // Start Over is offered again, as its message says
        if good.isEmpty { return (salts.isEmpty && !shared.isEmpty ? .replaced : .none,good) }
        return (shared.count == 1 && !past.any && salts.isEmpty ? .take(good[0]) : .ask,good)
    }
}

// MARK: The Devices and Daily Backups pages. Reading only, except Cloud.remove above, which both Devices and Delete the iCloud
// Copy use. Design/SYNC.md, "Devices and daily backups".
extension Cloud {
    static let copyAway = "This daily backup is still on its way from iCloud. Try again in a minute."
    static let copyOldKey = "This daily backup is locked with a Recovery Key that this device no longer has. Nothing was changed."
    static let copyUnread = "This daily backup could not be read. Nothing was changed."

    // Every other device that has a file in iCloud, also one that is only in iCloud's own list (`listed`, as the iPhone has it).
    // Each with the name in its file and when that file last changed: a device writes it when it was opened and something had
    // changed anywhere. A file that is not here yet is asked for; it has no name until it arrives.
    static func devices(_ state: SyncState,listed: Set<String> = []) -> [CloudDevice] {
        let mine = folder.file(state.device).lastPathComponent, fm = FileManager.default
        var found: [CloudDevice] = []
        for name in Set(folder.top().compactMap(SyncFolder.deviceFile)).union(listed).subtracting([mine]) {
            let url = folder.url.appendingPathComponent(name)
            // A file that iCloud has not brought yet may still say when it changed.
            var device = CloudDevice(file:name,changed:(try? fm.attributesOfItem(atPath:url.path))?[.modificationDate] as? Date)
            guard here(url) else { fetch(url); found.append(device); continue }
            // Only with a key this vault has. A key it never had would cost a long derivation and open nothing.
            if let data = try? readLimited(url), let salt = Backup.salt(of:data), state.knows(salt), let key = try? key(state,salt),
               let body = try? Backup.openShared(data,key:key) {
                (device.name,device.off) = (body.name,body.off)
            }
            found.append(device)
        }
        return found.sorted { a,b in
            let names = a.shownName.localizedStandardCompare(b.shownName)
            return names == .orderedSame ? a.file < b.file : names == .orderedAscending
        }
    }
    // This device's own daily copies, the newest day first. There are at most 30, see SyncFolder.keepDaily.
    static func copies(_ state: SyncState) -> [DailyCopy] {
        let prefix = "TouchOTP-"+state.device.uuidString.prefix(8)+"-"
        return folder.copies(state.device).map(\.lastPathComponent).map { name in
            DailyCopy(file:name,day:String(name.dropFirst(prefix.count).prefix(10)))
        }.sorted { $0.day != $1.day ? $0.day > $1.day : $0.file > $1.file }
    }
    // The accounts in one of them, opened with the Recovery Key this vault holds or one it replaced. Throws a plain
    // sentence when the copy is not here yet or is locked with a key that this device no longer has.
    static func accounts(in copy: DailyCopy,_ state: SyncState) throws -> [Account] {
        // Only a copy of this device, by the name the list gave. Nothing else in the folder is read.
        guard let url = folder.copies(state.device).first(where:{ $0.lastPathComponent == copy.file }) else { throw Problem(copyUnread) }
        guard here(url) else { fetch(url); throw Problem(copyAway) }
        guard let data = try? readLimited(url), let salt = Backup.salt(of:data) else { throw Problem(copyUnread) }
        guard state.knows(salt), let key = try? key(state,salt) else { throw Problem(copyOldKey) }
        guard let body = try? Backup.openShared(data,key:key) else { throw Problem(copyUnread) }
        return body.accounts
    }
}
extension DailyCopy {
    // What a copy has that the list does not, by setup key as an import decides, without the keys, by name. A screen
    // that shows a day gets these, so it can never make a code.
    static func missing(_ copy: [Account],from live: [Account]) -> [Account] {
        let here = Set(live.map(\.token.key))
        var seen: Set<Data> = []
        return copy.filter { !here.contains($0.token.key) && seen.insert($0.token.key).inserted }.map { account in
            var plain = account
            plain.token = Token(key:Data())
            return plain
        }.sorted { a,b in
            let names = a.site.localizedStandardCompare(b.site)
            return names == .orderedSame ? a.username.localizedStandardCompare(b.username) == .orderedAscending : names == .orderedAscending
        }
    }
}

// The words of the Devices and Daily Backups pages, in one place for the iPhone, the Mac and the tests.
enum DataWords {
    static let devicesNote = "Remove a device only when you do not use it anymore."
    static let backupsNote = "One for each day with changes, the last 30. Open one to bring an account back."
    static let dayNote = "Touch an account to put it back into your list."
    static let noCopies = "There is no daily backup yet."
    static let allThere = "Every account in this backup is in your list."
    static let renamedNote = "Your other devices show it once they are connected."
    static func stop(_ device: String) -> String { "To stop syncing this \(device), turn iCloud off in Settings." }
    // The subtitle of another device's card.
    static func seen(_ device: CloudDevice,on here: String) -> String {
        if device.off { return "iCloud is off there" }
        return device.changed.map { "Last used \($0.formatted(date:.abbreviated,time:.omitted))" } ?? "Not on this \(here) yet"
    }
    // The question before Remove. What happens is what Delete the iCloud Copy's Remove does: see Cloud.remove.
    static func removeTitle(_ device: CloudDevice) -> String { "Remove \(device.shownName)?" }
    static func removeText(_ device: CloudDevice,now: Date = Date()) -> String {
        var first = "If you still use it, keep it."
        if device.off { first = "iCloud is off there." }
        else if let used = device.changed {
            let words = RelativeDateTimeFormatter()
            words.locale = Locale(identifier:"en_US")
            words.dateTimeStyle = .named
            first = "It was used \(words.localizedString(for:min(used,now),relativeTo:now)). " + first
        }
        return first+"\n\nIts file and its daily backups go from iCloud. Its accounts stay on it, and if TouchOTP opens there again with iCloud on, it joins again."
    }
}
