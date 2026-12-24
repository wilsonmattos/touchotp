import AppKit
import SwiftUI

let accent = Color(red:0.12,green:0.57,blue:0.51)

// Every screen is named the same way, such as "TouchOTP - Vault".
let titleFont: NSFont = {
    let plain = NSFont.systemFont(ofSize:16,weight:.regular)
    return plain.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor:$0,size:16) } ?? plain
}()
func screenTitle(_ name: String) -> String { "TouchOTP - " + name }

// One row: the standard window buttons, the app icon and title, and the gear.
@MainActor struct WindowHeader: View {
    let name: String
    var detail = ""
    var gear = true
    var back: (label: String,action: () -> Void)?
    var body: some View {
        HStack(spacing:8) {
            Image(nsImage:NSApp.applicationIconImage).resizable().interpolation(.high).frame(width:24,height:24).accessibilityHidden(true)
            Text(screenTitle(name)).font(Font(titleFont)).lineLimit(1)
            if !detail.isEmpty { Text(detail).foregroundColor(.secondary).lineLimit(1) }
            Spacer()
            if let back = back { Button(action:back.action) { Text("←  "+back.label).frame(minWidth:64) }.controlSize(.large) }
            if gear && SettingsWindow.available {
                Button { SettingsWindow.showNext() } label: {
                    Image(systemName:"gearshape").font(.system(size:16)).frame(width:32,height:28).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundColor(.secondary).help("Settings").accessibilityLabel("Settings")
            }
        }.padding(.leading,84).padding(.trailing,12).frame(height:32)
    }
}

// Where every window of the app opens (Placement.swift has the geometry): centered, right under the menu bar, on the
// screen the person is using. For a click that is the screen with the mouse, for the keyboard shortcut and for otp in
// Terminal the one they are typing on. Inside one visit, the next window takes the place of the last one.
@MainActor enum WindowPlace {
    // Vars only for the windows test, which brings its own displays.
    static var screens: () -> [ScreenArea] = { NSScreen.screens.map { ScreenArea(frame:$0.frame,visible:$0.visibleFrame) } }
    static var mouse: () -> NSPoint = { NSEvent.mouseLocation }
    static var pressed: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
    static var typing: () -> NSPoint? = { NSScreen.main.map { NSPoint(x:$0.frame.midX,y:$0.frame.midY) } }

    private static var asked: NSPoint?      // on the screen where the person asked for a window
    private static var last: NSPoint?       // the middle of the top edge of the visit's last window, where it closed
    private static var sizes: [WindowSize:NSSize] = [:]     // how large the visit's last window of a kind was, also zoomed
    private static func top(_ window: NSWindow) -> NSPoint { NSPoint(x:window.frame.midX,y:window.frame.maxY) }

    // Called before TouchOTP comes to the front, while the screen in use is still the person's own.
    static func ask(typed: Bool) { asked = typed ? typing() : mouse() }
    static func visit(typed: Bool) { ask(typed:typed); last = nil; sizes = [:] }
    // The gear: Settings opens on the screen of the window it was clicked in.
    static func ask(from window: NSWindow?) { if let window = window { asked = top(window) } }

    // A new window. next: one of a visit, which takes the place of the window before it, and with the same kind also its size.
    // Gives back the size it has where there is room for it.
    @discardableResult static func open(_ window: NSWindow,_ full: NSSize,least: NSSize? = nil,kind: WindowSize? = nil,next: Bool) -> NSSize {
        let least = least ?? full, size = kind.flatMap { sizes[$0] } ?? full
        let before = next ? last : nil
        guard let point = before ?? asked ?? typing(), let area = Placement.area(at:point,of:screens()) else {
            window.contentMinSize = least; window.setContentSize(size)      // no display at all
            return size
        }
        put(window,Placement.frame(size,in:area.visible,top:before),least)
        return size
    }
    static func closed(_ window: NSWindow,kind: WindowSize? = nil) {
        last = top(window)
        if let kind = kind { sizes[kind] = window.frame.size }
    }
    // The displays changed while the window is open.
    static func keep(_ window: NSWindow,_ full: NSSize,home: NSRect? = nil,least: NSSize? = nil) {
        put(window,Placement.kept(window.frame,full:full,home:home,in:screens()),least ?? full)
    }
    private static func put(_ window: NSWindow,_ frame: NSRect,_ least: NSSize) {
        // Smaller than its least size only on a screen that is too small for it.
        window.contentMinSize = NSSize(width:min(least.width,frame.width),height:min(least.height,frame.height))
        if window.frame != frame { window.setFrame(frame,display:false) }
    }
    static func watch(_ change: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName:NSApplication.didChangeScreenParametersNotification,object:nil,queue:.main) { _ in
            MainActor.assumeIsolated { change() }
        }
    }
}

// An open window while its displays change. When one goes or gets smaller, macOS fits the window by itself before it
// tells the app, so the frame it had until then is kept here, and comes back when there is room again.
@MainActor final class Placed {
    private weak var window: NSWindow?
    private let least: NSSize
    private var full: NSSize                            // the size it has where there is room
    private var given: (frame: NSRect,home: NSRect?)    // where it was put here, and where it was before it became smaller
    private var known: [NSRect] = [], last = NSRect.zero        // its frame while the displays were as known here
    private var watches: [NSObjectProtocol] = []
    init(_ window: NSWindow,_ full: NSSize,least: NSSize) {
        (self.window,self.full,self.least,given) = (window,full,least,(window.frame,nil))
        remember()
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification,NSWindow.didResizeNotification] {
            watches.append(center.addObserver(forName:name,object:window,queue:nil) { [weak self] _ in MainActor.assumeIsolated { self?.framed() } })
        }
        watches.append(center.addObserver(forName:NSWindow.didDeminiaturizeNotification,object:window,queue:nil) { [weak self] _ in MainActor.assumeIsolated { self?.back() } })
        watches.append(WindowPlace.watch { [weak self] in self?.displaysChanged() })
    }
    func end() { watches.forEach(NotificationCenter.default.removeObserver); watches = [] }
    private var displays: [NSRect] { WindowPlace.screens().map(\.frame) }         // without the Dock, which comes and goes
    private func remember() { if let window = window { (known,last) = (displays,window.frame) } }
    private func framed() { if let window = window, !window.isMiniaturized, displays == known { last = window.frame } }
    // From the Dock, where the displays may have changed meanwhile.
    private func back() { if displays == known { framed() } else { displaysChanged() } }
    // The person let go of an edge or a corner that they dragged.
    func dragged(from start: NSRect) {
        guard let window = window else { return }
        full = Placement.chosen(from:start,to:window.frame,full:full,least:least) ?? full
        given = (window.frame,nil)
        remember()
    }
    private func displaysChanged() {
        guard let window = window, !window.isMiniaturized else { return }
        // A size that somebody gave it since, also by macOS's own tiling, is its size now. Moved since, it stays there.
        if last.size != given.frame.size { full = last.size }
        let home = (last == given.frame ? given.home : nil) ?? (last.size == full ? last : nil)
        WindowPlace.keep(window,full,home:home,least:least)
        given = (window.frame,home)
        remember()
    }
}

// A page with nothing in it that scrolls. On a screen too short for it, the whole page does, so its buttons can be reached.
struct ShortScreen<Page: View>: View {
    let height: CGFloat
    @ViewBuilder let page: Page
    var body: some View {
        GeometryReader { room in
            if room.size.height < height { ScrollView { page.frame(width:room.size.width,height:height) } }
            else { page.frame(width:room.size.width,height:room.size.height) }
        }
    }
}

@MainActor private final class ModalCloser: NSObject, NSWindowDelegate {
    let least: NSSize, kind: WindowSize?
    private(set) var full: NSSize           // its own size: the remembered one, or the built-in one
    private var start: NSRect?
    var placed: Placed?
    init(_ size: NSSize,_ kind: WindowSize?) { (least,self.kind) = (size,kind); full = kind?.kept(least:size) ?? size }
    // macOS reports Zoom, and any animated change of size, as a live resize too. No mouse button is down when those start.
    func windowWillStartLiveResize(_ notification: Notification) {
        start = WindowPlace.pressed() ? (notification.object as? NSWindow)?.frame : nil
    }
    func windowDidEndLiveResize(_ notification: Notification) {
        defer { start = nil }
        guard let start = start, let window = notification.object as? NSWindow, !window.styleMask.contains(.fullScreen) else { return }
        placed?.dragged(from:start)
        guard let kind = kind, let size = Placement.chosen(from:start,to:window.frame,full:full,least:least) else { return }
        full = size
        kind.keep(size)
    }
    func windowWillClose(_ notification: Notification) { NSApp.stopModal() }
}

// Runs one window until it finishes, is closed or times out. With secret, it
// also closes when another app takes focus, unless it is minimized. With remembers, it opens at the size the person gave it;
// size is then the smallest one, and the one to start with.
@MainActor func runWindow<V: View>(_ view: V,_ size: NSSize,title: String,lifetime: Double,secret: Bool,
                                        resizable: Bool = true,remembers kind: WindowSize? = nil,first: NSView? = nil,key: @escaping (NSEvent) -> NSEvent?) {
    // The screen went away during this visit: nothing in it opens again.
    if VisitLock.locked { return }
    var style: NSWindow.StyleMask = [.titled,.closable,.miniaturizable,.fullSizeContentView]
    if resizable { style.insert(.resizable) }
    let panel = NSPanel(contentRect:NSRect(origin:.zero,size:size),
                        styleMask:style,backing:.buffered,defer:false)
    panel.title = screenTitle(title)
    panel.titleVisibility = .hidden
    panel.titlebarAppearsTransparent = true
    panel.level = secret ? .floating : .normal
    panel.hidesOnDeactivate = false
    panel.sharingType = .none
    panel.isReleasedWhenClosed = false
    panel.isRestorable = false
    panel.collectionBehavior = [.moveToActiveSpace,.fullScreenAuxiliary]
    // Never show codes or account names in the Dock while minimized.
    panel.miniwindowImage = NSApp.applicationIconImage
    let closer = ModalCloser(size,kind)
    panel.delegate = closer
    // The view draws its own header beside the window buttons. Keep the window
    // at its own size instead of growing it by the title bar's height.
    let host = NSHostingView(rootView:view.ignoresSafeArea())
    host.sizingOptions = []
    panel.contentView = host
    let placed = Placed(panel,WindowPlace.open(panel,closer.full,least:size,kind:kind,next:true),least:size)
    closer.placed = placed
    NSApp.activate(ignoringOtherApps:true)
    panel.makeKeyAndOrderFront(nil)
    if let first = first {
        host.layoutSubtreeIfNeeded()
        panel.makeFirstResponder(first)
    }
    let observer = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { event in
        MainActor.assumeIsolated { event.window === panel ? key(event) : event }
    }
    let deadline = ProcessInfo.processInfo.systemUptime + lifetime
    let focus = FocusWatch()
    let timer = Timer(timeInterval:0.3,repeats:true) { _ in
        MainActor.assumeIsolated {
            let left = !panel.isMiniaturized && focus.lost()
            // A window under a question closes here, once the question has gone.
            if VisitLock.locked { NSApp.stopModal(); return }
            if (left && secret) || ProcessInfo.processInfo.systemUptime >= deadline { NSApp.stopModal() }
        }
    }
    RunLoop.main.add(timer,forMode:.modalPanel)
    _ = NSApp.runModal(for:panel)
    timer.invalidate()
    if let observer = observer { NSEvent.removeMonitor(observer) }
    placed.end()
    panel.delegate = nil
    WindowPlace.closed(panel,kind:kind)
    panel.close()
    panel.contentView = nil
}
