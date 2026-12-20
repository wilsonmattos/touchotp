import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var asksTurnOff = false
    @State private var turningOff = false
    @State private var erasing = false          // Delete the iCloud Copy, from Turn Off
    @State private var inFront = true           // no page of its own is over it
    #if DEBUG
    @State private var demoPage: DemoScreen?
    #endif
    private var canReconnect: Bool { model.cloud.strangers > 0 || model.cloud.problem == CloudWords.split }
    private var version: String { "Version \(AppVersion.shown)" }

    var body: some View {
        @Bindable var model = model
        List {
            Section("Appearance") {
                Picker("Appearance",selection:$model.look) {
                    ForEach(Look.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                VStack(alignment:.leading,spacing:4) {
                    Toggle("Show website icons",isOn:$model.websiteIcons).tint(Theme.fill)
                        .accessibilityHint("Asks an account's own website for its icon.")
                    detail("Asks an account's own website for its icon.").accessibilityHidden(true)
                }
                VStack(alignment:.leading,spacing:4) {
                    Toggle("Hide codes",isOn:$model.hideCodes).tint(Theme.fill)
                        .accessibilityHint("Tap an account to see its code.")
                    detail("Tap an account to see its code.").accessibilityHidden(true)
                }
            }
            if model.hasPin { Section("Unlock") { PinRow() } }
            Section("iCloud Backup & Sync") {
                if model.cloud.on { on } else { off }
            }
            if model.cloud.on {
                Section {
                    Button { asksTurnOff = true } label: {
                        if turningOff { WorkingLabel("Turning off…") } else { Text("Turn Off iCloud…").frame(maxWidth:.infinity,alignment:.leading) }
                    }
                    .disabled(turningOff)
                }
            }
            Section {
                NavigationLink { TrashView().escapeGoesBack() } label: { TrashLabel(count:model.trash.count) }
                    .accessibilityLabel("Trash")
                    .accessibilityValue(TrashWords.count(model.trash.count))
            }
            Section {
                NavigationLink { ExportBackupView() } label: { Label("Export encrypted backup",systemImage:"square.and.arrow.up") }
                NavigationLink { ImportBackupView().escapeGoesBack() } label: { Label("Import encrypted backup",systemImage:"square.and.arrow.down") }
            }
            Section {
                Button {
                    model.sheet = nil           // the codes come next, not the settings
                    model.lock()
                } label: { Label("Lock Now",systemImage:"lock").frame(maxWidth:.infinity,alignment:.leading) }
            }
            Section {
                pageRow("Privacy Policy",symbol:"hand.raised",url:HelpLinks.privacy)
                pageRow("Help",symbol:"questionmark.circle",url:HelpLinks.support)
            } footer: {
                Text("\(version) · © 2026 Rapid Crush, Inc.")
                .multilineTextAlignment(.center)
                .font(.footnote)
                .foregroundStyle(Color.primary.opacity(0.75))
                .frame(maxWidth:.infinity)
                .padding(.vertical,4)
            }
        }
        .environment(\.defaultMinListRowHeight,Metrics.target)
        .listSectionSpacing(8)
        .navigationTitle("Settings")
        .toolbar {
            ToolbarItem(placement:.confirmationAction) { Button { model.sheet = nil } label: { Text("Done").frame(minWidth:Metrics.target,minHeight:Metrics.target) }.tint(Theme.tint).key(.cancelAction,when:inFront && !asksTurnOff) }
        }
        .task { await model.refreshStatus() }
        .onAppear { inFront = true }
        .onDisappear { inFront = false }
        .alert("Turn off iCloud on this \(Device.name)?",isPresented:$asksTurnOff) {
            Button("Keep the iCloud Copy") { turnOff() }
            Button("Delete the iCloud Copy…") { erasing = true }
            Button("Cancel",role:.cancel) {}.takesReturn()
        } message: {
            Text("Your accounts stay on this \(Device.name), and changes here no longer reach your other devices. Keep the iCloud copy for your other devices, or delete it from iCloud. You can turn iCloud on again at any time.")
        }
        .navigationDestination(isPresented:$erasing) { EraseCloudView(rest:false) }
        #if DEBUG
        .navigationDestination(item:$demoPage) { page in
            switch page {
            case .password: BackupPasswordView()
            case .export: ExportBackupView()
            case .restore: ImportBackupView()
            case .erase: EraseCloudView(rest:false)
            case .newKey: NewKeyView(Demo.password)
            case .restPage: EraseCloudView(rest:true)
            case .pinOn: AccessPinView()
            default: EmptyView()
            }
        }
        .task {
            guard let page = Demo.screen, [.password,.export,.restore,.pinOn,.erase,.newKey,.restPage].contains(page), !Self.shownDemo else { return }
            Self.shownDemo = true
            demoPage = page
        }
        .task {
            if Demo.screen == .turnOff, !Self.shownDemo { Self.shownDemo = true; try? await Task.sleep(for:.seconds(0.6)); asksTurnOff = true }
        }
        #endif
    }
    #if DEBUG
    private static var shownDemo = false
    #endif

    @ViewBuilder private var on: some View {
        VStack(alignment:.leading,spacing:4) {
            Text(model.cloud.devices == 1 ? "On for 1 device" : "On for \(model.cloud.devices) devices").font(.body.weight(.semibold))
            if let updated = model.cloud.updated { detail("Updated \(updated.formatted(.relative(presentation:.named)))") }
                else { detail("Not updated yet") }
        }
        .accessibilityElement(children:.combine)
        if let problem = model.cloud.problem {
            ProblemLabel(problem)
            if !canReconnect {
                Button { Task { await model.refresh() } } label: {
                    if model.refreshing { WorkingLabel("Trying again…") } else { Label("Try Again",systemImage:"arrow.clockwise").frame(maxWidth:.infinity,alignment:.leading) }
                }
                .disabled(model.refreshing)
            }
        }
        if model.cloud.strangers > 0 {
            ProblemLabel(model.cloud.strangers == 1 ? "1 file in iCloud uses a different Recovery Key."
                                                    : "\(model.cloud.strangers) files in iCloud use a different Recovery Key.")
        }
        if canReconnect && model.cloud.asks == nil { NavigationLink { ConnectView().escapeGoesBack() } label: { Label("Reconnect",systemImage:"arrow.triangle.2.circlepath.icloud") } }
        NavigationLink { BackupPasswordView().escapeGoesBack() } label: { Label("Show Recovery Key",systemImage:"key") }
        CloudKeyRows()
    }
    @ViewBuilder private var off: some View {
        VStack(alignment:.leading,spacing:2) {
            Text("Off").font(.body.weight(.semibold))
            detail("Encrypted, and shared with your devices.")
        }
        .accessibilityElement(children:.combine)
        CloudGoneRows()
        NavigationLink { ConnectView().escapeGoesBack() } label: { Label("Turn On",systemImage:"icloud") }
    }
    // A page of the website, shown by the browser. Leaving the app locks it, as always.
    private func pageRow(_ title: String,symbol: String,url: URL) -> some View {
        Button { model.openPage(url) } label: {
            HStack {
                Label(title,systemImage:symbol)
                Spacer(minLength:8)
                Image(systemName:"arrow.up.right.square").foregroundStyle(Color.primary.opacity(0.75)).accessibilityHidden(true)
            }
        }
        .accessibilityLabel("\(title), opens in your browser")
    }
    private func detail(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(Color.primary.opacity(0.75)).fixedSize(horizontal:false,vertical:true)
    }
    private func turnOff() {
        turningOff = true
        Task {
            do { try await model.turnOffCloud(); model.say("iCloud is off") }
            catch LockProblem.canceled {}
            catch { model.explain(error,"iCloud could not be turned off") }
            turningOff = false
        }
    }
}
