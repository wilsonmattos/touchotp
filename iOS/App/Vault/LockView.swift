import SwiftUI

// What everybody sees before the codes: the app's icon and one big button. When
// something is wrong it says what, and the button is the way out.
struct LockView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.horizontalSizeClass) private var width
    private var isWide: Bool { Device.isPad && width == .regular }
    @State private var asks = false
    @State private var typed = ""          // here, so it is still there after a look in another app for the rest
    private var problem: LockProblem? {
        if case .locked(let problem) = model.phase { return problem } else { return nil }
    }
    private var step: LockStep { problem?.step(with:model.unlockName) ?? .unlock }
    var body: some View {
        Group { if problem == .newFace && !model.entersPin { NewFaceView(typed:$typed) { asks = true } } else { usual } }
            .alert("Start again without these accounts?",isPresented:$asks) {
                Button("Cancel",role:.cancel) {}.takesReturn()
                Button("Start Again") { Task { await model.startAgain() } }
            } message: {
                Text(problem == .newFace ? "The old file is kept, but TouchOTP cannot open it again. You then need the Recovery Key for iCloud, a backup file, or a new setup QR code from each website."
                                         : "If iCloud was on, connecting brings your accounts back. If it was off, you need a backup file, or a new setup QR code from each website.")
            }
            .onChange(of:problem) { _,now in
                if let words = now?.words(model.unlockName) { AccessibilityNotification.Announcement("\(words.title). \(words.text)").post() }
            }
            // Locked in front of nobody, after three minutes: what was typed goes too. After a look in another app it stays.
            .onChange(of:model.visit) { if !model.covered { typed = "" } }
            .task(id:model.phase) { await model.refreshPin() }      // whether the Access PIN is offered
            #if DEBUG
            .onChange(of:model.offersPin,initial:true) { if Demo.screen == .pin, model.offersPin { model.usePin() } }
            #endif
    }
    @ViewBuilder private var usual: some View {
        let words = problem?.words(model.unlockName)
        GeometryReader { space in
            ScrollView {
                VStack(spacing:Metrics.gap) {
                    // At the largest text sizes the words need the room more than the icon.
                    if words == nil || !size.isAccessibilitySize { AppMark(size:96) }
                    Text("TouchOTP").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    if model.entersPin { PinWords() } else if let words = words {
                        VStack(spacing:8) {
                            Text(words.title).font(.title3.weight(.semibold))
                            Text(words.text).font(.body).foregroundStyle(Color.primary.opacity(0.75))
                        }
                        .padding(.top,8)
                        .accessibilityElement(children:.combine)
                    }
                    if isWide { buttons.padding(.top,24) }       // with the words, not at the far end of an iPad
                }
                .multilineTextAlignment(.center)
                .padding(24)
                .column()
                .frame(minHeight:space.size.height)      // centered while it fits
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge:.bottom) {
            if !isWide {
                buttons
                    .padding(.horizontal,24)
                    .padding(.vertical,Metrics.gap)
                    .background(Color(uiColor:.systemBackground))
            }
        }
    }
    private var buttons: some View {
        VStack(spacing:Metrics.gap) {
            if model.entersPin { PinEntry() } else {
                BigButton(step.title,symbol:step.symbol(model.unlockName),busy:model.phase == .unlocking,action:go)
                    .key(.defaultAction,when:!asks && model.notice == nil)
            }
            // Face ID or Touch ID stays first. The PIN only after it said no or could not ask.
            if model.offersPin && !model.entersPin { BigButton("Use Access PIN",symbol:"circle.grid.3x3",kind:.plain) { model.usePin() } }
            if problem?.mayStartAgain == true && !model.entersPin {
                BigButton(LockStep.startAgain.title,symbol:LockStep.startAgain.symbol(model.unlockName),kind:.plain) { asks = true }
            }
        }
    }
    private func go() {
        switch step {
        case .unlock, .again: Task { await model.unlock() }
        case .passcode: Task { await model.clearLockout() }
        case .settings: model.openSettings()     // coming back asks again by itself
        case .startAgain: asks = true
        }
    }
}
