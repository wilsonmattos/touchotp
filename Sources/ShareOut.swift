import AppKit
import SwiftUI

// Files made on this Mac for sending (a person's card, a sealed share) and the Mac's share menu for them.

// Each file has a folder of its own in this app's temporary folder, readable by this user only, so the name can stay
// plain ("TouchOTP Share"). Erased when sending ends, after 5 minutes, and at the lock (the callers).
enum Outbox {
    static var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Sharing",isDirectory:true) }
    static func keep(_ data: Data,named name: String) throws -> URL {
        let plain = name.replacingOccurrences(of:"/",with:"-").replacingOccurrences(of:":",with:"-")
        let inner = folder.appendingPathComponent(UUID().uuidString,isDirectory:true), url = inner.appendingPathComponent(plain)
        try FileManager.default.createDirectory(at:inner,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try data.write(to:url,options:.withoutOverwriting)       // a new folder: never over another file
        return url
    }
    // A card the share menu is still sending when its page went because another app came to the front: Mail or
    // Messages, given the card, come to the front themselves. It is erased when the share menu says the sending is over,
    // or when Settings closes or the screen goes away (dropKeptUntilSent), whichever comes first.
    @MainActor private(set) static var keptUntilSent: Set<URL> = []
    @MainActor static func keepUntilSent(_ url: URL) { keptUntilSent.insert(url) }
    // The sending of this file is over. true: it was handed off, and is erased now.
    @MainActor static func sendingOver(_ url: URL) -> Bool {
        guard keptUntilSent.remove(url) != nil else { return false }
        erase(url)
        return true
    }
    @MainActor static func dropKeptUntilSent() {
        for url in keptUntilSent { erase(url) }
        keptUntilSent = []
    }
    // The file and its own folder. Never anything outside the outbox.
    static func erase(_ url: URL) {
        let inner = url.deletingLastPathComponent()
        guard inner.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at:inner)
    }
}

// The view a share menu opens from. Set when the view is in a window.
@MainActor final class Anchor {
    weak var view: NSView?
}
struct AnchorView: NSViewRepresentable {
    let anchor: Anchor
    func makeNSView(context: Context) -> NSView { let view = NSView(); anchor.view = view; return view }
    func updateNSView(_ view: NSView,context: Context) { anchor.view = view }
}

// The Mac's share menu (Messages, Mail, AirDrop, and the rest) for one file. `done(true)`: it was sent. `done(false)`:
// the menu closed without a choice, or the chosen way failed or was canceled. Either way the sending is over.
@MainActor final class SendOut: NSObject, @preconcurrency NSSharingServicePickerDelegate, @preconcurrency NSSharingServiceDelegate {
    // How the menu appears. Tests replace it, so that nothing opens on the screen.
    static var show: @MainActor (_ file: URL,_ from: NSView?,_ done: @escaping @MainActor (Bool) -> Void) -> Void = { file,view,done in
        guard let view = view, view.window != nil else { done(false); return }
        let out = SendOut(done)
        let picker = NSSharingServicePicker(items:[file])
        picker.delegate = out
        out.keep = out          // held until the menu or the chosen way has finished
        picker.show(relativeTo:view.bounds,of:view,preferredEdge:.minY)
    }
    private let done: @MainActor (Bool) -> Void
    private var keep: SendOut?
    private var over = false
    private init(_ done: @escaping @MainActor (Bool) -> Void) { self.done = done }
    private func finish(_ sent: Bool) {
        guard !over else { return }
        over = true
        keep = nil
        done(sent)
    }
    func sharingServicePicker(_ picker: NSSharingServicePicker,delegateFor service: NSSharingService) -> NSSharingServiceDelegate? { self }
    func sharingServicePicker(_ picker: NSSharingServicePicker,didChoose service: NSSharingService?) {
        if service == nil { finish(false) }
    }
    func sharingService(_ service: NSSharingService,didShareItems items: [Any]) { finish(true) }
    func sharingService(_ service: NSSharingService,didFailToShareItems items: [Any],error: Error) { finish(false) }
}
