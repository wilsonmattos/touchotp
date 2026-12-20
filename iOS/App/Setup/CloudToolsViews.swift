import SwiftUI

// Change Recovery Key, Start Over in iCloud and Delete the iCloud Copy on iPhone and iPad.
// The rules and their reasons are in Design/SYNC.md.

// A new Recovery Key, shown once right after it was made. Nobody else has it yet.
struct NewKeyView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var password: String?
    init(_ password: String) { _password = State(initialValue:password) }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:24) {
                if let password = password {
                    VStack(alignment:.leading,spacing:24) {
                        Label("Not saved yet",systemImage:"exclamationmark.circle").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        Text(password)
                            .font(.system(.title2,design:.monospaced).weight(.semibold))
                            .fixedSize(horizontal:false,vertical:true)
                            .frame(maxWidth:.infinity,alignment:.leading)
                            .padding(20)
                            .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:Metrics.corner,style:.continuous))
                            .accessibilityLabel("Recovery Key")
                            .accessibilityValue(password.map(String.init).joined(separator:" "))
                            .privacySensitive()
                        Text("This new Recovery Key locks your TouchOTP files in iCloud from now on. It is not your Apple password. A device that does not receive it through iCloud Keychain asks for it.")
                        Text("Save it now in a password manager that has its own password, not in Apple Passwords on this \(Device.name).")
                        BigButton("Copy",symbol:"doc.on.doc") { model.copyRecoveryKey(password) }
                        BigButton("Done",kind:.plain) { dismiss() }
                    }
                    .secretScreen(lifetime:300) { self.password = nil }
                } else {
                    Label("The Recovery Key is hidden",systemImage:"eye.slash").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text("Settings shows it again after \(model.unlockName).")
                }
            }
            .padding(Metrics.gap)
            .frame(maxWidth:.infinity,alignment:.leading)
        }
        .navigationTitle("New Recovery Key")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// Below the iCloud rows in Settings while iCloud is on: a quiet Change Recovery Key, or, when another device
// changed it or started over, the way to enter the new one.
struct CloudKeyRows: View {
    @Environment(AppModel.self) private var model
    @State private var asks = false
    @State private var working = false
    @State private var made: NewKey?
    private struct NewKey: Identifiable, Hashable { let password: String; var id: String { password } }
    var body: some View {
        Group {
            if model.cloud.asks == "both" {         // this key was replaced by one changed elsewhere at the same time
                ProblemLabel(CloudText.both)
            } else if let asking = model.cloud.asks {
                ProblemLabel(asking == "over" ? "TouchOTP was started over on another device, with a new Recovery Key. Your accounts here are kept."
                                              : "The Recovery Key was changed on another device. Your accounts here are kept.")
                NavigationLink { ConnectView().escapeGoesBack() } label: { Label("Enter New Recovery Key",systemImage:"key.icloud") }
            } else {
                Button { asks = true } label: {
                    if working { WorkingLabel("Changing…") } else { Text("Change Recovery Key…").frame(maxWidth:.infinity,alignment:.leading) }
                }
                .disabled(working)
            }
        }
        .alert("Change the Recovery Key?",isPresented:$asks) {
            Button("Change Key") { change() }
            Button("Cancel",role:.cancel) {}.takesReturn()
        } message: {
            Text("A new key is made, and the old one stops working once your devices have the new one. A device that does not receive it through iCloud Keychain asks for it, so save it before you close the next page.")
        }
        .navigationDestination(item:$made) { NewKeyView($0.password) }
        #if DEBUG
        .task { if Demo.screen == .changeKey { try? await Task.sleep(for:.seconds(0.8)); asks = true } }
        #endif
    }
    private func change() {
        working = true
        Task {
            do { made = NewKey(password:try await model.changeRecoveryKey()) }
            catch LockProblem.canceled {}
            catch { model.explain(error,"The Recovery Key was not changed") }
            working = false
        }
    }
}

// Below the iCloud rows in Settings while iCloud is off: what happened to the iCloud copy.
struct CloudGoneRows: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if model.cloud.erasing {
            ProblemLabel("Deleting the iCloud copy did not finish, and part of it is still in iCloud. Nothing on this \(Device.name) was changed.")
            NavigationLink { EraseCloudView(rest:true).escapeGoesBack() } label: { Label("Delete the Rest",systemImage:"trash") }
        } else if model.cloud.gone {
            Text("The iCloud copy was deleted, on another device or in your iCloud settings, so iCloud was turned off here. Your accounts here are kept. Turn On begins a new iCloud copy with a new Recovery Key.")
                .font(.subheadline).fixedSize(horizontal:false,vertical:true)
        }
    }
}

// The quiet way out for somebody who lost the Recovery Key. Only on a device that is not connected and finds
// files in iCloud that it cannot open. It asks first.
struct StartOverLink: View {
    @Environment(AppModel.self) private var model
    @State private var asks = false
    let run: (@escaping @MainActor () async throws -> Void) -> Void
    var body: some View {
        VStack(spacing:0) {
            Text("Lost your Recovery Key?").font(.body).foregroundStyle(Color.primary.opacity(0.75))
            Button { asks = true } label: {
                Text("Start Over in iCloud").font(.headline).frame(maxWidth:.infinity,minHeight:Metrics.target).contentShape(Rectangle())
            }
        }
        .padding(.top,8)
        .alert("Start over in iCloud?",isPresented:$asks) {
            Button("Start Over") { run { _ = try await model.startOverInCloud() } }
            Button("Cancel",role:.cancel) {}.takesReturn()
        } message: {
            Text("What is in iCloud now cannot be opened without the old Recovery Key. It is set aside, not erased. A device that still has the old Recovery Key keeps its own accounts. This \(Device.name) starts a new iCloud copy with a new Recovery Key, and your accounts here go into it.")
        }
        #if DEBUG
        .task { if Demo.screen == .startOver { try? await Task.sleep(for:.seconds(0.8)); asks = true } }
        #endif
    }
}

// Delete the iCloud Copy: what it erases, what still needs the copy, and the result.
struct EraseCloudView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let rest: Bool
    @State private var check: EraseCheck?
    @State private var erased: Erased?
    @State private var problem: String?
    @State private var working = false
    @State private var asks = false
    @State private var removing: CloudDevice?
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:20) {
                if let erased = erased { result(erased) } else { question }
                if let problem = problem { ProblemLabel(problem) }
                if erased != nil { BigButton("Done") { dismiss() } } else {
                    BigButton(rest ? "Delete the Rest" : "Delete",symbol:"trash",busy:working) { asks = true }
                        .disabled(working || !rest && check?.mayErase != true)
                }
            }
            .padding(Metrics.gap)
            .frame(maxWidth:.infinity,alignment:.leading)
        }
        .navigationTitle("Delete the iCloud Copy")
        .navigationBarTitleDisplayMode(.inline)
        .task { if !rest { await look() } }
        .alert(rest ? "Delete the rest of the iCloud copy?" : "Delete the iCloud copy now?",isPresented:$asks) {
            Button("Delete") { erase() }
            Button("Cancel",role:.cancel) {}.takesReturn()
        } message: { Text("This cannot be undone.") }
        .alert("Remove device \(removing?.short ?? "")?",isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),presenting:removing) { device in
            Button("Remove") { remove(device) }
            Button("Cancel",role:.cancel) {}.takesReturn()
        } message: { _ in
            Text("Its file and its daily copies go from iCloud. What is on that device stays there. If you still use it, turn iCloud off there instead.")
        }
    }
    @ViewBuilder private var question: some View {
        Text(rest ? "Delete the rest of the iCloud copy?" : "Delete the iCloud copy?").font(.title2.bold()).accessibilityAddTraits(.isHeader)
        Text("Everything TouchOTP keeps in your iCloud is erased: the files of your devices, the daily copies and any Set Aside folders. This cannot be undone.")
        Text("Your accounts and the Trash stay on this \(Device.name), and iCloud is turned off here. Your other devices keep their own accounts, but stop syncing.")
            .foregroundStyle(Color.primary.opacity(0.8))
        if !rest { needs }
    }
    @ViewBuilder private var needs: some View {
        if let check = check {
            if let problem = check.problem { ProblemLabel(problem) }
            if !check.devices.isEmpty {
                Text(check.devices.count == 1 ? "This device may still use iCloud. Turn iCloud off there first, or remove it here." : "These devices may still use iCloud. Turn iCloud off on each first, or remove it here.")
                    .font(.headline)
                ForEach(check.devices) { device in
                    VStack(alignment:.leading,spacing:8) {
                        VStack(alignment:.leading,spacing:2) {
                            Text("Device \(device.short)").font(.body.weight(.semibold))
                            Text(device.changed.map { "Last changed \($0.formatted(date:.abbreviated,time:.shortened))" } ?? "Not on this \(Device.name) yet").font(.subheadline)
                        }
                        .accessibilityElement(children:.combine)
                        BigButton("Remove",kind:.plain) { removing = device }.accessibilityLabel("Remove device \(device.short)")
                    }
                    .frame(maxWidth:.infinity,alignment:.leading)
                }
            }
            if check.mayErase { Label("No other device uses iCloud now.",systemImage:"checkmark.circle") }
            else { BigButton("Check Again",symbol:"arrow.clockwise",kind:.plain) { Task { await look() } }.disabled(working) }
        } else {
            WorkingLabel("Looking at your devices in iCloud…")
        }
    }
    @ViewBuilder private func result(_ erased: Erased) -> some View {
        Text(!erased.finished ? "The iCloud copy is partly deleted" : "The iCloud copy is deleted").font(.title2.bold()).accessibilityAddTraits(.isHeader)
        Text(erased.words)
        Text(!erased.finished ? "Nothing on this \(Device.name) was changed, and iCloud is off here. Settings offers Delete the Rest."
                             : "Your accounts stay on this \(Device.name), and iCloud is off here. You can turn it on again at any time, as a new start with a new Recovery Key.")
            .foregroundStyle(Color.primary.opacity(0.8))
    }
    private func look() async {
        check = nil
        problem = nil
        check = await model.eraseCheck()
    }
    private func remove(_ device: CloudDevice) {
        working = true
        Task {
            do { check = try await model.removeDevice(device) } catch { problem = model.reason(error) }
            working = false
        }
    }
    private func erase() {
        working = true
        problem = nil
        Task {
            do { erased = try await model.eraseCloud(rest:rest) }
            catch LockProblem.canceled {}
            catch {
                problem = model.reason(error)
                if !rest { check = await model.eraseCheck() }
            }
            working = false
        }
    }
}
