import AppKit
import SwiftUI

// The pages reached from Settings and the questions over them. Each opens inside the Settings window in place
// of the list, as TouchSafe's do inside its card, and Escape goes one step back. The steps themselves are in
// CloudWindows.swift, CloudTools.swift, PinWindows.swift and Forms.swift. Each takes the vault from vault(for:), which
// asks for Touch ID only when Settings does not hold the vault open or the step asks again (SettingsUnlock.swift).

extension SettingsPageKind {
    var id: String { String(describing:self) }
}

enum ExportStep: Equatable { case password, ready(count: Int), saved(count: Int) }
enum ImportStep: Equatable { case choose, password, confirm(count: Int), done(title: String,text: String) }

// What each button does
extension SettingsModel {
    // Connect: wait for iCloud to bring the files, then say what is there.
    func lookInCloud() {
        problem = nil
        anotherKey = false
        finding = .looking
        lookingSince = Date()
        lookStep()
    }
    private func lookStep() {
        lookTimer = nil
        guard Cloud.available else { finding = .driveOff; return }
        let looked = Date().timeIntervalSince(lookingSince)
        // After 90 seconds with a set-aside file still on its way, the page asks for the key instead of choosing one.
        if Cloud.prepare(), looked >= 90 || !Cloud.early(looked) {
            do {
                finding = try Cloud.finding()
                if finding == .choose { typedKey = Sync.newPassword() }
            } catch { finding = .needsKey; problem = error.localizedDescription }
            return
        }
        if looked >= 90 { finding = .slow; return }
        let timer = Timer(timeInterval:0.3,repeats:false) { [weak self] _ in MainActor.assumeIsolated { if self?.page == .connect { self?.lookStep() } } }
        RunLoop.main.add(timer,forMode:.common)
        lookTimer = timer
    }
    func connect() {
        // A key typed beside the one that connects by itself is taken as any typed key.
        let found = finding == .shared && anotherKey ? .needsKey : finding, typed = typedKey
        act {
            let state: SyncState
            switch found {
            case .shared: state = try Cloud.sharedState()
            case .fresh: state = try Cloud.newState()
            case .choose: state = try Cloud.newState(typed)
            case .needsKey:
                // A key that was replaced does not connect. What it still opens can be brought here.
                do { state = try Cloud.typedState(typed) }
                catch let old as OldKey {
                    self.anotherKey = false         // the question may say to choose Connect
                    self.question = .oldKey(old)
                    return
                }
            case .looking, .driveOff, .slow: return
            }
            try self.vault(for:.turnOnCloud).startSync(state)
            // A key made here is offered at once, covered, until the person says it is saved.
            let made = found == .fresh || found == .choose
            if made { CloudKey.shareChanged(state) }       // beside one that was replaced
            KeySaved.note(!made)
            self.page = made ? .recoveryKey(new:false) : nil
            try tellMoved(inside:true)
        }
    }
    func paste() { typedKey = NSPasteboard.general.string(forType:.string)?.trimmed ?? "" }
    // To the field for another key, or back to the one from iCloud Keychain.
    func typeAnother() { anotherKey.toggle(); typedKey = ""; problem = nil }

    // Get My Accounts, after the question. The field is empty from here on, whatever comes of it, and the old key is
    // held no longer than this step. With the newer key in iCloud Keychain the page looks again and offers to connect.
    func getAccounts(_ old: OldKey) {
        question = nil
        typedKey = ""
        act {
            let result = try self.vault(for:.importFile).getOldAccounts(old).result
            if old.connects { self.lookInCloud() }
            self.question = .message(title:result.title,text:result.words("Mac"))
        }
    }
    func dropOldKey() {
        guard case .oldKey(let old)? = question else { return }
        question = nil
        typedKey = ""
        if old.connects { lookInCloud() }
    }
    // One touch joins two keys: the one to go on with comes from iCloud Keychain.
    func reconnect() { act { try joinOtherRecoveryKey(in:self.vault(for:.newRecoveryKey)) } }

    // Recovery Key
    func showKey() {
        act {
            guard let state = try self.vault(for:.showRecoveryKey).sync else { Cloud.note(enabled:false); self.page = nil; return }
            if Cloud.asks == "both" { Cloud.note(asks:nil) }       // the key that replaced this Mac's own, seen now
            self.shownKey = state.password
        }
    }
    // Like a code, it may reach your other devices nearby through Universal Clipboard, and this Mac forgets it after 30 seconds.
    // Copying asks for Touch ID once more, and copies the key still shown after it.
    func copyKey() {
        guard shownKey != nil else { return }
        act {
            _ = try self.vault(for:.copyRecoveryKey)
            guard let key = self.shownKey else { return }
            try Paste.put(key,.nearbyDevices)
            self.note = "Copied. It clears from the clipboard after \(Paste.clearAfter) seconds."
        }
    }
    func keyIsSaved() {
        KeySaved.note(true)
        refreshCloud()
        page = nil
    }
    func changeKey() {
        question = nil
        act { let password = try changeRecoveryKey(in:self.vault(for:.changeRecoveryKey)); self.page = .recoveryKey(new:true); self.shownKey = password }
    }
    func startOver() {
        question = nil
        act { let password = try startOverInCloud { try self.vault(for:.startOver) }; self.page = .recoveryKey(new:true); self.shownKey = password }
    }
    func typeNewKey() {
        let typed = typedKey
        act { try enterNewRecoveryKey(typed,in:self.vault(for:.newRecoveryKey)); self.page = nil }
    }

    // Turn Off iCloud and Delete the iCloud Copy
    func keepCloudCopy() {
        question = nil
        act { try self.vault(for:.turnOffCloud).stopSync() }
    }
    func openErase() {
        question = nil
        act {
            // The page only reads, on the vault Settings holds. Delete itself asks (eraseNow).
            let model = EraseModel(try self.vault(for:.eraseCheck))
            model.recheck()
            self.page = .erase
            self.setErase(model)
        }
    }
    func removeDevice(_ device: CloudDevice) {
        question = nil
        act { _ = try self.vault(for:.removeDevice); self.erase?.remove(device) }
    }
    // Delete asks for Touch ID at the moment it erases, whatever the page asked when it opened.
    func eraseNow() {
        question = nil
        act { _ = try self.vault(for:.deleteCloud); self.erase?.erase() }
    }
    func deleteRest() {
        question = nil
        act { let said = try deleteRestOfCloud { try self.vault(for:.deleteRest) }; self.question = .message(title:said.title,text:said.text) }
    }

    // Access PIN
    func savePin() {
        let (one,two) = (pinOne,pinTwo), changing = page == .setPin(changing:true)
        (pinOne,pinTwo) = ("","")
        act {
            try PinSettings.keep(one,two) { try self.vault(for:changing ? .changePin : .setPin) }
            self.page = .pin
            self.note = "Your Access PIN is set. It opens TouchOTP on this Mac when Touch ID cannot."
        }
    }
    func turnOffPin() {
        question = nil
        act { try PinSettings.turnOff { try self.vault(for:.turnOffPin) }; self.page = nil }
    }

    // Export: the File Password, Touch ID, then where the file goes.
    func exportSeal() {
        let (one,two) = (fileOne,fileTwo)
        guard one == two else { problem = "The File Passwords do not match."; return }
        do { try Backup.checkFilePassword(one) } catch { problem = error.localizedDescription; return }
        (fileOne,fileTwo) = ("","")
        act {
            let sealed = try sealBackup(one,in:self.vault(for:.export))
            self.sealed = sealed.data
            self.exportStep = .ready(count:sealed.count)
        }
    }
    func exportSave() {
        guard let data = sealed, case .ready(let count) = exportStep, !saving else { return }
        act {
            guard let target = FilePanel.choose(backupSavePanel()) else { return }
            try self.stillHere()        // or nothing is written
            // Beside the main thread: a slow drive holds up nothing.
            self.saving = true
            SafeCopy.start({ data },write:{ try writeBackup($0,to:target) }) { end,_ in self.exported(end,data,count) }
        }
    }
    // The page that asked is still there, or, gone meanwhile, a failure is said all the same.
    private func exported(_ end: SendEnd,_ data: Data,_ count: Int) {
        if page == .export && sealed == data {
            saving = false
            if end == .saved { sealed = nil; exportStep = .saved(count:count) }
            if case .failed(let why) = end { problem = why }
        } else if case .failed(let why) = end {
            if SettingsWindow.window?.isVisible == true { question = .message(title:"The file was not saved",text:why) }
            else { tellLater("The file was not saved",why) }
        }
    }

    // Import: the file, then its File Password unless the Recovery Key of a connected Mac opens it.
    func chooseImport() {
        act {
            guard let file = FilePanel.choose(backupOpenPanel()) else { return }
            try self.stillHere()
            let data = try readLimited(file)
            self.importData = data
            // Copies from iCloud open with the password already in the vault.
            if Cloud.enabled {
                let early = try self.vault(for:.importFile)
                self.importSession = early
                if let known = early.sync?.password, let list = try? Backup.open(data,password:known) { try self.count(list,in:early); return }
            }
            self.importStep = .password
        }
    }
    func importWithPassword() {
        guard let data = importData else { return }
        let password = fileOne
        act {
            let incoming = try Backup.open(data,password:password)
            self.fileOne = ""
            let session = try self.importSession ?? self.vault(for:.importFile)
            try self.count(incoming,in:session)
            if case .confirm = self.importStep { try self.importConfirmed() }
        }
    }
    func importNow() { act { try self.importConfirmed() } }
    private func count(_ incoming: [Account],in session: Session) throws {
        let merged = try merge(incoming,into:session.accounts), count = merged.count - session.accounts.count
        guard count > 0 else { importStep = .done(title:"No new accounts",text:"Every account in this file is already in TouchOTP."); return }
        importSkipped = incoming.count-count
        importSession = session
        importMerged = merged
        importStep = .confirm(count:count)
    }
    private func importConfirmed() throws {
        guard let session = importSession, let merged = importMerged, case .confirm(let count) = importStep else { return }
        try session.save(merged)
        importSession = nil
        importMerged = nil
        let skipped = importSkipped == 0 ? "" : importSkipped == 1 ? "1 account you already have was skipped. " : "\(importSkipped) accounts you already have were skipped. "
        importStep = .done(title:count == 1 ? "1 account imported" : "\(count) accounts imported",text:skipped+"Nothing was replaced.")
    }
}

@MainActor struct SettingsPageView: View {
    @ObservedObject var model: SettingsModel
    let page: SettingsPageKind
    var body: some View {
        switch page {
        case .pin: PinPage(model:model)
        case .setPin(let changing): SetPinPage(model:model,changing:changing)
        case .recoveryKey(let new): RecoveryKeyPage(model:model,new:new)
        case .connect: ConnectPage(model:model)
        case .newKey: NewKeyPage(model:model)
        case .erase: if let erase = model.erase { ErasePage(model:model,erase:erase) }
        case .export: ExportPage(model:model)
        case .importFile: ImportPage(model:model)
        case .devices: if let devices = model.devicesPage { DevicesPage(model:model,devices:devices) }
        case .dailyBackups: if let backups = model.backupsPage { DailyBackupsPage(model:model,backups:backups) }
        case .people: if let people = model.peoplePage { PeoplePage(model:model,people:people) }
        }
    }
}

// What a page says below its content: a problem, or a quiet note.
@MainActor private struct Said: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        if let problem = model.problem { ProblemLabel(problem) }
        if let note = model.note { Label(note,systemImage:"checkmark.circle").font(.system(size:15)).foregroundColor(Paper.ink).fixedSize(horizontal:false,vertical:true) }
        if model.working || model.saving { ProgressView().controlSize(.small).frame(maxWidth:.infinity).accessibilityLabel("Working") }
    }
}

// Access PIN, while it is on
@MainActor private struct PinPage: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        SettingsPage(title:"Access PIN",text:"Your Access PIN is on. It opens TouchOTP on this Mac when Touch ID does not recognize you or cannot be used right now. Touch ID stays the first way in.") {
            if let words = model.pin.words("Touch ID") { ProblemLabel(words) }
            BigButton("Change Access PIN",symbol:"circle.grid.3x3",kind:.plain) { model.page = .setPin(changing:true) }
            BigButton("Turn Off Access PIN",symbol:"xmark.circle",kind:.plain) { model.question = .turnOffPin }
            Said(model:model)
        } buttons: {
            BigButton("Done") { model.page = nil }.keyboardShortcut(.defaultAction)
        }
    }
}

// Access PIN, while it is set or changed
@MainActor private struct SetPinPage: View {
    @ObservedObject var model: SettingsModel
    let changing: Bool
    var body: some View {
        SettingsPage(title:changing ? "Change Access PIN" : "Set Access PIN",text:PinSettings.explained) {
            VStack(spacing:0) {
                GroupField(label:"Access PIN, \(PinGuard.least) to \(PinGuard.most) digits",text:$model.pinOne,first:true)
                Hairline().padding(.leading,16)
                GroupField(label:"The same PIN again",text:$model.pinTwo)
            }.slab()
            Said(model:model)
        } buttons: {
            BigButton(changing ? "Cancel" : "Not Now",kind:.plain) { model.back() }
            BigButton("Save") { model.savePin() }.keyboardShortcut(.defaultAction).disabled(model.pinOne.isEmpty || model.pinTwo.isEmpty)
        }
    }
}

// The Recovery Key: covered until Touch ID, then Copy. Later and Saved until it is saved, then Done.
@MainActor private struct RecoveryKeyPage: View {
    @ObservedObject var model: SettingsModel
    let new: Bool
    var body: some View {
        SettingsPage(title:new ? "New Recovery Key" : "Your Recovery Key",
                     text:new ? "This key locks your TouchOTP files in iCloud from now on. Save it in your password manager now. A device that does not receive it through iCloud Keychain asks for it."
                              : "This locks your TouchOTP files in iCloud Drive. Your other Macs get it through iCloud Keychain, or you can type it there. Keep a copy in your password manager in case you ever lose access to your Apple account.") {
            if let key = model.shownKey {
                Text(key)
                    .font(.system(size:20,weight:.semibold,design:.monospaced)).foregroundColor(Paper.ink)
                    .textSelection(.disabled).fixedSize(horizontal:false,vertical:true)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(18).slab()
                    .accessibilityLabel("Recovery Key")
                BigButton("Copy",symbol:"doc.on.doc",kind:.plain) { model.copyKey() }
            } else {
                BigButton("Show Recovery Key",symbol:"eye",kind:.plain) { model.showKey() }
            }
            Text("It is not your Apple password.").font(.system(size:15)).foregroundColor(Paper.soft)
            Said(model:model)
            if !new && model.cloudTools.asks == nil {
                QuietLink(title:"Change Recovery Key") { model.question = .changeKey }.padding(.top,8)
            }
        } buttons: {
            if model.keySaved {
                BigButton("Done") { model.page = nil }.keyboardShortcut(.defaultAction)
            } else {
                BigButton("Later",kind:.plain) { model.page = nil }
                BigButton("Saved",symbol:"checkmark") { model.keyIsSaved() }
            }
        }
    }
}

// Turn On or Connect: what iCloud holds right now, with the one button that fits it.
@MainActor private struct ConnectPage: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        VStack(spacing:0) {
            ScrollView {
                VStack(spacing:20) {
                    Image(systemName:symbol).font(.system(size:56,weight:.medium)).foregroundColor(Paper.green).frame(height:72).accessibilityHidden(true)
                    Text(title).font(.system(size:26,weight:.bold)).foregroundColor(Paper.ink).accessibilityAddTraits(.isHeader)
                    Text(text).font(.system(size:17)).foregroundColor(Paper.soft)
                    if model.finding == .looking { ProgressView().controlSize(.large).accessibilityLabel("Looking in iCloud") }
                    if typing || model.finding == .choose {
                        GroupField(label:"Recovery Key",text:$model.typedKey,secret:typing,first:true).slab().multilineTextAlignment(.leading)
                        if typing { BigButton("Paste",symbol:"doc.on.clipboard",kind:.plain) { model.paste() } }
                    }
                    Said(model:model).multilineTextAlignment(.leading)
                    // A key that was replaced still gives the accounts that it opens, so it can be typed beside the one that
                    // connects by itself.
                    if model.finding == .shared && !model.cloud {
                        QuietLink(title:model.anotherKey ? "Use the Key from iCloud Keychain" : "Type Another Recovery Key") { model.typeAnother() }
                    }
                    if model.finding == .needsKey && model.cloudTools.lockedOut {
                        QuietLink(lead:"Lost your Recovery Key?",title:"Start Over in iCloud") { model.question = .startOver }
                    }
                }
                .multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:.infinity)
                .padding(.horizontal,Paper.gap*1.5).padding(.top,24).padding(.bottom,Paper.gap)
            }
            BottomBar {
                BigButton("Not Now",kind:.plain) { model.page = nil }
                switch model.finding {
                case .looking: EmptyView()
                case .driveOff, .slow: BigButton("Try Again") { model.lookInCloud() }.keyboardShortcut(.defaultAction)
                case .fresh, .choose: BigButton("Turn On",symbol:"icloud") { model.connect() }.keyboardShortcut(.defaultAction)
                case .shared: BigButton("Connect",symbol:"icloud") { model.connect() }.keyboardShortcut(.defaultAction).disabled(model.anotherKey && model.typedKey.trimmed.isEmpty)
                case .needsKey: BigButton("Connect",symbol:"icloud") { model.connect() }.keyboardShortcut(.defaultAction).disabled(model.typedKey.trimmed.isEmpty)
                }
            }
        }
    }
    private var typing: Bool { model.finding == .needsKey || model.anotherKey }
    private var symbol: String {
        switch model.finding {
        case .driveOff: return "icloud.slash"
        case .looking, .slow: return "icloud.and.arrow.down"
        case .fresh, .choose: return "icloud"
        case .shared: return "checkmark.icloud"
        case .needsKey: return "key.icloud"
        }
    }
    private var title: String {
        switch model.finding {
        case .looking: return "Looking in iCloud"
        case .driveOff: return "iCloud Drive is off"
        case .slow: return "iCloud is slow right now"
        case .fresh, .choose: return model.cloudTools.gone ? "Your iCloud copy was deleted" : "Your accounts on all your Macs"
        case .shared: return "Your accounts are in iCloud"
        case .needsKey: return "Connect to iCloud"
        }
    }
    private var text: String {
        switch model.finding {
        case .looking: return "Getting your accounts from iCloud…"
        case .driveOff: return Cloud.driveOff
        case .slow: return Cloud.slow
        case .fresh: return model.cloudTools.gone ? "Turn On begins a new iCloud copy with a new Recovery Key, and your accounts here go into it."
                                                  : "TouchOTP backs up and shares your accounts with your other Macs through your own iCloud Drive, encrypted on this Mac first. A new Recovery Key locks them, and you save it next."
        case .choose: return "This Recovery Key locks your files before they reach iCloud. It is not your Apple password. Save it in your password manager now. You need it on your other Macs, or if you ever lose this one. Nobody can reset it."
        case .shared: return "Another Mac already keeps TouchOTP in your iCloud Drive, and its Recovery Key reached this Mac through iCloud Keychain. Connect to use your accounts here. Accounts on both Macs are combined."
        case .needsKey: return "Another Mac already keeps TouchOTP in your iCloud Drive. Enter the TouchOTP Recovery Key from that Mac: Settings → iCloud → Recovery Key. Accounts on both Macs are combined."
        }
    }
}

// After Change Recovery Key or Start Over on another device, when the new key did not arrive by itself.
@MainActor private struct NewKeyPage: View {
    @ObservedObject var model: SettingsModel
    private var words: (title: String,text: String,field: String) {
        if model.cloudTools.stays { return ("Two Recovery Keys are in use","The Recovery Key of this Mac stays. Open TouchOTP on the other device and connect it with this one. Only if you cannot do that, type the Recovery Key of the other device here.","Recovery Key") }
        switch model.cloudTools.asks {
        case "over": return ("TouchOTP was started over","Another device started TouchOTP in iCloud over, with a new Recovery Key. Nothing was erased, and your accounts here are kept. Enter the new Recovery Key, and they come together with the others. On that device it is in Settings. If no other device has one, turn iCloud off on this Mac and on again.","New Recovery Key")
        case "foreign": return ("iCloud has another Recovery Key","The files in iCloud now use a Recovery Key that this Mac never had. Your accounts here are kept. Type that Recovery Key to connect. If no other device has one, turn iCloud off on this Mac and on again. Until then your changes stay on this Mac.","Recovery Key")
        case "split": return ("Two Recovery Keys are in use","Another device uses a different Recovery Key. Type the Recovery Key of that device, and this Mac connects with it. Your accounts here are kept. On that device it is in Settings.","Recovery Key")
        default: return ("Your Recovery Key was changed","The Recovery Key was changed on another device. Enter the new one, and this Mac seals its files in iCloud again with it. Nothing is lost. On that device it is in Settings.","New Recovery Key")
        }
    }
    var body: some View {
        SettingsPage(title:words.title,text:words.text) {
            GroupField(label:words.field,text:$model.typedKey,first:true).slab()
            BigButton("Paste",symbol:"doc.on.clipboard",kind:.plain) { model.paste() }
            Said(model:model)
        } buttons: {
            BigButton("Not Now",kind:.plain) { model.page = nil }
            BigButton("Connect",symbol:"icloud") { model.typeNewKey() }.keyboardShortcut(.defaultAction).disabled(model.typedKey.trimmed.isEmpty)
        }
    }
}

// Delete the iCloud Copy
@MainActor private struct ErasePage: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var erase: EraseModel
    var body: some View {
        if let erased = erase.erased { done(erased) } else { ask }
    }
    private var ask: some View {
        SettingsPage(title:"Delete the iCloud Copy",text:"Everything TouchOTP keeps in iCloud is erased: the files of your devices, the daily copies and any Set Aside folders. That is the whole TouchOTP folder in iCloud Drive. This cannot be undone.") {
            Text("Your accounts and the Trash stay on this Mac, and iCloud is turned off here. Your other devices keep their own accounts, but stop syncing.")
                .font(.system(size:15)).foregroundColor(Paper.soft).fixedSize(horizontal:false,vertical:true)
            if let check = erase.check {
                if let problem = check.problem { ProblemLabel(problem) }
                if !check.devices.isEmpty {
                    Text(check.devices.count == 1 ? "This device may still use iCloud. Turn iCloud off there first, or remove it here." : "These devices may still use iCloud. Turn iCloud off on each first, or remove it here.")
                        .font(.system(size:15,weight:.semibold)).foregroundColor(Paper.ink).fixedSize(horizontal:false,vertical:true)
                    VStack(spacing:0) {
                        ForEach(check.devices) { device in
                            if device != check.devices.first { Hairline().padding(.leading,16) }
                            HStack(spacing:12) {
                                VStack(alignment:.leading,spacing:2) {
                                    Text("Device \(device.short)").font(.system(size:17)).foregroundColor(Paper.ink)
                                    Text(device.changed.map { "Last changed \(DateFormatter.localizedString(from:$0,dateStyle:.medium,timeStyle:.short))" } ?? "Not on this Mac yet")
                                        .font(.system(size:15)).foregroundColor(Paper.soft)
                                }.frame(maxWidth:.infinity,alignment:.leading)
                                BigButton("Remove",kind:.plain) { model.question = .removeDevice(device) }.frame(width:120)
                                    .accessibilityLabel("Remove device \(device.short)")
                            }.padding(.horizontal,16).padding(.vertical,10)
                        }
                    }.slab()
                    Text("This Mac is \(erase.this).").font(.system(size:15)).foregroundColor(Paper.soft)
                }
                if check.mayErase { Label("No other device uses iCloud now.",systemImage:"checkmark.circle").font(.system(size:15)).foregroundColor(Paper.ink) }
                else { QuietLink(title:"Check Again") { erase.recheck() } }
            }
            if let problem = erase.problem { ProblemLabel(problem) }
            Said(model:model)
        } buttons: {
            BigButton("Cancel",kind:.plain) { model.page = nil }
            BigButton("Delete") { model.question = .eraseNow }.disabled(erase.check?.mayErase != true)
        }
    }
    private func done(_ erased: Erased) -> some View {
        SettingsPage(title:!erased.finished ? "The iCloud copy is partly deleted" : "The iCloud copy is deleted",text:erased.words) {
            Text(!erased.finished ? "Nothing on this Mac was changed, and iCloud is off here. Settings offers Delete the Rest."
                                  : "Your accounts stay on this Mac, and iCloud is off here. You can turn it on again at any time, as a new start with a new Recovery Key.")
                .font(.system(size:17)).foregroundColor(Paper.soft).fixedSize(horizontal:false,vertical:true)
        } buttons: {
            BigButton("Done") { model.page = nil }.keyboardShortcut(.defaultAction)
        }
    }
}

// Export: one encrypted file with every account, sealed with a File Password of its own.
@MainActor private struct ExportPage: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        switch model.exportStep {
        case .password: password
        case .ready(let count):
            SettingsPage(title:"Export",text:"Your file is ready: \(count == 1 ? "1 account" : "\(count) accounts"), encrypted with your File Password. Choose where to save it.") {
                Said(model:model)
            } buttons: {
                BigButton("Cancel",kind:.plain) { model.page = nil }
                BigButton("Save the File",symbol:"square.and.arrow.down") { model.exportSave() }.keyboardShortcut(.defaultAction).disabled(model.saving)
            }
        case .saved(let count):
            SettingsPage(title:"Backup verified",text:"\(count == 1 ? "1 account" : "\(count) accounts"). The file was read back and matches. Store the File Password separately.") {
                Said(model:model)
            } buttons: {
                BigButton("Done") { model.page = nil }.keyboardShortcut(.defaultAction)
            }
        }
    }
    private var password: some View {
        SettingsPage(title:"Export",text:"This makes one encrypted file with every account. What is in the Trash is not in it.") {
            VStack(alignment:.leading,spacing:0) {
                GroupField(label:"New File Password",text:$model.fileOne,shown:model.fileShown,first:true)
                Hairline().padding(.leading,16)
                GroupField(label:"The same File Password again",text:$model.fileTwo,shown:model.fileShown)
                Hairline().padding(.leading,16)
                Button { model.fileShown.toggle() } label: {
                    Label(model.fileShown ? "Hide" : "Show",systemImage:model.fileShown ? "eye.slash" : "eye").font(.system(size:17,weight:.semibold)).foregroundColor(Paper.green)
                        .padding(.horizontal,16).frame(minHeight:Paper.button).contentShape(Rectangle())
                }.buttonStyle(.plain).target("Show")
            }.slab()
            Text("\(FileWords.advice) \(FileWords.keep)")
                .font(.system(size:17)).foregroundColor(Paper.soft).fixedSize(horizontal:false,vertical:true)
            Said(model:model)
        } buttons: {
            BigButton("Cancel",kind:.plain) { model.page = nil }
            BigButton("Export",symbol:"lock.doc") { model.exportSeal() }.keyboardShortcut(.defaultAction).disabled(model.fileOne.isEmpty || model.fileTwo.isEmpty)
        }
    }
}

// Import: accounts from a file you exported, added beside the ones here.
@MainActor private struct ImportPage: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        switch model.importStep {
        case .choose:
            SettingsPage(title:"Import",text:"Adds the accounts of a file you exported. \(importWords)") {
                Said(model:model)
            } buttons: {
                BigButton("Cancel",kind:.plain) { model.page = nil }
                BigButton("Choose File",symbol:"doc") { model.chooseImport() }.keyboardShortcut(.defaultAction)
            }
        case .password:
            SettingsPage(title:"Import",text:"Enter the File Password you chose when you exported this file.") {
                GroupField(label:"File Password",text:$model.fileOne,first:true).slab()
                Said(model:model)
            } buttons: {
                BigButton("Cancel",kind:.plain) { model.page = nil }
                BigButton("Import") { model.importWithPassword() }.keyboardShortcut(.defaultAction).disabled(model.fileOne.isEmpty)
            }
        case .confirm(let count):
            SettingsPage(title:"Import \(count == 1 ? "1 account" : "\(count) accounts")?",text:importWords) {
                Said(model:model)
            } buttons: {
                BigButton("Cancel",kind:.plain) { model.page = nil }
                BigButton("Import") { model.importNow() }.keyboardShortcut(.defaultAction)
            }
        case .done(let title,let text):
            SettingsPage(title:title,text:text) {
                Said(model:model)
            } buttons: {
                BigButton("Done") { model.page = nil }.keyboardShortcut(.defaultAction)
            }
        }
    }
}

// The questions. The safe answer is the filled one, and Escape gives it.
@MainActor struct QuestionView: View {
    @ObservedObject var model: SettingsModel
    let question: SettingsQuestion
    var body: some View {
        switch question {
        case .turnOffCloud:
            QuestionPanel(title:CloudAsk.turnOff.title,text:CloudAsk.turnOff.detail,stacked:true) {
                BigButton("Keep the iCloud Copy",kind:.plain) { model.keepCloudCopy() }
                BigButton("Delete the iCloud Copy",kind:.plain) { model.openErase() }
                BigButton("Leave It On") { model.question = nil }.keyboardShortcut(.defaultAction)
            }
        case .turnOffPin: pair(PinSettings.turnOffAsk.title,PinSettings.turnOffAsk.detail,PinSettings.turnOffAsk.yes,safe:"Leave It On") { model.turnOffPin() }
        case .changeKey: pair(CloudAsk.changeKey.title,CloudAsk.changeKey.detail,CloudAsk.changeKey.yes) { model.changeKey() }
        case .startOver: pair(CloudAsk.startOver.title,CloudAsk.startOver.detail,CloudAsk.startOver.yes) { model.startOver() }
        case .deleteRest: pair(CloudAsk.rest.title,CloudAsk.rest.detail,CloudAsk.rest.yes) { model.deleteRest() }
        case .eraseNow: pair(CloudAsk.eraseNow.title,CloudAsk.eraseNow.detail,CloudAsk.eraseNow.yes) { model.eraseNow() }
        case .oldKey(let old):
            QuestionPanel(title:old.title,text:old.text("Mac",now:Date())) {
                BigButton(old.go,kind:.plain) { model.getAccounts(old) }
                BigButton(OldKey.stay) { model.dropOldKey() }.keyboardShortcut(.defaultAction)
            }
        case .removeDevice(let device):
            let ask = CloudAsk.remove(device)
            pair(ask.title,ask.detail,ask.yes,safe:"Keep It") { model.removeDevice(device) }
        case .removeDevicePage(let device):
            pair(DataWords.removeTitle(device),DataWords.removeText(device),"Remove",safe:"Keep It") { model.forgetDevice(device) }
        case .removePerson(let id,let name):
            pair("Remove \(name)?",MacPeopleWords.removeText,"Remove",safe:"Keep") { model.question = nil; model.peoplePage?.remove(id) }
        case .message(let title,let text):
            QuestionPanel(title:title,text:text) {
                BigButton("OK") { model.back() }.keyboardShortcut(.defaultAction)
            }
        }
    }
    private func pair(_ title: String,_ text: String,_ yes: String,safe: String = "Cancel",_ go: @escaping () -> Void) -> some View {
        QuestionPanel(title:title,text:text) {
            BigButton(yes,kind:.plain,action:go)
            BigButton(safe) { model.question = nil }.keyboardShortcut(.defaultAction)
        }
    }
}
