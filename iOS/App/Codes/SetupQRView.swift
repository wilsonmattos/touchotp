import SwiftUI

// Opened only by AppModel.showSetupQR, after the warning and a fresh Face ID check.
struct SetupQRView: View {
    private enum Drawing { case working, ready(CGImage), failed(String), hidden }
    private static let lifetime = 30
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var type
    @State private var drawing = Drawing.working
    @State private var account: Account?
    @State private var opened = Date()
    let id: UUID
    var body: some View {
        ScrollView {
            VStack(spacing:Metrics.gap) {
                // The largest letters would push the code out of view.
                if type.isAccessibilitySize { picture; names } else { names; picture }
            }
            .padding(Metrics.gap)
            .frame(maxWidth:.infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge:.bottom,spacing:0) { bottom }
        .navigationTitle("Setup QR")
        .navigationBarTitleDisplayMode(.inline)
        .task { await draw() }
        .onChange(of:model.account(id) == nil) { _,gone in if gone { hide() } }
        .secretScreen(lifetime:Self.lifetime) { hide() }
    }
    @ViewBuilder private var names: some View {
        if let account = account {
            VStack(spacing:4) {
                Text(account.site).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                if !account.username.trimmed.isEmpty { Text(account.username).font(.body).foregroundStyle(Color.primary.opacity(0.75)) }
            }
            .multilineTextAlignment(.center)
        }
    }
    @ViewBuilder private var picture: some View {
        switch drawing {
        case .working: WorkingLabel("Drawing the QR code…").frame(minHeight:240)
        case .ready(let image):
            // White in dark mode too, or cameras cannot read it.
            Image(decorative:image,scale:1).interpolation(.none).resizable().scaledToFit()
                .frame(maxWidth:320)
                .padding(8)
                .background(.white,in:RoundedRectangle(cornerRadius:Metrics.corner,style:.continuous))
                .accessibilityElement(children:.ignore)
                .accessibilityAddTraits(.isImage)
                .accessibilityLabel("Setup QR code for \(account?.site ?? "this account")")
        case .failed(let text): ProblemLabel(text).frame(minHeight:240)
        case .hidden: Color.clear.frame(height:240)
        }
    }
    private var bottom: some View {
        VStack(spacing:12) {
            if case .failed = drawing { BigButton("Close") { hide() }.key(.cancelAction) } else {
                TimelineView(.periodic(from:opened,by:1)) { clock in
                    let left = min(Self.lifetime,max(1,Self.lifetime-Int(clock.date.timeIntervalSince(opened)+0.01)))
                    Text(left == 1 ? "Hides in 1 second" : "Hides in \(left) seconds").font(.headline).monospacedDigit()
                        .multilineTextAlignment(.center)
                }
                BigButton("Hide Now") { hide() }.key(.cancelAction)
            }
        }
        .padding(Metrics.gap)
        .frame(maxWidth:.infinity)
        .background(.bar)
    }
    private func draw() async {
        guard let account = model.account(id) else { hide(); return }
        self.account = account
        let answer = await Task.detached(priority:.userInitiated) { Result { try QRCodec.render(account) } }.value
        if case .hidden = drawing { return }        // too late: never draw after hiding
        switch answer {
        case .success(let image): drawing = .ready(image)
        case .failure(let error): drawing = .failed(error.localizedDescription)
        }
    }
    private func hide() {
        drawing = .hidden
        if model.sheet == .setupQR(id) { model.sheet = nil }
    }
}
