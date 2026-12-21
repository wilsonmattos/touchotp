import Foundation
import LocalAuthentication

// One app on two devices. The words, the symbols and the way out have to fit both.
enum DeviceTests { @MainActor static func run() async {
    func onPad<T>(_ body: () throws -> T) rethrows -> T {
        Device.isPad = true
        defer { Device.isPad = false }
        return try body()
    }
    // Everything that Logic can say about this device.
    func everything(_ unlock: String) -> [String] {
        let problems: [LockProblem] = [.failed,.lockedOut,.notEnrolled,.turnedOff,.noPasscode,.unopenable,.notNow,.faceUnread,.newFace,.newFaceWaits(1),.newFaceWaits(58)]
        let findings: [CloudFinding] = [.off,.looking,.downloading(1),.downloading(2),.ready(0),.ready(2),.needsPassword(2),.asksPassword(2),.nothing]
        let account = demoAccount("Harbor")
        return problems.compactMap { $0.words(unlock) }.flatMap { [$0.title,$0.text] }+problems.compactMap(\.errorDescription)
            + findings.flatMap { [$0.title,$0.text] }+[CloudWords.slow,CloudWords.full,removalText(account,syncing:true),removalText(account,syncing:false)]
    }
    await test("T-267 every text names the device it runs on") {
        let pad = onPad { everything("Touch ID") }, phone = everything("Face ID")
        for text in pad {
            // Another iPhone may be named. This one may not.
            for wrong in ["this iPhone","This iPhone","your iPhone passcode","a new iPhone","Face ID"," iOS "] { try expect(!text.contains(wrong),"on an iPad: \(text)") }
        }
        for text in phone {
            for wrong in ["this iPad","This iPad","your iPad","a new iPad","Touch ID","iPadOS"] { try expect(!text.contains(wrong),"on an iPhone: \(text)") }
        }
        try expect(pad.filter { $0.contains("iPad") }.count >= 12,"too few name the iPad, so this proves little: \(pad.filter { $0.contains("iPad") }.count)")
        // What a person reads on the iPhone is what it was before there was an iPad app.
        try expect(LockProblem.newFace.words("Face ID")! == ("Face ID changed on this iPhone","Enter your TouchOTP Recovery Key once. Your Mac shows it in TouchOTP → Settings → Recovery Key → Show Recovery Key. An iOS update can also cause this."),"the iPhone's words changed")
        try expect(LockProblem.turnedOff.words("Face ID")! == ("Face ID is off for TouchOTP","Turn it on in Settings → Apps → TouchOTP."),"the iPhone's words changed")
        try expect(Device.name == "iPhone","a test left the iPad on")
    }
    // A screen that writes the name itself is wrong on the other device.
    await test("T-268 no screen has the name of one device or one sensor fixed in its words") {
        let app = URL(fileURLWithPath:ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? "/missing").appendingPathComponent("iOS/App")
        let files = (FileManager.default.enumerator(at:app,includingPropertiesForKeys:nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" && $0.lastPathComponent != "Device.swift" && $0.lastPathComponent != "DemoServices.swift" }
        try expect(files.count > 25,"found \(files.count) files")
        for file in files {
            for line in try String(contentsOf:file,encoding:.utf8).split(separator:"\n") {
                let code = line.components(separatedBy:"//")[0]
                let quoted = code.components(separatedBy:"\"").enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
                for text in quoted { for name in ["iPhone","iPad","Face ID","faceid","touchid"] {
                    // LockWords chooses: it compares with Touch ID and has both symbols in one place.
                    if text.contains(name), !(file.lastPathComponent == "LockWords.swift" && ["faceid","touchid"].contains(text)) { throw Failed(message:"\(file.lastPathComponent): \(line.trimmingCharacters(in:.whitespaces))") }
                } }
            }
        }
    }
    await test("T-269 a Touch ID device shows Touch ID wherever it asks") {
        try expect(Device.unlockName(.touchID) == "Touch ID" && Device.unlockName(.faceID) == "Face ID","the sensor has the wrong name")
        try expect(onPad { Device.unlockName(.faceID) } == "Face ID","an iPad with Face ID says Touch ID")
        // No answer from the system: what most of these devices have.
        try expect(Device.unlockName(.none) == "Face ID" && onPad { Device.unlockName(.none) } == "Touch ID","the guess is wrong")
        try expect(LockStep.unlock.symbol("Touch ID") == "touchid" && LockStep.unlock.symbol("Face ID") == "faceid","the symbol does not fit")
    }
    await test("T-270 Touch ID has no switch for one app, so nobody is sent to look for it") {
        for pad in [true,false] {
            Device.isPad = pad
            defer { Device.isPad = false }
            let words = LockProblem.turnedOff.words("Touch ID")!
            try expect(!(words.title+words.text).contains("TouchOTP") && words.text.contains("Touch ID & Passcode") && words.text.contains(pad ? "this iPad" : "this iPhone"),"\(words)")
        }
        try expect(LockProblem.turnedOff.step(with:"Touch ID") == .again && LockProblem.turnedOff.wayOut(with:"Touch ID") == nil,"the button opens a page without that switch")
        try expect(LockProblem.turnedOff.words("Face ID")!.text.contains("Apps → TouchOTP"),"Face ID lost its switch")
        for problem in [LockProblem.canceled,.failed,.lockedOut,.notEnrolled,.turnedOff,.noPasscode,.unopenable,.notNow,.faceUnread,.newFace,.newFaceWaits(58)] {
            try expect(problem.step(with:"Face ID") == problem.step && problem.wayOut(with:"Face ID") == problem.wayOut,"\(problem) changed with Face ID")
            if problem != .turnedOff { try expect(problem.step(with:"Touch ID") == problem.step && problem.wayOut(with:"Touch ID") == problem.wayOut,"\(problem) changed with Touch ID") }
        }
    }
    // Whoever answers no gets a second Recovery Key, and that splits the devices.
    await test("T-272 the question about other devices names all three kinds") {
        for text in [CloudFinding.nothing.text,onPad { CloudFinding.nothing.text }] {
            for kind in ["Mac","iPhone","iPad"] { try expect(text.contains(kind),"\(kind) is missing: \(text)") }
        }
    }
    await test("T-273 a camera that iPadOS withholds says how to get it back") {
        let words = ScanReading.crowded
        try expect(words.text.contains("fill the screen") && words.text.contains("buttons below") && words.title.contains("whole screen"),"\(words)")
    }
    Device.isPad = false
} }
