import Foundation

// One copy into a place the person chose, made beside the main thread: a slow drive or a server never stops the app.
// Ended before the bytes were read, as by a lock, it writes nothing. Once it writes, it goes on to its end, also over
// a lock: the person asked for the file in this place. The file appears there whole or not at all.
@MainActor final class SafeCopy {
    // How the bytes are read and put in place. Tests replace them, to be as slow as a server.
    struct Disk: Sendable {
        var read: @Sendable (URL) throws -> Data = { try Data(contentsOf:$0) }
        var place: @Sendable (Data,URL,_ new: Bool) throws -> Void = { try SafeCopy.place($0,$1,new:$2) }
    }
    nonisolated(unsafe) static var disk = Disk()
    // What is remembered about copies, none of it about accounts. A var only for the tests.
    nonisolated(unsafe) static var store = UserDefaults.standard
    // The Terminal command waits for its copy and says at once how it ended. It keeps no notes and acts on none:
    // the menu app may be copying while it runs.
    private nonisolated static let terminal = CommandLine.arguments.contains("--cli")

    private static var count = 0          // copies on their way
    private let gate = Gate()

    // `write` puts the bytes in place and reads them back. It and `read` run beside the main thread, and what they
    // throw is what is said. `done`: how it ended, and whether it had begun to write. .closed: ended before that.
    @discardableResult static func start(_ read: @escaping @Sendable () throws -> Data,write: @escaping @Sendable (Data) throws -> Void,
                                         done: @escaping @MainActor (_ end: SendEnd,_ wrote: Bool) -> Void) -> SafeCopy {
        afterStart()
        let copy = SafeCopy(), gate = copy.gate
        count += 1
        if !terminal { store.set(true,forKey:"copyRuns") }
        DispatchQueue.global(qos:.userInitiated).async {
            let end: SendEnd
            do {
                let data = try read()
                if gate.mayWrite() { try write(data); end = .saved } else { end = .closed }
            } catch { end = .failed(error.localizedDescription) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    count -= 1
                    if count == 0 && !terminal { store.removeObject(forKey:"copyRuns") }
                    done(end,gate.wrote)
                }
            }
        }
        return copy
    }
    func end() { gate.end() }

    // Between the two threads: whether it had ended when it came to the writing.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var shut = false, writes = false
        func end() { lock.withLock { shut = true } }
        func mayWrite() -> Bool { lock.withLock { writes = !shut; return writes } }
        var wrote: Bool { lock.withLock { writes } }
    }

    // Quit waits this long for copies on their way. What is not done by then is said at the next opening.
    static var quitWait: TimeInterval = 10
    static var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    // Calls `done` once every copy has ended or the wait is over. false: none is on its way, and `done` is not called.
    static func whenDone(_ done: @escaping @MainActor () -> Void) -> Bool {
        guard count > 0 else { return false }
        let end = now()+quitWait
        let timer = Timer(timeInterval:0.1,repeats:true) { timer in
            MainActor.assumeIsolated {
                guard count == 0 || now() >= end else { return }
                timer.invalidate()
                done()
            }
        }
        RunLoop.main.add(timer,forMode:.common)      // also the mode in which macOS waits to quit
        return true
    }

    // Once in each run of the menu app, before its first copy or at its first opening: what a run that ended in the
    // middle of a copy left behind.
    private static var started = false
    static func afterStart() {
        guard !started, !terminal else { return }
        started = true
        if store.bool(forKey:"copyRuns") { store.set(true,forKey:"copyCut"); store.removeObject(forKey:"copyRuns") }
        for path in store.object(forKey:"copyFolders") as? [String] ?? [] {
            // Away from the main thread, each by itself: a drive can be a server that hangs.
            DispatchQueue.global(qos:.utility).async { erase(URL(fileURLWithPath:path,isDirectory:true)) }
        }
    }
    static let cutTitle = "Your last file may not be saved"
    static let cutText = "TouchOTP closed while it was saving a file for you. Look for the file, and save it again if it is not there."
    static var cut: Bool { afterStart(); return !terminal && store.bool(forKey:"copyCut") }
    static func cutSaid() { store.removeObject(forKey:"copyCut") }

    // Whole or not at all: first in a folder that macOS gives for it on the drive of its place, then there in one step.
    // The folder is remembered until it is gone, so a later start erases it when the app ends in the middle.
    // new: never over a file that is there.
    nonisolated static func place(_ data: Data,_ target: URL,new onlyNew: Bool) throws {
        let files = FileManager.default
        let aside = try files.url(for:.itemReplacementDirectory,in:.userDomainMask,appropriateFor:target,create:true)
            .appendingPathComponent(prefix+UUID().uuidString,isDirectory:true)
        remember(aside,isThere:true)
        defer { erase(aside) }
        try files.createDirectory(at:aside,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let new = aside.appendingPathComponent(target.lastPathComponent)
        try data.write(to:new)
        if !onlyNew && files.fileExists(atPath:target.path) { _ = try files.replaceItemAt(target,withItemAt:new) }
        else { try files.moveItem(at:new,to:target) }        // fails when a file is there
    }
    private nonisolated static let prefix = "TouchOTP-copy-", folderLock = NSLock()
    private nonisolated static func remember(_ folder: URL,isThere: Bool) {
        guard !terminal else { return }
        folderLock.withLock {
            let others = (store.object(forKey:"copyFolders") as? [String] ?? []).filter { $0 != folder.path }
            store.set(isThere ? others+[folder.path] : others,forKey:"copyFolders")
        }
    }
    // Only a folder that TouchOTP made itself, whatever the preferences say. Forgotten once it is gone: when it cannot
    // be erased, or its drive is not there now, a later start tries again.
    private nonisolated static func erase(_ folder: URL) {
        let name = folder.lastPathComponent
        if name.hasPrefix(prefix), UUID(uuidString:String(name.dropFirst(prefix.count))) != nil {
            try? FileManager.default.removeItem(at:folder)
            var facts = stat()
            guard lstat(folder.path,&facts) != 0, errno == ENOENT else { return }
            let parts = folder.pathComponents
            if parts.count > 2, parts[1] == "Volumes", lstat("/Volumes/"+parts[2],&facts) != 0 { return }
            rmdir(folder.deletingLastPathComponent().path)        // the one of macOS around it, which goes only when empty
        }
        remember(folder,isThere:false)
    }
}
