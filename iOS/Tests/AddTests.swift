import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

// A made-up key: the ASCII digits 1 to 0, twice.
private let demoKey = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
private let demoLink = "otpauth://totp/Maple%20Demo:alex@example.com?secret=\(demoKey)&issuer=Maple%20Demo"
private let otherLink = "otpauth://totp/Cedar%20Demo:sam@example.com?secret=GEZDGNBVGY3TQOJQ&issuer=Cedar%20Demo"
private let start = Date(timeIntervalSince1970:1_700_000_000)

private func demoPNG() throws -> Data {
    guard let repo = ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] else { throw Failed(message:"TOUCHOTP_REPO is not set") }
    return try Data(contentsOf:URL(fileURLWithPath:repo).appendingPathComponent("Tests/Public-demo-only.png"))
}
private func picture(_ data: Data) throws -> CIImage {
    guard let image = CIImage(data:data) else { throw Failed(message:"not a picture") }
    return image
}
// Draws pictures on a plain background and gives the file a photo library would.
private func file(_ width: Int,_ height: Int,_ type: UTType = .png,background: CGFloat? = 1,parts: [(CIImage,CGRect)]) throws -> Data {
    let space = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,space:space,
                              bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failed(message:"no canvas") }
    if let g = background { ctx.setFillColor(red:g,green:g,blue:g,alpha:1); ctx.fill(CGRect(x:0,y:0,width:width,height:height)) }
    ctx.interpolationQuality = .none
    for (image,place) in parts {
        guard let drawn = CIContext().createCGImage(image,from:image.extent) else { throw Failed(message:"not drawn") }
        ctx.draw(drawn,in:place)
    }
    let out = NSMutableData()
    guard let image = ctx.makeImage(), let target = CGImageDestinationCreateWithData(out,type.identifier as CFString,1,nil) else { throw Failed(message:"no file") }
    CGImageDestinationAddImage(target,image,nil)
    guard CGImageDestinationFinalize(target) else { throw Failed(message:"not written") }
    return out as Data
}
private func message(_ body: () throws -> Void) throws -> String {
    do { try body() } catch { return error.localizedDescription }
    throw Failed(message:"nothing was refused")
}
@MainActor private func opened(_ scenario: DemoScenario = .full) async throws -> AppModel {
    for k in ["look","websiteIcons","hideCodes","cloudDeclined"] { UserDefaults.standard.removeObject(forKey:k) }
    let m = AppModel(.demo(scenario))
    await m.start(); m.moved(to:.active)
    for _ in 0..<400 where !(m.isOpen && !m.refreshing) { try await Task.sleep(for:.milliseconds(5)) }
    try expect(m.isOpen,"the demo did not open")
    return m
}

enum AddTests { @MainActor static func run() async {
    await camera()
    await photos()
    await pasting()
    await typing()
    await editing()
}

@MainActor private static func camera() async {
    await test("T-69 several codes only change the hint") {
        var r = ScanReading()
        try expect(r.hint == .point,"starts with \(r.hint)")
        for i in 0..<60 { try expect(r.see([demoLink,otherLink],at:start.addingTimeInterval(Double(i)/30)) == nil,"took one of two") }
        try expect(r.hint == .several && r.hint.rawValue.contains("one setup QR code"),"hint is \(r.hint)")
        // One of the two blinks out of the picture for a moment.
        let t = start.addingTimeInterval(3)
        try expect(r.see([demoLink],at:t) == nil && r.see([demoLink],at:t.addingTimeInterval(0.1)) == nil,"too quick")
        try expect(r.see([demoLink,otherLink],at:t.addingTimeInterval(0.2)) == nil,"took one of two")
        try expect(r.see([demoLink],at:t.addingTimeInterval(0.3)) == nil,"did not start over")
        try expect(r.see([demoLink],at:t.addingTimeInterval(0.6)) == demoLink,"never took the one that is left")
    }
    await test("T-69 a wrong code only changes the hint, which goes back by itself") {
        for wrong in ["https://example.com","otpauth://hotp/A:b?secret=\(demoKey)&counter=1","otpauth://totp/A:b?secret=1189",nil] {
            var r = ScanReading()
            for i in 0..<30 { try expect(r.see([wrong],at:start.addingTimeInterval(Double(i)/30)) == nil,"took \(wrong ?? "nothing")") }
            try expect(r.hint == .other,"no hint for \(wrong ?? "nothing")")
            r.quiet(start.addingTimeInterval(1.5))
            try expect(r.hint == .other,"the hint went too soon")
            try expect(r.see([],at:start.addingTimeInterval(4)) == nil && r.hint == .point,"the hint stayed")
        }
    }
    await test("T-69 a steady code is taken, also when a shaking hand loses it") {
        var r = ScanReading()
        try expect(r.see([demoLink],at:start) == nil,"took it at first sight")
        try expect(r.see([],at:start.addingTimeInterval(0.1)) == nil,"nothing in view")
        try expect(r.see([demoLink],at:start.addingTimeInterval(0.9)) == demoLink,"lost it")
        r = ScanReading()
        _ = r.see([demoLink],at:start)
        try expect(r.see([demoLink],at:start.addingTimeInterval(60)) == nil,"remembered it for a minute")
        _ = r.see([otherLink],at:start.addingTimeInterval(60.1))
        try expect(r.see([otherLink],at:start.addingTimeInterval(60.4)) == otherLink,"mixed up two codes")
        _ = r.see(["https://example.com"],at:start.addingTimeInterval(61))
        _ = r.see([demoLink],at:start.addingTimeInterval(61.1))
        try expect(r.hint == .point,"still complains about the last one")
    }
}

@MainActor private static func photos() async {
    await test("T-70 a photo of one setup QR fills in the account") {
        let data = try demoPNG(), link = try ScanReading.photo(data)
        try expect(link == QRCodec.detect(picture(data)),"another link")
        let a = try AccountDraft(link:link).account(), (token,name,user) = try Token.enroll(link,algorithm:.SHA1,digits:6,period:30)
        try expect(!a.site.isEmpty && a.site == name && a.username == user && a.token == token,"not filled in")
    }
    await test("T-70 photos of every size and kind work") {
        let data = try demoPNG(), qr = try picture(data), link = try ScanReading.photo(data)
        // 48 megapixels, as the camera of a Pro iPhone makes them.
        let huge = try file(8064,6048,.jpeg,background:0.8,parts:[(qr,CGRect(x:3000,y:2000,width:1400,height:1400))])
        try await refuses("QRCodec takes this size now, so the shrinking can go") { _ = try QRCodec.detect(picture(huge)) }
        try expect(try ScanReading.photo(huge) == link,"a 48 megapixel photo")
        let long = try file(1200,12000,parts:[(qr,CGRect(x:200,y:9000,width:800,height:800))])
        try expect(try ScanReading.photo(long) == link,"a long screenshot")
        // Black on nothing, as some websites draw it.
        guard let mask = CIFilter(name:"CIMaskToAlpha",parameters:[kCIInputImageKey:CIFilter(name:"CIColorInvert",parameters:[kCIInputImageKey:qr])!.outputImage!])?.outputImage,
              let black = CIFilter(name:"CIColorInvert",parameters:[kCIInputImageKey:mask])?.outputImage else { throw Failed(message:"no filter") }
        let clear = try file(600,600,background:nil,parts:[(black,CGRect(x:60,y:60,width:480,height:480))])
        try expect(try ScanReading.photo(clear) == link,"a code without a background")
    }
    await test("T-70 a photo without exactly one setup QR is refused") {
        let qr = try picture(demoPNG())
        let two = try file(1200,600,parts:[(qr,CGRect(x:40,y:60,width:480,height:480)),(qr,CGRect(x:660,y:60,width:480,height:480))])
        try await refuses("took one of two") { _ = try ScanReading.photo(two) }
        try await refuses("found one in nothing") { _ = try ScanReading.photo(file(400,400,parts:[])) }
        try await refuses("read a text file") { _ = try ScanReading.photo(Data("not a picture".utf8)) }
        try await refuses("read an empty file") { _ = try ScanReading.photo(Data()) }
    }
}

@MainActor private static func pasting() async {
    await test("T-72 a pasted setup link fills in the account") {
        for text in [demoLink,"  \(demoLink)\n",demoLink.replacingOccurrences(of:"otpauth://totp",with:"OTPAUTH://TOTP")] {
            let d = try ScanReading.text(text), a = try d.account()
            try expect(d.details.site == "Maple Demo" && d.details.username == "alex@example.com" && !d.isTyped && d.key.isEmpty,"the form is not filled")
            try expect(a.site == "Maple Demo" && a.username == "alex@example.com" && a.token.key == Data("12345678901234567890".utf8),"another account")
        }
        let odd = try ScanReading.text(demoLink+"&digits=8&period=60&algorithm=SHA256").account().token
        try expect(odd.digits == 8 && odd.period == 60 && odd.algorithm == .SHA256,"lost the settings")
    }
    await test("T-72 a link that cannot work says why") {
        let hotp = try message { _ = try ScanReading.text("otpauth://hotp/A:b?secret=\(demoKey)&counter=1") }
        try expect(hotp.contains("HOTP"),hotp)
        try await refuses("took a bad key") { _ = try ScanReading.text("otpauth://totp/A:b?secret=1189") }
    }
    await test("T-73 a pasted key opens the form with the key in place") {
        for text in [demoKey,demoKey.lowercased()," \(demoKey)\n","GEZD GNBV GY3T QOJQ GEZD GNBV GY3T QOJQ","gezd-gnbv-gy3t-qojq-gezd-gnbv-gy3t-qojq",
                     "GEZD\u{00A0}GNBV\u{00A0}GY3T\u{00A0}QOJQ\u{200B}","GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGE======","GEZDG NBVGY 3TQOJ Q"] {
            var d = try ScanReading.text(text)
            try expect(d.isTyped && !d.key.isEmpty && d.details == .init(),"the form is wrong for \(text.count) characters")
            try expect(try message { _ = try d.account() } == "Enter the site name.","did not ask for the name")
            d.details.site = "Harbor"
            try expect(try d.account().token.key.starts(with:Data("1234567890".utf8)),"another key")
        }
    }
    await test("T-74 anything else says what to copy instead") {
        for text in ["","   ","123456","https://example.com/setup","please send me this text now","Hello","correct-horse-battery-staple",
                     "otpauth-migration://offline?data=abc","alex@example.com","Meet me at the harbor"] {
            let said = try message { _ = try ScanReading.text(text) }
            try expect(said == ScanReading.whatToCopy && said.contains("setup key") && said.contains("setup link") && said.contains("QR code"),"\(text): \(said)")
        }
    }
    await test("T-77 a scanned account is complete as it is") {
        let m = try await opened(), d = try AccountDraft(link:demoLink), entry = try d.account()
        try expect(!d.changed && d.hasWork,"leaving would lose the scan without a question")
        try await m.add(entry)
        try expect(m.account(entry.id) == entry,"not saved")
    }
}

@MainActor private static func typing() async {
    await test("T-78 a site name and a setup key are enough") {
        var d = AccountDraft()
        try expect(!d.hasWork,"an empty form has work")
        d.details.site = "  Harbor "
        d.key = "gezd gnbv gy3t qojq"
        let a = try d.account()
        try expect(d.hasWork && a.site == "Harbor" && a.username.isEmpty && a.url.isEmpty && a.customLoginURL == nil && a.icon == nil,"more was needed")
        try expect(a.token == Token(key:Data("1234567890".utf8)),"not the usual settings")
        let m = try await opened()
        try await m.add(a)
        try expect(m.account(a.id) == a,"not saved")
        (d.algorithm,d.digits,d.period) = (.SHA512,8,60)
        try expect(try d.account().token == Token(key:Data("1234567890".utf8),algorithm:.SHA512,digits:8,period:60),"lost the settings")
        for p in AccountDraft.periods { d.period = p; _ = try d.account() }
    }
    await test("T-78 a link in the key field brings its names and settings") {
        var d = AccountDraft()
        d.key = demoLink+"&digits=8"
        d.readKey()
        try expect(d.details.site == "Maple Demo" && d.details.username == "alex@example.com","names \(d.details)")
        try expect(try d.account().token.digits == 8,"lost the digits")
        d.details.site = "Mine"
        d.readKey()
        try expect(try d.account().site == "Mine","overwrote what was typed")
    }
    await test("T-79 a wrong setup key keeps everything typed") {
        var d = AccountDraft()
        d.details = .init(site:"Harbor",username:"alex",url:"harbor.example.com",login:"login.example.com/team",tags:"work",notes:"note")
        (d.algorithm,d.digits,d.period) = (.SHA256,7,60)
        for wrong in ["","123456","GEZD","not a key!","otpauth://totp/x"] {
            d.key = wrong
            d.readKey()
            let before = d
            try expect(try !message { _ = try d.account() }.isEmpty,"no reason")
            try expect(d == before && d.details.notes == "note" && d.key == wrong,"something is gone")
            try expect(!d.troubleInMore,"blames a field under More")
        }
        d.key = demoKey
        let a = try d.account()
        try expect(a.username == "alex" && a.url == "harbor.example.com" && a.customLoginURL == "login.example.com/team" && a.tags == "work" && a.notes == "note","not all of it was saved")
    }
    await test("T-79 a refused save and a lock keep everything typed") {
        let m = try await opened()
        var d = AccountDraft()
        d.details.site = "Harbor"
        d.key = QRCodec.base32(Demo.full[0].token.key)
        let before = d
        try await refuses("took a key twice") { try await m.add(d.account()) }
        m.lock()
        try await refuses("saved while locked") { try await m.add(d.account()) }
        try expect(d == before,"something is gone")
        d.details.url = "http://"
        try expect(d.troubleInMore,"the bad website stays hidden")
        d.details.url = ""; d.details.login = "a b"
        try expect(d.troubleInMore,"the bad login address stays hidden")
    }
}

@MainActor private static func editing() async {
    await test("T-84 an edit keeps every field it did not touch") {
        let m = try await opened()
        guard let old = m.accounts.first(where:{ $0.customLoginURL != nil && $0.icon != nil && !$0.notes.isEmpty && !$0.tags.isEmpty }) else { throw Failed(message:"no full demo account") }
        var d = AccountDraft(editing:old)
        try expect(!d.changed && !d.hasWork && d.key.isEmpty,"the form starts changed, or with the key")
        try expect(try d.account() == old,"an untouched edit differs")
        d.details.username = " new.name "
        guard let (from,new) = try d.edit(of:m.account(old.id)) else { throw Failed(message:"no edit") }
        var wanted = old; wanted.username = "new.name"
        try expect(from == old && new == wanted,"something else changed")
        try await m.replace(from,with:new)
        try expect(m.account(old.id) == wanted,"saved something else")
        d.details.login = ""
        try expect(try d.account().customLoginURL == nil,"the login address cannot be removed")
    }
    await test("T-84 text that today's rules would write differently stays as it is") {
        var old = demoAccount("Harbor ")
        old.notes = " two  spaces "; old.tags = "a,b "; old.icon = Data([1,2,3])
        old.token = Token(key:old.token.key,algorithm:.SHA512,digits:8,period:45)
        var d = AccountDraft(editing:old)
        d.details.username = "sam"
        var wanted = old; wanted.username = "sam"
        try expect(try d.account() == wanted,"tidied a field nobody touched")
        d.details.notes = "one\ntwo\n"
        try expect(try d.account().notes == "one two","a line break was saved")
    }
    await test("T-84 a website icon that arrives meanwhile is kept and no conflict") {
        let old = demoAccount("Harbor")
        var d = AccountDraft(editing:old), current = old
        d.details.tags = "work"
        current.icon = Data([1,2,3])
        guard let (from,new) = try d.edit(of:current) else { throw Failed(message:"no edit") }
        try expect(from == current && new.icon == current.icon && new.tags == "work","lost the icon")
        // A real change elsewhere must reach the vault as a conflict.
        current.notes = "from another device"
        guard let (stale,_) = try d.edit(of:current) else { throw Failed(message:"no edit") }
        try expect(stale == old,"would overwrite another device's change")
        try expect(try d.edit(of:nil)?.old == old,"would hide that the account is gone")
    }
} }
