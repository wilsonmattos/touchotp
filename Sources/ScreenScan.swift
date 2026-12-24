import AppKit
import CoreGraphics
import CoreImage
import ScreenCaptureKit

@MainActor private enum ScreenAccess { static var asked = false }

private struct ScanArea {
    let id: CGDirectDisplayID
    let rect: CGRect
    let frame: CGRect
    let scale: CGFloat
}

@MainActor private final class AreaPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { NSApp.stopModal() }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor private final class AreaView: NSView {
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds,cursor:.crosshair) }
    private var anchor: NSPoint?
    private var region: NSRect = .zero
    var selected: ((NSRect) -> Void)?
    override func mouseDown(with event: NSEvent) {
        anchor = convert(event.locationInWindow,from:nil)
        region = .zero
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start = anchor else { return }
        let p = convert(event.locationInWindow,from:nil)
        region = NSRect(x:min(p.x,start.x),y:min(p.y,start.y),
                        width:abs(p.x-start.x),height:abs(p.y-start.y)).integral.intersection(bounds)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard anchor != nil else { return }
        mouseDragged(with:event)
        anchor = nil
        guard region.width >= 32, region.height >= 32 else { needsDisplay = true; return }
        selected?(region)
    }
    override func rightMouseDown(with event: NSEvent) { NSApp.stopModal() }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.38).setFill()
        bounds.fill()
        if anchor != nil && !region.isEmpty {
            NSGraphicsContext.current?.cgContext.clear(region)
            NSColor.white.setStroke()
            let outline = NSBezierPath(rect:region.insetBy(dx:-1,dy:-1))
            outline.lineWidth = 2
            outline.stroke()
        } else {
            let heading = "Drag around one QR code, including its white border.    Esc to cancel" as NSString
            let attrs: [NSAttributedString.Key:Any] = [.foregroundColor:NSColor.white,
                .font:NSFont.systemFont(ofSize:15,weight:.semibold)]
            let size = heading.size(withAttributes:attrs)
            let rect = NSRect(x:bounds.midX-size.width/2,y:60,width:size.width,height:size.height)
            NSColor.black.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect:rect.insetBy(dx:-18,dy:-12),xRadius:12,yRadius:12).fill()
            heading.draw(in:rect,withAttributes:attrs)
        }
    }
}

@MainActor private func chooseRegion() -> ScanArea? {
    if VisitLock.locked { return nil }
    NSApp.activate(ignoringOtherApps:true)
    var result: ScanArea?
    var windows: [AreaPanel] = []
    for screen in NSScreen.screens {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
        let window = AreaPanel(contentRect:screen.frame,styleMask:.borderless,backing:.buffered,defer:false)
        window.setFrame(screen.frame,display:false)
        window.worksWhenModal = true
        window.level = .screenSaver
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.transient]
        let overlay = AreaView(frame:NSRect(origin:.zero,size:screen.frame.size))
        overlay.selected = { area in
            result = ScanArea(id:number.uint32Value,rect:area,frame:screen.frame,scale:screen.backingScaleFactor)
            NSApp.stopModal()
        }
        window.contentView = overlay
        window.orderFrontRegardless()
        windows.append(window)
    }
    guard let first = windows.first else { return nil }
    let main = windows.first(where:{ $0.frame.contains(NSEvent.mouseLocation) }) ?? first
    main.makeKeyAndOrderFront(nil)
    let monitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { event in
        if event.keyCode == 53 { MainActor.assumeIsolated { NSApp.stopModal() } }
        return nil
    }
    let deadline = ContinuousClock.now.advanced(by:.seconds(60))
    let focus = FocusWatch()
    let timeout = Timer(timeInterval:0.25,repeats:true) { _ in
        MainActor.assumeIsolated {
            // Never leave a full-screen overlay up if activation does not arrive.
            if focus.lost() || focus.gaveUp || ContinuousClock.now >= deadline { NSApp.stopModal() }
        }
    }
    RunLoop.main.add(timeout,forMode:.modalPanel)
    _ = NSApp.runModal(for:main)
    timeout.invalidate()
    if let monitor = monitor { NSEvent.removeMonitor(monitor) }
    for window in windows { window.orderOut(nil); window.contentView = nil }
    return result
}

// The middle of the chosen area in window list space.
private func listPoint(_ area: ScanArea) -> CGPoint? {
    guard let main = NSScreen.screens.first?.frame else { return nil }
    return ScreenPoint.inList(CGPoint(x:area.rect.midX,y:area.rect.midY),screen:area.frame,main:main)
}

// The site for the add form: the browser window under the QR code, then the site
// the shortcut saw, if any. When neither is known, a sentence that says why.
@MainActor private func scannedSite(_ area: ScanArea,_ enrollment: EnrollmentSite?) -> (EnrollmentSite?,String?) {
    // From the otp command the request would come from the Terminal app, which
    // should not be asked to control a browser.
    guard !CommandLine.arguments.contains("--cli") else { return (enrollment,nil) }
    switch listPoint(area).flatMap(BrowserTab.under) {
    case .site(let host,_)?: return (EnrollmentSite(host:host,accounts:[]),nil)
    case .problem(let problem)?: return (enrollment,enrollment?.host == nil ? problem.sentence : nil)
    case nil: return (enrollment,nil)
    }
}

@MainActor func scanFromScreen(enrollment: EnrollmentSite? = nil,session: Session? = nil) async throws -> Added? {
    guard let (frame,area) = try await screenArea() else { return nil }
    let link = try QRCodec.detect(CIImage(cgImage:frame))
    guard NSApp.isActive else { return nil }
    // Read only after a QR code was found. The first time, macOS may ask whether
    // TouchOTP may read the browser; the add form brings TouchOTP back after.
    let (site,note) = scannedSite(area,enrollment)
    return try await onRunLoop { try addAccount(from:link,enrollment:site,note:note,session:session) }
}

// A person's code on this screen (People, Scan Their Code): what every QR code in the chosen area says. nil: nothing chosen.
@MainActor func scanCodesFromScreen() async throws -> [String?]? {
    guard let (frame,_) = try await screenArea() else { return nil }
    let codes = try QRCodec.payloads(CIImage(cgImage:frame))
    return NSApp.isActive ? codes : nil
}

// The area the person drags around, as a picture of the screen without TouchOTP's own windows. nil: nothing chosen.
@MainActor private func screenArea() async throws -> (CGImage,ScanArea)? {
    guard #available(macOS 14.0, *) else {
        throw Problem("Screen scanning requires macOS 14 or later. Use Add from QR image or enter the setup key.")
    }
    guard CGPreflightScreenCaptureAccess() else {
        // macOS shows its own request the first time. Do not cover it with ours.
        let first = !ScreenAccess.asked
        ScreenAccess.asked = true
        _ = CGRequestScreenCaptureAccess()
        if first && !CommandLine.arguments.contains("--cli") { return nil }
        throw Problem("Allow screen recording in System Settings → Privacy & Security, reopen the requesting app, and try again. You can also enter the manual key without this permission.")
    }
    // A lock closes the area, and nothing chosen or pictured before it counts after it.
    var gone = false
    let watch = ScreenWatch { gone = true; if NSApp.modalWindow is AreaPanel { NSApp.stopModal() } }
    defer { watch.stop() }
    guard let area = try await onRunLoop({ chooseRegion() }), !gone else { return nil }
    let picture = try await capture(area)
    return gone ? nil : (picture,area)
}

// The picture of that area.
@available(macOS 14.0, *)
@MainActor private func capture(_ area: ScanArea) async throws -> CGImage {
    // The view is flipped, so its local origin is already the top left.
    // No screen image is read until after the user makes a selection.
    let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
    guard let display = content.displays.first(where: { $0.displayID == area.id }),
          NSScreen.screens.contains(where: {
              ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == area.id &&
              $0.frame == area.frame && $0.backingScaleFactor == area.scale
          }), NSApp.isActive else {
        throw Problem("The active app or display changed. Bring the QR code into view and retry.")
    }
    let excluded = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
    let filter = SCContentFilter(display:display,excludingApplications:excluded,exceptingWindows:[])
    let options = SCStreamConfiguration()
    options.sourceRect = area.rect
    let scale = min(area.scale, 4096 / max(area.rect.width,area.rect.height))
    options.width = max(1,Int(area.rect.width*scale))
    options.height = max(1,Int(area.rect.height*scale))
    options.showsCursor = false
    return try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:options)
}
