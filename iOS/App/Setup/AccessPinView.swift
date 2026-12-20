import SwiftUI

// The Access PIN: its field on the lock screen, its row in Settings and its page. What it does is at the end of
// Logic/AppModel.swift. Nothing typed here is kept, copied or said aloud.

// Digits only, covered, in the middle. Never selectable, so iOS offers no Copy.
struct PinField: View {
    let title: String
    @Binding var text: String
    let done: () -> Void
    var body: some View {
        SecureField("",text:$text,prompt:Text(title).foregroundStyle(Color.primary.opacity(0.65)))
            .font(.system(.title2,design:.monospaced).weight(.semibold))
            .multilineTextAlignment(.center)
            .keyboardType(.numberPad)
            .autocorrectionDisabled()
            .onSubmit(done)
            .onChange(of:text) { _,typed in
                let digits = String(typed.filter { $0.isASCII && $0.isNumber }.prefix(PinGuard.most))
                if digits != typed { text = digits }
            }
            .padding(.horizontal,Metrics.gap)
            .frame(minHeight:Metrics.button)
            .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:Metrics.corner,style:.continuous))
            .accessibilityLabel(title)
    }
}

// On the lock screen, in place of the big button.
struct PinEntry: View {
    @Environment(AppModel.self) private var model
    @State private var typed = ""
    @FocusState private var focused: Bool
    private var waits: Bool { if case .ready = model.pin.state { return false } else { return true } }
    var body: some View {
        VStack(spacing:Metrics.gap) {
            if !waits { PinField(title:"Access PIN",text:$typed,done:open).focused($focused) }
            BigButton("Open",symbol:"lock.open",busy:model.pin.busy,action:open)
                .disabled(waits || !PinGuard.digits(typed))
                .key(.defaultAction,when:model.notice == nil)
            if model.phase == .locked(.newFace) {
                BigButton("Use Recovery Key",symbol:"key",kind:.plain) { model.leavePin() }
            } else {
                BigButton("Use \(model.unlockName)",symbol:LockStep.unlock.symbol(model.unlockName),kind:.plain) {
                    model.leavePin()
                    if model.phase == .locked(.canceled) || model.phase == .locked(.failed) { Task { await model.unlock() } }
                }
            }
        }
        .onAppear { focused = !waits }
        .onChange(of:model.pin.problem) { _,problem in if let problem { typed = ""; AccessibilityNotification.Announcement(problem).post() } }
        .onChange(of:model.covered) { _,covered in if covered { typed = "" } }
        // The wait ends by itself.
        .task(id:waits) {
            while waits && !Task.isCancelled {
                try? await Task.sleep(for:.seconds(5))
                await model.refreshPin()
            }
        }
    }
    private func open() {
        guard !waits, !model.pin.busy, PinGuard.digits(typed) else { return }
        let pin = typed
        typed = ""
        Task { await model.open(pin:pin) }
    }
}

// What the lock screen says while the field is there.
struct PinWords: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing:8) {
            Text("Enter your Access PIN").font(.title3.weight(.semibold))
            Text(model.pin.problem ?? model.pinWords ?? "The PIN you chose for TouchOTP, not your \(Device.name) passcode.")
                .font(.body).foregroundStyle(Color.primary.opacity(0.75))
        }
        .padding(.top,8)
        .accessibilityElement(children:.combine)
    }
}

// A row of Settings.
struct PinRow: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        NavigationLink { AccessPinView().escapeGoesBack() } label: {
            HStack {
                Label("Access PIN",systemImage:"circle.grid.3x3")
                Spacer(minLength:8)
                Text(model.pin.state.isOn ? "On" : "Off").foregroundStyle(Color.primary.opacity(0.75))
            }
        }
        .accessibilityLabel("Access PIN")
        .accessibilityValue(model.pin.state.isOn ? "On" : "Off")
        .task { await model.refreshPin() }
    }
}

// Set, change or turn off. Offered once right after the vault was made, as a sheet; otherwise a page of Settings.
struct AccessPinView: View {
    private enum Spot { case one, two }
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var offered = false
    @FocusState private var spot: Spot?
    @State private var changing = false
    @State private var first = ""
    @State private var again = ""
    @State private var asksOff = false
    private var on: Bool { model.pin.state.isOn }
    private var asking: Bool { !on || changing }
    var body: some View {
        BackupPage {
            if asking {
                Text("A PIN of at least \(PinGuard.least) digits that opens TouchOTP when \(model.unlockName) does not recognize you or cannot be used right now. \(model.unlockName) stays the first way in.")
                Label { Text("Do not use your \(Device.name) passcode. Somebody who has seen you type it could then open your codes too.").fixedSize(horizontal:false,vertical:true) } icon: { Image(systemName:"hand.raised") }
                    .font(.body.weight(.semibold))
                VStack(spacing:12) {
                    PinField(title:changing ? "New Access PIN" : "Access PIN",text:$first) { spot = .two }.focused($spot,equals:.one)
                    PinField(title:"The same PIN again",text:$again,done:save).focused($spot,equals:.two)
                }
                Text("After \(PinGuard.firstWait) wrong tries TouchOTP makes you wait. After \(PinGuard.limit) the PIN is turned off until \(model.unlockName) opens TouchOTP again. The PIN stays on this \(Device.name) and never goes to iCloud.")
                    .font(.callout).foregroundStyle(Color.primary.opacity(0.8))
            } else {
                Label("Your Access PIN is on",systemImage:"checkmark.circle").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text("It opens TouchOTP on this \(Device.name) when \(model.unlockName) does not recognize you or cannot be used right now. With iCloud on it also opens TouchOTP after \(model.unlockName) was changed, as the Recovery Key does.")
            }
            if let problem = model.pin.problem { ProblemLabel(problem) }
        } actions: {
            if asking {
                BigButton("Save",symbol:"checkmark",busy:model.pin.busy,action:save).disabled(first.isEmpty || again.isEmpty)
                BigButton(offered ? "Not Now" : "Cancel",kind:.plain) { leave() }
            } else {
                BigButton("Change Access PIN",symbol:"circle.grid.3x3",kind:.plain) { (changing,first,again) = (true,"",""); model.pin.problem = nil }
                BigButton("Turn Off Access PIN",symbol:"xmark.circle",kind:.plain) { asksOff = true }
                if offered { BigButton("Done") { model.closePinOffer() } }
            }
        }
        .navigationTitle("Access PIN")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Turn off the Access PIN?",isPresented:$asksOff) {
            Button("Turn Off") { Task { await model.turnOffPin() } }
            Button("Keep It",role:.cancel) {}.takesReturn()
        } message: {
            Text("Then only \(model.unlockName) opens TouchOTP on this \(Device.name). You can set a new PIN at any time.")
        }
        .onChange(of:model.pin.problem) { _,problem in if let problem { AccessibilityNotification.Announcement(problem).post() } }
        // The app switcher would show how many digits were typed.
        .onChange(of:model.showsCover) { (first,again) = ("","") }
        .onAppear { model.pin.problem = nil }
        .onDisappear { if offered { model.pin.offering = false } }
        .task { await model.refreshPin() }
    }
    private func leave() {
        if changing { changing = false; model.pin.problem = nil; return }
        if offered { model.closePinOffer() } else { model.pin.problem = nil; dismiss() }
    }
    private func save() {
        guard !first.isEmpty, !again.isEmpty else { return }
        spot = nil
        let (one,two) = (first,again)
        Task {
            guard await model.setPin(one,two) else { (first,again) = ("",""); return }
            (first,again,changing) = ("","",false)
            if offered { model.closePinOffer() }
        }
    }
}
