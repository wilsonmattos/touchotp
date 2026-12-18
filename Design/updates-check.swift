// Checks what Design/updates.sh signed, with the public key that is inside the app and nothing else.
//   swift updates-check.swift sample <Info.plist> <file> <signature>
//   swift updates-check.swift feed <Info.plist> <appcast.xml> <disk image> <address of the disk image>
import CryptoKit
import Foundation

func fail(_ text: String) -> Never { FileHandle.standardError.write(Data((text+"\n").utf8)); exit(1) }
func read(_ path: String) -> Data { FileManager.default.contents(atPath:path) ?? { fail("Cannot read \(path)") }() }
let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 4, let info = (try? PropertyListSerialization.propertyList(from:read(args[1]),format:nil)) as? [String:Any] else { fail("Wrong arguments") }
func setting(_ name: String) -> String { info[name] as? String ?? { fail("Info.plist has no \(name)") }() }
guard let raw = Data(base64Encoded:setting("SUPublicEDKey")), let key = try? Curve25519.Signing.PublicKey(rawRepresentation:raw) else {
    fail("SUPublicEDKey in Info.plist is not a key")
}
func check(_ data: Data,_ signature: String?,_ what: String) {
    guard let signature = signature.flatMap({ Data(base64Encoded:$0.trimmingCharacters(in:.whitespacesAndNewlines)) }),
          key.isValidSignature(signature,for:data) else { fail("The signature of \(what) does not match the public key in the app") }
}

if args[0] == "sample" { check(read(args[2]),args[3],"the sample"); print("The signing key matches the app."); exit(0) }
guard args[0] == "feed", args.count == 5 else { fail("Wrong arguments") }
let feed = read(args[2]), image = read(args[3])

// The feed ends with a comment that signs everything before it.
guard let start = feed.range(of:Data("<!-- sparkle-signatures:\n".utf8),options:.backwards) else { fail("The appcast is not signed") }
let note = String(decoding:feed[start.upperBound...],as:UTF8.self).components(separatedBy:"\n")
let signature = note.first { $0.hasPrefix("edSignature:") }.map { String($0.dropFirst("edSignature:".count)) }
check(feed.subdata(in:0..<start.lowerBound),signature,"the appcast")

guard let channel = (try? XMLDocument(data:feed))?.rootElement()?.elements(forName:"channel").first else { fail("The appcast is not a feed") }
let items = channel.elements(forName:"item")
guard items.count == 1, let enclosure = items[0].elements(forName:"enclosure").first else { fail("The appcast must hold one version") }
func same(_ found: String?,_ wanted: String,_ what: String) { if found != wanted { fail("\(what) in the appcast is \(found ?? "missing"), not \(wanted)") } }
func value(_ element: XMLElement,_ name: String) -> String? { element.elements(forName:name).first?.stringValue }
same(value(channel,"sparkle:bundleIdentifier"),setting("CFBundleIdentifier"),"The app")
same(value(items[0],"sparkle:version"),setting("CFBundleVersion"),"The build number")
same(value(items[0],"sparkle:shortVersionString"),setting("CFBundleShortVersionString"),"The version")
same(value(items[0],"sparkle:minimumSystemVersion"),setting("LSMinimumSystemVersion"),"The oldest macOS")
same(enclosure.attribute(forName:"url")?.stringValue,args[4],"The address")
same(enclosure.attribute(forName:"length")?.stringValue,String(image.count),"The length")
check(image,enclosure.attribute(forName:"sparkle:edSignature")?.stringValue,"the disk image")
print("The appcast and the disk image match the key in the app.")
