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

@MainActor private final class ModalCloser: NSObject, NSWindowDelegate {
    func windowWillClose(_ notification: Notification) { NSApp.stopModal() }
}

// Runs one window until it finishes, is closed or times out. With secret, it
// also closes when another app takes focus, unless it is minimized.
@MainActor func runWindow<V: View>(_ view: V,_ size: NSSize,title: String,lifetime: Double,secret: Bool,
                                        resizable: Bool = true,first: NSView? = nil,key: @escaping (NSEvent) -> NSEvent?) {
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
    panel.contentMinSize = size
    // Never show codes or account names in the Dock while minimized.
    panel.miniwindowImage = NSApp.applicationIconImage
    let closer = ModalCloser()
    panel.delegate = closer
    // The view draws its own header beside the window buttons. Keep the window
    // at its own size instead of growing it by the title bar's height.
    let host = NSHostingView(rootView:view.ignoresSafeArea())
    host.sizingOptions = []
    panel.contentView = host
    panel.center()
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
    panel.delegate = nil
    panel.close()
    panel.contentView = nil
}
