import SwiftUI

// The enrolled faces changed. The codes stay away until somebody gives the Recovery Key,
// once. It is shown in place of the lock screen.
struct NewFaceView: View {
    @Environment(AppModel.self) private var model
    @Binding var typed: String
    let startAgain: () -> Void
    @State private var busy = false
    @State private var problem: String?
    @Environment(\.dynamicTypeSize) private var size
    var body: some View {
        let words = LockProblem.newFace.words(model.unlockName)
        BackupPage {
            if !size.isAccessibilitySize { AppMark(size:72).frame(maxWidth:.infinity).padding(.top,8) }
            Text(words?.title ?? "").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(words?.text ?? "")
            // Small and up here: the place where Unlock was must not cost anybody the accounts.
            Button(action:startAgain) {
                Text("I Don't Have the Recovery Key").font(.headline).multilineTextAlignment(.leading).frame(minHeight:Metrics.target).contentShape(Rectangle())
            }
            .disabled(busy)
        } actions: {
            if let problem = problem { ProblemLabel(problem).frame(maxWidth:.infinity,alignment:.leading) }
            BigPasteButton([.plainText]) { copied in
                Task {
                    do { typed = try await Pasted.password(in:copied,called:"Recovery Key") } catch { show(error); return }
                    open(typed)
                }
            }
            PasswordField(name:"Recovery Key",text:$typed) { open(typed) }
            if busy || !typed.trimmed.isEmpty { BigButton("Open",symbol:"lock.open",busy:busy) { open(typed) } }
            if model.offersPin { BigButton("Use Access PIN",symbol:"circle.grid.3x3",kind:.plain) { model.usePin() }.disabled(busy) }
        }
    }
    private func open(_ password: String) {
        guard !busy else { return }
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do { try await model.prove(password) } catch { show(error) }     // what was typed stays
        }
    }
    private func show(_ error: Error) {
        guard let text = model.reason(error) else { return }
        problem = text
        AccessibilityNotification.Announcement(text).post()
    }
}
