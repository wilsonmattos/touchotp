import Foundation

enum SafetyTests { @MainActor static func run() async {
    await test("T-8 the real home folder or settings are out of reach") {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let given = URL(fileURLWithPath:ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] ?? "/missing")
        try expect(URL(fileURLWithPath:home).standardizedFileURL == given.standardizedFileURL,"home is \(home)")
        try expect(URL.applicationSupportDirectory.path.hasPrefix(home),"Application Support is elsewhere")
        UserDefaults.standard.set("x",forKey:"probe")
        let leaked = Foundation.UserDefaults.standard.string(forKey:"probe") != nil
        if leaked { Foundation.UserDefaults.standard.removeObject(forKey:"probe") }     // or every later run fails too
        try expect(!leaked,"settings reached the system")
    }
    await test("T-129 the privacy manifest names what Apple wants explained") {
        let app = (ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? "")+"/iOS/App/"
        let manifest = try String(contentsOfFile:app+"PrivacyInfo.xcprivacy",encoding:.utf8)
        let cloud = try String(contentsOfFile:app+"Logic/PhoneCloud.swift",encoding:.utf8)
        try expect(manifest.contains("CategoryUserDefaults</string>") && manifest.contains("CA92.1"),"settings are not explained")
        try expect(!cloud.contains(".modificationDate") || manifest.contains("CategoryFileTimestamp</string>") && manifest.contains("C617.1"),"the dates of the iCloud files are not explained")
        try expect(!cloud.contains("systemUptime") || manifest.contains("CategorySystemBootTime</string>") && manifest.contains("35F9.1"),"the clock is not explained")
    }
    // iOS's own Copy has no time limit and reaches other devices.
    await test("T-139 only the facts about an account can be selected, never a password or a code") {
        let app = URL(fileURLWithPath:ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? "/missing").appendingPathComponent("iOS/App")
        let files = (FileManager.default.enumerator(at:app,includingPropertiesForKeys:nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
        try expect(files.count > 20,"found \(files.count) files")
        let lines = try files.flatMap { file in
            try String(contentsOf:file,encoding:.utf8).split(separator:"\n").filter { $0.contains("textSelection") }.map { file.lastPathComponent+":"+$0.trimmingCharacters(in:.whitespaces) }
        }
        try expect(lines == ["AccountDetailView.swift:Text(value).font(.body).textSelection(.enabled)"],"\(lines)")
    }
    // Apple asks for a privacy policy link inside the app. The browser shows it, never a page of our own.
    await test("T-296 Settings opens the privacy and help pages in the browser, with addresses written once") {
        for (url,page) in [(HelpLinks.privacy,"privacy.html"),(HelpLinks.support,"support.html")] {
            try expect(url.absoluteString == "https://wilsonmattos.github.io/touchotp/"+page,"\(url)")
        }
        let app = URL(fileURLWithPath:ProcessInfo.processInfo.environment["TOUCHOTP_REPO"] ?? "/missing").appendingPathComponent("iOS/App")
        let files = (FileManager.default.enumerator(at:app,includingPropertiesForKeys:nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
        try expect(files.count > 20,"found \(files.count) files")
        let written = try files.filter { try String(contentsOf:$0,encoding:.utf8).contains("github.io") }.map(\.lastPathComponent)
        try expect(written == ["HelpLinks.swift"],"the addresses are written in \(written)")
        let settings = try String(contentsOf:app.appendingPathComponent("Setup/SettingsView.swift"),encoding:.utf8)
        try expect(settings.contains("openPage(HelpLinks.privacy)") && settings.contains("openPage(HelpLinks.support)"),"Settings does not use both addresses")
        try expect(settings.contains("model.openPage(HelpLinks.") && !settings.contains("WebView") && !settings.contains("SFSafari"),"Settings does not leave through the phone's own action")
    }
    await test("T-135 the real Keychain item is out of reach") {
        try expect(CloudKey.service == "com.rapidcrush.touchotp.test","service is \(CloudKey.service)")
    }
} }
