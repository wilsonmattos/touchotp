import SwiftUI

// Start Over in iCloud and Delete the iCloud Copy on iPhone and iPad. Change Recovery Key is on the Recovery Key page.
// The rules and their reasons are in Design/SYNC.md.

// The quiet way out for somebody who lost the Recovery Key. Only on a device that is not connected and finds
// files in iCloud that it cannot open. It asks first.
struct StartOverLink: View {
    @Environment(AppModel.self) private var model
    let run: (@escaping @MainActor () async throws -> Void) -> Void
    var body: some View {
        QuietChoice(lead:"Lost your Recovery Key?","Start Over in iCloud") { Task { ask(await model.cloudFilesNeverCame()) } }
        #if DEBUG
        .task { if Demo.screen == .startOver { try? await Task.sleep(for:.seconds(0.8)); ask(false) } }
        #endif
    }
    // `missing`: iCloud named device files and never brought them, so nobody can say what is in them.
    private func ask(_ missing: Bool) {
        model.question = Question("Start over in iCloud?",
            (missing ? CloudText.neverCame+" " : "")+"What is in iCloud now cannot be opened without the old Recovery Key. It is set aside, not erased. A device that still has the old Recovery Key keeps its own accounts. This \(Device.name) starts a new iCloud copy with a new Recovery Key, and your accounts here go into it.",
            stay:"Cancel",
            .init(title:"Start Over") { [model] in run { _ = try await model.startOverInCloud() } })
    }
}

// Delete the iCloud Copy: what it erases, what still needs the copy, and the result.
struct EraseCloudView: View {
    @Environment(AppModel.self) private var model
    let rest: Bool, close: () -> Void
    @State private var check: EraseCheck?
    @State private var erased: Erased?
    @State private var problem: String?
    @State private var working = false
    var body: some View {
        FullPage(erased.map { $0.finished ? "The iCloud copy is deleted" : "The iCloud copy is partly deleted" } ?? (rest ? "Delete the rest of the iCloud copy?" : "Delete the iCloud copy?")) {
            if let erased { result(erased) } else { question }
            if let problem { ProblemLabel(problem) }
        } buttons: {
            if erased != nil { BigButton("Done",action:close).key(.cancelAction) } else {
                BigButton("Cancel",kind:.plain,action:close).disabled(working).key(.cancelAction)
                BigButton(rest ? "Delete the Rest" : "Delete",symbol:"trash",busy:working) { askErase() }
                    .disabled(working || !rest && check?.mayErase != true)
            }
        }
        .task { if !rest { await look() } }
    }
    @ViewBuilder private var question: some View {
        Text("Everything TouchOTP keeps in your iCloud is erased: the files of your devices, the daily copies and any Set Aside folders. This cannot be undone.")
            .font(.title3).fixedSize(horizontal:false,vertical:true)
        Text("Your accounts and the Trash stay on this \(Device.name), and iCloud is turned off here. Your other devices keep their own accounts, but stop syncing.")
            .pageWords()
        if !rest { needs }
    }
    @ViewBuilder private var needs: some View {
        if let check {
            if let problem = check.problem { ProblemLabel(problem) }
            if !check.devices.isEmpty {
                Text(check.devices.count == 1 ? "This device may still use iCloud. Turn iCloud off there first, or remove it here." : "These devices may still use iCloud. Turn iCloud off on each first, or remove it here.")
                    .font(.title3.weight(.semibold)).fixedSize(horizontal:false,vertical:true)
                ForEach(check.devices) { device in
                    VStack(alignment:.leading,spacing:12) {
                        VStack(alignment:.leading,spacing:2) {
                            Text("Device \(device.short)").font(.title3.weight(.semibold))
                            Text(device.changed.map { "Last changed \($0.formatted(date:.abbreviated,time:.shortened))" } ?? "Not on this \(Device.name) yet").font(.body).foregroundStyle(Theme.soft)
                        }
                        .accessibilityElement(children:.combine)
                        BigButton("Remove",kind:.plain) { askRemove(device) }.disabled(working).accessibilityLabel("Remove device \(device.short)")
                    }
                    .frame(maxWidth:.infinity,alignment:.leading).padding(16).slab()
                }
            }
            if check.mayErase { Label("No other device uses iCloud now.",systemImage:"checkmark.circle").font(.title3) }
            else { QuietChoice("Check Again") { Task { await look() } }.disabled(working) }
        } else {
            WorkingLabel("Looking at your devices in iCloud…").font(.title3).foregroundStyle(Theme.soft)
        }
    }
    @ViewBuilder private func result(_ erased: Erased) -> some View {
        Text(erased.words).font(.title3).fixedSize(horizontal:false,vertical:true)
        Text(!erased.finished ? "Nothing on this \(Device.name) was changed, and iCloud is off here. Settings offers Delete the Rest."
                             : "Your accounts stay on this \(Device.name), and iCloud is off here. You can turn it on again at any time, as a new start with a new Recovery Key.")
            .pageWords()
    }
    private func askErase() {
        model.question = Question(rest ? "Delete the rest of the iCloud copy?" : "Delete the iCloud copy now?","This cannot be undone.",stay:"Cancel",
                                  .init(title:"Delete") { erase() })
    }
    private func askRemove(_ device: CloudDevice) {
        model.question = Question("Remove device \(device.short)?",
            "Its file and its daily copies go from iCloud. What is on that device stays there. If you still use it, turn iCloud off there instead.",
            stay:"Keep It",
            .init(title:"Remove") { remove(device) })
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
