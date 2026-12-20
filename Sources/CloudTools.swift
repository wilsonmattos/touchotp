import AppKit
import SwiftUI

// The Mac's windows for Change Recovery Key, Start Over in iCloud and Delete the iCloud Copy.
// The rules and their reasons are in Design/SYNC.md. The vault work is in Store.swift, the files in Cloud.swift.

extension Cloud {
    // Files from other devices are here, and no Recovery Key in iCloud Keychain fits them. Only then is Start Over
    // offered. Reads the start of each file only, so Settings can ask without the vault.
    static var lockedOut: Bool {
        guard !enabled, available else { return false }
        let aside = setAside().salts, salts = Set(folder.files().compactMap(salt)).subtracting(aside)
        guard !salts.isEmpty else { return false }
        return !CloudKey.all().contains { salts.contains($0.salt) }
    }
    // The Recovery Key in iCloud Keychain that fits the files in iCloud. After a change there can be several,
    // and one that a Start Over set aside never counts.
    static func sharedKey() -> CloudKey? {
        let aside = setAside().salts, keys = CloudKey.all().filter { !aside.contains($0.salt) }
        let salts = Set(folder.files().compactMap(salt))
        if let fits = keys.first(where:{ salts.contains($0.salt) }) { return fits }
        if salts.isEmpty, let first = keys.first { return first }
        return CloudKey.load().flatMap { aside.contains($0.salt) ? nil : $0 }
    }
}

// The questions before each step, in one place, so pictures of them show the same words.
enum CloudAsk {
    static let changeKey = (title:"Change the Recovery Key?",detail:"A new key is made, and the old one stops working once your devices have the new one. A device that does not receive it through iCloud Keychain asks for it, so save it before you close the next window.",yes:"Change Key")
    static let startOver = (title:"Start over in iCloud?",detail:"What is in iCloud now cannot be opened without the old Recovery Key. It is set aside, not erased. A device that still has the old Recovery Key keeps its own accounts. This Mac starts a new iCloud copy with a new Recovery Key, and your accounts here go into it.",yes:"Start Over")
    static let rest = (title:"Delete the rest of the iCloud copy?",detail:"Everything TouchOTP still keeps in iCloud is erased. Your accounts stay on this Mac. This cannot be undone.",yes:"Delete")
}

// A new Recovery Key is shown at once. Nobody else has it yet.
@MainActor func showNewKey(_ password: String) {
    let form = Form("New Recovery Key","Not saved yet. This key locks your TouchOTP files in iCloud from now on. It is not your Apple password. Save it in your password manager now. A device that does not receive it through iCloud Keychain asks for it. Copy clears from the clipboard after 30 seconds.","Copy")
    form.cancel = "Close"
    let field = form.field("Recovery Key",value:password)
    (field as NSTextField).isEditable = false
    defer { field.stringValue = "" }
    if form.ask() { try? Paste.put(password,.thisMac) }     // as the Recovery Key itself: it stays on this Mac
}

@MainActor func changeRecoveryKey() throws {
    guard confirm(CloudAsk.changeKey.title,CloudAsk.changeKey.detail,CloudAsk.changeKey.yes) else { return }
    let changed = try Session(reason:"change the Recovery Key").changeKey()
    showNewKey(changed.password)
}

// After Change Recovery Key or Start Over on another device, when the new key did not arrive by itself.
@MainActor func enterNewRecoveryKey() throws {
    let over = Cloud.asks == "over"
    let session = try Session(reason:"use the new Recovery Key")
    let form = Form(over ? "TouchOTP was started over" : "Your Recovery Key was changed",
                    over ? "Another device started TouchOTP in iCloud over, with a new Recovery Key. Nothing was erased, and your accounts here are kept. Enter the new Recovery Key, and they come together with the others. On that device it is in Settings."
                         : "The Recovery Key was changed on another device. Enter the new one, and this Mac seals its files in iCloud again with it. Nothing is lost. On that device it is in Settings.","Connect")
    let field = form.field("New Recovery Key",secret:true)
    defer { field.stringValue = "" }
    while form.ask() {
        do { try session.takeKey(field.stringValue); return } catch { notice("Could not connect",error.localizedDescription) }
    }
}

// For somebody who lost the Recovery Key. Offered only while iCloud is off here and its files do not open.
@MainActor func startOverInCloud() throws {
    guard confirm(CloudAsk.startOver.title,CloudAsk.startOver.detail,CloudAsk.startOver.yes) else { return }
    let session = try Session(create:true,reason:"start over in iCloud")
    guard try waitForCloud() else { return }
    try Cloud.setAsideAll()
    let password = Sync.newPassword(), salt = Sync.newSalt()
    var state = SyncState(password:password,salt:salt)
    state.key = try Backup.derive(password,salt:salt).withUnsafeBytes { Data($0) }
    try session.startSync(state)
    CloudKey.shareChanged(state)
    showNewKey(password)
    try tellMoved(inside:true)
}

// After an erase that did not finish, with iCloud off here.
@MainActor func deleteRestOfCloud() throws {
    guard Cloud.erasing else { return }
    guard confirm(CloudAsk.rest.title,CloudAsk.rest.detail,CloudAsk.rest.yes) else { return }
    _ = try Session(reason:"delete the rest of the iCloud copy")
    let erased = Cloud.eraseAll(forget:CloudKey.forgetAll)
    notice(!erased.finished ? "The iCloud copy is partly deleted" : "The iCloud copy is deleted",erased.words)
}

// Delete the iCloud Copy, from Turn Off. One Touch ID check opens the vault, which reads iCloud once more.
@MainActor func deleteCloudCopy() throws {
    let model = EraseModel(try Session(reason:"delete the iCloud copy"))
    model.recheck()
    runWindow(EraseView(model:model),NSSize(width:560,height:520),title:"Delete the iCloud Copy",lifetime:.infinity,secret:false,resizable:false) { event in
        if event.keyCode == 53 { NSApp.stopModal(); return nil }
        return event
    }
    if let failure = model.failure { throw failure }
}

@MainActor final class EraseModel: ObservableObject {
    @Published private(set) var check: EraseCheck?
    @Published private(set) var erased: Erased?
    @Published private(set) var problem: String?
    private(set) var failure: Error?
    let session: Session
    private var asking = false
    init(_ session: Session) { self.session = session }
    var this: String { session.sync.map { String($0.device.uuidString.prefix(8)) } ?? "" }
    func recheck() { problem = nil; check = session.eraseCheck() }
    // Each question is a window of its own, so the click that asked finishes first.
    private func ask(_ title: String,_ detail: String,_ yes: String,_ then: @escaping @MainActor () -> Void) {
        guard !asking else { return }
        asking = true
        RunLoop.main.perform(inModes:[.modalPanel]) {
            MainActor.assumeIsolated {
                defer { self.asking = false }
                if confirm(title,detail,yes) { then() }
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
    func remove(_ device: CloudDevice) {
        ask("Remove device \(device.short)?","Its file and its daily copies go from iCloud. What is on that device stays there. If you still use it, turn iCloud off there instead.","Remove") {
            do { try Cloud.remove(device) } catch { self.problem = error.localizedDescription }
            self.check = self.session.eraseCheck()
        }
    }
    func erase() {
        guard check?.mayErase == true else { return }
        ask("Delete the iCloud copy now?","Everything TouchOTP keeps in iCloud is erased. This cannot be undone.","Delete") {
            do { self.erased = try self.session.eraseCloud() } catch {
                self.problem = error.localizedDescription
                self.check = self.session.eraseCheck()
            }
        }
    }
}

@MainActor private struct EraseView: View {
    @ObservedObject var model: EraseModel
    var body: some View {
        VStack(spacing:0) {
            WindowHeader(name:"Delete the iCloud Copy",gear:false)
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    if let erased = model.erased { done(erased) } else { ask }
                    if let problem = model.problem { Label(problem,systemImage:"exclamationmark.triangle.fill").fixedSize(horizontal:false,vertical:true) }
                }
                .font(.system(size:14))
                .frame(maxWidth:.infinity,alignment:.leading)
                .padding(EdgeInsets(top:16,leading:24,bottom:16,trailing:24))
            }
            Divider()
            HStack(spacing:10) {
                Spacer()
                if model.erased != nil { Button("Done") { NSApp.stopModal() }.keyboardShortcut(.defaultAction) } else {
                    Button("Cancel") { NSApp.stopModal() }.keyboardShortcut(.cancelAction)
                    Button("Delete") { model.erase() }.disabled(model.check?.mayErase != true)
                }
            }
            .controlSize(.large)
            .padding(EdgeInsets(top:14,leading:24,bottom:18,trailing:24))
        }
        .frame(width:560,height:520)
    }
    @ViewBuilder private var ask: some View {
        Text("Everything TouchOTP keeps in iCloud is erased: the files of your devices, the daily copies and any Set Aside folders. That is the whole TouchOTP folder in iCloud Drive. This cannot be undone.")
            .fixedSize(horizontal:false,vertical:true)
        Text("Your accounts and the Trash stay on this Mac, and iCloud is turned off here. Your other devices keep their own accounts, but stop syncing.")
            .foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
        if let check = model.check {
            if let problem = check.problem { Label(problem,systemImage:"exclamationmark.triangle.fill").fixedSize(horizontal:false,vertical:true) }
            if !check.devices.isEmpty {
                Text(check.devices.count == 1 ? "This device may still use iCloud. Turn iCloud off there first, or remove it here." : "These devices may still use iCloud. Turn iCloud off on each first, or remove it here.")
                    .font(.system(size:14,weight:.semibold)).fixedSize(horizontal:false,vertical:true)
                ForEach(check.devices) { device in
                    HStack(spacing:12) {
                        VStack(alignment:.leading,spacing:2) {
                            Text("Device \(device.short)").font(.system(size:14,weight:.medium))
                            Text(device.changed.map { "Last changed \(DateFormatter.localizedString(from:$0,dateStyle:.medium,timeStyle:.short))" } ?? "Not on this Mac yet").font(.callout).foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("Remove") { model.remove(device) }.controlSize(.large).accessibilityLabel("Remove device \(device.short)")
                    }
                }
                Text("This Mac is \(model.this).").font(.callout).foregroundColor(.secondary)
            }
            if check.mayErase { Label("No other device uses iCloud now.",systemImage:"checkmark.circle") }
            else { Button("Check Again") { model.recheck() }.buttonStyle(.link) }
        } else {
            HStack(spacing:10) { ProgressView().controlSize(.small); Text("Looking at your devices in iCloud…") }
        }
    }
    @ViewBuilder private func done(_ erased: Erased) -> some View {
        Text(!erased.finished ? "The iCloud copy is partly deleted" : "The iCloud copy is deleted").font(.system(size:17,weight:.semibold))
        Text(erased.words).fixedSize(horizontal:false,vertical:true)
        Text(!erased.finished ? "Nothing on this Mac was changed, and iCloud is off here. Settings offers Delete the Rest."
                             : "Your accounts stay on this Mac, and iCloud is off here. You can turn it on again at any time, as a new start with a new Recovery Key.")
            .foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
    }
}
