import SwiftUI
import UniformTypeIdentifiers

extension UTType { static let touchOTPBackup = UTType(exportedAs:"com.rapidcrush.touchotp.backup") }

// An encrypted file with a File Password the person chooses and types twice, as in TouchSafe. The app recommends a strong
// one of 12 or more characters and enforces no rule (FileWords, AppModel.exportBackup).
//
// It takes the place of Settings' contents: Cancel and Export, then Cancel and Save the File, then Done. One key on an
// iPad keyboard never throws away what was typed, and the File Password is never copied or kept after the page.
struct ExportBackupView: View {
    private enum Stage: Equatable { case asking, working, ready(Int), saved(Int) }
    private enum Spot { case one, two }
    @Environment(AppModel.self) private var model
    @Environment(\.isSceneCaptured) private var recorded
    let close: () -> Void
    @FocusState private var spot: Spot?
    @State private var stage = Stage.asking
    @State private var one = ""
    @State private var two = ""
    @State private var shown = false
    @State private var exporting = false
    @State private var file: BackupFile?
    @State private var problem: String?
    private var typed: Bool { !one.isEmpty || !two.isEmpty }
    // The screen is recorded or mirrored: the File Password stays covered and Show does nothing.
    #if DEBUG
    private var captured: Bool { recorded || Demo.captured }
    #else
    private var captured: Bool { recorded }
    #endif
    private var revealed: Bool { shown && !captured }

    var body: some View {
        FullPage(title) { content } buttons: { buttons }
            // Work is held while a File Password is typed, in any stage, and while the file is made or waits to be saved.
            .onChange(of:stage != .asking || typed,initial:true) { _,holds in model.holdsWork = holds }
            .onDisappear { model.holdsWork = false }
            // The app switcher must not show a File Password in the clear.
            .onChange(of:model.showsCover) { _,covered in if covered { shown = false } }
            // Covered at once when a recording or mirroring starts, at a lock, and when the app leaves.
            .secretScreen { shown = false }
            .onChange(of:captured,initial:true) { _,now in if now { shown = false } }
            .fileExporter(isPresented:$exporting,document:file,contentTypes:[.touchOTPBackup],
                          defaultFilename:"TouchOTP-\(Int(Date().timeIntervalSince1970)).touchotp",onCompletion:finish,
                          onCancellation:{ exporting = false })
            #if DEBUG
            .task { if Demo.screen == .exportReady { (one,two) = (Demo.filePassword,Demo.filePassword); make() } }
            #endif
    }
    private var title: String {
        switch stage { case .asking, .working: return "Export"; case .ready: return "The File Is Ready"; case .saved: return "The File Is Saved" }
    }
    @ViewBuilder private var content: some View {
        switch stage {
        case .asking where model.accounts.isEmpty:
            Text("Nothing to export yet. Add an account first.").pageWords()
        case .asking:
            Text("This makes one encrypted file with every account. What is in the Trash is not in it.").pageWords()
            fields
            Text(FileWords.advice).font(.title3.weight(.medium)).fixedSize(horizontal:false,vertical:true)
            Text(FileWords.keep).pageWords()
        case .working:
            WorkingLabel("Making the file and checking it").font(.title3)
        case .ready(let count):
            Text("It holds \(accounts(count)). It was read back and checked.").pageWords()
            Text("Choose where to keep it, best not only on this \(Device.name).").pageWords()
        case .saved(let count):
            Text("It holds \(accounts(count)).").pageWords()
            Text("Keep its File Password somewhere safe. The file stays as it is today, so make a new one now and then.").pageWords()
        }
        if let problem { ProblemLabel(problem) }
    }
    @ViewBuilder private var buttons: some View {
        switch stage {
        case .asking where model.accounts.isEmpty: BigButton("Done",action:close).key(.cancelAction)
        case .asking:
            BigButton("Cancel",kind:.plain,action:close).key(.cancelAction,when:!typed)
            BigButton("Export",symbol:"lock.doc") { make() }.disabled(one.isEmpty || two.isEmpty)
        case .working: BigButton("Cancel",kind:.plain,action:close)
        case .ready:
            BigButton("Cancel",kind:.plain,action:close)
            BigButton("Save the File",symbol:"folder") { problem = nil; exporting = true }
        case .saved: BigButton("Done",action:close).key(.cancelAction)
        }
    }
    // The two entries in one group, each with its name above it, and Show or Cover below them.
    private var fields: some View {
        VStack(spacing:0) {
            field("New File Password",$one,.one,last:false)
            Hairline().padding(.leading,16)
            field("The same File Password again",$two,.two,last:true)
            Hairline().padding(.leading,16)
            Button { if !captured { shown.toggle() } } label: {
                Label(revealed ? "Cover" : "Show",systemImage:revealed ? "eye.slash" : "eye").font(.title3.weight(.semibold)).foregroundStyle(Theme.tint)
                    .frame(maxWidth:.infinity,minHeight:Metrics.button,alignment:.leading).padding(.horizontal,16).contentShape(Rectangle())
            }
            .buttonStyle(SlabRowStyle())
            .disabled(captured)
            .opacity(captured ? 0.45 : 1)
            .accessibilityLabel(revealed ? "Cover the File Password" : "Show the File Password")
            if captured {
                Text("Your screen is being recorded or shared, so the File Password stays covered.")
                    .font(.body).foregroundStyle(Theme.soft).fixedSize(horizontal:false,vertical:true)
                    .frame(maxWidth:.infinity,alignment:.leading).padding([.horizontal,.bottom],16)
            }
        }
        .slab()
    }
    private func field(_ name: String,_ text: Binding<String>,_ here: Spot,last: Bool) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(name).font(.subheadline).foregroundStyle(spot == here ? Theme.tint : Theme.soft).accessibilityHidden(true)
            Group { if revealed { TextField(name,text:text,prompt:Text("")) } else { SecureField(name,text:text,prompt:Text("")) } }
                .textFieldStyle(.plain).font(.system(.title3,design:.monospaced)).foregroundStyle(Theme.ink)
                .keyboardType(.asciiCapable).textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($spot,equals:here)
                .submitLabel(last ? .go : .next)
                .onSubmit { if last { make() } else { spot = .two } }
                .accessibilityLabel(name)
                .frame(minHeight:28)
        }
        .padding(.horizontal,16).padding(.vertical,10)
        .frame(maxWidth:.infinity,minHeight:76,alignment:.leading)
        .contentShape(Rectangle())
        .onTapGesture { spot = here }
    }
    private func accounts(_ n: Int) -> String { n == 1 ? "1 account" : "\(n) accounts" }

    // Face ID or Touch ID, then the file, read back. What was typed goes as soon as the file is made.
    private func make() {
        guard stage == .asking, !one.isEmpty, !two.isEmpty else { return }
        spot = nil
        problem = nil
        let (first,again) = (one,two)
        stage = .working
        Task {
            do {
                let data = try await model.exportBackup(first,again)
                (one,two,shown) = ("","",false)
                file = BackupFile(data:data)
                stage = .ready(model.accounts.count)
            } catch {
                stage = .asking
                problem = model.reason(error)
            }
        }
    }
    private func finish(_ result: Result<URL,Error>) {
        exporting = false
        switch result {
        case .success:
            file = nil
            if case .ready(let count) = stage { stage = .saved(count) }
            model.say("Backup saved")
        case .failure(let error): problem = "The file was not saved. \(error.localizedDescription)"
        }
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
