import SwiftUI

// The password that locks the files in iCloud. Every look at it needs Face ID.
struct BackupPasswordView: View {
    @Environment(AppModel.self) private var model
    @State private var password: String?
    @State private var asking = false
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:24) {
                if let password = password { shown(password).secretScreen(lifetime:120) { self.password = nil } } else { hidden }
            }
            .padding(Metrics.gap)
            .frame(maxWidth:.infinity,alignment:.leading)
        }
        .navigationTitle("Backup Password")
        .navigationBarTitleDisplayMode(.inline)
        .task { await ask() }
    }
    private func shown(_ password: String) -> some View {
        VStack(alignment:.leading,spacing:24) {
            Text(password)      // never selectable: iOS's own Copy has no time limit and reaches other devices
                .font(.system(.title2,design:.monospaced).weight(.semibold))
                .fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:.infinity,alignment:.leading)
                .padding(20)
                .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:Metrics.corner,style:.continuous))
                .accessibilityLabel("Backup password")
                .accessibilityValue(password.map(String.init).joined(separator:" "))
                .privacySensitive()
            Text("This locks your TouchOTP files in iCloud. It is not your Apple password. You need it when \(model.unlockName) on this \(Device.name) changes, or if you ever lose your Apple account.")
            Text("Save it in a password manager that has its own password, not in Apple Passwords on this \(Device.name). Anyone who knows your \(Device.name) passcode can open that.")
            BigButton("Copy",symbol:"doc.on.doc") { model.copy(password,saying:"Copied for 30 seconds") }
            Text("This screen hides itself after two minutes.").font(.callout).foregroundStyle(Color.primary.opacity(0.8))
        }
    }
    private var hidden: some View {
        VStack(alignment:.leading,spacing:24) {
            if asking { WorkingLabel("Waiting for \(model.unlockName)…") } else {
                Label("The password is hidden",systemImage:"eye.slash").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text("It also stays hidden while the screen is recorded or shared.")
                BigButton("Show Password",symbol:"eye") { Task { await ask() } }
            }
        }
    }
    private func ask() async {
        guard !asking, password == nil else { return }
        asking = true
        password = await model.backupPassword()
        asking = false
    }
}
