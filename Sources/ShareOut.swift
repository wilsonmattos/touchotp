import AppKit
import SwiftUI

// Files made on this Mac for sending (a person's card, a sealed share) and the Mac's share menu for them.

// Each file has a folder of its own in this app's temporary folder, readable by this user only, so the name can stay
// plain ("TouchOTP Share"). Erased when sending ends, after 5 minutes, and at the lock (the callers).
enum Outbox {
    nonisolated(unsafe) static var folder = FileManager.default.temporaryDirectory.appendingPathComponent("Sharing",isDirectory:true)      // tests set their own
    static func keep(_ data: Data,named name: String) throws -> URL {
        let plain = name.replacingOccurrences(of:"/",with:"-").replacingOccurrences(of:":",with:"-")
        let inner = folder.appendingPathComponent(UUID().uuidString,isDirectory:true), url = inner.appendingPathComponent(plain)
        try FileManager.default.createDirectory(at:inner,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try data.write(to:url,options:.withoutOverwriting)       // a new folder: never over another file
        return url
    }
    // The owner's card, erased here once `cardLife` is over, whatever has become of its page. Each file has a folder of its
    // own, so its time ends that very file, never a newer one. `over`: its time is up, and it is gone.
    @MainActor static var cardLife = TimeInterval(ShareRules.copyKept)       // tests shorten it
    @MainActor static func keepCard(_ card: Card,over: @escaping @MainActor (URL) -> Void) throws -> URL {
        let url = try keep(card.file,named:"\(card.name).\(ShareRules.cardExtension)")
        let clock = Timer(timeInterval:cardLife,repeats:false) { _ in
            MainActor.assumeIsolated {
                if !sendingOver(url) { erase(url) }
                over(url)
            }
        }
        RunLoop.main.add(clock,forMode:.common)
        return url
    }
    // A card the share menu is still sending when its page went because another app came to the front: Mail or
    // Messages, given the card, come to the front themselves. It is erased when the share menu says the sending is over,
    // when Settings closes or the screen goes away (dropKeptUntilSent), or after its 5 minutes, whichever comes first.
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
    // A share menu or save panel still open for it closes, and sends nothing (SendOut, FileSave).
    @MainActor static func erase(_ url: URL) {
        FileSave.erased(url)
        SendOut.closeMenu(for:url)
        let inner = url.deletingLastPathComponent()
        guard inner.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at:inner)
    }
}

// The point a share menu opens from: a plain view of the window itself, above its bottom buttons. Kept in AppKit,
// because a view in the background of a SwiftUI page was gone after the page changed (Send My Card after Add Person
// had no view, so no menu opened). Made once per window.
@MainActor enum MenuAnchor {
    private static let name = NSUserInterfaceItemIdentifier("TouchOTP.shareMenu")
    static func view(in window: NSWindow?) -> NSView? {
        guard let content = window?.contentView else { return nil }
        if let kept = content.subviews.first(where:{ $0.identifier == name }) { return kept }
        let up: CGFloat = 96
        let view = NSView(frame:NSRect(x:content.bounds.midX,y:content.isFlipped ? content.bounds.height-up : up,width:1,height:1))
        view.identifier = name
        view.autoresizingMask = [.minXMargin,.maxXMargin,content.isFlipped ? .minYMargin : .maxYMargin]
        content.addSubview(view)
        return view
    }
}

// The Mac's share menu (Messages, Mail, AirDrop, and the rest, and the app's own Save as File…) for one file. `done` says
// how it ended: sent, saved as a file, or closed (no choice, or the chosen way failed or was canceled). A save that failed
// says why. Either way the sending is over.
// The open menu counts as use: Settings does not close under it. A lock, its page closing and the end of its file close
// it, and so do 5 minutes, because macOS might not say that it has gone. A way that was chosen goes on over all of these.
@MainActor final class SendOut: NSObject, @preconcurrency NSSharingServicePickerDelegate, @preconcurrency NSSharingServiceDelegate {
    // How the menu appears. Tests replace it, so that nothing opens on the screen.
    // `note`: what the save panel says about the file.
    static var show: @MainActor (_ file: URL,_ note: String,_ from: NSView?,_ done: @escaping @MainActor (SendEnd) -> Void) -> Void = { file,note,view,done in
        guard let view = view, let page = view.window else { done(.closed); return }
        let out = SendOut(file,done)
        // Once the menu has gone.
        out.save = { [weak out,weak page] in
            out?.gone()
            DispatchQueue.main.async { if out?.over == false { FileSave.start(file,note:note,over:page) { out?.finish($0) } } }
        }
        let picker = NSSharingServicePicker(items:[file])
        picker.delegate = out
        out.keep = out          // held until the menu or the chosen way has finished
        out.opened { picker.close() }
        picker.show(relativeTo:view.bounds,of:view,preferredEdge:.minY)
    }
    private let file: URL
    private let done: @MainActor (SendEnd) -> Void
    private var save: @MainActor () -> Void = {}
    private lazy var saving = NSSharingService(title:MacPeopleWords.saveAsFile,
        image:NSImage(systemSymbolName:"square.and.arrow.down",accessibilityDescription:nil) ?? NSImage(),alternateImage:nil) { [weak self] in
            MainActor.assumeIsolated { self?.save() }
        }
    private var keep: SendOut?
    private var over = false
    private static var menu: SendOut?          // the open one
    static var isOpen: Bool { menu != nil }
    static var life = TimeInterval(ShareRules.copyKept)
    static var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private var close: @MainActor () -> Void = {}
    private var watch: ScreenWatch?
    private var clock: Timer?
    static func closeMenu(for file: URL) { if menu?.file == file { menu?.shut() } }
    private func opened(_ close: @escaping @MainActor () -> Void) {
        Self.menu?.shut()
        Self.menu = self
        self.close = close
        watch = ScreenWatch { [weak self] in self?.shut() }
        let end = Self.now()+Self.life
        let timer = Timer(timeInterval:1,repeats:true) { [weak self] _ in MainActor.assumeIsolated { if SendOut.now() >= end { self?.shut() } } }
        RunLoop.main.add(timer,forMode:.common)
        clock = timer
    }
    // The menu has gone: by a choice, by itself, or closed here.
    private func gone() {
        guard Self.menu === self else { return }
        Self.menu = nil
        watch?.stop()
        clock?.invalidate()
        (watch,clock,close) = (nil,nil,{})
    }
    // Closed from outside. A choice that macOS still lets through then gets nothing.
    private func shut() {
        guard Self.menu === self else { return }
        let close = close
        finish(.closed)
        close()
    }
    private init(_ file: URL,_ done: @escaping @MainActor (SendEnd) -> Void) { (self.file,self.done) = (file,done) }
    private func finish(_ end: SendEnd) {
        guard !over else { return }
        over = true
        gone()
        keep = nil
        done(end)
    }
    // After Messages, Mail and AirDrop, in the same list.
    func sharingServicePicker(_ picker: NSSharingServicePicker,sharingServicesForItems items: [Any],proposedSharingServices proposed: [NSSharingService]) -> [NSSharingService] {
        proposed + [saving]
    }
    // Save as File… answers for itself: macOS calls a way of the app's own "shared" as soon as it was chosen, before
    // anything was saved.
    func sharingServicePicker(_ picker: NSSharingServicePicker,delegateFor service: NSSharingService) -> NSSharingServiceDelegate? { service === saving ? nil : self }
    func sharingServicePicker(_ picker: NSSharingServicePicker,didChoose service: NSSharingService?) {
        gone()
        // The file may have gone while the menu was open: then nothing is sent, whatever the chosen way says.
        if service == nil || !FileManager.default.fileExists(atPath:file.path) { finish(.closed) }
    }
    func sharingService(_ service: NSSharingService,didShareItems items: [Any]) { finish(.sent) }
    func sharingService(_ service: NSSharingService,didFailToShareItems items: [Any],error: Error) { finish(.closed) }
}
