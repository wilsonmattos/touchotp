import SwiftUI
import UniformTypeIdentifiers

// Opens a backup file, says how many accounts it would add, and adds them.
// iCloud's daily copies open without a question, because their password is
// already in the vault.
struct ImportBackupView: View {
    private enum Stage: Equatable { case start, reading, password, found([Account]) }
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var stage = Stage.start
    @State private var choosing = false
    @State private var file = Data()            // still encrypted
    @State private var typed = ""
    @State private var busy = false
    @State private var problem: String?
    @State private var wayOut: LockStep?

    var body: some View {
        content
            .navigationTitle("Import Backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.sheet == .restore { ToolbarItem(placement:.cancellationAction) { Button { model.sheet = nil } label: { Text("Close").frame(minWidth:Metrics.target,minHeight:Metrics.target) }.tint(Theme.tint).key(.cancelAction) } }
            }
            .fileImporter(isPresented:$choosing,allowedContentTypes:[.touchOTPBackup,.data]) { result in
                switch result {
                case .success(let url): Task { await read(url) }
                case .failure(let error): problem = error.localizedDescription
                }
            }
            // Opened accounts are as secret as the list itself. The file and what
            // was typed stay, so the password can be fetched from another app.
            .onChange(of:model.isOpen) { _,open in
                if !open, case .found = stage { restart() }
            }
    }
    @ViewBuilder private var content: some View {
        switch stage {
        case .start:
            BackupPage {
                Text("Open an encrypted backup").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text("Choose a file that ends in .touchotp. The daily copies are in iCloud Drive → TouchOTP → History.")
                if let problem = problem { ProblemLabel(problem) }
            } actions: {
                BigButton("Choose File",symbol:"folder") { problem = nil; choosing = true }
            }
        case .reading:
            WorkingLabel("Opening the file…").frame(maxWidth:.infinity,maxHeight:.infinity).padding(Metrics.gap)
        case .password: password
        case .found(let accounts): found(accounts)
        }
    }
    private var password: some View {
        BackupPage {
            Text("File Password").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Enter the File Password you chose when you exported this file. Copy it from your password manager, then come back and tap Paste.")
            PasswordField(name:"File Password",text:$typed) { Task { await open() } }
            if let problem = problem { ProblemLabel(problem) }
            Button("Choose Another File") { restart(); choosing = true }
                .font(.headline)
                .frame(minHeight:Metrics.target)
                .contentShape(Rectangle())
                .disabled(busy)
        } actions: {
            BigPasteButton([.plainText]) { copied in
                if !busy { Task { await paste(copied) } }
            }
            .disabled(busy)
            if busy || !typed.trimmed.isEmpty { BigButton("Open",symbol:"lock.open",busy:busy) { Task { await open() } } }
        }
    }
    @ViewBuilder private func found(_ accounts: [Account]) -> some View {
        let new = model.newAccounts(in:accounts)
        BackupPage {
            if new == 0 {
                Text("No new accounts").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(accounts.isEmpty ? "This backup is empty." : "Every account in this backup is already on this \(Device.name).")
            } else {
                Text("Import \(count(new))?").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text("Accounts you already have are skipped. Nothing is replaced.")
            }
            if let problem = problem { ProblemLabel(problem) }
        } actions: {
            if let step = wayOut { WayOutButton(step) { Task { await add(accounts) } } }
            BigButton("Choose Another File",symbol:"folder",kind:.plain) { restart(); choosing = true }.disabled(busy)
            if new == 0 { BigButton("Done") { dismiss() } }
            else { BigButton(new == 1 ? "Import 1 Account" : "Import \(new) Accounts",symbol:"square.and.arrow.down",busy:busy) { Task { await add(accounts) } } }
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
    private func read(_ url: URL) async {
        restart()
        stage = .reading
        do {
            file = try await Self.contents(url)
            guard looksLikeBackup(file) else { throw Problem("This is not a TouchOTP backup. Choose a file that ends in .touchotp.") }
        } catch {
            stage = .start
            problem = error.localizedDescription
            return
        }
        // The password that is already in the vault first. Any no means: ask.
        if let accounts = try? await model.readBackup(file,password:nil) { stage = .found(accounts) }
        else { stage = .password }
    }
    // One touch: what was copied is tried at once.
    private func paste(_ copied: [NSItemProvider]) async {
        do { typed = try await Pasted.password(in:copied,called:"File Password") } catch { show(error); return }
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
        defer { busy = false }
        do {
            let added = try await model.importAccounts(accounts)
            model.say("Imported \(count(added))")
            dismiss()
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
