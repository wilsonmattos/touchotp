import SwiftUI

// Settings, as in TouchSafe: it covers the whole screen, with the groups Look, Unlock, iCloud, Backup and About, and one
// Done at the bottom. Every page reached from it covers it too; Export and Import take the place of its contents.
// Besides TouchSafe's rows it keeps TouchOTP's own: Show website icons and Hide codes under Look, Lock Now under Unlock,
// the Trash under Backup, and the privacy policy and help under About.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @ScaledMetric(relativeTo:.title3) private var sign: CGFloat = 28
    private var indent: CGFloat { 30+min(sign,62) }        // where the words of a row with a symbol begin
    private var front: Bool { model.settingsPage == nil && model.data.page == nil && model.question == nil }
    private var canReconnect: Bool { model.cloud.strangers > 0 || model.cloud.problem == CloudWords.split }

    var body: some View {
        Group {
            switch model.settingsBackup {
            case .export: ExportBackupView { model.settingsBackup = nil }
            case .restore: ImportBackupView { model.settingsBackup = nil }
            case nil: settings
            }
        }
        .fullScreenCover(item:Binding(get:{ model.settingsPage },set:{ model.settingsPage = $0 })) { page in
            self.page(page)
                .tint(Theme.ofViews)
                .messages(when:!model.showsCover)
        }
        .dataPages()        // Devices and Daily Backups
        .task { await model.refreshStatus() }
        .task { await model.refreshPin() }
        #if DEBUG
        .task { await openDemoPage() }
        #endif
    }

    private var settings: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment:.leading,spacing:0) {
                    Text("Settings").font(.largeTitle.bold()).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader).padding(.top,24)
                    look
                    unlock
                    cloud
                    backup
                    if model.canShare { sharing }
                    about
                }
                .padding(.horizontal,Metrics.gap).padding(.bottom,Metrics.gap)
                .column()
            }
            #if DEBUG
            .task { if Demo.screen == .settingsEnd { try? await Task.sleep(for:.seconds(0.5)); reader.scrollTo("end",anchor:.bottom) } }
            #endif
        }
        .paper()
        .safeAreaInset(edge:.bottom,spacing:0) {
            BottomBar { BigButton("Done") { model.sheet = nil }.key(.cancelAction,when:front) }
        }
        .environment(\.pageLook,true)
    }

    // Look
    @ViewBuilder private var look: some View {
        @Bindable var model = model
        Text("Look").sectionTitle()
        VStack(spacing:0) {
            ForEach(Look.allCases,id:\.self) { look in
                if look != Look.allCases.first { Hairline().padding(.leading,indent) }
                Button { model.look = look } label: { lookRow(look) }
                    .buttonStyle(SlabRowStyle())
                    .accessibilityLabel(look.rawValue)
                    .accessibilityAddTraits(model.look == look ? .isSelected : [])
            }
        }
        .slab()
        VStack(spacing:0) {
            choice("Show website icons",detail:"Asks an account's own website for its icon.",symbol:"globe",isOn:$model.websiteIcons)
            Hairline().padding(.leading,indent)
            choice("Hide codes",detail:"Tap an account to see its code.",symbol:"eye.slash",isOn:$model.hideCodes)
        }
        .slab()
        .padding(.top,12)
    }
    private func lookRow(_ look: Look) -> some View {
        HStack(spacing:14) {
            Image(systemName:look.symbol).font(.title3.weight(.medium)).foregroundStyle(Theme.tint).frame(width:min(sign,62))
            Text(look.rawValue).font(.title3).foregroundStyle(Theme.ink).frame(maxWidth:.infinity,alignment:.leading)
            if model.look == look { Image(systemName:"checkmark").font(.title3.weight(.semibold)).foregroundStyle(Theme.tint) }
        }
        .padding(.horizontal,16).padding(.vertical,10).frame(minHeight:Metrics.button)
    }
    private func choice(_ title: String,detail: String,symbol: String,isOn: Binding<Bool>) -> some View {
        Toggle(isOn:isOn) {
            HStack(spacing:14) {
                Image(systemName:symbol).font(.title3.weight(.medium)).foregroundStyle(Theme.tint).frame(width:min(sign,62)).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:2) {
                    Text(title).font(.title3).foregroundStyle(Theme.ink)
                    Text(detail).font(.body).foregroundStyle(Theme.soft)
                }
                .fixedSize(horizontal:false,vertical:true)
            }
        }
        .tint(Theme.fill)
        .padding(.horizontal,16).padding(.vertical,10).frame(minHeight:Metrics.row)
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }

    // Unlock
    @ViewBuilder private var unlock: some View {
        Text("Unlock").sectionTitle()
        VStack(spacing:0) {
            if model.hasPin {
                SettingsRow("Access PIN",detail:model.pin.state.isOn ? "On" : "Off",symbol:"circle.grid.3x3") { model.settingsPage = .pin }
                Hairline().padding(.leading,indent)
            }
            SettingsRow("Lock Now",symbol:"lock",end:nil) {
                model.sheet = nil           // the codes come next, not the settings
                model.lock()
            }
        }
        .slab()
    }

    // iCloud
    @ViewBuilder private var cloud: some View {
        Text("iCloud").sectionTitle()
        VStack(alignment:.leading,spacing:0) {
            if model.cloud.on { cloudOn } else { cloudOff }
        }
        .slab()
    }
    @ViewBuilder private var cloudOn: some View {
        let cloud = model.cloud
        VStack(alignment:.leading,spacing:4) {
            Text(cloud.problem == nil && cloud.strangers == 0 ? "iCloud is on" : "iCloud needs a moment").font(.title3.weight(.semibold)).foregroundStyle(Theme.ink)
            if let problem = cloud.problem { Text(problem).font(.body).foregroundStyle(Theme.ink) }
            if cloud.strangers > 0 {
                Text(cloud.strangers == 1 ? "1 file in iCloud uses a different Recovery Key." : "\(cloud.strangers) files in iCloud use a different Recovery Key.")
                    .font(.body).foregroundStyle(Theme.ink)
            }
            if cloud.asks == "both" { Text(CloudText.both).font(.body).foregroundStyle(Theme.ink) }
            Text(received(cloud)).font(.body).foregroundStyle(Theme.soft)
        }
        .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading).padding(16)
        .accessibilityElement(children:.combine)
        if cloud.problem != nil && !canReconnect {
            line(model.refreshing ? "Trying Again…" : "Try Again") { Task { await model.refresh() } }.disabled(model.refreshing)
        }
        if canReconnect && cloud.asks == nil { line("Reconnect",detail:"Connect with the Recovery Key of your other devices") { model.settingsPage = .connect } }
        if let asks = cloud.asks, asks != "both" {
            line("Enter New Recovery Key",detail:asks == "over" ? "TouchOTP was started over on another device" : "It was changed on another device") { model.settingsPage = .connect }
        }
        line("Recovery Key") { model.settingsPage = .recoveryKey }
        line("Devices") { model.openDevices() }
        line("Daily Backups") { model.openDailyBackups() }
        line("Turn Off iCloud") { askTurnOff() }
    }
    @ViewBuilder private var cloudOff: some View {
        let cloud = model.cloud
        Text(offWords(cloud)).font(.body).foregroundStyle(cloud.gone || cloud.erasing ? Theme.ink : Theme.soft)
            .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading).padding(16)
        if cloud.erasing { BigButton("Delete the Rest",symbol:"trash",kind:.plain) { model.settingsPage = .eraseRest }.padding([.horizontal,.bottom],16) }
        BigButton("Turn On",symbol:"icloud") { model.settingsPage = .connect }.padding([.horizontal,.bottom],16)
    }
    private func offWords(_ cloud: CloudStatus) -> String {
        if cloud.erasing { return "Deleting the iCloud copy did not finish, and part of it is still in iCloud. Nothing on this \(Device.name) was changed." }
        if cloud.gone { return "The iCloud copy was deleted, on another device or in your iCloud settings, so iCloud was turned off here. Your accounts here are kept. Turn On begins a new iCloud copy with a new Recovery Key." }
        return "Your accounts are only on this \(Device.name). With iCloud they are on all your devices, encrypted, and safe when this one is lost."
    }
    private func received(_ cloud: CloudStatus) -> String {
        let devices = cloud.devices == 1 ? "On for 1 device." : "On for \(cloud.devices) devices."
        guard let updated = cloud.updated else { return devices+" Not updated yet." }
        return devices+" Updated \(updated.formatted(.relative(presentation:.named)))."
    }
    @ViewBuilder private func line(_ title: String,detail: String? = nil,_ action: @escaping () -> Void) -> some View {
        Hairline().padding(.leading,16)
        SettingsRow(title,detail:detail,action:action)
    }
    private func askTurnOff() {
        model.question = Question("Turn off iCloud on this \(Device.name)?",
            "Your accounts stay on this \(Device.name), and changes here no longer reach your other devices. Keep the iCloud copy for your other devices, or delete it from iCloud. You can turn iCloud on again at any time.",
            stay:"Leave It On",
            .init(title:"Keep the iCloud Copy") { [model] in
                Task {
                    do { try await model.turnOffCloud(); model.say("iCloud is off") }
                    catch LockProblem.canceled {}
                    catch { model.explain(error,"iCloud could not be turned off") }
                }
            },
            .init(title:"Delete the iCloud Copy") { [model] in model.settingsPage = .erase })
    }

    // Backup
    @ViewBuilder private var backup: some View {
        Text("Backup").sectionTitle()
        VStack(spacing:0) {
            SettingsRow("Export",detail:"One encrypted file with all your accounts",symbol:"square.and.arrow.up") { model.settingsBackup = .export }
            Hairline().padding(.leading,indent)
            SettingsRow("Import",detail:"From a file you exported",symbol:"square.and.arrow.down") { model.settingsBackup = .restore }
            Hairline().padding(.leading,indent)
            SettingsRow("Trash",detail:TrashWords.count(model.trash.count),symbol:"trash") { model.settingsPage = .trash }
        }
        .slab()
    }

    // Sharing
    @ViewBuilder private var sharing: some View {
        Text("Sharing").sectionTitle()
        VStack(spacing:0) {
            SettingsRow("People",detail:"Share an account with someone",symbol:"person.2") { model.openPeople() }
        }
        .slab()
    }

    // About
    @ViewBuilder private var about: some View {
        Text("About").sectionTitle()
        VStack(spacing:0) {
            HStack(spacing:14) {
                AppMark(size:52)
                VStack(alignment:.leading,spacing:2) {
                    Text("TouchOTP").font(.title3.weight(.semibold)).foregroundStyle(Theme.ink)
                    Text("Version \(AppVersion.shown)").font(.body).foregroundStyle(Theme.soft)
                }
                Spacer(minLength:0)
            }
            .padding(16)
            .accessibilityElement(children:.combine)
            // Pages of the website, shown by the browser. Leaving the app locks it, as always.
            Hairline().padding(.leading,indent)
            SettingsRow("Privacy Policy",symbol:"hand.raised",end:"arrow.up.right.square") { model.openPage(HelpLinks.privacy) }
                .accessibilityHint("Opens in your browser")
            Hairline().padding(.leading,indent)
            SettingsRow("Help",symbol:"questionmark.circle",end:"arrow.up.right.square") { model.openPage(HelpLinks.support) }
                .accessibilityHint("Opens in your browser")
        }
        .slab()
        Text("© 2026 Rapid Crush, Inc.").font(.footnote).foregroundStyle(Theme.soft)
            .frame(maxWidth:.infinity).padding(.top,14).padding(.bottom,12).id("end")
    }

    // The pages over Settings. Each closes back to Settings.
    @ViewBuilder private func page(_ page: SettingsPage) -> some View {
        let close = { model.settingsPage = nil }
        switch page {
        case .connect: ConnectView(close:close)
        case .recoveryKey: RecoveryKeyView(close:close).onDisappear { model.newKey = nil }
        case .pin: AccessPinView(close:close)
        case .erase: EraseCloudView(rest:false,close:close)
        case .eraseRest: EraseCloudView(rest:true,close:close)
        case .trash: NavigationStack { TrashView(close:close) }        // its title bar, as from the list
        case .people: PeopleView()
        }
    }

    #if DEBUG
    private static var shownDemo = false
    // For pictures of one page.
    private func openDemoPage() async {
        guard let screen = Demo.screen, !Self.shownDemo else { return }
        Self.shownDemo = true
        switch screen {
        case .password, .keyShown, .changeKey: model.settingsPage = .recoveryKey
        case .newKey: model.showMadeKey(Demo.password)
        case .export, .exportReady: model.settingsBackup = .export
        case .restore: model.settingsBackup = .restore
        case .pinOn: model.settingsPage = .pin
        case .erase: model.settingsPage = .erase
        case .restPage: model.settingsPage = .eraseRest
        case .turnOff: try? await Task.sleep(for:.seconds(0.6)); askTurnOff()
        case .devices: try? await Task.sleep(for:.seconds(0.6)); model.openDevices()
        case .people, .person, .addPerson, .myCode, .scanCode, .sendCard, .yourName:
            try? await Task.sleep(for:.seconds(0.6)); model.openPeople()
            try? await Task.sleep(for:.seconds(0.4))
            switch screen {
            case .person: if let first = model.people.book.list.first { model.go(.person(first.id)) }
            case .addPerson: model.go(.add)
            case .myCode: model.go(.showCode)
            case .scanCode: model.go(.scan)
            case .sendCard: model.go(.sendCard)
            case .yourName: model.go(.name)
            default: break
            }
        case .dailyBackups: try? await Task.sleep(for:.seconds(0.6)); model.openDailyBackups()
        default: break
        }
    }
    #endif
}

private extension Look {
    var symbol: String { switch self { case .system: return "circle.lefthalf.filled"; case .light: return "sun.max"; case .dark: return "moon" } }
}
