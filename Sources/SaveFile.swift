import AppKit
import UniformTypeIdentifiers

// Save as File…, one of the ways to send a file from the outbox (ShareOut.swift): a copy in a folder the person chooses.

// How a sending ended. closed: nothing was chosen, or it was canceled. failed: why, in plain words.
enum SendEnd: Equatable { case sent, saved, closed, failed(String) }

// One save, from the panel to the copy. It is over when the copy was made, when the panel was canceled, when the outbox
// file is erased (the 5 minutes, the page or Settings closing) and when the screen goes away. The panel then closes, and
// an answer that still comes from it writes nothing. The app never touches the copy again.
@MainActor final class FileSave {
    // Shows the panel and gives back what closes it. Tests replace it, so that nothing opens on the screen.
    static var ask: @MainActor (_ file: URL,_ note: String,_ page: NSWindow?,_ chosen: @escaping @MainActor (URL?) -> Void) -> (@MainActor () -> Void) = { file,note,page,chosen in
        guard let page = page, page.isVisible else { chosen(nil); return {} }
        let panel = NSSavePanel()
        panel.message = note
        panel.nameFieldStringValue = file.lastPathComponent
        // The panel then keeps the ending of the name, which is what opens the file in TouchOTP.
        if let type = UTType(filenameExtension:file.pathExtension,conformingTo:.data) { panel.allowedContentTypes = [type] }
        panel.isExtensionHidden = false
        // A sheet of the page, so no second modal window runs, and it stays when another app comes to the front.
        panel.beginSheetModal(for:page) { answer in
            panel.orderOut(nil)
            chosen(answer == .OK ? panel.url : nil)
        }
        return {
            if let question = panel.attachedSheet { panel.endSheet(question) }      // such as Replace?
            panel.cancel(nil)
            if let page = panel.sheetParent { page.endSheet(panel) }
            panel.orderOut(nil)
        }
    }
    private static var open: [URL:FileSave] = [:]
    // A panel is open: Settings is not idle then.
    static var choosing: Bool { !open.isEmpty }
    // `done` is called once, whatever ends it.
    static func start(_ file: URL,note: String,over page: NSWindow?,done: @escaping @MainActor (SendEnd) -> Void) {
        // The sending may have ended since the menu opened.
        guard !VisitLock.locked, open[file] == nil, FileManager.default.fileExists(atPath:file.path) else { done(.closed); return }
        let save = FileSave(file,done)
        open[file] = save
        save.watch = ScreenWatch { [weak save] in save?.finish(.closed) }
        let close = ask(file,note,page) { [weak save] in save?.chosen($0) }
        if save.over { close() } else { save.close = close }
    }
    // The outbox erased this file.
    static func erased(_ file: URL) { open[file]?.finish(.closed) }

    private let file: URL
    private let done: @MainActor (SendEnd) -> Void
    private var watch: ScreenWatch?
    private var close: (@MainActor () -> Void)?
    private var over = false
    private init(_ file: URL,_ done: @escaping @MainActor (SendEnd) -> Void) { (self.file,self.done) = (file,done) }
    private func chosen(_ target: URL?) {
        guard !over else { return }
        close = nil         // the panel closed itself
        finish(target.map { Self.copy(file,to:$0) } ?? .closed)
    }
    private func finish(_ end: SendEnd) {
        guard !over else { return }
        over = true
        Self.open[file] = nil
        watch?.stop()
        watch = nil
        close?()
        close = nil
        done(end)
    }
    // Byte for byte, then read back. In one step, so a file being replaced (the panel asked) stays whole if this fails.
    static func copy(_ file: URL,to target: URL) -> SendEnd {
        guard target.pathExtension.lowercased() == file.pathExtension.lowercased() else {
            return .failed("The file was not saved. Its name must end in .\(file.pathExtension).")
        }
        do {
            let data = try Data(contentsOf:file)
            try data.write(to:target,options:.atomic)
            guard try Data(contentsOf:target) == data else { return .failed("The file was not saved correctly. Save it again.") }
            return .saved
        } catch { return .failed("The file was not saved. \(error.localizedDescription)") }
    }
}
