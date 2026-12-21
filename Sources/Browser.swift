import AppKit

// Ask one specific process for a tab address. Several copies of a browser can run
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
    private static func window(_ index: Int) -> NSAppleEventDescriptor? {
        specifier("cwin","indx",NSAppleEventDescriptor(int32:Int32(index)),of:.null())
    }
    private static func property(_ name: String,of container: NSAppleEventDescriptor?) -> NSAppleEventDescriptor? {
        container.flatMap { specifier("prop","prop",NSAppleEventDescriptor(typeCode:code(name)),of:$0) }
    }
    // One "get". A failure inside the browser, such as no window, comes back in the
    // reply rather than as a thrown error, so it is turned into one here.
    private static func get(_ object: NSAppleEventDescriptor?,pid: pid_t,timeout: TimeInterval = 6) throws -> NSAppleEventDescriptor? {
        guard let object = object else { return nil }
        let event = NSAppleEventDescriptor(eventClass:code("core"),eventID:code("getd"),
            targetDescriptor:NSAppleEventDescriptor(processIdentifier:pid),returnID:-1,transactionID:0)
        event.setParam(object,forKeyword:code("----"))
        let reply = try event.sendEvent(options:[.waitForReply],timeout:timeout)
        if let status = reply.paramDescriptor(forKeyword:code("errn"))?.int32Value, status != 0 {
            throw NSError(domain:NSOSStatusErrorDomain,code:Int(status))
        }
        return reply.paramDescriptor(forKeyword:code("----"))
    }
    // Whether TouchOTP may ask this browser, without waiting for the person. Asking
    // can take as long as they take, and Apple says not to wait for it on the main
    // thread. So the first time, macOS's question is started in the background and
    // this read reports that access is being asked for; the next one works.
    static func permission(pid: pid_t) -> Int {
        let target = NSAppleEventDescriptor(processIdentifier:pid)
        guard let desc = target.aeDesc else { return 0 }
        let status = Int(AEDeterminePermissionToAutomateTarget(desc,code("core"),code("getd"),false))
        if status == -1744 {   // errAEEventWouldRequireUserConsent
            DispatchQueue.global(qos:.userInitiated).async {
                let ask = NSAppleEventDescriptor(processIdentifier:pid)
                if let desc = ask.aeDesc { _ = AEDeterminePermissionToAutomateTarget(desc,code("core"),code("getd"),true) }
            }
        }
        return status
    }
    // URL of the given tab property of a window, counted from 1 at the front.
    static func address(pid: pid_t,tab: String,url: String,window index: Int = 1) throws -> String? {
        try get(property(url,of:property(tab,of:window(index))),pid:pid)?.stringValue
    }
    // Frames of the browser's windows, front to back, nil where one cannot be read.
    static func frames(pid: pid_t,limit: Int = 12) -> [CGRect?] {
        var found: [CGRect?] = []
        for index in 1...limit {
            do {
                guard let value = try get(property("pbnd",of:window(index)),pid:pid,timeout:2) else { found.append(nil); continue }
                found.append(rect(value))
            } catch { break }   // past the last window, or the browser will not say
        }
        return found
    }
    private static func rect(_ value: NSAppleEventDescriptor) -> CGRect? {
        if let list = value.descriptorType == typeAEList ? value : value.coerce(toDescriptorType:typeAEList),
           list.numberOfItems == 4 {
            return WindowChoice.frame((1...4).compactMap { list.atIndex($0).map { Double($0.int32Value) } })
        }
        // An old-style rectangle: top, left, bottom, right.
        let data = value.data
        guard value.descriptorType == typeQDRectangle, data.count == 8 else { return nil }
        let n = data.withUnsafeBytes { raw in (0..<4).map { Double(raw.loadUnaligned(fromByteOffset:$0*2,as:Int16.self)) } }
        return WindowChoice.frame([n[1],n[0],n[3],n[2]])
    }
}

// What the frontmost windows look like, for finding the browser window meant.
@MainActor enum ScreenWindows {
    static func list() -> [ScreenWindow] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]]
        return (info ?? []).compactMap(ScreenWindow.init)
    }
}

// The site of a browser tab, or why there is none.
enum TabRead {
    case site(host: String,path: String)
    case problem(SiteProblem)
}

@MainActor enum BrowserTab {
    // The tab of the window `pick` chooses among the browser's windows. Without
    // a choice, the window in front.
    static func read(_ app: NSRunningApplication,pick: (([CGRect?]) -> Int?)? = nil) -> TabRead {
        guard let id = app.bundleIdentifier, let codes = BrowserScript.codes(id) else { return .problem(.noBrowser) }
        let pid = app.processIdentifier
        let allowed = FrontTab.permission(pid:pid)
        guard allowed == 0 else { return .problem(SiteProblem(status:allowed)) }
        var index = 1
        if let pick = pick {
            guard let chosen = pick(FrontTab.frames(pid:pid)) else { return .problem(.unknownWindow) }
            index = chosen
        }
        do {
            guard let address = try FrontTab.address(pid:pid,tab:codes.tab,url:codes.url,window:index) else {
                return .problem(.noWindow)
            }
            guard let host = webHost(address,requireScheme:true) else { return .problem(.notWebsite) }
            return .site(host:host,path:LoginMatch(address)?.path ?? "")
        } catch {
            return .problem(SiteProblem(status:(error as NSError).code))
        }
    }
    // The browser window under a point on screen, given in window list space.
    // nil when no browser window is there, such as a QR code in a picture viewer.
    static func under(_ point: CGPoint) -> TabRead? {
        let windows = ScreenWindows.list()
        guard let top = ScreenWindow.topmost(windows,at:point,excluding:ProcessInfo.processInfo.processIdentifier),
              let app = NSRunningApplication(processIdentifier:top.pid),
              let id = app.bundleIdentifier, BrowserScript.codes(id) != nil else { return nil }
        let inFront = ScreenWindow.front(windows,of:top.pid)?.bounds == top.bounds
        return read(app) { frames in
            WindowChoice.index(frames:frames,target:top.bounds,point:point) ?? (inFront ? 1 : nil)
        }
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
        // The browser's own front window. Picked by its frame when the browser tells
        // it, because one browser process can hold windows of several profiles.
        let front = ScreenWindow.front(ScreenWindows.list(),of:app.processIdentifier)?.bounds
        let read = BrowserTab.read(app) { frames in
            WindowChoice.index(frames:frames,target:front,point:nil) ?? 1
        }
        switch read {
        case .site(let host,let path): return SiteContext(host:host,message:host,path:path)
        case .problem(let problem): return SiteContext(host:nil,message:problem.line)
        }
    }
}

@MainActor enum Paste {
    // Who can paste a copy. Apple's Universal Clipboard may carry a code to the person's
    // iPhone. A copied Recovery Key may travel the same way.
    enum Reach { case thisMac, nearbyDevices }
    // A fixed window, so a code copied just before rollover can still be pasted.
    static let clearAfter = 30
    static func put(_ text: String,_ reach: Reach) throws {
        let pb = NSPasteboard.general
        pb.prepareForNewContents(with:reach == .thisMac ? .currentHostOnly : [])
        let item = NSPasteboardItem()
        item.setString(text,forType:.string)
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
