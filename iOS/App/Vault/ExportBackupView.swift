import SwiftUI
import UniformTypeIdentifiers

extension UTType { static let touchOTPBackup = UTType(exportedAs:"com.rapidcrush.touchotp.backup") }

// An encrypted file with a password of its own, made here so nobody has to
// think one up or type it.
//
// People leave in the middle to store the password somewhere. The app locks
// then, and the password is hidden but not replaced: a new one would not match
// the one that was just stored.
struct ExportBackupView: View {
    private enum Stage { case start, refused, nothing, ready }
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isSceneCaptured) private var captured
    @State private var stage = Stage.start
    @State private var password = ""
    @State private var shown = false
    @State private var copied = false
    @State private var making = false
    @State private var exporting = false
    @State private var file: BackupFile?
    @State private var saved = false
    @State private var problem: String?

    var body: some View {
        content
            .navigationTitle("Export Backup")
            .navigationBarTitleDisplayMode(.inline)
            .task { if stage == .start { await begin() } }
            .onChange(of:stage == .ready,initial:true) { _,ready in model.holdsWork = ready }
            .onDisappear { model.holdsWork = false }
            .interactiveDismissDisabled(Device.isPad && stage == .ready)        // Escape must not throw the password away
            // The system's save sheet can also cover the app. That is not leaving.
            .secretScreen { if !exporting { shown = false } }
            .fileExporter(isPresented:$exporting,document:file,contentTypes:[.touchOTPBackup],
                          defaultFilename:"TouchOTP-\(Int(Date().timeIntervalSince1970)).touchotp",onCompletion:finish,
                          onCancellation:{ leaveSheet() })
    }
    @ViewBuilder private var content: some View {
        switch stage {
        case .start: Color.clear
        case .nothing:
            ScrollView { EmptyState("Nothing to export yet",symbol:"lock.doc",text:"Add an account first.") {} }
        case .refused:
            ScrollView {
                EmptyState("Export your accounts",symbol:"lock.doc",text:"The file can open all your accounts, so \(model.unlockName) has to say yes first.") {
                    BigButton("Continue",symbol:LockStep.unlock.symbol(model.unlockName)) { Task { await begin() } }
                }
            }
        case .ready: ready
        }
    }
    private var ready: some View {
        BackupPage {
            if saved {
                Label("Backup saved",systemImage:"checkmark.circle.fill").font(.title2.bold()).foregroundStyle(Theme.tint)
                Text("Did you save the File Password? It is gone when you leave this page.")
            } else {
                Text("This File Password opens the file").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text("Save it in a password manager that has its own password, not in Apple Passwords on this \(Device.name). Without it nobody can open the file.")
            }
            secret
            if let problem = problem { ProblemLabel(problem) }
        } actions: {
            if saved {
                BigButton("Copy File Password Again",symbol:"doc.on.doc",kind:.plain) { Task { await copy() } }
                BigButton("Done") { dismiss() }
            } else {
                BigButton("1. Copy File Password",symbol:copied ? "checkmark" : "doc.on.doc",kind:copied ? .plain : .main) { Task { await copy() } }
                    .accessibilityValue(copied ? "Copied" : "")
                BigButton("2. Export",symbol:"square.and.arrow.down",busy:making) { Task { await save() } }
                    .disabled(!copied)
                    .accessibilityHint(copied ? "" : "Copy the File Password first")
            }
        }
    }
    @ViewBuilder private var secret: some View {
        if shown && !captured {
            Text(password)
                .font(.system(.title2,design:.monospaced).weight(.semibold))
                .speechSpellsOutCharacters()
                .frame(maxWidth:.infinity,alignment:.leading)
                .padding(Metrics.gap)
                .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:Metrics.corner,style:.continuous))
                .accessibilityLabel("File Password \(password)")
        } else if captured {
            ProblemLabel("The File Password is hidden while the screen is recorded or shared. You can still copy it.")
        } else {
            BigButton("Show File Password",symbol:"eye",kind:.plain) { Task { if await allowed() { shown = true } } }
        }
    }

    private func begin() async {
        guard !model.accounts.isEmpty else { stage = .nothing; return }
        guard await model.confirm("Export your accounts") else { if stage == .start { stage = .refused }; return }
        password = Sync.newPassword()
        shown = true
        stage = .ready
    }
    // While it is on screen, Face ID has already said yes to it.
    private func allowed() async -> Bool {
        if shown { return true }
        return await model.confirm("Show the File Password of this backup")
    }
    private func copy() async {
        guard await allowed() else { return }
        if !captured { shown = true }
        model.copy(password,saying:"File Password copied. Paste it within 30 seconds.")
        copied = true
    }
    private func save() async {
        making = true
        problem = nil
        defer { making = false }
        do {
            let data = try await model.makeBackup(password:password)
            guard model.isOpen else { return }
            file = BackupFile(data:data)
            exporting = true
        } catch {
            problem = model.reason(error)
        }
    }
    private func finish(_ result: Result<URL,Error>) {
        switch result {
        case .success: saved = true; model.say("Backup saved")
        case .failure(let error): problem = "The file was not saved. \(error.localizedDescription)"
        }
        leaveSheet()
    }
    private func leaveSheet() {
        exporting = false
        file = nil
        if !model.isOpen { shown = false }
    }
}

private struct BackupFile: FileDocument {
    static let readableContentTypes = [UTType.touchOTPBackup]
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) }    // only for saving
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents:data) }
}

// Text above, big buttons near the thumb. At the largest text sizes the buttons
// would cover the text, so there they follow it instead.
struct BackupPage<Content: View,Actions: View>: View {
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.horizontalSizeClass) private var width
    private var together: Bool { size.isAccessibilitySize || Device.isPad && width == .regular }     // also in a wide window, far from any thumb
    let content: Content, actions: Actions
    init(@ViewBuilder content: () -> Content,@ViewBuilder actions: () -> Actions) { self.content = content(); self.actions = actions() }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:Metrics.gap) {
                content
                if together { VStack(spacing:12) { actions }.padding(.top,8) }
            }
            .frame(maxWidth:.infinity,alignment:.leading)
            .padding(Metrics.gap)
            .column()
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge:.bottom) {
            if !together {
                VStack(spacing:12) { actions }.padding(Metrics.gap).background(Color(uiColor:.systemBackground))
            }
        }
    }
}
