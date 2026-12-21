import SwiftUI

// The Recovery Key that locks the files in iCloud, as TouchSafe shows it: covered until Show Recovery Key and Face ID
// or Touch ID, then Copy. Until somebody says it is saved, the page offers Later and Saved; after that, Done.
// A key that was just made (Change Recovery Key, Start Over in iCloud) is shown at once.
struct RecoveryKeyView: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void
    @State private var key: String?
    @State private var asking = false
    @State private var changing = false
    private var saved: Bool { !model.keyUnsaved }
    // Only while connected, and while nothing else about the key waits for the person.
    private var mayChange: Bool { model.syncing && model.cloud.asks == nil && !changing && !asking }
    var body: some View {
        FullPage("Your Recovery Key") {
            Text(saved ? "It locks your TouchOTP files in iCloud. You need it when \(model.unlockName) on this \(Device.name) changes, or if you ever lose your Apple account."
                       : "Not saved yet. Save it now in a password manager that has its own password, not in Apple Passwords on this \(Device.name). Anyone who knows your \(Device.name) passcode can open that.")
                .pageWords()
            if let key {
                // Touched, it is covered again. Never selectable: iOS's own Copy has no 30 second limit.
                Button { self.key = nil } label: {
                    Text(key)
                        .font(.system(.title2,design:.monospaced).weight(.semibold)).foregroundStyle(Theme.ink).multilineTextAlignment(.leading)
                        .fixedSize(horizontal:false,vertical:true)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(20).slab()
                }
                .buttonStyle(.plain)
                .accessibilityElement(children:.ignore)
                .accessibilityLabel("Recovery Key")
                .accessibilityValue(key.map(String.init).joined(separator:" "))
                .accessibilityIdentifier("shownKey")
                .accessibilityHint("Covers it")
                .accessibilityAddTraits(.isButton)
                .privacySensitive()
                .secretScreen(lifetime:saved ? 120 : 300) { self.key = nil }
                BigButton("Copy",symbol:"doc.on.doc",kind:.plain) { model.copyRecoveryKey(key) }
                Text("It covers itself when you touch it, and after \(saved ? "two" : "five") minutes.").font(.body).foregroundStyle(Theme.soft)
            } else if asking {
                WorkingLabel("Waiting for \(model.unlockName)…").font(.title3)
            } else {
                BigButton("Show Recovery Key",symbol:"eye",kind:.plain) { Task { await show() } }
            }
            Text("It is not your Apple password.").font(.body).foregroundStyle(Theme.soft)
            if changing { WorkingLabel("Changing…").font(.title3) }
            if mayChange { QuietChoice("Change Recovery Key") { askChange() } }
        } buttons: {
            if saved { BigButton("Done",action:close).key(.cancelAction) } else {
                BigButton("Later",kind:.plain,action:close).key(.cancelAction)
                BigButton("Saved",symbol:"checkmark") { model.recoveryKeyIsSaved(); close() }
            }
        }
        .onAppear { if let made = model.newKey { key = made } }
        .onChange(of:model.newKey) { _,made in if let made { key = made } }
        #if DEBUG
        .task {
            if Demo.screen == .keyShown { await show() }
            if Demo.screen == .changeKey { try? await Task.sleep(for:.seconds(0.8)); askChange() }
        }
        #endif
    }
    private func show() async {
        guard !asking, key == nil else { return }
        asking = true
        key = await model.backupPassword()
        asking = false
    }
    private func askChange() {
        model.question = Question("Change the Recovery Key?",
            "A new key is made, and the old one stops working once your devices have the new one. A device that does not receive it through iCloud Keychain asks for it, so save it before you close this page.",
            stay:"Cancel",
            .init(title:"Change Key") { change() })
    }
    // The new key comes through model.newKey and is shown here at once, not saved yet.
    private func change() {
        changing = true
        Task {
            do { _ = try await model.changeRecoveryKey() }
            catch LockProblem.canceled {}
            catch { model.explain(error,"The Recovery Key was not changed") }
            changing = false
        }
    }
}
