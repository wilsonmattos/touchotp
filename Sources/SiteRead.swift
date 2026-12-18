import Foundation
import CoreGraphics

// The parts of reading a browser tab that need no browser: which apps can be
// asked, what an error means for the person, and which window is meant.
// Browser.swift does the asking. Tested in Tests/main.swift.

enum BrowserScript {
    // Four-letter codes of the tab and its address, from each browser's
    // scripting dictionary. Chromium browsers share one dictionary.
    static func codes(_ bundleID: String) -> (tab: String,url: String)? {
        switch bundleID {
        case "com.apple.Safari","com.apple.SafariTechnologyPreview": return ("cTab","pURL")
        case "com.google.Chrome","com.google.Chrome.beta","com.google.Chrome.dev","com.google.Chrome.canary",
             "com.brave.Browser","com.brave.Browser.beta","com.brave.Browser.nightly",
             "com.microsoft.edgemac","com.microsoft.edgemac.Beta","com.microsoft.edgemac.Dev","com.microsoft.edgemac.Canary",
             "org.chromium.Chromium","com.vivaldi.Vivaldi","company.thebrowser.Browser": return ("acTa","URL ")
        default: return nil
        }
    }
}

// Why a tab address could not be read, in words for the person.
enum SiteProblem: Equatable {
    case noBrowser
    case accessOff
    case askingAccess
    case noAnswer
    case noWindow
    case notWebsite
    case browserQuit
    case unknownWindow
    case other(Int)

    init(status: Int) {
        switch status {
        case -1743: self = .accessOff              // errAEEventNotPermitted: Automation is off
        case -1744: self = .askingAccess           // errAEEventWouldRequireUserConsent
        case -1712: self = .noAnswer               // errAETimeout
        case -1728, -1719: self = .noWindow        // errAENoSuchObject, errAEIllegalIndex
        case -600, -609: self = .browserQuit       // procNotFound, connectionInvalid
        default: self = .other(status)
        }
    }

    var reason: String {
        switch self {
        case .noBrowser: return "No supported browser in front"
        case .accessOff: return "Browser access is off"
        case .askingAccess: return "TouchOTP is asking for access to the browser"
        case .noAnswer: return "The browser did not answer"
        case .noWindow: return "No browser window found"
        case .notWebsite: return "This tab is not a website"
        case .browserQuit: return "The browser quit"
        case .unknownWindow: return "Could not tell which browser window holds the QR code"
        case .other(let status): return "Could not read the browser tab (error \(status))"
        }
    }

    // Something the person can do about it, when there is something.
    var advice: String? {
        switch self {
        case .accessOff: return "Allow TouchOTP in System Settings → Privacy & Security → Automation"
        case .askingAccess: return "Choose Allow, then try again"
        case .noAnswer: return "Try again"
        default: return nil
        }
    }

    // One line for the top of the account list.
    var line: String { reason + " · " + (advice ?? (self == .noBrowser ? "All accounts" : "Search all accounts")) }
    // Sentences for the add form after a scan.
    var sentence: String { "The site was not filled in. " + reason + "." + (advice.map { " " + $0 + "." } ?? "") }
}

struct ScreenWindow {
    let pid: Int32
    let layer: Int
    let bounds: CGRect

    // One entry of CGWindowListCopyWindowInfo, or nil when it lacks what is needed.
    init?(_ info: [String:Any]) {
        guard let pid = info["kCGWindowOwnerPID"] as? Int32,
              let layer = info["kCGWindowLayer"] as? Int,
              let raw = info["kCGWindowBounds"] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation:raw as CFDictionary) else { return nil }
        self.init(pid:pid,layer:layer,bounds:bounds)
    }
    init(pid: Int32,layer: Int,bounds: CGRect) {
        self.pid = pid
        self.layer = layer
        self.bounds = bounds
    }

    // Ordinary app windows only. Browsers keep tiny helper windows at the same layer.
    var isDocument: Bool { layer == 0 && bounds.width >= 100 && bounds.height >= 100 }

    // The list runs from front to back.
    static func topmost(_ list: [ScreenWindow],at point: CGPoint,excluding own: Int32) -> ScreenWindow? {
        list.first { $0.pid != own && $0.isDocument && $0.bounds.contains(point) }
    }
    static func front(_ list: [ScreenWindow],of pid: Int32) -> ScreenWindow? {
        list.first { $0.pid == pid && $0.isDocument }
    }
}

enum WindowChoice {
    // Scripting index (from 1) of the window whose frame is `target`, or else the
    // first one, front to back, that holds `point`. nil when neither is found.
    static func index(frames: [CGRect?],target: CGRect?,point: CGPoint?) -> Int? {
        func near(_ a: CGRect,_ b: CGRect) -> Bool {
            abs(a.minX-b.minX) <= 4 && abs(a.minY-b.minY) <= 4 && abs(a.width-b.width) <= 4 && abs(a.height-b.height) <= 4
        }
        if let target = target, let i = frames.firstIndex(where:{ $0.map { near($0,target) } ?? false }) { return i + 1 }
        if let point = point, let i = frames.firstIndex(where:{ $0?.contains(point) ?? false }) { return i + 1 }
        return nil
    }
    // A scripting "bounds" value: left, top, right, bottom in screen points from
    // the top left of the main display, the same space as the window list.
    static func frame(_ numbers: [Double]) -> CGRect? {
        guard numbers.count == 4, numbers[2] > numbers[0], numbers[3] > numbers[1] else { return nil }
        return CGRect(x:numbers[0],y:numbers[1],width:numbers[2]-numbers[0],height:numbers[3]-numbers[1])
    }
}

enum ScreenPoint {
    // A point in an area drawn on one screen (origin at that screen's top left,
    // y downward) in window list space (origin at the main display's top left).
    // `screen` and `main` are frames in AppKit space, y upward.
    static func inList(_ local: CGPoint,screen: CGRect,main: CGRect) -> CGPoint {
        CGPoint(x:screen.minX + local.x,y:main.maxY - screen.maxY + local.y)
    }
}
