import SwiftUI
import UniformTypeIdentifiers

// Opens a backup file, says how many accounts it would add, and adds them.
// iCloud's daily copies open without a question, because their password is
// already in the vault.
//
// In Settings it takes the place of Settings' contents, as in TouchSafe; before there is a vault it is a sheet.
// Either way Cancel and the next step are at the bottom, then Done.
struct ImportBackupView: View {
    private enum Stage: Equatable { case start, reading, password, found([Account]) }
    @Environment(AppModel.self) private var model
    let close: () -> Void
    @State private var stage = Stage.start
    @State private var files = SystemPanel()
    @State private var reading = LateRead()
    @State private var file = Data()            // still encrypted
    @State private var typed = ""
    @State private var busy = false
    @State private var problem: String?
    @State private var wayOut: LockStep?

    var body: some View {
        FullPage(title) { content } buttons: { buttons }
            .choosesFile($files,[.touchOTPBackup,.data]) { result in
                switch result {
                case .success(let url): read(url)
                case .failure(let error): problem = error.localizedDescription
                }
            } late: { problem = LateRead.Kind.file.dropped }
            // Opened accounts are as secret as the list itself. The file and what
            // was typed stay, so the password can be fetched from another app.
            .onChange(of:model.isOpen) { _,open in
                if !open, case .found = stage { restart() }
            }
            // A file that is still on its way at a lock is not taken after it.
            .onChange(of:model.visit) { if let dropped = reading.locked() { restart(); problem = dropped } }
    }
    private var title: String {
        switch stage {
        case .found(let accounts):
            let new = model.newAccounts(in:accounts)
            return new == 0 ? "No new accounts" : "Import \(count(new))?"
        case .password: return "File Password"
        default: return "Import"
        }
    }
    @ViewBuilder private var content: some View {
        switch stage {
        case .start:
            Text("Open an encrypted backup. Choose a file that ends in .touchotp. The daily copies are in iCloud Drive → TouchOTP → History.").pageWords()
        case .reading:
            WorkingLabel("Opening the file…").font(.title3)
        case .password:
            Text("Enter the File Password you chose when you exported this file. Copy it from your password manager, then come back and tap Paste.").pageWords()
            PasswordField(name:"File Password",text:$typed) { Task { await open() } }
            BigPasteButton([.plainText]) { copied in
                if !busy { Task { await paste(copied) } }
            }
            .disabled(busy)
            QuietChoice("Choose Another File") { restart(); files.show(model) }.disabled(busy)
        case .found(let accounts):
            let new = model.newAccounts(in:accounts)
            if new == 0 { Text(accounts.isEmpty ? "This backup is empty." : "Every account in this backup is already on this \(Device.name).").pageWords() }
            else { Text("Accounts you already have are skipped. Nothing is replaced.").pageWords() }
            if let step = wayOut { WayOutButton(step) { Task { await add(accounts) } } }
            BigButton("Choose Another File",symbol:"folder",kind:.plain) { restart(); files.show(model) }.disabled(busy)
        }
        if let problem = problem { ProblemLabel(problem) }
    }
    @ViewBuilder private var buttons: some View {
        switch stage {
        case .start:
            BigButton("Cancel",kind:.plain,action:close).key(.cancelAction)
            BigButton("Choose File",symbol:"folder") { problem = nil; files.show(model) }
        case .reading: BigButton("Cancel",kind:.plain,action:close).key(.cancelAction)
        case .password:
            BigButton("Cancel",kind:.plain,action:close).disabled(busy).key(.cancelAction)
            BigButton("Open",symbol:"lock.open",busy:busy) { Task { await open() } }.disabled(typed.trimmed.isEmpty)
        case .found(let accounts):
            let new = model.newAccounts(in:accounts)
            if new == 0 { BigButton("Done",action:close).key(.cancelAction) } else {
                BigButton("Cancel",kind:.plain,action:close).disabled(busy).key(.cancelAction)
                BigButton(new == 1 ? "Import 1 Account" : "Import \(new) Accounts",symbol:"square.and.arrow.down",busy:busy) { Task { await add(accounts) } }
            }
        }
    }
    private func count(_ n: Int) -> String { n == 1 ? "1 account" : "\(n) accounts" }

    private func restart() {
        stage = .start
        file = Data()
        typed = ""
        problem = nil
        wayOut = nil
    }
    private func read(_ url: URL) {
        restart()
        stage = .reading
        // The password that is already in the vault first. Any no means: ask.
        reading.read(.file,model) { () -> (file: Data,accounts: [Account]?) in
            let file = try await Self.contents(url)
            guard looksLikeBackup(file) else { throw Problem("This is not a TouchOTP backup. Choose a file that ends in .touchotp.") }
            return (file,try? await model.readBackup(file,password:nil))
        } then: { found in
            switch found {
            case .success(let (data,accounts)):
                file = data
                stage = accounts.map { .found($0) } ?? .password
            case .failure(let error):
                stage = .start
                problem = error.localizedDescription
            }
        }
    }
    // One touch: what was copied is tried at once.
    private func paste(_ copied: [NSItemProvider]) async {
        do { typed = try await model.unlessLocked { try await Pasted.password(in:copied,called:"File Password") } } catch { show(error); return }
        await open()
    }
    private func open() async {
        guard !busy else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            let accounts = try await model.readBackup(file,password:typed)
            typed = ""
            stage = .found(accounts)
        } catch { show(error) }
    }
    private func add(_ accounts: [Account]) async {
        guard !busy else { return }
        busy = true
        problem = nil
        wayOut = nil
        let turn = model.visit
        defer { busy = false }
        do {
            let added = try await model.importAccounts(accounts)
            model.say("Imported \(count(added))",from:turn)
            close()
        } catch { show(error) }
    }
    private func show(_ error: Error) {
        guard let text = model.reason(error) else { return }
        problem = text
        wayOut = model.wayOut(error)
        AccessibilityNotification.Announcement(text).post()
    }
    // A file in iCloud Drive is downloaded first, which can take as long as it
    // takes. Going back is possible meanwhile, so there is no limit here.
    private static func contents(_ url: URL) async throws -> Data {
        try await withCheckedThrowingContinuation { next in
            DispatchQueue.global(qos:.userInitiated).async {
                next.resume(with:Result {
                    let allowed = url.startAccessingSecurityScopedResource()
                    defer { if allowed { url.stopAccessingSecurityScopedResource() } }
                    var trouble: NSError?, bytes: Result<Data,Error>?
                    NSFileCoordinator().coordinate(readingItemAt:url,options:[],error:&trouble) { ready in
                        bytes = Result { try readLimited(ready) }
                    }
                    if let trouble = trouble { throw trouble }
                    guard let bytes = bytes else { throw Problem("The file could not be read. Try again.") }
                    return try bytes.get()
                })
            }
        }
    }
}
