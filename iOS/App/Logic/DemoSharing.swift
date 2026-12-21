#if DEBUG
import CryptoKit
import Foundation

// Made-up people and shares for the simulator, which has no Secure Enclave. Keys in software, from fixed seeds, so the
// same person has the same keys at every start. Never in a release build.
enum DemoSharing {
    // This device, and the made-up devices of others.
    static let this: ShareDevice = { let made = device("demo-this-iphone"); _ = try? made.handles(create:true); return made }()
    static func device(_ seed: String) -> ShareDevice { ShareDevice(chip:.software(seed:Data(seed.utf8)),store:.memory()) }
    static func keys(_ seed: String) -> DeviceKeys {
        let h = try! device(seed).handles(create:true)!
        return DeviceKeys(agree:h.agreeKey,sign:h.signKey)
    }
    static let me = "Alex Morgan"
    static let jamie = ["demo-jamie-iphone","demo-jamie-mac"], sam = ["demo-sam-iphone"]
    static let riley = ["demo-riley-iphone","demo-riley-ipad"]
    static func person(_ name: String,_ seeds: [String],_ n: Int) -> Person {
        let b = Array(SHA256.hash(data:Data(name.utf8)))
        let id = UUID(uuid:(b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15]))
        let devices = DeviceKeys.sorted(seeds.map(keys))
        return Person(id:id,name:name,cardName:name,devices:devices,stamp:Mark(count:n,device:UUID()))
    }
    // What a vault of the demos knows about sharing. -people NO: nobody yet.
    static var book: SharingBook {
        var book = SharingBook()
        book.own = keys("demo-this-iphone")
        guard !UserDefaults.standard.bool(forKey:"nobody") else { return book }
        book.me = OwnName(name:me,stamp:Mark(count:1,device:UUID()))
        for p in [person("Jamie Rivera",jamie,2),person("Sam Okafor",sam,3)] { book.people[p.id] = p }
        return book
    }
    static func card(_ name: String,_ seeds: [String]) -> Card {
        let all = seeds.map(keys)
        return try! Card.make(name:name,devices:all,signer:all[0],made:Demo.now) { try device(seeds[0]).sign($0) }
    }
    // -scan riley: what the camera stand-in sees on the other screen.
    static var scanned: String? {
        switch UserDefaults.standard.string(forKey:"scan") {
        case "riley": return card("Riley Chen",riley).text
        case "jamie": return card("Jamie Rivera",jamie).text
        default: return nil
        }
    }
    // -receive share|ended|other|card|update: as if another app had handed TouchOTP this file.
    static var incoming: URL? { UserDefaults.standard.string(forKey:"receive").flatMap(file) }
    // The same for the pictures of these screens.
    static func file(for screen: DemoScreen) -> URL? {
        switch screen {
        case .cardWords: return file("card")
        case .received: return file("share")
        case .shareEnded: return file("ended")
        case .shareOther: return file("other")
        case .cardUpdated: return file("update")
        default: return nil
        }
    }
    static func file(_ kind: String) -> URL? {
        let account = Demo.account("Maple Library","alex@example.com",url:"library.example.com",icon:true)
        let me = keys("demo-this-iphone"), from = device("demo-jamie-iphone")
        let data: Data, name: String
        switch kind {
        case "share": data = try! ShareFile.seal(account,to:[me,keys("demo-this-ipad")],from:"Jamie Rivera",made:Demo.now,me:from); name = ShareRules.shareFileName
        case "ended": data = try! ShareFile.seal(account,to:[me],from:"Jamie Rivera",made:Demo.now-3600,me:from); name = ShareRules.shareFileName
        case "other": data = try! ShareFile.seal(account,to:[keys("demo-old-iphone")],from:"Jamie Rivera",made:Demo.now,me:from); name = ShareRules.shareFileName
        case "card": data = card("Riley Chen",riley).file; name = "Riley Chen.touchotp-card"
        case "update": data = card("Jamie Rivera",jamie+["demo-jamie-ipad"]).file; name = "Jamie Rivera.touchotp-card"
        default: return nil
        }
        let url = URL.temporaryDirectory.appendingPathComponent("Inbox",isDirectory:true).appendingPathComponent(name)
        try? FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try? data.write(to:url)
        return url
    }
}
#endif
