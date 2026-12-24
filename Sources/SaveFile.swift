import AppKit
import UniformTypeIdentifiers

// Save as File…, one of the ways to send a file from the outbox (ShareOut.swift): a copy in a folder the person chooses.

// How a sending ended. closed: nothing was chosen, or it was canceled. failed: why, in plain words.
enum SendEnd: Equatable { case sent, saved, closed, failed(String) }

// One save, from the panel to the copy. It is over when the copy was made, when the panel was canceled, when the outbox
// file is erased (the 5 minutes, the page or Settings closing) and when the screen goes away. The panel then closes, and
// an answer that still comes from it writes nothing. The app never touches the copy again.
// The copy is made beside the main thread (SafeCopy.swift). One that has begun to write when the save is over goes on.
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
    // A copy that failed after the sending was over, such as one whose page had closed. The app's pages say it.
    static var failedLate: @MainActor (_ why: String) -> Void = { _ in }
    // A panel is open or its copy is being made: Settings is not idle then.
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
    private var work: SafeCopy?
    private init(_ file: URL,_ done: @escaping @MainActor (SendEnd) -> Void) { (self.file,self.done) = (file,done) }
    private func chosen(_ target: URL?) {
        guard !over, work == nil else { return }
        close = nil         // the panel closed itself
        guard let target = target else { finish(.closed); return }
        guard target.pathExtension.lowercased() == file.pathExtension.lowercased() else {
            finish(.failed("The file was not saved. Its name must end in .\(file.pathExtension)."))
            return
        }
        let file = file
        work = SafeCopy.start({ try Self.read(file) },write:{ try Self.write($0,to:target) }) { end,wrote in
            if !self.over { self.finish(end) } else if wrote, case .failed(let why) = end { Self.failedLate(why) }
        }
    }
    private func finish(_ end: SendEnd) {
        guard !over else { return }
        over = true
        work?.end()
        Self.open[file] = nil
        watch?.stop()
        watch = nil
        close?()
        close = nil
        done(end)
    }
    private nonisolated static func read(_ file: URL) throws -> Data {
        do { return try SafeCopy.disk.read(file) } catch { throw Problem("The file was not saved. \(error.localizedDescription)") }
    }
    // Byte for byte, then read back. In one step, so a file being replaced (the panel asked) stays whole if this fails.
    private nonisolated static func write(_ data: Data,to target: URL) throws {
        let back: Data
        do {
            try SafeCopy.disk.place(data,target,false)
            back = try SafeCopy.disk.read(target)
        } catch { throw Problem("The file was not saved. \(error.localizedDescription)") }
        guard back == data else { throw Problem("The file was not saved correctly. Save it again.") }
    }
}
