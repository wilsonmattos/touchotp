import AppKit

// Ask one specific process for its front tab. Several copies of a browser can run
// with the same bundle ID (extra profiles, automation), and "tell application id"
// may reach any of them, including hidden ones without windows.
enum FrontTab {
    private static func code(_ text: String) -> FourCharCode { text.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }
    private static func specifier(_ want: String,_ form: String,_ data: NSAppleEventDescriptor,
                                  of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode:code(want)),forKeyword:code("want"))
        record.setDescriptor(NSAppleEventDescriptor(enumCode:code(form)),forKeyword:code("form"))
        record.setDescriptor(data,forKeyword:code("seld"))
        record.setDescriptor(container,forKeyword:code("from"))
        return record.coerce(toDescriptorType:code("obj "))
    }
    // URL of the given tab property of window 1. Codes come from each browser's
    // scripting dictionary.
    static func address(pid: pid_t,tab: String,url: String) throws -> String? {
        guard let window = specifier("cwin","indx",NSAppleEventDescriptor(int32:1),of:.null()),
              let page = specifier("prop","prop",NSAppleEventDescriptor(typeCode:code(tab)),of:window),
              let value = specifier("prop","prop",NSAppleEventDescriptor(typeCode:code(url)),of:page) else { return nil }
        let event = NSAppleEventDescriptor(eventClass:code("core"),eventID:code("getd"),
            targetDescriptor:NSAppleEventDescriptor(processIdentifier:pid),returnID:-1,transactionID:0)
        event.setParam(value,forKeyword:code("----"))
        return try event.sendEvent(options:[.waitForReply,.canInteract],timeout:6).paramDescriptor(forKeyword:code("----"))?.stringValue
    }
}

struct SiteContext {
    var host: String?
    var message: String
    var path: String = ""
    static let all = SiteContext(host:nil,message:"All accounts")
    @MainActor static func capture() -> SiteContext {
        guard let app = NSWorkspace.shared.frontmostApplication else { return all }
        return capture(app)
    }
    @MainActor static func capture(_ app: NSRunningApplication) -> SiteContext {
        guard let id = app.bundleIdentifier else { return all }
        let tab: String, url: String
        switch id {
        case "com.apple.Safari","com.apple.SafariTechnologyPreview": (tab,url) = ("cTab","pURL")
        case "com.google.Chrome","com.google.Chrome.beta","com.brave.Browser","com.microsoft.edgemac",
             "org.chromium.Chromium","com.vivaldi.Vivaldi","company.thebrowser.Browser": (tab,url) = ("acTa","URL ")
        default: return SiteContext(host:nil,message:"No supported browser in front · All accounts")
        }
        do {
            guard let address = try FrontTab.address(pid:app.processIdentifier,tab:tab,url:url),
                  let host = webHost(address,requireScheme:true) else {
                return SiteContext(host:nil,message:"Site unavailable · Search all accounts")
            }
            return SiteContext(host:host,message:host,path:LoginMatch(address)?.path ?? "")
        } catch {
            let denied = (error as NSError).code == -1743
            return SiteContext(host:nil,message:denied ? "Browser access is off · Allow TouchOTP in Privacy & Security → Automation"
                                                       : "Site unavailable · Search all accounts")
        }
    }
}

@MainActor enum Paste {
    // A fixed window, so a code copied just before rollover can still be pasted.
    static let clearAfter = 30
    static func put(_ code: String) throws {
        let pb = NSPasteboard.general
        pb.prepareForNewContents(with:.currentHostOnly)
        let item = NSPasteboardItem()
        item.setString(code,forType:.string)
        item.setData(Data(),forType:NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setData(Data(),forType:NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        guard pb.writeObjects([item]) else { throw Problem("Could not copy the code.") }
        let count = pb.changeCount
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["--clear-if-unchanged",String(count),String(clearAfter)]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() }
        catch {
            if pb.changeCount == count { pb.clearContents() }
            throw Problem("Could not schedule clipboard cleanup. Copy canceled.")
        }
    }
}
