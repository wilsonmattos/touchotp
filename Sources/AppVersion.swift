import Foundation

// What the app says about itself: the version and, in parentheses, the build number, such as "2.5.0 (2026122001)".
// The version is set by hand in Resources/Info.plist. install.sh and iOS/archive.sh write the build number in; see number.sh.
// This file is the same in Sources/ and in iOS/App/Logic/ (iOS/check.sh number compares them), and the only
// place that reads CFBundleVersion (iOS/check.sh version).
enum AppVersion {
    static var shown: String { shown(Bundle.main.infoDictionary ?? [:]) }
    static func shown(_ info: [String:Any]) -> String {
        let version = info["CFBundleShortVersionString"] as? String ?? "?", build = info["CFBundleVersion"] as? String ?? ""
        return build.isEmpty || build == version ? version : "\(version) (\(build))"
    }
}
