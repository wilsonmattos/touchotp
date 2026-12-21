import SwiftUI

// Connecting to the accounts the other devices keep in iCloud. It covers the whole screen, from the list and from
// Settings, with Not Now at the bottom as in TouchSafe.
struct ConnectView: View {
    @Environment(AppModel.self) private var model
    @State private var now = Connecting.shared
    let close: () -> Void
    var body: some View {
        CloudSteps {
            if let asks = model.cloud.asks {        // another device changed the Recovery Key, or started over
                Text(asks == "over" ? "TouchOTP was started over on another device, with a new Recovery Key. Nothing was erased, and your accounts here are kept. Enter the new Recovery Key, and they come together with the others. On that device it is in Settings."
                                    : "The Recovery Key was changed on another device. Enter the new one, and this \(Device.name) seals its files in iCloud again with it. Nothing is lost. On that device it is in Settings.")
                    .font(.body.weight(.semibold)).multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
            }
        } footer: {
            EmptyView()
        } connected: {
            // From Settings. The list's own page closes itself, and Start Over has put the new key in front instead.
            if model.settingsPage == .connect { close() }
        }
        .safeAreaInset(edge:.bottom,spacing:0) {
            BottomBar(ground:Color(uiColor:.systemBackground)) {
                BigButton("Not Now",kind:.plain,action:close).disabled(now.working).key(.cancelAction,when:!now.working)
            }
        }
        .background(Color(uiColor:.systemBackground).ignoresSafeArea())
    }
}

// One connection at a time, whichever screen it started on.
@MainActor @Observable private final class Connecting {
    static let shared = Connecting()
    var working = false             // with Face ID in front of it
    var problem: String?
    var typed = ""                  // here, because connecting on the welcome moves to a sheet
    private(set) var wayOut: LockStep?
    private(set) var work: (@MainActor () async throws -> Void)?      // what to repeat after the way out
    func forget() { (problem,wayOut,work) = (nil,nil,nil) }
    func failed(_ words: String?,_ step: LockStep?,_ work: @escaping @MainActor () async throws -> Void) {
        problem = words
        wayOut = step
        self.work = step == nil ? nil : work
    }
}

// What iCloud holds right now, one state at a time, with the button that fits it.
// The welcome puts its own words above and its own button below.
struct CloudSteps<Header: View, Footer: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width
    private var isWide: Bool { Device.isPad && width == .regular }
    @State private var finding = CloudFinding.looking       // on screen
    @State private var latest: CloudFinding?                // what iCloud said last
    @State private var now = Connecting.shared
    @State private var checking = false         // Check Again was tapped
    @State private var keepsLooking = false     // "Yes, Keep Looking"
    @State private var slow = false             // two minutes without an answer
    let header: Header, footer: Footer, connected: () -> Void
    init(@ViewBuilder header: () -> Header,@ViewBuilder footer: () -> Footer,connected: @escaping () -> Void = {}) {
        self.header = header(); self.footer = footer(); self.connected = connected
    }
    private var working: Bool { now.working }
    private var searching: Bool { finding == .nothing && keepsLooking }
    private var waits: Bool { finding.waits || searching }
    // The lock screen's words for the same thing. They know whether it is Touch ID.
    private var newFace: (title: String,text: String)? {
        if case .asksPassword = finding, !working { return LockProblem.newFace.words(model.unlockName) } else { return nil }
    }
    private var title: String { working ? "Connecting…" : searching ? CloudFinding.looking.title : newFace?.title ?? finding.title }
    private var text: String {
        working ? "Your accounts appear in a moment." : searching ? "On your other device, open TouchOTP → Settings and check that iCloud is on. New files can take a few minutes." : newFace?.text ?? finding.text
    }
    private var symbol: String {
        if searching { return "icloud" }
        switch finding {
        case .off: return "icloud.slash"
        case .looking, .nothing: return "icloud"
        case .downloading: return "icloud.and.arrow.down"
        case .ready(0): return "icloud.and.arrow.down"
        case .ready: return "checkmark.icloud"
        case .needsPassword, .asksPassword: return "key.icloud"
        }
    }

    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing:24) {
                    header
                    if !isWide { Spacer(minLength:0) }        // in a wide window the buttons stay with the words
                    state
                    if !isWide { Spacer(minLength:0) }
                    VStack(spacing:12) {
                        if let problem = now.problem { ProblemLabel(problem).frame(maxWidth:.infinity,alignment:.leading) }
                        if let step = now.wayOut { WayOutButton(step) { if let work = now.work { run(work) } } }
                        buttons
                        footer
                    }
                }
                .padding(Metrics.gap)
                .column()
                .frame(minHeight:space.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .task {
            if !now.working { now.forget(); now.typed = "" }
            for await answer in model.searchCloud() {
                // Our own connecting changes the answer too. That waits until it is done.
                if !now.working || latest == nil { show(answer) }
                latest = answer
            }
        }
        .onChange(of:now.working) { _,working in if !working, let latest = latest, latest != finding { finding = latest } }
        .task(id:waits) {
            slow = false
            guard waits else { return }
            try? await Task.sleep(for:.seconds(120))
            if !Task.isCancelled { slow = true }
        }
        .onChange(of:title) { _,words in AccessibilityNotification.Announcement(words).post() }
    }

    private func show(_ answer: CloudFinding) {
        if answer != finding && !now.working { now.forget() }
        finding = answer
    }

    private var state: some View {
        VStack(spacing:12) {
            Image(systemName:symbol).font(.system(size:56)).foregroundStyle(Theme.tint)
                .frame(height:72).accessibilityHidden(true)
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(text).font(.body).foregroundStyle(Color.primary.opacity(0.8))
            if finding == .nothing && !searching && !working {
                Text("If this is your first, TouchOTP starts an encrypted backup in your iCloud.").font(.callout).foregroundStyle(Color.primary.opacity(0.8))
            }
            if waits || working { ProgressView().controlSize(.large).padding(.top,8).accessibilityLabel("Working") }
            if slow { Text("Check that this \(Device.name) is online.").font(.body.weight(.semibold)) }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal:false,vertical:true)
    }

    @ViewBuilder private var buttons: some View {
        switch finding {
        case .looking, .downloading: EmptyView()
        case .ready:
            BigButton("Connect",symbol:"icloud",busy:working) { run { try await model.connect(password:nil) } }.key(.defaultAction)
        case .needsPassword, .asksPassword:
            if !working {
                BigPasteButton([.plainText]) { copied in
                    run { try await model.connect(password:Pasted.password(in:copied,called:"Recovery Key")) }
                }
                PasswordField(name:"Recovery Key",text:$now.typed,done:useTyped)
            }
            if working || !now.typed.trimmed.isEmpty {
                BigButton("Connect",symbol:"icloud",busy:working,action:useTyped)
            }
            if case .needsPassword = finding {      // otherwise there is nothing to wait for
                Button { checkAgain() } label: {
                    if checking { WorkingLabel("Checking…") } else { Label("Check Again",systemImage:"arrow.clockwise") }
                }
                .font(.headline)
                .frame(maxWidth:.infinity,minHeight:Metrics.target)
                .contentShape(Rectangle())
                .disabled(working || checking)
            }
            if mayStartOver { StartOverLink(run:run) }
        case .nothing where searching:
            BigButton("Stop Looking",kind:.plain) { keepsLooking = false }
        case .nothing:
            BigButton("Yes, Keep Looking") { now.forget(); keepsLooking = true }.disabled(working)
            BigButton("No, This Is My First",kind:.plain,busy:working) { run { try await model.startNewBackup() } }
        case .off:
            BigButton("Open Settings",symbol:"gear") { model.openSettings() }
        }
    }

    // Only on a device that is not connected and finds files that it cannot open. A connected one turns iCloud off first.
    private var mayStartOver: Bool {
        guard !working, !model.syncing else { return false }
        switch finding { case .needsPassword(let n), .asksPassword(let n): return n > 0; default: return false }
    }
    private func useTyped() {
        let typed = now.typed
        run { try await model.connect(password:typed) }
    }
    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !working else { return }
        now.working = true
        now.forget()
        // After Face ID the list comes up behind this, still empty. The sheet
        // stays in front until the accounts have arrived.
        if model.phase == .welcome { model.sheet = .connect }
        Task {
            defer { now.working = false }
            do {
                try await work()
                now.typed = ""
                connected()
                if model.sheet == .connect { model.sheet = nil }
                model.say("iCloud is on")
            } catch {
                now.failed(model.reason(error),model.wayOut(error),work)      // nothing at all for a cancel
            }
        }
    }
    // The search never stops, so this only shows that it looked just now.
    private func checkAgain() {
        guard !checking else { return }
        checking = true
        now.forget()
        Task {
            try? await Task.sleep(for:.seconds(2))
            checking = false
            if case .needsPassword = finding, !working { now.problem = CloudWords.late }
        }
    }
}
