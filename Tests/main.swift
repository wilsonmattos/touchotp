import Foundation
#if os(macOS)
import CryptoKit
import CoreImage
#else
import Crypto
#endif

var checks = 0
func expect(_ test: Bool,_ message: String) {
    if !test { fatalError("FAILED \(message)") }
    checks += 1
}
func rejects(_ body: () throws -> Void) {
    do { try body(); fatalError("Expected rejection") } catch { checks += 1 }
}
func runSyncTests(_ merged: [Account],_ k: SymmetricKey,_ header: Data) throws {
    // Several Macs sharing one folder.
    func record(_ name: String,_ byte: UInt8) -> Account { Account(site:name,username:"u",url:"",tags:"",notes:"",token:Token(key:Data(repeating:byte,count:20))) }
    func shared(_ a: [Account],_ s: SyncState) -> SharedBody { SharedBody(accounts:a,marks:s.marks,gone:s.gone) }
    let secret = Sync.newPassword(), salt = Sync.newSalt()
    try Backup.checkPassword(secret)
    expect(secret.count == 35 && secret != Sync.newPassword(),"generated password")
    var a1 = [record("One",1),record("Two",2)]
    var s1 = Sync.record(a1,over:[],in:SyncState(password:secret,salt:salt))
    var (a2,s2) = try Sync.merge([],SyncState(password:secret,salt:salt),with:[shared(a1,s1)])
    expect(Set(a2) == Set(a1) && s2.marks == s1.marks,"second Mac receives everything")
    expect(try Sync.merge(a1,s1,with:[shared(a2,s2)]) == (a1,s1),"nothing new, nothing changes")
    // Remove on one Mac, edit and add on the other.
    let removed = a1[0].id, edited = a1[1].id
    var next = a1.filter { $0.id != removed }
    s1 = Sync.record(next,over:a1,in:s1); a1 = next
    next = a2; next[next.firstIndex { $0.id == edited }!].tags = "new"; next.append(record("Three",3))
    s2 = Sync.record(next,over:a2,in:s2); a2 = next
    let m1 = try Sync.merge(a1,s1,with:[shared(a2,s2)]), m2 = try Sync.merge(a2,s2,with:[shared(a1,s1)])
    let sameList = Set(m1.0) == Set(m2.0), sameMarks = m1.1.marks == m2.1.marks && m1.1.gone == m2.1.gone
    expect(sameList && sameMarks,"both Macs agree")
    let goneOne = !m1.0.contains { $0.id == removed }, tag = m1.0.first { $0.id == edited }?.tags
    expect(m1.0.count == 2 && goneOne && tag == "new","removal and edit both arrive")
    expect(try Sync.merge(m1.0,m1.1,with:[shared([record("One",1)],SyncState(password:"",salt:salt)),shared(a2,s2)]) == m1,"an old file cannot undo newer changes")
    // An edit made after seeing more changes outranks a stale removal.
    var s3 = m1.1, a3 = m1.0
    a3[0].notes = "later"; s3 = Sync.record(a3,over:m1.0,in:s3)
    var stale = m2.1; stale.gone[a3[0].id] = Mark(count:1,device:UUID()); stale.marks[a3[0].id] = nil
    expect(try Sync.merge(a3,s3,with:[shared(m2.0.filter { $0.id != a3[0].id },stale)]).0.contains(a3[0]),"newer edit survives older removal")
    // The same account imported separately on each Mac becomes one entry.
    let twinA = record("Twin",9), twinB: Account = { var x = twinA; x.id = UUID(); x.icon = Data([1]); return x }()
    let tA = Sync.record([twinA],over:[],in:SyncState(password:secret,salt:salt)), tB = Sync.record([twinB],over:[],in:SyncState(password:secret,salt:salt))
    let wA = try Sync.merge([twinA],tA,with:[shared([twinB],tB)]), wB = try Sync.merge([twinB],tB,with:[shared([twinA],tA)])
    expect(wA.0.count == 1 && wA.0 == wB.0 && wA.0[0].icon == Data([1]),"twins collapse the same way on both")
    let again = try Sync.merge(wA.0,wA.1,with:[shared(wB.0,wB.1)]).0, old = try Sync.merge(wA.0,wA.1,with:[shared([twinA],tA),shared([twinB],tB)]).0
    expect(again == wA.0 && old == wA.0,"twins stay collapsed")
    // Random edits on three Macs always settle on the same answer.
    var seed: UInt64 = 42
    func roll(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
    var macs: [([Account],SyncState)] = (0..<3).map { _ in ([],SyncState(password:secret,salt:salt)) }
    for step in 0..<400 {
        let i = roll(3)
        if roll(3) == 0 { macs[i] = try Sync.merge(macs[i].0,macs[i].1,with:macs.enumerated().filter { $0.offset != i && roll(4) > 0 }.map { shared($0.element.0,$0.element.1) }); continue }
        var list = macs[i].0
        switch roll(3) {
        case 0: var r = record("S\(step)",UInt8(step % 251)); r.notes = "\(step)"; list.append(r)
        case 1: if !list.isEmpty { list[roll(list.count)].tags = "t\(step)" }
        default: if !list.isEmpty { list.remove(at:roll(list.count)) }
        }
        macs[i].1 = Sync.record(list,over:macs[i].0,in:macs[i].1); macs[i].0 = list
    }
    for _ in 0..<2 { for i in 0..<3 { macs[i] = try Sync.merge(macs[i].0,macs[i].1,with:macs.enumerated().filter { $0.offset != i }.map { shared($0.element.0,$0.element.1) }) } }
    let sets = macs.map { Set($0.0) }
    expect(!sets[0].isEmpty && sets[0] == sets[1] && sets[1] == sets[2],"three Macs settle")
    expect(macs[0].1.marks == macs[2].1.marks,"three Macs agree on changes")
    // Files: sealed like backups, readable by Import, refused when altered.
    let shareKey = try Backup.derive(secret,salt:salt)
    let sealedShare = try Backup.sealShared(shared(m1.0,m1.1),key:shareKey,salt:salt)
    let reopenedShare = try Backup.openShared(sealedShare,key:shareKey)
    expect(Backup.salt(of:sealedShare) == salt && reopenedShare == shared(m1.0,m1.1),"shared file")
    expect(try Backup.open(sealedShare,password:secret) == m1.0,"Import reads a shared file")
    expect(sealedShare.range(of:Data("Three".utf8)) == nil && sealedShare.range(of:Data(secret.utf8)) == nil,"nothing readable in a shared file")
    var bent = sealedShare; bent[bent.count-3] ^= 1
    rejects { _ = try Backup.openShared(bent,key:shareKey) }
    // Daily copies: one per day, the newest 30, and never another Mac's files.
    let place = FileManager.default.temporaryDirectory.appendingPathComponent("touchotp-history-"+UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:place) }
    let box = SyncFolder(url:place), macA = UUID(), macB = UUID()
    try box.keepDaily(sealedShare,macB,day:"2020-01-01")
    for n in 1...40 { try box.keepDaily(sealedShare,macA,day:String(format:"2026-%02d-%02d",n <= 28 ? 1 : 2,n <= 28 ? n : n-28)) }
    try box.keepDaily(Data("newer".utf8),macA,day:"2026-02-12")
    let kept = try FileManager.default.contentsOfDirectory(atPath:box.history.path).sorted()
    let own = kept.filter { $0.contains(macA.uuidString.prefix(8)) }
    expect(own.count == 30 && own.first!.contains("2026-01-11") && own.last!.contains("2026-02-12"),"keep the newest 30 days")
    expect(kept.count == 31,"leave the other Mac's copies alone")
    expect(try Data(contentsOf:box.history.appendingPathComponent(own.last!)) == Data("newer".utf8),"one copy per day, the latest")
    expect(box.files().isEmpty && SyncFolder.day(Date(timeIntervalSince1970:86400*200)).hasPrefix("1970-07-"),"history is not read as another Mac")
    // Bringing a removed account back from a copy also brings it back elsewhere.
    let lost = record("Lost",4), full = Sync.record([lost],over:[],in:SyncState(password:secret,salt:salt)), emptied = Sync.record([],over:[lost],in:full)
    let restored = try merge([lost],into:[]), after = Sync.record(restored,over:[],in:emptied)
    expect(try Sync.merge([],emptied,with:[shared(restored,after)]).0 == [lost],"restore wins over the earlier removal")
    // Vaults: the plain list is unchanged until sync is on.
    let synced = VaultBody(accounts:m1.0,sync:m1.1)
    expect(try decodeBody(encodeBody(synced,key:k,aad:header),key:k,aad:header) == synced,"vault keeps sync state")
    expect(try decodeBody(encodeVault(merged,key:k,aad:header),key:k,aad:header) == VaultBody(accounts:merged,sync:nil),"earlier vault opens")
    expect(try decodeVault(encodeBody(VaultBody(accounts:merged,sync:nil),key:k,aad:header),key:k,aad:header) == merged,"unsynced vault still a plain list")
}
func runTests() throws {
    let s = "12345678901234567890"
    let key = Data(s.utf8)
    let example = Account(site:"GitHub",username:"wil+dev@example.com",url:"https://github.com/team",
        tags:"work, ops",notes:"café",token:Token(key:key))
    if CommandLine.arguments.contains("--tty") {
        let copied = try terminalPicker([example,example],lifetime:4) { _,_ in print("COPY_CALLED") }
        print(copied ? "confirmed" : "dismissed")
        return
    }
    let times: [TimeInterval] = [59,1111111109,1111111111,1234567890,2000000000,20000000000]
    let expected = [
        ["94287082","07081804","14050471","89005924","69279037","65353130"],
        ["46119246","68084774","67062674","91819424","90698825","77737706"],
        ["90693936","25091201","99943326","93441116","38618901","47863826"]]
    for (j,a) in Algorithm.allCases.enumerated() {
        let bytes = Data(String(repeating:s,count:4).utf8.prefix([20,32,64][j]))
        let t = Token(key:bytes,algorithm:a,digits:8)
        for (i,time) in times.enumerated() { expect(t.current(time).code == expected[j][i],"RFC 6238") }
    }
    let token = example.token
    expect(token.current(59.99).left == 1 && token.current(60).left == 30,"timer")
    expect(token.current(59.99).code != token.current(60).code,"rollover")
    expect(token.current(59).code == "287082","six digits")
    let base = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
    expect(QRCodec.base32(key) == base,"standard Base32 encoding")
    let output = try QRCodec.provisioningURI(example)
    expect(output == "otpauth://totp/GitHub:wil%2Bdev%40example.com?secret=\(base)&issuer=GitHub&algorithm=SHA1&digits=6&period=30","only setup fields")
    expect(try QRCodec.validatedLink([output]) == output,"valid scan")
    for bad in [[String?](),[nil],[output,nil],[output,output],["https://example.org"],["otpauth://hotp/test?secret=\(base)"],["otpauth://totp/test?secret=BAD"],["otpauth://totp/A%0AB?secret=\(base)"]] {
        rejects { _ = try QRCodec.validatedLink(bad) }
    }
    for (index,algorithm) in Algorithm.allCases.enumerated() {
        for count in [10,11,12,13,14,15,16,19,20,32,64,128,512] {
            var item = example
            item.site = "A & B/São + #1"
            item.username = "wil+test%?\(count)@example.org"
            item.token = Token(key:Data((0..<count).map{ UInt8(truncatingIfNeeded:$0*191+5) }),
                               algorithm:algorithm,digits:index+6,period:[30,20,60][index])
            let uri = try QRCodec.provisioningURI(item)
            let decoded = try Token.enroll(uri,algorithm:.SHA1,digits:6,period:30)
            expect(decoded.0 == item.token && decoded.1 == item.site && decoded.2 == item.username,"round trip")
            expect(decoded.0.current(123456).code == item.token.current(123456).code,"same code")
        }
    }
    var spare = example
    spare.username = ""
    spare.site = "Test: Team"
    let clean = try Token.enroll(QRCodec.provisioningURI(spare),algorithm:.SHA1,digits:6,period:30)
    expect(clean.1 == "Test- Team" && clean.2 == "Account","empty and colon handling")
    spare.site = String(repeating:"&",count:1000)
    rejects { _ = try QRCodec.provisioningURI(spare) }
    #if os(macOS)
    // Public RFC vector only. Never require or load a user's vault.
    let rendered = try QRCodec.render(example)
    let scanned = try QRCodec.detect(CIImage(cgImage:rendered))
    expect(scanned == output,"Core Image rendering and Vision decoding")
    #endif
    let link = "otpauth://totp/Example%3Awil%2Bwork?secret=\(base)&issuer=Example&algorithm=SHA256&digits=8&period=45"
    let (t,n,u) = try Token.enroll(link,algorithm:.SHA1,digits:6,period:30)
    expect(t.key == key && t.digits == 8 && t.period == 45 && t.algorithm == .SHA256,"link settings")
    expect(n == "Example" && u == "wil+work","label")
    expect(try Token.decodeKey(base.lowercased()) == key,"base32")
    // Real sites vary in how they write the issuer. The issuer setting wins.
    for (label,issuer,wanted) in [("Rapid%20Crush","Rapid+Crush","Rapid Crush"),("acme","Acme","Acme"),
                                  ("Acme%20Inc","Acme","Acme"),("Acme","","Acme"),("A+B","A+B","A+B"),("A%2BB","A%2BB","A+B")] {
        let r = try Token.enroll("otpauth://totp/\(label):me?secret=\(base)&issuer=\(issuer)",algorithm:.SHA1,digits:6,period:30)
        expect(r.1 == wanted && r.2 == "me" && r.0.key == key,"issuer variant \(label) / \(issuer)")
    }
    expect(try Token.decodeKey("GEZDGNBVGY3TQOJQGEZDGNBVGZ") == Token.decodeKey("GEZDGNBVGY3TQOJQGEZDGNBVGY"),"ignore leftover bits")
    for bad in ["ABC", "A==========", "xyz!", "123456", "AB","",link+"&secret="+base,link+"&counter=1",
                link.replacingOccurrences(of:"totp/",with:"hotp/"),link.replacingOccurrences(of:"SHA256",with:"MD5")] {
        rejects { _ = try Token.enroll(bad,algorithm:.SHA1,digits:6,period:30) }
    }
    for bad in ["github.com.example.org","notgithub.com","evilgithUb.com","github.com.evil"] {
        expect(!example.matchesHost(bad),"host suffix")
    }
    for good in ["github.com","login.github.com"] { expect(example.matchesHost(good),"site") }
    expect(webHost("https://GITHUB.COM./x?test=1",requireScheme:true) == "github.com","normalize")
    for bad in ["data:text/plain,hello","https://github.com@evil.com","file:///tmp/a","about:blank","chrome://settings"] {
        expect(webHost(bad,requireScheme:true) == nil,"reject non-web or ambiguous")
    }
    // The captured browser context and any full URL entered as a correction
    // each pass through the same host-only policy before saving.
    let sso = "https://Login.EU.Example.co.uk:8443/oauth/private-account?state=PRIVATE&return=https://elsewhere.org#session"
    let captured = webHost(sso,requireScheme:true)
    expect(captured == "login.eu.example.co.uk","preserve all hostname labels")
    let firstSite = EnrollmentSite(host:captured,accounts:[])
    expect(firstSite.title == "Add code","first enrollment in an empty vault")
    let newSite = EnrollmentSite(host:captured,accounts:[example])
    expect(newSite.title == "Add code","unrelated site")
    expect(try newSite.savedHost(sso) == captured,"strip path, port, parameters and fragment on correction")
    expect(try newSite.savedHost("Accounts.Example.co.uk/login?redirect=https://example.net") == "accounts.example.co.uk","schemeless correction")
    expect(webHost("HTTPS://LOGIN.Example.COM?redirect=" + String(repeating:"a",count:8192),requireScheme:true) == "login.example.com","long login URL")
    expect(webHost("http://sub.example.org#fragment",requireScheme:true) == "sub.example.org","fragment without path")
    expect(webHost("https://app.example.org:443/a;b?x=1#y",requireScheme:true) == "app.example.org","path parameters")
    expect(webHost("https://localhost:3000/setup",requireScheme:true) == "localhost","local dev host")
    expect(webHost("https://192.0.2.3:8080/?x=y",requireScheme:true) == "192.0.2.3","IP host")
    let unknown = EnrollmentSite(host:nil,accounts:[example])
    expect(unknown.host == nil && unknown.title == "Add code","no fabricated site")
    expect(try unknown.savedHost("") == "","allow no host in fallback")
    rejects { _ = try newSite.savedHost("") }
    for unsafe in ["https://user:pw@example.org","https://good.example%2F@bad.example",
                   "https://good.example\\@evil.test/path","chrome://settings","about:blank","file:///Users/demo","https://a..b/path","https://:443/"] {
        expect(webHost(unsafe,requireScheme:true) == nil,"reject ambiguous browser address")
    }
    let github = EnrollmentSite(host:"github.com",accounts:[example])
    expect(github.title == "Add another code","already saved account with a legacy URL")
    expect(EnrollmentSite(host:"sso.github.com",accounts:[example]).hasAccounts,"parent domain match")
    expect(!EnrollmentSite(host:"github.com.other.net",accounts:[example]).hasAccounts,"lookalike hostname")
    var saved = example
    saved.url = try newSite.savedHost(sso)
    let dataString = String(decoding:try JSONEncoder().encode(saved),as:UTF8.self)
    expect(!["PRIVATE","private-account","elsewhere.org","#session",":8443"].contains(where:{ dataString.contains($0) }),"stored record omits URL details")
    var other = saved
    other.id = UUID()
    other.username = "second account"
    other.token.key[0] ^= 1
    let both = [saved,other]
    expect(matches(both,host:captured).count == 2,"multiple codes for a single hostname")
    expect(matches(both,query:"absent",host:captured).isEmpty && EnrollmentSite(host:captured,accounts:both).hasAccounts,"filter does not change add label")
    expect(example.url == "https://github.com/team","preserve legacy metadata")
    for term in ["gitHUB","wil+","team","WORK","cafe","ops wil team"] {
        expect(matches([example],query:term) == [example],"metadata search")
    }
    // Matching hints never alter the QR or browser enrollment host.
    var team = example
    team.customLoginURL = try LoginMatch.fromField("https://SSO.Example.NET:8443/Org/Blue/?ticket=sensitive#debug")
    expect(team.customLoginURL == "sso.example.net/Org/Blue","sanitize custom login URL")
    expect(try LoginMatch.fromField("  ") == nil,"optional match")
    try team.validate()
    expect(try QRCodec.provisioningURI(team) == output,"no login hint in setup QR")
    expect(try JSONDecoder().decode(Account.self,from:JSONEncoder().encode(example)).customLoginURL == nil,"legacy account")
    expect(!String(decoding:try JSONEncoder().encode(team),as:UTF8.self).contains("sensitive"),"no query in record")
    let alias = "sso.example.net"
    expect(matches([team],host:alias,path:"/Org/Blue") == [team],"alternate sign-in domain")
    expect(matches([team],host:alias,path:"/Org/Blue/mfa") == [team],"descendant path")
    expect(matches([team],host:alias,path:"/Org/Blueberry").isEmpty,"path segment boundary")
    expect(matches([team],host:alias,path:"/org/blue").isEmpty,"case-sensitive path")
    expect(matches([team],host:"evil.sso.example.net",path:"/Org/Blue").isEmpty,"no custom subdomain expansion")
    expect(matches([team],host:"sso.example.net.evil.example",path:"/Org/Blue").isEmpty,"no lookalike domain")
    expect(matches([team],host:"github.com") == [team],"primary hostname preserved")
    expect(matches([team],query:"sso.example blue") == [team],"text search includes hint")
    expect(EnrollmentSite(host:alias,accounts:[team],path:"/Org/Blue").hasAccounts,"add-another label includes custom match")
    expect(!EnrollmentSite(host:alias,accounts:[team],path:"/Org/Red").hasAccounts,"different alias path")
    var rootMatch = example
    rootMatch.id = UUID()
    rootMatch.customLoginURL = try LoginMatch.fromField("sso.example.net/")
    var parentMatch = example
    parentMatch.id = UUID()
    parentMatch.customLoginURL = "sso.example.net/Org"
    var normal = example
    normal.id = UUID()
    normal.url = alias
    let choices = [normal,rootMatch,parentMatch,team]
    let preferred = [team,parentMatch,rootMatch,normal]
    expect(matches(choices,host:alias,path:"/Org/Blue") == preferred,"exact path ranks highest")
    expect(matches(choices,host:alias,path:"/Org/Blue/mfa") == preferred,"longest matching path wins")
    expect(matches(choices,host:alias,path:"/unrelated") == [rootMatch,normal],"host-only fallback")
    for invalid in ["file:///tmp/x","javascript:alert(1)","https://user:pass@host.example/log","https://host.example/../admin","example.org/%2e%2e/admin","host.example/one%2ftwo","example.org/path%0a","https://a..b/login"] {
        rejects { _ = try LoginMatch.fromField(invalid) }
    }
    var second = example
    second.username = "other"
    second.url = "login.github.com"
    let merged = try merge([example,second],into:[example])
    expect(merged.count == 2 && merged[1].id != example.id,"preserve both")
    expect(try merge([second],into:merged).count == 2,"repeat import")
    expect(matches(merged,host:"login.github.com").first?.username == "other","rank exact")
    expect(matches(merged,host:"example.org").isEmpty,"no fallback leak")
    var invalid = example
    invalid.site = "evil\u{001b}[3J"
    rejects { try invalid.validate() }
    let p = "sample-Pass-92840.++-NeverUseMe!"
    rejects { try Backup.checkPassword("123") }
    rejects { try Backup.checkPassword(String(repeating:"a",count:54)) }
    let data = try Backup.seal(merged,password:p)
    expect(try Backup.open(data,password:p) == merged,"backup")
    expect(data.range(of:key) == nil && data.range(of:Data(example.username.utf8)) == nil,"no cleartext")
    rejects { _ = try Backup.open(data,password:p+"!") }
    var tampered = data
    tampered[tampered.count-1] ^= 1
    rejects { _ = try Backup.open(tampered,password:p) }
    rejects { _ = try Backup.open(Data(data.prefix(50)),password:p) }
    let result = try Backup.derive(p,salt:Data(repeating:0,count:32)).withUnsafeBytes { $0.map { String(format:"%02x",$0) }.joined() }
    expect(result == "752105ae64c0712f91b945ca871ad7eaf2fcc0b826f4ceb763e364b8ae352c46","PBKDF2 interoperability")
    let x = P256.KeyAgreement.PrivateKey(), y = P256.KeyAgreement.PrivateKey()
    let shared = try x.sharedSecretFromKeyAgreement(with:y.publicKey)
    let k = vaultKey(shared,peer:y.publicKey.x963Representation)
    let header = Data("test context".utf8)
    let sealed = try encodeVault(merged,key:k,aad:header)
    expect(try decodeVault(sealed,key:k,aad:header) == merged,"local encryption")
    rejects { _ = try decodeVault(sealed,key:k,aad:Data()) }
    // One odd record must never lock out the others, locally or in a backup.
    var odd = example
    odd.id = UUID()
    odd.url = "not a host"
    odd.customLoginURL = "../bad"
    rejects { try odd.validate() }
    let mixed = [example,odd]
    expect(try decodeVault(encodeVault(mixed,key:k,aad:header),key:k,aad:header) == mixed,"odd URL keeps vault open")
    expect(try Backup.open(Backup.seal(mixed,password:p),password:p) == mixed,"odd URL keeps backup open")
    expect(odd.host == nil && matches([odd],host:"github.com").isEmpty,"odd URL never matches a site")
    var hostile = odd
    hostile.site = "evil\u{001b}[3J"
    hostile.username = "\u{0007}"
    hostile.notes = String(repeating:"é",count:2000)
    func rawBox(_ list: [Account]) throws -> Data {
        try AES.GCM.seal(JSONEncoder().encode(list),using:k,authenticating:header).combined!
    }
    let opened = try decodeVault(rawBox([example,hostile]),key:k,aad:header)
    expect(opened.count == 2 && opened[0] == example && opened[1].site == "evil[3J" && opened[1].username.isEmpty
           && opened[1].notes.utf8.count == 1024 && opened[1].token == hostile.token,"repair unsafe text")
    expect(try decodeVault(encodeVault(opened,key:k,aad:header),key:k,aad:header) == opened,"repaired vault can be saved")
    hostile.token.period = 0
    rejects { _ = try decodeVault(rawBox([hostile]),key:k,aad:header) }
    // Icons travel with the account but never make it a different one.
    var pictured = example
    pictured.icon = Data(repeating:7,count:900)
    expect(try Backup.open(Backup.seal([pictured],password:p),password:p) == [pictured],"icon in backup")
    expect(try merge([pictured],into:[example]) == [example],"icon alone is not a new account")
    expect(try QRCodec.provisioningURI(pictured) == output,"no icon in setup QR")
    pictured.icon = Data(count:Account.iconLimit+1)
    expect(pictured.repaired().icon == nil && pictured.repaired().token == pictured.token,"drop an oversized icon only")
    try runSyncTests(merged,k,header)
    print("PASS \(checks) checks")
}
try runTests()
