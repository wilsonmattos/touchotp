import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var asksTurnOff = false
    @State private var turningOff = false
    #if DEBUG
    @State private var demoPage: DemoScreen?
    #endif
    private var canReconnect: Bool { model.cloud.strangers > 0 || model.cloud.problem == CloudWords.split }
    private var version: String { "Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")" }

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
            }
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
                NavigationLink { TrashView() } label: { TrashLabel(count:model.trash.count) }
                    .accessibilityLabel("Trash")
                    .accessibilityValue(TrashWords.count(model.trash.count))
            }
            Section {
                NavigationLink { ExportBackupView() } label: { Label("Export encrypted backup",systemImage:"square.and.arrow.up") }
                NavigationLink { ImportBackupView() } label: { Label("Import encrypted backup",systemImage:"square.and.arrow.down") }
            }
            Section {
                Button {
                    model.sheet = nil           // the codes come next, not the settings
                    model.lock()
                } label: { Label("Lock Now",systemImage:"lock").frame(maxWidth:.infinity,alignment:.leading) }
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
            ToolbarItem(placement:.confirmationAction) { Button { model.sheet = nil } label: { Text("Done").frame(minWidth:Metrics.target,minHeight:Metrics.target) } }
        }
        .task { await model.refreshStatus() }
        .alert("Turn off iCloud on this iPhone?",isPresented:$asksTurnOff) {
            Button("Turn Off") { turnOff() }
            Button("Cancel",role:.cancel) {}
        } message: {
            Text("Your accounts stay on this iPhone. The encrypted files stay in iCloud Drive, but changes here no longer reach your other devices.")
        }
        #if DEBUG
        .navigationDestination(item:$demoPage) { page in
            switch page {
            case .password: BackupPasswordView()
            case .export: ExportBackupView()
            case .restore: ImportBackupView()
            default: EmptyView()
            }
        }
        .task {
            guard let page = Demo.screen, [.password,.export,.restore].contains(page), !Self.shownDemo else { return }
            Self.shownDemo = true
            demoPage = page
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
            ProblemLabel(model.cloud.strangers == 1 ? "1 file in iCloud uses a different backup password."
                                                    : "\(model.cloud.strangers) files in iCloud use a different backup password.")
        }
        if canReconnect { NavigationLink { ConnectView() } label: { Label("Reconnect",systemImage:"arrow.triangle.2.circlepath.icloud") } }
        NavigationLink { BackupPasswordView() } label: { Label("Show Backup Password",systemImage:"key") }
    }
    @ViewBuilder private var off: some View {
        VStack(alignment:.leading,spacing:2) {
            Text("Off").font(.body.weight(.semibold))
            detail("Encrypted, and shared with your devices.")
        }
        .accessibilityElement(children:.combine)
        NavigationLink { ConnectView() } label: { Label("Turn On",systemImage:"icloud") }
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
