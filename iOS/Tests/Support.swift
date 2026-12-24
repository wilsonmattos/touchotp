import Foundation

// Each file named <Something>Tests.swift holds enum <Something>Tests with
// static func run() async. test.sh finds them, so nobody edits a shared list.
// Every name starts with a fixed test number, so one can be run alone: test("T-46 one tap copies") { … }
// Takes the place of the system's settings store in test builds. The real one is
// saved by a system service in the real home folder, whatever folder a test uses.
final class UserDefaults: @unchecked Sendable {
    static let standard = UserDefaults()
    private let lock = NSLock()
    private var values: [String:Any] = [:]
    func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    func set(_ value: Any?,forKey key: String) { lock.withLock { values[key] = value } }
    func removeObject(forKey key: String) { set(nil,forKey:key) }
    func string(forKey key: String) -> String? { object(forKey:key) as? String }
    func bool(forKey key: String) -> Bool { object(forKey:key) as? Bool ?? false }
    // The settings of one pretend device in place of another's, see KeySimulation. Returns what was here.
    func exchange(_ next: [String:Any]) -> [String:Any] { lock.withLock { let now = values; values = next; return now } }
}

// The app's temporary folder for these tests: test.sh's own, never the real one, where a TouchOTP that runs on this Mac
// keeps what it is sending (Sharing). macOS ignores TMPDIR for it, so the folder comes from test.sh. Before any test.
@MainActor func useOwnTemporaryFolder() {
    func plain(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
    let real = plain(URL.temporaryDirectory.appendingPathComponent("Sharing",isDirectory:true))
    if let own = ProcessInfo.processInfo.environment["TOUCHOTP_TEMP"], !own.isEmpty { AppModel.temporary = URL(fileURLWithPath:own,isDirectory:true) }
    guard plain(AppModel.outbox) != real else {
        print("FAILED the tests would empty the real Sharing folder, which a running TouchOTP uses: \(real). Run them with bash iOS/test.sh. Nothing was changed.")
        exit(1)
    }
}

struct Failed: Error { let message: String }
func expect(_ ok: Bool,_ message: String) throws { if !ok { throw Failed(message:message) } }
func refuses(_ message: String,_ body: () async throws -> Void) async throws {
    do { try await body() } catch { return }
    throw Failed(message:message)
}

// Fails the run when no test has finished for the given time. It has its own thread, so it also works while
// the main actor is blocked. The lock guards what that thread shares with the tests.
final class Watchdog: @unchecked Sendable {
    static let shared = Watchdog()
    private let lock = NSLock()
    private var since = DispatchTime.now()
    private var running: String?, last: String?
    func began(_ name: String) {
        lock.lock()
        running = name
        lock.unlock()
    }
    func finished() {
        lock.lock()
        last = running
        running = nil
        since = DispatchTime.now()
        lock.unlock()
    }
    func start(minutes: Int) {
        lock.lock()
        since = DispatchTime.now()
        lock.unlock()
        Thread.detachNewThread { [self] in
            let limit: DispatchTimeInterval = DispatchTimeInterval.seconds(minutes * 60)
            while true {
                Thread.sleep(forTimeInterval:1)
                lock.lock()
                let began: DispatchTime = since
                let current: String? = running
                let previous: String? = last
                lock.unlock()
                let due: DispatchTime = began + limit
                if DispatchTime.now() < due { continue }
                var test: String = "none had started"
                if let name: String = current { test = "running: \(name)" }
                else if let name: String = previous { test = "last finished: \(name)" }
                print("FAILED no test finished in \(minutes) minutes,",test)
                exit(1)
            }
        }
    }
}

@MainActor enum Checks {
    static let wanted = CommandLine.arguments.dropFirst().first
    static var passed = 0, failed = 0
}
@MainActor func test(_ name: String,_ body: @MainActor () async throws -> Void) async {
    if let wanted = Checks.wanted, name != wanted, !name.hasPrefix(wanted+" ") { return }
    Watchdog.shared.began(name)
    do { try await body(); Checks.passed += 1; print("ok    ",name) }
    catch { Checks.failed += 1; print("FAILED",name,"-",(error as? Failed)?.message ?? error.localizedDescription) }
    Watchdog.shared.finished()
}
// A new empty folder inside this run's scratch home.
func scratchFolder() throws -> URL {
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(UUID().uuidString,isDirectory:true)
    try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
    return url
}
func demoAccount(_ site: String,digits: Int = 6,period: Int = 30) -> Account {
    Account(site:site,username:"demo@example.com",url:"",tags:"",notes:"",
            token:Token(key:Data((site+"-demo-only-not-a-real-key").utf8),digits:digits,period:period))
}

// The demo iPhone's sharing keys. A test that makes or erases a vault takes a device of its own: a new vault deletes the keys
// of its device, and other tests open shares that were made for DemoSharing.this.
extension DemoSharing {
    static func own() -> ShareDevice { let made = device("demo-this-iphone"); _ = try? made.handles(create:true); return made }
    static var isWhole: Bool { (try? this.handles(create:false))??.agreeKey == keys("demo-this-iphone").agree }
}
