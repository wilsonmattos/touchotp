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
    static func note(problem: String?) { UserDefaults.standard.set(problem,forKey:trouble) }

    // A file with an earlier salt may be locked with a Recovery Key that this one replaced.
    static func key(_ state: SyncState,_ salt: Data) throws -> SymmetricKey {
        if salt == state.salt, let saved = state.key { return SymmetricKey(data:saved) }
        if let old = state.before.first(where:{ $0.salt == salt }) { return SymmetricKey(data:old.key) }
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
    // A file that never comes holds nothing up once its time is over, see Arrivals.
    @discardableResult static func prepare() -> Bool { folder.files().map { url in
        let newest = "newest "+url.lastPathComponent
        if ready(url) { looking.forget(newest); return true }
        return looking.wait(newest) == .never
    }.allSatisfy { $0 } }
    // What iCloud has, this device's own file included. That one is newer than the vault when the vault
    // came back from an older copy, or when the trash beside it cannot be read.
    static func others(_ state: SyncState) -> [SharedBody] {
        // Give a late file two seconds. After that the vault opens without it.
        let limit = Date().addingTimeInterval(2)
        while !prepare() || away(folder.file(state.device)), Date() < limit { usleep(100_000) }
        let files = folder.files().filter { FileManager.default.isReadableFile(atPath:$0.path) && !missing($0) }, mine = folder.file(state.device)
        looking.read = Dictionary(uniqueKeysWithValues:files.filter { $0.lastPathComponent != mine.lastPathComponent }.map { ($0.lastPathComponent,Arrivals.stamp($0)) })
        return files.compactMap { url in
            guard let data = try? readLimited(url), let salt = Backup.salt(of:data), let k = try? key(state,salt), var body = try? Backup.openShared(data,key:k) else { return nil }
            body.late = !state.counts(salt)
            return body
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
    static let ownNever = "iCloud has not brought the newest TouchOTP file of this device yet. Your changes are kept on this device, and are sent once it has come. If it never comes, turn iCloud off on this device and on again. An account that you changed meanwhile can then show the version from iCloud, so check it afterward."
    static let behind = "iCloud has newer changes from this device. They are combined with your accounts the next time you unlock TouchOTP."
    // This device's own file is not here, or iCloud has a newer copy of it than the one here: the vault and that one can both have
    // come back from an older copy, and the newer one may be the last place that has an account. However long it takes, nothing
    // is written over it and it is not erased. The same while it is here and the system cannot read it. What to say meanwhile.
    // nil: it is here, or there is none.
    static func unreadOwn(_ state: SyncState,_ view: Arrivals = looking) -> String? {
        let name = folder.file(state.device).lastPathComponent
        guard view.listed.contains(name) || folder.top().contains(where:{ SyncFolder.plain($0) == name }) else { return nil }
        var coming = view.look(name,newest:true)
        let unreadable = "unreadable "+name
        if coming == .here, !isReadable(folder.url.appendingPathComponent(name)) { coming = view.wait(unreadable) } else { view.forget(unreadable) }
        switch coming { case .here: return nil; case .late: return waiting; case .never: return ownNever }
    }
    // Whether its bytes can be read now, whatever they are. An empty one has nothing to read.
    static func isReadable(_ url: URL) -> Bool {
        (try? readLimited(url)) != nil || (try? FileManager.default.attributesOfItem(atPath:url.path))?[.size] as? Int == 0
    }
    // Also while it is still locked with a Recovery Key that this one replaced: it may know more all the same. `damaged`: it is
    // no file of ours, or its own key does not open it, so nobody can. One with a key that this vault never had: see held.
    private enum OwnFile { case none, damaged, newer, read(SharedBody,Data) }
    private static func own(_ state: SyncState) -> OwnFile {
        let mine = folder.file(state.device)
        guard !missing(mine), let data = try? readLimited(mine) else { return .none }
        guard let salt = Backup.salt(of:data), state.knows(salt), let secret = try? key(state,salt) else { return .damaged }
        do { return .read(try Backup.openShared(data,key:secret),salt) }
        catch is CryptoKitError { return .damaged }
        catch { return .newer }
    }
    // Whether this device's own file has exactly this, locked with the Recovery Key it has now. One that
    // cannot be read right now proves nothing, so the answer is no and it is written again.
    static func holds(_ vault: VaultBody) -> Bool { vault.sync.map { state in if case .read(let body,let salt) = own(state) { return salt == state.salt && body == vault.shared }; return false } ?? false }
    // Does nothing without sync.
    //
    // Never writes over a file of its own that knows more than this vault: it may be the last place
    // that has a deleted account. The next visit reads it, combines both and sends the result. A file
    // that is not there, or that nobody can open, holds nothing up. One with a key that this vault never had
    // does: the vault came back from an older copy, and the page asks for that key, see held.
    //
    // `leaving`: Turn Off. The file says, as its last word, that iCloud is off here, and no daily copy is made.
    static func push(_ vault: VaultBody,leaving: Bool = false,_ shared: [CloudKey] = CloudKey.all(),_ view: Arrivals = looking) {
        guard let state = vault.sync, var body = vault.shared else { return }
        if let unread = unreadOwn(state,view) { note(problem:unread); return }
        if let stop = held(state,shared,view) { note(problem:stop); return }
        switch own(state) {
        case .none, .damaged: break
        case .newer: note(problem:CloudText.newer); return
        // Locked with a key that is over: only what is missing here is read from it, so only that has to be here.
        case .read(let there,let salt): if state.counts(salt) ? !Sync.covers(body,there) : !Sync.missing(in:vault,from:there).isEmpty { note(problem:behind); return }
        }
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
    // False means that it does not connect. Files still downloading are a different problem.
    static func matches(_ password: String) throws -> Bool {
        do { _ = try unlock(password); return true } catch let late as Problem where late.localizedDescription == CloudText.downloading { throw late } catch { return false }
    }
    // Find what this password opens, on a Mac that joins, or on one that is connected with another key (`state`). Throws an
    // OldKey when it opens a file and was replaced.
    static func unlock(_ password: String,_ state: SyncState? = nil) throws -> (salt: Data,key: Data,bodies: [SharedBody]) {
        let shared = CloudKey.all()
        switch try answer([password],own:state.map { Own($0,past(shared,$0)) },shared) {
        case .opens(let state,let bodies): return (state.salt,state.key!,bodies)
        case .old(let old): throw old
        case .late: throw Problem(CloudText.downloading)
        case .replaced: throw Problem(CloudText.replaced)
        case .perhaps: throw Problem(CloudText.maybeReplaced)
        case .unproven: throw Problem(CloudText.unproven)
        case .wrong, .nothing: throw Problem(state == nil ? "That Recovery Key does not open the files in iCloud Drive → TouchOTP. Nothing was changed." : CloudText.notNew)
        }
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
    var stopped = false                 // a "Not Put Back" folder could not go, so nothing after it was erased
    var keys = 0, keysLeft = 0          // Recovery Keys removed from iCloud Keychain, and those that could not be
    // Nothing is left in iCloud, and no Recovery Key in iCloud Keychain. Until then Settings offers Delete the Rest.
    var finished: Bool { left == 0 && keysLeft == 0 }
    var words: String {
        if stopped { return "The folder Not Put Back could not be erased from iCloud, so nothing else was." }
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
    static let startedOver = "TouchOTP in iCloud was started over on another device, with a new Recovery Key. Nothing was erased. Enter the new Recovery Key to connect. If no other device has one, turn iCloud off on this device and on again. Until then your changes stay on this device."
    static let asideWaits = "iCloud is still downloading this device's file that was set aside. Your changes are saved here and are sent after that."
    static let gathering = "iCloud is still bringing the files of your other devices. Your changes are saved here and are sent after that."
    // Its own file is gone or came from a newer vault, and the files there have keys that this one never had.
    static let foreign = "The files in iCloud now use a Recovery Key that this device never had. Your accounts here are kept. Type that Recovery Key to connect. If no other device has one, turn iCloud off on this device and on again. Until then your changes stay on this device."
    static let newer = "This device's file in iCloud is from a newer version of TouchOTP. Update the app on this device. Your changes are saved here and are sent after that."
    static let changed = "The Recovery Key was changed on another device. Enter the new one to share accounts with it again. Your accounts here are kept."
    static let stillOld = "A device still uses a Recovery Key that was replaced. Open TouchOTP there and enter the new Recovery Key."
    // Two keys in use, and this device's is the one that stays, see Cloud.first.
    static let twoKeysHere = "Another device uses a different Recovery Key. Connect with that one to share accounts with it."
    static var twoKeys: [String] { [otherKey,twoKeysHere] }
    static let otherKey = "Another device uses a different Recovery Key. Open TouchOTP there and connect it with the Recovery Key of this device."
    static let stillUsed = "Another device still uses iCloud. Turn iCloud off there first, or remove it here. Nothing was erased."
    static let downloading = "iCloud is still downloading your TouchOTP files. Try again in a minute."
    static let notAside = "Some TouchOTP files in iCloud could not be set aside. Nothing was erased. Try again."
    // After a Start Over that did not finish. `folder`: where the files are that could not go back, see Cloud.putBack.
    static func notPutBack(_ folder: String) -> String {
        "Some TouchOTP files had to stay in the folder “\(folder)” in iCloud: leave it there, nothing was erased, and try Start Over again."
    }
    static let unreachable = "iCloud could not be reached. Check that this device is online and that iCloud Drive is on."
    static let both = "Your Recovery Key was also changed on another device at the same time. TouchOTP uses that one now, on every device. Show it and save it."
    static let replaced = "This Recovery Key was replaced by a newer one. Type the newer one. Nothing was changed."
    static let maybeReplaced = "A newer Recovery Key may have replaced this one. Type the newer one. Nothing was changed."
    static let unproven = "No TouchOTP file in iCloud opens with that Recovery Key yet. If it is your newest one, check that this device is online and wait for the file of your other device. Nothing was changed."
    static let changeWaits = "iCloud does not have this device's newest file yet, so your other devices could not learn of a new Recovery Key. Nothing was changed. Try again in a minute."
    static let neverCame = "iCloud has not brought every file that it names. They may hold accounts that are not here, and Start Over sets them aside unread."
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
    fileprivate static func here(_ url: URL) -> Bool { FileManager.default.fileExists(atPath:url.path) && !missing(url) }
    fileprivate static func fetch(_ url: URL) { try? FileManager.default.startDownloadingUbiquitousItem(at:url) }

    // Why this device must not read or write in iCloud right now. nil: it may.
    // - A Start Over on another device set its Recovery Key aside, or one that came after it. The new iCloud belongs to a new
    //   key, and the two must never mix. The person enters the new key; until then the accounts here stay as they are.
    // - Its own file in such a folder is still on its way, so it cannot tell yet. That one is waited for as long as it takes,
    //   everything else that would tell only for a while, see Arrivals.
    // - Its own file has a key that this vault never had: the vault came back from a copy older than a change of the key. The
    //   file may be the last place that has an account, so it is never written over. The person types that key.
    // - It had sent its file, the file is gone, and no file of another device can be read: iCloud may still
    //   list files that were just erased with the iCloud copy. A removed device joins again once one can be read. When every
    //   file that came has a key that it never had, the person types that one. When none ever comes, it goes on. So it does when
    //   there is no device file at all and the copy was not deleted either, see copyGone: a folder of a Start Over is there.
    static func held(_ state: SyncState,_ shared: [CloudKey] = CloudKey.all(),_ view: Arrivals = looking) -> String? { held(state,past(shared,state,view)) }
    static func held(_ state: SyncState,_ past: Past) -> String? {
        let mine = folder.file(state.device).lastPathComponent, view = past.view
        if isBehind(state,past) { return CloudText.startedOver }
        if past.asideAway.keys.contains(where:{ ($0 as NSString).lastPathComponent == mine }) { return CloudText.asideWaits }
        if (past.notes[state.salt] ?? []).contains(where:{ $0.hasPrefix(SyncFolder.asidePrefix) && view.look($0,newest:true) == .late })
            || past.asideAway.values.contains(.late) && !line(state.salt,past).isEmpty { return CloudText.asideWaits }
        func stranger() -> String { onward(state,past) == nil ? CloudText.foreign : CloudText.changed }
        if let there = past.tops[mine] { return there.salt.map(state.knows) == false ? stranger() : nil }
        guard updated != nil else { return nil }
        // A Start Over that did not finish could not put it back. Then nothing was deleted, and it writes its file again.
        if let left = past.left[mine] {
            let salts = left.compactMap { salt(folder.url.appendingPathComponent($0)) }
            if salts.contains(where:state.knows) { return nil }
            if !salts.isEmpty { return stranger() }
            if left.contains(where:{ view.look($0) == .late }) { return CloudText.gathering }
        }
        if past.tops.values.contains(where:{ $0.salt.map(state.counts) == true }) { return nil }
        // Its own file is in a folder of a Start Over, locked with a key that still counts here: the app ended in the middle of
        // a change of the key, so the new one is in no file and isBehind cannot tell. With a key that is over this device has
        // joined the new copy since, and its old file stays in there for good.
        if past.asideOwn(mine).contains(where:state.counts) { return CloudText.startedOver }
        if !view.complete || past.tops.values.contains(where:{ $0.coming == .late }) { return CloudText.gathering }
        if past.tops.isEmpty { return view.wait("no device file",for:view.whenEmpty) == .late ? CloudText.gathering : nil }
        return past.tops.values.contains { $0.salt != nil } ? stranger() : nil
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
    // A device whose own file stayed in a "Not Put Back" folder writes it again, see held: nothing was deleted.
    static func copyGone(_ state: SyncState? = nil,listed: Set<String>? = nil,complete: Bool = true,now: Int = Trash.now) -> Bool {
        guard available, complete, updated != nil else { return false }
        let top = folder.top()
        let mine = state.map { folder.file($0.device).lastPathComponent }, names = Set(top).union(listed ?? [])
        let left = folder.leftFolders().contains { each in mine.map { FileManager.default.fileExists(atPath:each.appendingPathComponent($0).path) || FileManager.default.fileExists(atPath:each.appendingPathComponent("."+$0+".icloud").path) } ?? false }
            || names.contains { $0.hasPrefix(SyncFolder.leftPrefix) && ($0 as NSString).lastPathComponent == mine }
        let empty = !left && !top.contains { SyncFolder.deviceFile($0) != nil || $0.hasPrefix(SyncFolder.asidePrefix) } && !(listed ?? []).contains { SyncFolder.deviceFile($0) != nil }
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
    // On the device that changed it, at every send until the old key goes: one note for each key it replaced.
    #if TESTING
    // Tests: another device writes its note between this device's look and its write.
    nonisolated(unsafe) static var beforeNote: ((URL) -> Void)?
    // Tests: what iCloud says about a key note here, which a scratch folder cannot say: whether this copy is iCloud's
    // newest, and whether it has left this device. See T-470.
    nonisolated(unsafe) static var noteFacts: ((URL) -> (current: Bool?,sent: Bool?))?      // nil: iCloud says nothing
    #endif
    private static func noteChanges(_ state: SyncState) throws {
        for old in state.run where old.salt != state.salt {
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
            guard let salt = salt(url), salt != state.salt, let old = state.before.first(where:{ $0.salt == salt }),
                  let data = try? readLimited(url), let body = try? Backup.openShared(data,key:SymmetricKey(data:old.key)) else { continue }
            try folder.replace(Backup.sealShared(body,key:secret,salt:state.salt),at:url)
        }
    }
    // Whether the keys this one replaced are needed no more, so that from now on they only read: this device's own file and
    // daily copies are locked with this one, every note of a change made here is sure, no other change won over one of them,
    // and every device file that iCloud lists is here and locked with this one. Only after this device's own file was written.
    static func settled(_ state: SyncState,_ shared: [CloudKey] = CloudKey.all(),_ view: Arrivals = looking) -> Bool {
        let old = state.earlierSalts
        guard !old.isEmpty else { return true }
        guard view.complete, salt(folder.file(state.device)) == state.salt else { return false }
        // Another device may have changed the same key at the same time, iCloud may still put that device's note in the place,
        // and then this one has to take that key (lost) and needs the old one to read the note. One that lost to a key that
        // nobody here uses holds nothing up.
        // The same for a note about a key that another device changed, as soon as there is one: a double of it may still win.
        let notes = view.listed.filter { $0.hasPrefix("Keys/") }, past = past(shared,state,view), run = Set(state.run.map(\.salt))
        for old in state.earlier ?? [] {
            let name = "Keys/"+SyncFolder.noteName(old.salt)
            guard run.contains(old.salt) || past.notes[old.salt]?.contains(name) == true && view.look(name,newest:true) != .never else { continue }
            let look = note(old.salt,key:SymmetricKey(data:old.key),notes:notes)
            guard look.sure, look.next != nil else { return false }
        }
        guard lost(state,past) == nil else { return false }
        for url in folder.copies(state.device) {
            guard here(url) else { return false }
            if let salt = salt(url), old.contains(salt) { return false }
        }
        // A file sealed with a key that is not this device's shows that another device changed the same key and may have won,
        // whatever this device's note says: iCloud can call a note sent and single before its rename reaches this device. Only
        // the files prove that the two keys became one.
        guard let current = try? key(state,state.salt) else { return false }
        let mine = folder.file(state.device).lastPathComponent, names = Set(folder.top().compactMap(SyncFolder.deviceFile)).union(view.listed.filter { SyncFolder.deviceFile($0) == $0 })
        let read = view.read
        guard names.isSuperset(of:read.keys) else { return false }      // one has gone missing since this visit read it
        for name in names {
            let url = folder.url.appendingPathComponent(name)
            // iCloud's word first, and only then the file. A newer copy may say that a device is on again and still uses the old
            // key, so an older one here says nothing, not even that the device is off. The other way around, a newer copy that
            // lands in between would settle the change on what was read before it.
            if noteCopy(url) == .older { fetch(url); return false }
            guard here(url), let data = try? readLimited(url), let salt = Backup.salt(of:data) else { return false }
            // Another one than this visit read may hold an edit with the old key that nobody has taken in yet, also when it says
            // that the device is off. The next visit reads it and decides.
            guard name == mine || read[name] == Arrivals.stamp(url) else { return false }
            if salt == state.salt { if (try? Backup.openShared(data,key:current)) != nil { continue }; return false }
            // A key that is over has no say. A device that turned iCloud off writes nothing anymore, and need not take the new key.
            // These two belong together: a device that comes back with the old key finds it here, and it only adds.
            guard state.knows(salt), let key = try? key(state,salt), let body = try? Backup.openShared(data,key:key) else { return false }
            guard !state.counts(salt) || body.off && name != mine else { return false }
        }
        return true
    }

    // Delete the iCloud Copy: the other devices that may still use iCloud. A device does not when its own file,
    // read just now, says that it turned iCloud off. One whose file is not here, or cannot be read with this
    // device's keys, still counts. So does one that is only in iCloud's list, and one of which iCloud has a newer copy: that
    // one may say that the device is on again. iCloud is asked before the file is read, as in settled.
    static func eraseCheck(_ state: SyncState,listed: Set<String> = [],_ shared: [CloudKey] = CloudKey.all(),_ view: Arrivals = looking) -> EraseCheck {
        guard available else { return EraseCheck(problem:CloudText.unreachable) }
        if let stop = held(state,shared,view) ?? unreadOwn(state,view) { return EraseCheck(problem:stop) }
        let mine = folder.file(state.device).lastPathComponent
        var devices: [CloudDevice] = []
        for name in Set(folder.top().compactMap(SyncFolder.deviceFile)).union(listed).subtracting([mine]).sorted() {
            let url = folder.url.appendingPathComponent(name)
            guard here(url), noteCopy(url) != .older else { fetch(url); devices.append(CloudDevice(file:name,changed:nil)); continue }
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
    // What a Start Over could not put back goes first, or a device would find its own file there and write it again in the
    // middle of this. When it cannot go, nothing after it is erased.
    // Then the device files, so that a device that comes back meanwhile finds no file of any device and stops.
    // Then the daily copies and the notes, the folders that were set aside, and the rest. Only when nothing is left,
    // the Recovery Keys in iCloud Keychain. Delete the Rest is the same, for whatever is left.
    static func eraseAll(forget: () -> (removed: Int,left: Int)) -> Erased {
        let fm = FileManager.default
        func rank(_ top: String) -> Int {
            top.hasPrefix(SyncFolder.leftPrefix) ? -1 : SyncFolder.deviceFile(top) != nil ? 0 : ["History","Keys"].contains(top) ? 1 : top.hasPrefix(SyncFolder.asidePrefix) ? 2 : 3
        }
        func files(_ url: URL) -> Int {
            var folder: ObjCBool = false
            guard fm.fileExists(atPath:url.path,isDirectory:&folder), folder.boolValue else { return 1 }
            return (fm.enumerator(at:url,includingPropertiesForKeys:[.isDirectoryKey])?.allObjects as? [URL] ?? [])
                .filter { (try? $0.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) != true }.count
        }
        var erased = Erased()
        guard available else { erased.left = 1; return erased }
        for top in folder.top().sorted(by:{ (rank($0),$0) < (rank($1),$1) }) where !erased.stopped {
            #if TESTING
            erasesNext?(top)
            #endif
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
            if !whole, rank(top) < 0 { erased.stopped = true }
        }
        erased.left = folder.top().count
        if erased.left == 0 { (erased.keys,erased.keysLeft) = forget() }
        // A Recovery Key that iCloud Keychain kept is not finished either: Delete the Rest tries again, also after a restart.
        if erased.finished { note(erasing:false) }
        return erased
    }
    #if TESTING
    nonisolated(unsafe) static var erasesNext: ((String) -> Void)?        // Tests: told what is erased next
    #endif
    // Start Over in iCloud: every device file at the top, the daily copies and the notes are moved, byte for
    // byte, into a folder of their own, the device files first. Only when every device file is here, or iCloud has not brought
    // it in all the time it gets: that one goes along when the system can move it, and stays otherwise. When it comes later
    // with a key that was set aside, it has no say. When anything else cannot be moved, everything goes back (putBack) and it throws.
    // `begins`: asked right before the first change, and may throw.
    @discardableResult static func setAsideAll(_ view: Arrivals = looking,begins: () throws -> Void = {}) throws -> String? {
        guard available else { throw Problem(CloudText.unreachable) }
        let fm = FileManager.default, top = folder.top(), devices = top.filter { SyncFolder.deviceFile($0) != nil }
        let coming = devices.reduce(into:[String:Arrivals.Coming]()) { $0[$1] = view.look(SyncFolder.deviceFile($1)!) }
        guard !coming.values.contains(.late) else { throw Problem(CloudText.downloading) }
        let moving = devices.sorted()+["History","Keys"].filter(top.contains)
        guard !moving.isEmpty else { return nil }
        var name = SyncFolder.asideName(), n = 2
        while fm.fileExists(atPath:folder.url.appendingPathComponent(name).path) { name = SyncFolder.asideName()+" \(n)"; n += 1 }
        let aside = folder.url.appendingPathComponent(name,isDirectory:true)
        try begins()
        try fm.createDirectory(at:aside,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        do {
            for each in moving {
                do { try fm.moveItem(at:folder.url.appendingPathComponent(each),to:aside.appendingPathComponent(each)) }
                catch { if coming[each] != .never { throw error } }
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

// MARK: Which Recovery Key counts. iCloud Keychain keeps every key, the first one first, and none has a date. So what iCloud
// Drive holds decides: the device files, and the notes of Change Recovery Key. Design/SYNC.md, "Which key connects a device".

// A replaced Recovery Key that somebody typed and that opens device files at the top. It connects nothing, and is no dead end
// either: the accounts in those files can still be brought to this device.
struct OldKey: Error, Equatable, Sendable {
    var certain: Bool           // another key took its place. false: probably
    var connects: Bool          // iCloud Keychain has the newer one, so Connect works without typing
    var bodies: [SharedBody]    // what its files hold
    var others: Int             // how many files at the top it does not open
    var newest: Date?           // when the newest of those changed
    var unread: Unread
}
private extension Backup {
    // A backup of a later format, by its first bytes.
    static func isNewer(_ file: Data) -> Bool { file.starts(with:magic.prefix { $0 != UInt8(ascii:"1") }) && !file.starts(with:magic) }
}
// Device files at the top that nobody could read: not here, damaged, or from a newer version
struct Unread: Equatable, Sendable { var away = 0, broken = 0, newer = 0 }
extension OldKey: LocalizedError {
    var errorDescription: String? { certain ? CloudText.replaced : CloudText.maybeReplaced }
}

// What one device sees of the files in iCloud's folder, by their paths in it, such as "Keys/…" and "Set Aside …/TouchOTP-….touchotp".
// iCloud can name a file and never bring it. Each such file is waited for for two minutes from when it was first missed, as
// long as the app runs, also over a lock, and then nothing waits for it anymore.
final class Arrivals: @unchecked Sendable {
    enum Coming { case here, late, never }
    static let longest: TimeInterval = 120
    // For how long no device file at all is believed to be a list that is not whole yet, or a copy that is just being deleted.
    // The Mac has no list of iCloud's own, so there as long as in copyGone.
    let whenEmpty: TimeInterval
    private let lock = NSLock()
    private var since: [String:TimeInterval] = [:], awaited: Set<String> = []
    private var names: Set<String> = [], whole = true
    private let clock: @Sendable () -> TimeInterval, isHere: @Sendable (URL) -> Bool, fetch: @Sendable (URL) -> Void
    init(complete: Bool = true,whenEmpty: TimeInterval = TimeInterval(Cloud.emptyWait),clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },isHere: @escaping @Sendable (URL) -> Bool = { Cloud.here($0) },
         fetch: @escaping @Sendable (URL) -> Void = { Cloud.fetch($0) }) {
        self.clock = clock; self.isHere = isHere; self.fetch = fetch; self.whenEmpty = whenEmpty; whole = complete
    }
    // iCloud's own list, as the iPhone has it, and whether it is complete. The Mac has none, so there the folder has to do.
    var listed: Set<String> { lock.withLock { names } }
    var complete: Bool { lock.withLock { whole } }
    func list(_ names: Set<String>,complete: Bool) { lock.withLock { (self.names,whole) = (names,complete) } }

    // `newest`: a copy that is not iCloud's newest is as good as none. For notes, which another device's can still replace.
    // That has a clock of its own: the same file, looked at without it, is here all the time.
    func look(_ path: String,newest: Bool = false) -> Coming {
        let url = Cloud.folder.url.appendingPathComponent(path), what = (newest ? Self.newer : "")+path
        if isHere(url), !newest || !Cloud.isOlder(url) { lock.withLock { since[what] = nil }; return .here }
        fetch(url)
        return wait(what)
    }
    private static let newer = "newer "
    // The same for something that has no file: how long this has been so.
    func wait(_ what: String,for time: TimeInterval = longest) -> Coming {
        let now = clock()
        return lock.withLock {
            let first = since[what] ?? now
            since[what] = first
            if now-first >= time { return .never }
            awaited.insert(what)
            return .late
        }
    }
    func forget(_ what: String) { lock.withLock { since[what] = nil } }
    // The other devices' files as they were just before this visit read them. A change of the key is settled only over these.
    struct Stamp: Equatable { var date: Date?, size: Int? }
    private var files: [String:Stamp] = [:]
    var read: [String:Stamp] { get { lock.withLock { files } } set { lock.withLock { files = newValue } } }
    static func stamp(_ url: URL) -> Stamp {
        let facts = try? FileManager.default.attributesOfItem(atPath:url.path)
        return Stamp(date:facts?[.modificationDate] as? Date,size:facts?[.size] as? Int)
    }
    // A visit to iCloud begins, and finds out anew what it waits for. In between, whether something of that came or has had its time.
    func begin() { lock.withLock { awaited = [] } }
    var turned: Bool {
        let now = clock(), (all,first) = lock.withLock { (awaited,since) }
        return all.contains { what in
            let url = Cloud.folder.url.appendingPathComponent(what.hasPrefix(Self.newer) ? String(what.dropFirst(Self.newer.count)) : what)
            return first[what].map { now-$0 >= Self.longest } ?? true || isHere(url) && !Cloud.isOlder(url)
        }
    }
}

extension Cloud {
    nonisolated(unsafe) static var looking = Arrivals()         // this Mac's
    fileprivate static func isOlder(_ url: URL) -> Bool { noteCopy(url) == .older }

    // A key that opens a note. Deriving one takes a moment, so only when a note has to be read.
    final class NoteKey {
        private let make: () throws -> SymmetricKey
        private(set) lazy var key: SymmetricKey? = try? make()
        init(_ make: @escaping () throws -> SymmetricKey) { self.make = make }
    }
    // What iCloud shows of the keys, from one look.
    struct Past {
        let view: Arrivals
        var aside: Set<Data> = []                       // locked a device file that a Start Over set aside: replaced
        var asideFiles: [String:Set<Data>] = [:]        // the same for each device file there
        var asideAway: [String:Arrivals.Coming] = [:]   // set-aside device files that are not here, so their keys are not known
        var noted: Set<Data> = []                       // have a note in a folder that was set aside: from before that Start Over
        var left: [String:[String]] = [:]               // where device files are that could not go back after a Start Over
        var tops: [String:(salt: Data?,coming: Arrivals.Coming)] = [:]      // the device files at the top
        var notes: [Data:[String]] = [:]                // the notes about each key, the one at the top first
        var seen: Set<Data> = []                        // keys that are known to exist: they lock a device file, or iCloud Keychain has them
        var any = false                                 // a note, or a folder of a Start Over: this iCloud had another key before
        var keys: [Data:NoteKey] = [:]                  // those that this device has, to read the notes
        func asideOwn(_ name: String) -> Set<Data> { asideFiles[name] ?? [] }
        var topSalts: Set<Data> { Set(tops.values.compactMap(\.salt)) }
        var topsLate: Bool { tops.values.contains { $0.coming == .late } }
    }
    // `state`: of a device that is connected. The keys that it had open notes too.
    static func past(_ shared: [CloudKey],_ state: SyncState? = nil,_ view: Arrivals = looking) -> Past {
        func inside(_ path: String) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath:folder.url.appendingPathComponent(path).path)) ?? []).map(SyncFolder.plain)
        }
        var past = Past(view:view), names = view.listed
        for top in inside("") {
            if SyncFolder.deviceFile(top) != nil { names.insert(top) }
            else if top == "Keys" { for each in inside(top) { names.insert(top+"/"+each) } }
            else if top.hasPrefix(SyncFolder.asidePrefix) || top.hasPrefix(SyncFolder.leftPrefix) {
                past.any = true
                for part in [top+"/",top+"/Keys/"] { for each in inside(part) { names.insert(part+each) } }
            }
        }
        for name in names.sorted(by:{ ($0.hasPrefix("Keys/") ? 0 : 1,$0) < ($1.hasPrefix("Keys/") ? 0 : 1,$1) }) {
            let parts = name.split(separator:"/").map(String.init), last = parts.last ?? "", wasSetAside = name.hasPrefix(SyncFolder.asidePrefix)
            let moved = wasSetAside || name.hasPrefix(SyncFolder.leftPrefix)
            if parts.count == (moved ? 3 : 2), parts[parts.count-2] == "Keys", let salt = SyncFolder.noteSalt(last) {
                past.any = true
                past.notes[salt,default:[]].append(name)
                if wasSetAside { past.noted.insert(salt) }
            } else if SyncFolder.deviceFile(last) == last, parts.count == (moved ? 2 : 1) {
                let coming = view.look(name), salt = coming == .here ? salt(folder.url.appendingPathComponent(name)) : nil
                if let salt { past.seen.insert(salt) }
                if !moved { past.tops[name] = (salt,coming); continue }
                past.any = true
                if !wasSetAside { past.left[last,default:[]].append(name); continue }
                if let salt { past.aside.insert(salt); past.asideFiles[last,default:[]].insert(salt) }         // a file here that is no file of ours has none, and never will
                if coming != .here { past.asideAway[name] = coming }
            }
        }
        past.seen.formUnion(shared.map(\.salt))
        for each in shared { past.keys[each.salt] = NoteKey { try Backup.derive(each.password,salt:each.salt) } }
        for old in state?.before ?? [] { past.keys[old.salt] = NoteKey { SymmetricKey(data:old.key) } }
        if let state { past.keys[state.salt] = NoteKey { try key(state,state.salt) } }
        return past
    }

    private enum NoteText { case late, never, closed, next(Data) }
    private static func text(_ path: String,_ key: NoteKey?,_ past: Past) -> NoteText {
        switch past.view.look(path,newest:true) { case .late: return .late; case .never: return .never; case .here: break }
        guard let data = try? readLimited(folder.url.appendingPathComponent(path)) else { return past.view.wait(path) == .late ? .late : .never }
        guard let key, let next = successor(data,key) else { return .closed }
        return .next(next)
    }
    // The key that a note names. Settings looks often, so each note is opened once. Only salts are kept, never a key.
    private static let opened = NSLock()
    nonisolated(unsafe) private static var successors: [Data:Data] = [:]
    private static func successor(_ note: Data,_ key: NoteKey) -> Data? {
        let mark = Data(SHA256.hash(data:note))
        if let known = opened.withLock({ successors[mark] }) { return known }
        guard let next = key.key.flatMap({ KeyNote.open(note,key:$0) }) else { return nil }
        opened.withLock { successors[mark] = next }
        return next
    }
    // The key after this one, as far as this device can read the notes. A note that names its own key says nothing.
    private static func after(_ salt: Data,_ past: Past) -> Data? {
        for path in past.notes[salt] ?? [] { if case .next(let next) = text(path,past.keys[salt],past), next != salt { return next } }
        return nil
    }
    // There is a note about it, and nothing here could read it: it was changed to a key that is not known here.
    private static func unread(_ salt: Data,_ past: Past) -> Bool {
        guard let all = past.notes[salt] else { return false }
        return !all.contains { if case .next = text($0,past.keys[salt],past) { return true }; return false }
    }
    // The keys that came after this one.
    private static func line(_ salt: Data,_ past: Past) -> Set<Data> {
        var all: Set<Data> = [], at = salt
        while let next = after(at,past), next != salt, all.insert(next).inserted { at = next }
        return all
    }

    // Whether another key took the place of one.
    // `certain`: a Start Over set a file of it aside, or the notes lead from it to a key that is known to exist.
    // `probably`: its note names a key that is nowhere and was changed again, which only that key could tell, and a device file
    // at the top has a key that none of these notes names. That one is probably the newest, and can be a stranger's.
    // `late`: a note about it is not here yet, or the key that its note names may lock a file at the top that is not here.
    // `never`: its note did not come in all the time that it gets, so nobody can say.
    // A note alone says nothing: the device that wrote it may be lost, and with it the only copy of the new key.
    // Only `no` connects a device or is offered to one. Age decides nothing.
    enum Fate { case no, late, never, probably, certain }
    static func fate(_ salt: Data,_ past: Past) -> Fate {
        if past.aside.contains(salt) { return .certain }
        var late = false, never = false, probably = false
        for path in past.notes[salt] ?? [] {
            switch text(path,past.keys[salt],past) {
            case .late: late = true
            case .never: never = true
            case .closed: break
            case .next(let next):
                guard next != salt else { continue }
                switch followed(next,past,after:salt) {
                case .certain: return .certain
                case .probably: probably = true
                default: if past.topsLate { late = true }
                }
            }
        }
        return late ? .late : never ? .never : probably ? .probably : .no
    }
    private static func followed(_ salt: Data,_ past: Past,after first: Data) -> Fate {
        var at = salt, been: Set<Data> = [first]
        while been.insert(at).inserted {
            if past.seen.contains(at) { return .certain }
            guard let next = after(at,past) else { return unread(at,past) && !past.topSalts.subtracting(been).subtracting(past.aside).isEmpty ? .probably : .no }
            at = next
        }
        return .no
    }

    // MARK: A connected device

    // A Start Over set its key aside, or one that came after it. Its note can have gone along while no file did.
    private static func isBehind(_ state: SyncState,_ past: Past) -> Bool {
        if past.aside.contains(state.salt) || !line(state.salt,past).isDisjoint(with:past.aside) { return true }
        return (past.notes[state.salt] ?? []).contains { path in
            if path.hasPrefix(SyncFolder.asidePrefix), case .next(let next) = text(path,past.keys[state.salt],past) { return next != state.salt && past.seen.contains(next) }
            return false
        }
    }
    // The key that takes the place of this device's own, by its salt. nil: it stays with the one it has.
    // Forward, when a note says that its key was changed and the new one is known to exist.
    // Back, only for a change that a person made here and that lost, see lost.
    // Taking any key ends the run of changes made here. So this ends: each step goes forward along notes, which never form a
    // circle because each names a key made later, or it empties the run, and only a person fills it again.
    static func onward(_ state: SyncState,_ past: Past) -> (next: Data,lost: Bool)? {
        if let next = after(state.salt,past), [.certain,.probably].contains(followed(next,past,after:state.salt)) { return (next,false) }
        return lost(state,past).map { ($0,true) }
    }
    // Another device changed one of the same keys, and iCloud kept its note. The earliest one of the run decides, because all
    // after it were made on a key that was replaced already. Only when a device file that is here has the key that won or one
    // after it: one that is only in iCloud Keychain is no reason, its device is gone and the others go on. Nor while another
    // device here has this device's key, or this one would leave those that followed it: then they are two keys in use, and a
    // person joins them. Nor while the notes break off at a key that was changed again: nobody is asked for that one.
    private static func lost(_ state: SyncState,_ past: Past) -> Data? {
        let run = state.run, made = Set(run.dropFirst().map(\.salt)+[state.salt]), mine = folder.file(state.device).lastPathComponent
        for old in run {
            guard let next = after(old.salt,past), !made.contains(next), !state.knows(next) else { continue }
            let line = line(next,past).union([next])
            if !line.isDisjoint(with:past.aside) || !line.isDisjoint(with:made) { continue }         // that is over as well
            let others = past.tops.filter { $0.key != mine }
            guard others.values.contains(where:{ $0.salt.map(line.contains) == true }), !line.contains(where:{ unread($0,past) }) else { continue }
            // An older copy that says "off" proves nothing: the device may be on again.
            if others.contains(where:{ $0.value.salt == state.salt && (isOlder(folder.url.appendingPathComponent($0.key)) || look($0.key,state).says?.off != true) }) { continue }
            return next
        }
        return nil
    }
    // Whether a key of this vault opens a device file at the top, and what it says. One of a newer version opens and says nothing.
    private static func look(_ name: String,_ state: SyncState) -> (opens: Bool,says: SharedBody?) {
        guard let data = try? readLimited(folder.url.appendingPathComponent(name)), let salt = Backup.salt(of:data), state.knows(salt), let key = try? key(state,salt) else { return (false,nil) }
        do { return (true,try Backup.openShared(data,key:key)) } catch is CryptoKitError { return (false,nil) } catch { return (true,nil) }
    }
    // What this device goes on with. Keys that a Start Over set aside are over at once. The key that takes the place of its own
    // is the last one that the notes lead to, in one step, when iCloud Keychain has it and `may` allows it without typing.
    // `asks`: the one it wants and does not have.
    static func going(_ state: SyncState,_ shared: [CloudKey],_ past: Past,may: () -> Bool = { true }) -> (state: SyncState,lost: Bool,asks: Data?) {
        let now = state.retiring(past.aside.union(past.noted))
        guard let way = onward(now,past) else { return (now,false,nil) }
        var at = way.next, been: Set<Data> = [state.salt], last: CloudKey?
        while been.insert(at).inserted {
            guard past.keys[at] != nil else { last = nil; break }
            let gone = fate(at,past)
            last = gone == .no && !now.knows(at) ? shared.first { $0.salt == at } : nil
            guard gone != .no, let next = after(at,past) else { break }
            at = next
        }
        guard let last, may(), let key = try? Backup.derive(last.password,salt:last.salt).withUnsafeBytes({ Data($0) }) else { return (now,way.lost,way.next) }
        return (now.taking(password:last.password,salt:last.salt,key:key,changedHere:false),way.lost,nil)
    }

    // Two Recovery Keys in use. `others`: files with a key that was not replaced and is not this device's, also when this device
    // had it before, or two devices could each go on with a key of their own and nobody would know. Not those of a device that
    // turned iCloud off. `old`: files that do not open, with a key that was replaced: their devices have to take the new one.
    // `first`: this device's key is the one that stays, see yields.
    struct Apart: Equatable { var others: Set<String> = [], old: Set<String> = [], first = false }
    static func apart(_ state: SyncState,_ past: Past) -> Apart {
        let mine = folder.file(state.device).lastPathComponent
        var found = Apart(), lowest = state.salt
        for (name,file) in past.tops where name != mine {
            guard let salt = file.salt else { continue }
            let (opens,says) = look(name,state)
            if says?.off == true || salt == state.salt && opens { continue }
            var gone = past.aside.contains(salt) || past.noted.contains(salt), late = false
            if !gone {
                if past.keys[salt] == nil { gone = past.notes[salt] != nil }        // it cannot be read. That there is one says that a person changed this key
                else { switch fate(salt,past) { case .certain, .probably: gone = true; case .late: late = true; case .no, .never: break } }
            }
            // A change that was made here just now: its note is still to be written, and that device takes the new key by itself.
            let unsaid = "unsaid "+SyncFolder.noteName(salt)
            if !gone, !late, state.run.contains(where:{ $0.salt == salt }), after(salt,past) == nil { late = past.view.wait(unsaid) == .late } else { past.view.forget(unsaid) }
            // Replaced, but not by this device's key or one before it: that device goes on with another one, or knows of none, so it
            // does not come here by itself. It gets a while to go on.
            let elsewhere = "elsewhere "+SyncFolder.noteName(salt), strays = gone && opens && !past.aside.contains(salt) && !past.noted.contains(salt) && !line(salt,past).contains(state.salt)
            if strays { late = past.view.wait(elsewhere) == .late } else { past.view.forget(elsewhere) }
            if late { continue }
            if gone, !strays { if !opens { found.old.insert(name) }; continue }
            found.others.insert(name)
            if !gone, yields(lowest,to:salt,past) { lowest = salt }
        }
        found.first = !found.others.isEmpty && lowest == state.salt && !found.others.contains { past.tops[$0]?.salt == state.salt }
        return found
    }
    // Which of two keys in use stays, and is offered by one touch: one that nobody changed before one with a note about it, then
    // the one with the lower salt. A salt has no time in it, but both devices see the same salts and the same names of notes. So
    // both pick the same key, without anything new to remember and whatever iCloud Keychain has brought to one of them. A key
    // with a note can count as replaced on one device and not on the other, which does not know the newer one. The other
    // device says to connect that one, so two people never pass each other.
    static func yields(_ a: Data,to b: Data,_ past: Past) -> Bool {
        let (x,y) = (past.notes[a] != nil,past.notes[b] != nil)
        return x != y ? x : lower(b,a)
    }
    static func lower(_ a: Data,_ b: Data) -> Bool { a.lexicographicallyPrecedes(b) }

    // MARK: Connecting

    // A device that is connected and is given another key. Salts and names only.
    struct Own: Sendable {
        var salt: Data, file: String
        var moves = false               // its key was changed, set aside or is nowhere at the top: any key that counts is the way on
        var line: Set<Data> = []        // the keys that came after its own
        var closed: Set<String> = []    // device files at the top that its keys do not open
        init(_ state: SyncState,_ past: Past) {
            (salt,file) = (state.salt,folder.file(state.device).lastPathComponent)
            let stop = held(state,past)
            moves = [CloudText.startedOver,CloudText.foreign,CloudText.changed].contains(stop) || onward(state,past) != nil
            line = Cloud.line(state.salt,past)
            closed = Set(past.tops.filter { $0.value.salt != nil && !look($0.key,state).opens }.keys)
        }
    }
    enum KeyChoice: Equatable {
        case none                       // iCloud Keychain has no key that fits the files at the top, or none at all
        case replaced                   // no device file at the top, and only keys that were replaced: a new copy may begin
        case wait                       // a set-aside file or a note is not here
        case ask                        // a key is there that no file proves, and this iCloud had another one before. Or its files stayed in a "Not Put Back" folder
        case take(CloudKey)
    }
    // `good`: every key that was not replaced. `files`: the device files at the top that count. `waits`: what would tell still has time.
    struct Choice { var choice: KeyChoice, good: [CloudKey], files: [String], waits: Bool }
    // Which Recovery Key from iCloud Keychain connects this device. One that opens a device file at the top, or, with no such
    // file, the only one there is in an iCloud that never had another. Everything else waits for a file or for the person.
    static func choose(_ shared: [CloudKey],own: Own? = nil,_ past: Past) -> Choice {
        var good: [CloudKey] = [], bad = past.aside.union(past.noted), unsure = false, waits = past.asideAway.values.contains(.late)
        for each in shared {
            switch fate(each.salt,past) {
            case .certain, .probably: bad.insert(each.salt)
            case .late: (unsure,waits) = (true,true)
            case .never: unsure = true          // never taken by itself, and it holds up no other one
            case .no: good.append(each)
            }
        }
        var files = past.tops.filter { $0.value.salt.map { !bad.contains($0) } ?? true }.map(\.key).sorted()
        if let own { files = files.filter { name in own.closed.contains(name) || name != own.file && past.tops[name]?.salt != own.salt } }
        func answer(_ choice: KeyChoice) -> Choice { Choice(choice:choice,good:good,files:files,waits:waits) }
        // A set-aside file that is missing can lock any of them, so it holds up all, also once it had its time and never came.
        // A key that fits a file at the top is no proof then: a device that missed the Start Over still writes there with the
        // old key, and one touch would connect with a key that was replaced. The person types the key instead, see finding and
        // answer, or starts over.
        if !past.asideAway.isEmpty || waits { return answer(.wait) }
        let salts = Set(files.compactMap { past.tops[$0]?.salt })
        let fits = good.filter { key in salts.contains(key.salt) && own.map { $0.moves || !yields(key.salt,to:$0.salt,past) } ?? true }
        if let best = fits.min(by:{ a,b in
            let (x,y) = (own?.line.contains(a.salt) == true,own?.line.contains(b.salt) == true)
            return x != y ? x : yields(b.salt,to:a.salt,past)
        }) { return answer(.take(best)) }
        if unsure { return answer(.wait) }
        if !files.isEmpty { return answer(.none) }
        if past.tops.isEmpty, !past.left.isEmpty { return answer(.ask) }        // Start Over is offered again, as its message says
        if good.isEmpty { return answer(past.tops.isEmpty && !shared.isEmpty ? .replaced : .none) }
        return answer(shared.count == 1 && !past.any && (own != nil || past.tops.isEmpty) ? .take(good[0]) : .ask)
    }
    static func choose(_ shared: [CloudKey]) -> Choice { choose(shared,past(shared)) }

    // What a typed key does. Tried on every device file at the top but those that this device's own key opens: having been
    // replaced is the only reason not to connect with one that opens a file.
    enum KeyAnswer {
        case opens(SyncState,[SharedBody])
        case old(OldKey)                // it opens files and was replaced, on a device that is not connected
        case replaced, perhaps          // replaced, for certain or probably, and nothing more to say
        case late                       // something that would tell is not here yet
        case wrong, unproven, nothing   // it opens no file, nothing shows the newest key, or there is nothing in iCloud
    }
    // `words`: the key as it was typed, and as TouchOTP would write it.
    static func answer(_ words: [String],own: Own? = nil,_ shared: [CloudKey],_ view: Arrivals = looking,trusts: (CloudKey) -> Bool = { _ in true }) throws -> KeyAnswer {
        var past = past(shared,nil,view)
        let found = choose(shared,own:own,past)
        if found.waits || own == nil && past.topsLate { return .late }
        let all = past.tops.filter { $0.value.salt != nil }.map(\.key).sorted()
        let others = own.map { own in all.filter { past.tops[$0]?.salt != own.salt || own.closed.contains($0) } } ?? all
        let names = others.isEmpty ? all : others       // every file has the key of this device already: then that one is no mistake
        for word in words {
            guard let (salt,key) = opens(names,word) else { continue }
            past.keys[salt] = NoteKey { key }
            let fate = fate(salt,past)
            switch fate {
            case .no:
                return .opens(SyncState(password:word,salt:salt,key:key.withUnsafeBytes { Data($0) }),read(past,salt,key).bodies)
            case .late: return .late
            // A note that never came may say that it was replaced, and nobody can tell.
            case .never, .probably, .certain:
                if own != nil { return fate == .certain ? .replaced : .perhaps }
                let (bodies,unread,others) = read(past,salt,key)
                var connects = false
                if case .take(let newer) = found.choice { connects = trusts(newer) }
                let newest = others.compactMap { (try? FileManager.default.attributesOfItem(atPath:folder.url.appendingPathComponent($0).path))?[.modificationDate] as? Date }.max()
                return .old(OldKey(certain:fate == .certain,connects:connects,bodies:bodies,others:others.count,newest:newest,unread:unread))
            }
        }
        if past.topsLate { return .late }
        // No file proves this key, and the person says it is the one. Taken only when iCloud Keychain has it and it was not
        // replaced. A file that is named and never came says no more than none, nor does one with a key that was changed,
        // whether or not this device could read the note about it.
        func changed(_ salt: Data) -> Bool {
            unread(salt,past) || after(salt,past).map { followed($0,past,after:salt) != .no } == true
        }
        if found.files.allSatisfy({ past.tops[$0]?.salt.map(changed) ?? true }), let same = found.good.first(where:{ words.contains($0.password.trimmed) }) {
            return .opens(SyncState(password:same.password,salt:same.salt,key:try Backup.derive(same.password,salt:same.salt).withUnsafeBytes { Data($0) }),[])
        }
        if wasReplaced(words,past) { return .replaced }
        if !found.files.isEmpty { return .wrong }
        if past.any || own != nil { return .unproven }
        return found.good.isEmpty ? .nothing : .wrong
    }
    // The first of these files that a password opens: its salt and the key. A key is made once for each salt.
    private static func opens(_ names: [String],_ password: String) -> (salt: Data,key: SymmetricKey)? {
        var keys: [Data:SymmetricKey] = [:]
        for name in names {
            guard let data = try? readLimited(folder.url.appendingPathComponent(name)), let salt = Backup.salt(of:data),
                  let key = keys[salt] ?? (try? Backup.derive(password,salt:salt)) else { continue }
            keys[salt] = key
            do { _ = try Backup.openShared(data,key:key); return (salt,key) } catch is CryptoKitError {} catch { return (salt,key) }     // a newer version wrote it, with this key
        }
        return nil
    }
    // What one key opens at the top, what nobody could read, and the files of other keys. One that has the salt of this key
    // and does not open is damaged.
    private static func read(_ past: Past,_ salt: Data,_ key: SymmetricKey) -> (bodies: [SharedBody],unread: Unread,others: [String]) {
        var bodies: [SharedBody] = [], unread = Unread(), others: [String] = []
        for (name,file) in past.tops.sorted(by:{ $0.key < $1.key }) {
            guard file.coming == .here else { unread.away += 1; continue }
            guard let data = try? readLimited(folder.url.appendingPathComponent(name)) else { unread.broken += 1; continue }
            guard let its = Backup.salt(of:data) else { if Backup.isNewer(data) { unread.newer += 1 } else { unread.broken += 1 }; continue }
            guard its == salt else { others.append(name); continue }
            do { bodies.append(try Backup.openShared(data,key:key)) } catch is CryptoKitError { unread.broken += 1 } catch { unread.newer += 1 }
        }
        return (bodies,unread,others)
    }
    // A typed key that opens nothing that counts: whether it is one that was replaced, to say so.
    private static func wasReplaced(_ words: [String],_ past: Past) -> Bool {
        for folder in folder.asideFolders() {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath:folder.path)) ?? []).filter { SyncFolder.deviceFile($0) == $0 }.sorted().map { folder.lastPathComponent+"/"+$0 }
            if words.contains(where:{ opens(names,$0) != nil }) { return true }
        }
        for (salt,paths) in past.notes { for word in words {
            guard let key = try? Backup.derive(word,salt:salt), paths.contains(where:{ (try? readLimited(folder.url.appendingPathComponent($0))).flatMap { KeyNote.open($0,key:key) } != nil }) else { continue }
            var past = past
            past.keys[salt] = NoteKey { key }
            if fate(salt,past) == .certain { return true }
        } }
        return false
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
