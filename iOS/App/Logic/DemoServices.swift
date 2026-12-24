#if DEBUG
import CoreGraphics
import CryptoKit
import Foundation

// Made-up accounts for the simulator and for tests. Never in a release build.
enum DemoScenario: String, CaseIterable, Sendable {
    case full, empty, many, digits                                  // open
    case trash, trashOnly                                           // open, with deleted accounts. The second has no others
    case locked, canceled, failed, lockedOut, notEnrolled, turnedOff, noPasscode, unopenable, notNow
    case cloudOn, cloudTrouble, cloudStrangers, cloudKeyStays, cloudLate    // open, iCloud on
    case cloudOff, cloudLooking, cloudBusy, cloudReady, cloudEarly, cloudPassword, cloudNothing, cloudMissing, cloudUnproven   // no vault yet
    case cloudDeleted                                               // open, iCloud off, and one account was deleted in iCloud
    case newTurnedOff, newLockedOut                                 // no vault yet, and Face ID says no
    case newFace, newFaceWaits                                      // the enrolled faces changed, with iCloud and without
    case faceUnread                                                 // the Keychain gave no answer about the faces
    case cloudNewFace                                               // the same, and no vault yet
}

enum DemoScreen: String, CaseIterable, Sendable {
    case list, search, detail, remove, setupQR, add, cameraOff, manual, review, edit, connect, settings, password, export, restore, trash
    case erase, newKey                                              // Delete the iCloud Copy, and a new Recovery Key
    case oldAccounts, oldAccountsCame               // Get My Accounts: the question for a replaced Recovery Key, and what came
    case typeAnother                                // the Connect page with a field beside the key from iCloud Keychain
    case changeKey, turnOff, startOver, eraseRest, restPage         // the questions of those, and an erase that did not finish
    case pin, pinSetup, pinOn                       // the Access PIN: on the lock screen, offered, and in Settings. With -pin YES it is set
    case settingsEnd, keyShown                      // Settings scrolled to its end, and the Recovery Key shown after Face ID
    case devices, dailyBackups                      // the pages of those, over Settings
    case exportReady                                // Export after a made-up File Password, with the file ready to save
    case people, person, addPerson, myCode, scanCode, sendCard, yourName        // Settings, People and its steps
    case shareAccount, shareReady                   // Share on an account's page: choosing a person, and the share sheet
    case cardWords, received, shareEnded, shareOther, cardUpdated   // a card or a share that came as a file, see DemoSharing
    case strangerShare, shareAdded, vouchedShare                   // a share from someone new (before, and after its account is added: no offer), and one that updates Jamie
    case coveredShare                                               // a share that arrives while the scene is still inactive after Face ID (3 s), then the cover clears
    case openingFile                                                // the plain screen while a file that opened the app is read
    case cardSent, replyWords                                       // 2.7.1: a card answered with the owner's own card, and a reply to the owner's card
}

// Set with launch arguments: -demo full -screen detail
enum Demo {
    static var scenario: DemoScenario? { UserDefaults.standard.string(forKey:"demo").flatMap(DemoScenario.init) }
    static var screen: DemoScreen? { UserDefaults.standard.string(forKey:"screen").flatMap(DemoScreen.init) }
    // -link otpauth://…: as if iOS had handed the app this link.
    static var link: URL? { UserDefaults.standard.string(forKey:"link").flatMap { URL(string:$0) } }
    // -touch YES: a device with Touch ID, as most iPads are. No simulator says so by itself.
    static var touch: Bool { UserDefaults.standard.bool(forKey:"touch") }
    // -captured YES: as if the screen were recorded or mirrored, which no simulator can say by itself.
    static var captured: Bool { UserDefaults.standard.bool(forKey:"captured") }
    // The Recovery Key of the made-up Macs.
    static let password = "DEMQ2-DEMR3-DEMS4-DEMT5-DEMU6-DEMV7"
    // A made-up Recovery Key that was replaced, and what it still opens: two accounts that the phone does not have, and one that
    // was changed here since. One device's file is still on its way.
    static let oldPassword = "DEMA2-DEMB3-DEMC4-DEMD5-DEME6-DEMF7"
    static var oldKey: OldKey {
        var all = mac
        all[0].notes = "An older note"
        return OldKey(certain:true,connects:false,bodies:[SharedBody(accounts:all,marks:[:],gone:[:])],others:1,newest:Date().addingTimeInterval(-86_400),unread:Unread(away:1))
    }
    // A File Password for the export pictures.
    static let filePassword = "demo-file-password"
    static let salt = Data(SHA256.hash(data:Data("demo-salt".utf8)))

    // The same site always gets the same ID and key, so two demo devices agree.
    static func account(_ site: String,_ username: String,url: String = "",tags: String = "",notes: String = "",
                        login: String? = nil,digits: Int = 6,period: Int = 30,icon: Bool = false) -> Account {
        let b = Array(SHA256.hash(data:Data((site+username).utf8)))
        let id = UUID(uuid:(b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15]))
        return Account(id:id,site:site,username:username,url:url,tags:tags,notes:notes,
                       token:Token(key:Data((site+"-demo-only-not-a-real-key").utf8),digits:digits,period:period),
                       customLoginURL:login,icon:icon ? picture(site) : nil)
    }
    static let full = [
        account("Harbor Mail","alex@example.com",url:"mail.example.com",tags:"work, mail",icon:true),
        account("Northwind Bank","alex.morgan",url:"bank.example.com",tags:"money",notes:"Joint account. The branch number is on the card.",
                login:"login.bank.example.com/personal",icon:true),
        account("Pixel Foundry","studio@example.com",url:"pixel.example.com",tags:"work, design"),
        account("Juniper Cloud","admin@example.com",url:"cloud.example.com",tags:"work, servers",notes:"Production",icon:true),
        account("The Very Long Name of a Regional Insurance Company","alexandra.morgan.household@insurance.example.com",
                url:"insurance.example.com",tags:"home"),
        account("Acorn Payroll","alex@example.com",url:"payroll.example.com",tags:"work, money",icon:true),
        account("Cedar Travel","alex.travels",url:"travel.example.com"),
        account("Lumen Photos","alex@example.com",url:"photos.example.com",tags:"family",icon:true),
        account("Orbit Social","@alexmorgan",url:"social.example.com"),
        account("Tidepool Games","alex_plays",url:"games.example.com",tags:"fun")
    ]
    // Deleted accounts and how many days each has left.
    static let deleted = [
        (account("Willow Books","alex@example.com",url:"books.example.com",icon:true),30),
        (account("Granite Insurance","alexandra.morgan@example.com",url:"granite.example.com"),12),
        (account("Copper Kettle","alex.morgan",url:"kettle.example.com",icon:true),2),
        (account("Saffron Market","alex@example.com",url:"market.example.com"),1)
    ]
    // The same moment at every start, long after the first possible deletion, so every picture shows the same days.
    static let now = Trash.began+60*Trash.day
    static let digits = [
        account("Six Digits","30 seconds"),account("Six Slow Digits","60 seconds",period:60),
        account("Seven Digits","30 seconds",digits:7),account("Seven Slow Digits","60 seconds",digits:7,period:60),
        account("Eight Digits","30 seconds",digits:8,icon:true),account("Eight Slow Digits","60 seconds",digits:8,period:60)
    ]
    static let many = (1...200).map { account(String(format:"Demo Site %03d",$0),"user\($0)@example.com",url:"site\($0).example.com",icon:$0 % 3 == 0) }
    // What a made-up Mac keeps in iCloud: some accounts the phone has, some it does not.
    static let mac = Array(full.prefix(4))+[account("Maple Library","alex@example.com",url:"library.example.com",icon:true),
                                            account("Summit Gym","alex.morgan",url:"gym.example.com")]

    // A simple drawing, different for each site.
    static func picture(_ site: String) -> Data? {
        guard let ctx = CGContext(data:nil,width:128,height:128,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let (r,g,b) = LetterIcon.color(site)
        ctx.setFillColor(red:r,green:g,blue:b,alpha:1)
        ctx.fillEllipse(in:CGRect(x:6,y:6,width:116,height:116))
        ctx.setFillColor(red:1,green:1,blue:1,alpha:1)
        switch site.utf8.count % 3 {
        case 0: ctx.fill([CGRect(x:40,y:40,width:48,height:48)])
        case 1: ctx.fillEllipse(in:CGRect(x:38,y:38,width:52,height:52))
        default:
            ctx.addLines(between:[CGPoint(x:64,y:96),CGPoint(x:96,y:42),CGPoint(x:32,y:42)])
            ctx.fillPath()
        }
        return ctx.makeImage().flatMap(IconImage.draw)
    }
}

extension DemoScenario {
    var accounts: [Account] {
        switch self {
        case .empty, .cloudLate, .trashOnly: return []
        case _ where !hasVault: return []
        case .digits: return Demo.digits
        case .many: return Demo.many
        default: return Demo.full
        }
    }
    var deleted: [(Account,Int)] {
        switch self {
        case .trash: return Demo.deleted
        case .trashOnly: return Array(Demo.deleted.prefix(2))
        default: return []
        }
    }
    var hasVault: Bool {
        switch self {
        case .cloudOff, .cloudLooking, .cloudBusy, .cloudReady, .cloudEarly, .cloudPassword, .cloudNothing, .cloudMissing, .cloudUnproven, .newTurnedOff, .newLockedOut, .cloudNewFace: return false
        default: return true
        }
    }
    var syncs: Bool { [.cloudOn,.cloudTrouble,.cloudStrangers,.cloudKeyStays,.cloudLate,.newFace].contains(self) }
    var finding: CloudFinding {
        switch self {
        case .cloudOff: return .off
        case .cloudLooking: return .looking
        case .cloudBusy: return .downloading(2)
        case .cloudEarly: return .ready(0)
        case .cloudPassword: return .needsPassword(2)
        case .cloudMissing: return .missing(2)
        case .cloudUnproven: return .unproven
        case .newFace, .cloudNewFace: return .asksPassword(2)
        case .cloudNothing, .empty: return .nothing
        default: return .ready(2)
        }
    }
    var problem: LockProblem? {
        switch self {
        case .canceled: return .canceled
        case .failed: return .failed
        case .lockedOut, .newLockedOut: return .lockedOut
        case .notEnrolled: return .notEnrolled
        case .turnedOff, .newTurnedOff: return .turnedOff
        case .noPasscode: return .noPasscode
        case .unopenable: return .unopenable
        case .notNow: return .notNow
        case .newFace: return .newFace
        case .faceUnread: return .faceUnread
        case .newFaceWaits: return .newFaceWaits(58)
        default: return nil
        }
    }
}

extension Services {
    static func demo(_ scenario: DemoScenario) -> Services {
        let cloud = DemoCloud(scenario)
        var phone = PhoneActions()
        // No website is asked: the drawing arrives as late as a real icon would.
        phone.fetchIcon = { account in
            try? await Task.sleep(for:.seconds(1))
            return Demo.picture(account.site)
        }
        return Services(vault:DemoVault(scenario,cloud:cloud),cloud:cloud,phone:phone)
    }
}

// The "file": it outlives a visit, as the real one does, but only in memory.
final class DemoVault: VaultService, @unchecked Sendable {
    private let lock = NSLock(), cloud: any CloudService
    private var saved: VaultBody?
    private var problem: LockProblem?
    private var waits: Bool
    let chip = DemoChip(), pinStore = DemoPinStore()
    private let pins: PinGuard
    private static let header = Data("a demo vault".utf8)
    init(_ scenario: DemoScenario = .full,cloud: any CloudService = DemoCloud()) {
        self.cloud = cloud
        problem = scenario.problem
        waits = scenario == .locked
        pins = PinGuard(chip:chip.chip,store:pinStore.store)
        if Demo.pin, scenario.hasVault { try? pins.set(Demo.accessPin,key:SymmetricKey(size:.bits256),header:Self.header) }
        guard scenario.hasVault else { return }
        let accounts = scenario.accounts, deleted = scenario.deleted.sorted { $0.1 < $1.1 }
        let all = accounts+deleted.map(\.0)
        var sync: SyncState?
        if scenario.syncs { sync = Sync.record(all,over:[],in:SyncState(password:Demo.password,salt:Demo.salt)) }
        var body = VaultBody(accounts:all,sync:sync,sharing:DemoSharing.book)
        // Deleted one after the other, the oldest first, each on its own day.
        for (account,left) in deleted {
            body = Sync.change(body,to:body.accounts.filter { $0.id != account.id },now:Demo.now-(Trash.days-left)*Trash.day)
        }
        saved = body
    }
    var body: VaultBody? {
        get { lock.withLock { saved } }
        set { lock.withLock { saved = newValue } }
    }
    var exists: Bool { body != nil }
    var unlockName: String { Demo.touch ? "Touch ID" : "Face ID" }
    func open(_ reason: String) async throws -> any VaultSession {
        // "locked" stays at the question, as if nobody looked at the phone.
        if lock.withLock({ let first = waits; waits = false; return first }) {
            try? await Task.sleep(for:.seconds(3600))
            throw LockProblem.canceled
        }
        let no = lock.withLock { () -> LockProblem? in
            let now = problem
            if now == .canceled || now == .failed || now == .notNow || now == .faceUnread { problem = nil }   // the next try works
            return now
        }
        if no == .newFace { throw FaceChanged(gate:DemoGate(vault:self)) }
        if let no = no { throw no }
        return visit()
    }
    fileprivate func visit() -> any VaultSession {
        lock.withLock { problem = nil }
        pins.opened()
        return DemoSession(self,cloud:cloud)
    }
    func confirm(_ reason: String) async throws {}
    func clearLockout() async throws { lock.withLock { if problem == .lockedOut { problem = nil } } }
    func setAside() async throws { lock.withLock { problem = nil; saved = nil }; try? pins.turnOff() }
    var hasPin: Bool { true }
    var canShare: Bool { true }
    func pinState() async -> PinState { pins.state(exists ? Self.header : nil) }
    // A right PIN trusts the new face, as the Recovery Key does. The hour without iCloud never offers it.
    func open(pin: String) async throws -> any VaultSession {
        guard exists else { throw PinProblem.off }
        _ = try pins.open(pin,header:Self.header)
        return visit()
    }
    func setPin(_ pin: String,for session: any VaultSession,while pass: StepPass) async throws {
        try? await Task.sleep(for:.seconds(0.3))
        try pass.run { try pins.set(pin,key:SymmetricKey(size:.bits256),header:Self.header) }
    }
    func turnOffPin(while pass: StepPass) async throws { try pass.run { try pins.turnOff() } }
}

private struct DemoGate: VaultGate {
    let vault: DemoVault
    func enter(_ password: String) async throws -> any VaultSession {
        guard samePassword(password,Demo.password) else { throw Problem(FaceGuard.wrong) }
        return vault.visit()
    }
}

actor DemoSession: VaultSession {
    private let vault: DemoVault, cloud: any CloudService
    private var body: VaultBody
    private var moved: [TrashItem] = []
    private var unsent = false, sending: Task<Void,Never>?
    init(_ vault: DemoVault,cloud: any CloudService) {
        self.vault = vault
        self.cloud = cloud
        body = vault.body ?? VaultBody(accounts:[],sync:nil)
    }
    func accounts() -> [Account] { body.accounts }
    func add(_ entry: Account) throws -> [Account] {
        try entry.validate()
        guard !body.accounts.contains(where:{ $0.token.key == entry.token.key }) else {
            throw Problem("This account is already in TouchOTP. Open it to make changes.")
        }
        return try save(body.accounts+[entry])
    }
    func replace(_ old: Account,with new: Account) throws -> [Account] {
        let i = try place(old)
        var kept = new
        kept.id = old.id
        kept.token = old.token
        try kept.validate()
        var next = body.accounts
        next[i] = kept
        return try save(next)
    }
    func remove(_ account: Account) throws -> [Account] {
        let i = try place(account)
        var next = body.accounts
        next.remove(at:i)
        return try save(next)
    }
    func trash() -> [TrashItem] { Sync.items(body,now:Demo.now) }
    func taken() -> [TrashItem] { defer { moved = [] }; return moved }
    func putBack(_ id: UUID) throws -> [Account] {
        store(try Sync.putBack(id,in:body,now:Demo.now,from:2))
        return body.accounts
    }
    func erase(_ ids: Set<UUID>) throws -> [Account] {
        store(Sync.erase(ids,in:body))
        return body.accounts
    }
    func fillIcon(_ icon: Data,for id: UUID) throws -> [Account] {
        guard let i = body.accounts.firstIndex(where:{ $0.id == id && $0.icon == nil }) else { return body.accounts }
        var next = body.accounts
        next[i].icon = icon
        return try save(next)
    }
    func importAccounts(_ incoming: [Account]) throws -> [Account] {
        let next = try adding(incoming,to:body.accounts)
        return next == body.accounts ? next : try save(next)
    }
    func getOldAccounts(_ old: OldKey,while pass: StepPass) throws -> OldAccounts {
        let (next,result) = try old.added(to:body)
        try pass.run { if next != body { store(next) } }
        return result
    }
    func backup(password: String) throws -> Data { try Backup.seal(body.accounts,password:password) }
    func openBackup(_ file: Data,password: String?) throws -> [Account] {
        guard let password = password ?? body.sync?.password else { throw Problem("Enter the File Password of this backup.") }
        return try Backup.open(file,password:password)
    }
    func syncing() -> Bool { body.sync != nil }
    func refresh() async -> [Account] {
        guard let before = body.sync else { return body.accounts }
        let others = await cloud.others(before)
        // Against the body as it is now, not as it was before the wait.
        guard body.sync != nil, let merged = try? Sync.merge(body,with:others,now:Demo.now) else { return body.accounts }
        if merged != body { store(merged) }
        return body.accounts
    }
    func finishSending() async { while let now = sending { await now.value } }
    func connect(_ state: SyncState) async throws -> [Account] {
        func joined() -> SyncState {
            guard var now = body.sync else { return state }
            (now.password,now.salt,now.key) = (state.password,state.salt,state.key)
            return now
        }
        let others = await cloud.others(joined())
        var mine = body
        mine.sync = joined()
        let before = body
        body = try Sync.merge(mine,with:others,now:Demo.now,joining:true)
        moved += Sync.moved(before,body,now:Demo.now)
        if let now = body.sync { await cloud.connected(now) }
        store(body)
        return body.accounts
    }
    func disconnect() async throws {
        store(Sync.alone(body))
        await cloud.disconnected()
    }
    func backupPassword() -> String? { body.sync?.password }
    // Sharing with the made-up keys of this device, at the demos' fixed moment.
    func sharing<T: Sendable>(_ work: @escaping @Sendable (VaultBody,Int,Int,ShareDevice) throws -> (T,VaultBody)) async throws -> T {
        try? await Task.sleep(for:.seconds(0.2))
        let (answer,next) = try work(body,Demo.now,2,DemoSharing.this)
        if next != body { store(next) }
        return answer
    }

    private func place(_ account: Account) throws -> Int {
        guard let i = body.accounts.firstIndex(of:account) else {
            throw Problem("This account changed on another device. Nothing was saved. Open it again.")
        }
        return i
    }
    private func save(_ accounts: [Account]) throws -> [Account] {
        let next = try checked(accounts)
        store(Sync.change(body,to:next,now:Demo.now,from:2))
        return next
    }
    private func store(_ next: VaultBody) {
        body = next
        vault.body = next
        unsent = next.sync != nil
        guard unsent, sending == nil else { return }
        sending = Task { await send() }
    }
    // Always the newest body, so two quick saves cannot arrive in the wrong order.
    private func send() async {
        while unsent, body.sync != nil {
            unsent = false
            await cloud.send(body)
        }
        sending = nil
    }
}

final class DemoCloud: CloudService, @unchecked Sendable {
    fileprivate let lock = NSLock()
    private let scenario: DemoScenario
    private var now: CloudStatus
    fileprivate var demoDevices = Demo.otherDevices         // the Devices page can remove them
    init(_ scenario: DemoScenario = .full) {
        self.scenario = scenario
        now = CloudStatus()
        if [.eraseRest,.restPage].contains(Demo.screen) { now.erasing = true; return }     // an erase that did not finish, iCloud off
        guard scenario.syncs else { return }
        now = CloudStatus(on:true,devices:3,updated:Date().addingTimeInterval(-120))
        if scenario == .cloudTrouble {
            now.updated = Date().addingTimeInterval(-2*86400)
            now.problem = CloudWords.full
        }
        if scenario == .cloudStrangers { now.strangers = 2 }
        if scenario == .cloudKeyStays { (now.strangers,now.keyStays,now.problem) = (1,true,CloudText.otherKey) }
        if scenario == .cloudLate { now.waiting = 2 }
    }
    func status() async -> CloudStatus { lock.withLock { now } }
    // The pictures of Get My Accounts need a page that asks for a key, whatever else the scenario is.
    func search() -> AsyncStream<CloudFinding> {
        AsyncStream { $0.yield([.oldAccounts,.oldAccountsCame].contains(Demo.screen) ? .needsPassword(2) : scenario.finding) }
    }
    func join(password: String?) async throws -> SyncState {
        if password?.trimmed == Demo.oldPassword { throw Demo.oldKey }
        switch scenario.finding {
        case .off: throw Problem(CloudWords.off)
        case .looking, .downloading: throw Problem(CloudWords.downloading)
        case .nothing: throw Problem(CloudWords.nothing)
        case .needsPassword where password == nil, .missing where password == nil, .unproven where password == nil: throw Problem(CloudWords.late)
        case .asksPassword where password == nil: throw LockProblem.newFace
        case .needsPassword, .missing, .unproven, .asksPassword, .ready: break
        }
        if let password = password, password.trimmed != Demo.password, madePassword(password) != Demo.password {
            throw Problem(CloudWords.wrong)
        }
        return SyncState(password:Demo.password,salt:Demo.salt)
    }
    func startNew(noOtherDevice: Bool) async throws -> SyncState {
        guard noOtherDevice, scenario.finding == .nothing else {
            throw Problem(CloudWords.taken)
        }
        return SyncState(password:Sync.newPassword(),salt:Sync.newSalt())
    }
    func others(_ state: SyncState) async -> [SharedBody] {
        guard state.password == Demo.password, scenario != .cloudTrouble, scenario != .cloudLate, scenario != .cloudEarly else { return [] }
        let device = UUID(uuid:(0xDE,0xA0,0,0,0,0,0x40,0,0x80,0,0,0,0,0,0,1))
        let marks = Dictionary(uniqueKeysWithValues:Demo.mac.map { ($0.id,Mark(count:1,device:device)) })
        let gone = scenario == .cloudDeleted ? [Demo.account("Cedar Travel","alex.travels").id:Mark(count:9,device:device)] : [:]
        return [SharedBody(accounts:Demo.mac,marks:marks,gone:gone)]
    }
    func send(_ body: VaultBody) async {
        lock.withLock { if now.problem == nil { now.updated = Date() } }
    }
    func connected(_ state: SyncState) async {
        lock.withLock {
            switch scenario.finding {
            case .ready(let n), .needsPassword(let n), .asksPassword(let n): now.devices = n+1
            default: now.devices = 1
            }
            now.on = true
            now.strangers = 0
        }
    }
    func disconnected() async { lock.withLock { now = CloudStatus() } }
}
// Delete the iCloud Copy: two made-up devices that may still use iCloud, one of them not here yet.
extension DemoCloud {
    func eraseCheck(_ state: SyncState) async -> EraseCheck {
        try? await Task.sleep(for:.seconds(0.3))
        return EraseCheck(devices:[CloudDevice(file:"TouchOTP-1A2B3C4D.touchotp",changed:Date().addingTimeInterval(-2*86_400)),CloudDevice(file:"TouchOTP-9F8E7D6C.touchotp",changed:nil)])
    }
}
extension DemoSession {
    func eraseCheck() async -> EraseCheck { await cloud.eraseCheck(SyncState(password:Demo.password,salt:Demo.salt)) }
    // A new made-up key for the page that shows it. Nothing is sealed again.
    func changeKey() async throws -> String {
        guard body.sync != nil else { throw Problem(CloudWords.off) }
        return Sync.newPassword()
    }
}

// The Devices and Daily Backups pages: two made-up devices, and three days of this one's daily backups. The days hold
// accounts the list has, and the deleted ones of the Trash demo, which it has not.
extension Demo {
    static let otherDevices = [
        CloudDevice(file:"TouchOTP-1A2B3C4D.touchotp",changed:Date().addingTimeInterval(-2*86_400),name:"iPad"),
        CloudDevice(file:"TouchOTP-9F8E7D6C.touchotp",changed:Date().addingTimeInterval(-90*86_400),name:"Mac")
    ]
    static func copies(_ state: SyncState) -> [DailyCopy] {
        (0..<3).map { back in
            let day = SyncFolder.day(Date(timeIntervalSince1970:TimeInterval(Demo.now-back*Trash.day+Trash.day/2)))      // noon, so every time zone has the same day
            return DailyCopy(file:"TouchOTP-"+state.device.uuidString.prefix(8)+"-"+day+SyncFolder.suffix,day:day)
        }
    }
    static let copied = Array(full.prefix(3))+deleted.map(\.0)
}
extension DemoCloud {
    func devices(_ state: SyncState) async -> [CloudDevice] { lock.withLock { demoDevices } }
    func remove(_ device: CloudDevice) async throws {
        try? await Task.sleep(for:.seconds(0.3))
        lock.withLock { demoDevices.removeAll { $0.file == device.file } }
    }
    func copies(_ state: SyncState) async -> [DailyCopy] { Demo.copies(state) }
    func accounts(in copy: DailyCopy,_ state: SyncState) async throws -> [Account] {
        guard Demo.copies(state).contains(copy) else { throw Problem(Cloud.copyUnread) }
        return Demo.copied
    }
}
extension DemoSession {
    func devices() async -> [CloudDevice] {
        guard let state = body.sync else { return [] }
        let this = CloudDevice(file:SyncFolder.name(state.device),changed:nil,name:state.name ?? DeviceName.standard,isThis:true)
        return [this]+(await cloud.devices(state))
    }
    func rename(_ typed: String) async throws -> [CloudDevice] {
        guard let name = DeviceName.tidy(typed) else { throw Problem(DeviceName.problem) }
        guard var next = body.sync else { throw Problem(CloudWords.off) }
        next.name = name
        var changed = body
        changed.sync = next
        store(changed)
        return await devices()
    }
    func removeDevice(_ device: CloudDevice) async throws { try await cloud.remove(device) }
    func copies() async -> [DailyCopy] {
        guard let state = body.sync else { return [] }
        return await cloud.copies(state)
    }
    func accounts(in copy: DailyCopy) async throws -> [Account] {
        guard let state = body.sync else { throw Problem(CloudWords.off) }
        return try await cloud.accounts(in:copy,state)
    }
}
#endif
