import AppKit
import SwiftUI

// The Mac's Devices and Daily Backups pages, opened from Settings with showDevices() and showDailyBackups(). They open
// inside the Settings window in place of its list, as its other pages do, in the same look (SettingsLook.swift).
// The vault Settings holds open covers the visit (SettingsModel.vault); the names in the other devices' files and the daily copies can
// only be read with its Recovery Key. The file work is in Cloud.swift, the same as on the iPhone. Design/SYNC.md,
// "Devices and daily backups".

@MainActor func showDevices() {
    guard let settings = SettingsWindow.model else { return }
    settings.act {
        let model = DevicesModel(try settings.vault(for:.devices))
        settings.page = .devices
        settings.devicesPage = model
    }
}

@MainActor func showDailyBackups() {
    guard let settings = SettingsWindow.model else { return }
    settings.act {
        let model = BackupsModel(try settings.vault(for:.dailyBackups))
        settings.page = .dailyBackups
        settings.backupsPage = model
    }
}

extension SettingsModel {
    // Remove, after its question on the Devices page.
    func forgetDevice(_ device: CloudDevice) {
        question = nil
        act { _ = try self.vault(for:.removeDevice); self.devicesPage?.remove(device) }
    }
}

@MainActor final class DevicesModel: ObservableObject {
    @Published private(set) var devices: [CloudDevice] = []
    @Published var renaming = false
    @Published var typed = "" { didSet { if typed.count > DeviceName.longest { typed = String(typed.prefix(DeviceName.longest)) } } }
    @Published private(set) var problem: String?
    private(set) var session: Session
    init(_ session: Session) {
        self.session = session
        reload()
    }
    // This Mac first, with the name it sends, then every other device that has a file in iCloud.
    func reload() {
        guard let state = session.sync else { devices = []; problem = "iCloud is off on this Mac."; return }
        _ = Cloud.prepare()
        let this = CloudDevice(file:SyncFolder.name(state.device),changed:nil,name:state.name ?? DeviceName.standard,isThis:true)
        devices = [this]+Cloud.devices(state)
    }
    func startRename() { (typed,renaming,problem) = (devices.first?.shownName ?? "",true,nil) }
    func cancelRename() { (renaming,problem) = (false,nil) }
    func save() {
        guard renaming else { return }
        do {
            session = try session.renamed(typed)
            (renaming,problem) = (false,nil)
            reload()
        } catch { problem = error.localizedDescription }
    }
    // The same removal as in Delete the iCloud Copy: its file and its daily copies go from iCloud (Cloud.remove).
    // The page asks first; Keep It is the answer Return and Escape give.
    func remove(_ device: CloudDevice) {
        guard !device.isThis else { return }
        do { try Cloud.remove(device); problem = nil } catch { problem = error.localizedDescription }
        reload()
    }
}

@MainActor final class BackupsModel: ObservableObject {
    @Published private(set) var copies: [DailyCopy] = []
    @Published private(set) var day: DailyCopy?
    @Published private(set) var missing: [Account] = []     // without setup keys, see DailyCopy.missing
    @Published private(set) var problem: String?
    @Published private(set) var said = ""
    private(set) var session: Session
    init(_ session: Session) {
        self.session = session
        if let state = session.sync { copies = Cloud.copies(state) } else { problem = "iCloud is off on this Mac." }
    }
    func open(_ copy: DailyCopy) {
        guard let state = session.sync else { return }
        do {
            let all = try Cloud.accounts(in:copy,state)
            (day,missing,problem,said) = (copy,DailyCopy.missing(all,from:session.accounts),nil,"")
        } catch { problem = error.localizedDescription }
    }
    func back() { (day,missing,problem,said) = (nil,[],nil,"") }
    // As an import adds it: with its key, never twice, and out of the Trash if it was there.
    func takeBack(_ shown: Account) {
        guard let copy = day, let state = session.sync else { return }
        // The next row moves up under the pointer. A double click must not bring that one back too.
        if let click = NSApp.currentEvent, click.type == .leftMouseUp, click.clickCount > 1 { return }
        do {
            let all = try Cloud.accounts(in:copy,state)
            guard let account = all.first(where:{ $0.id == shown.id }) else { throw Problem("This account is not in this backup anymore. Nothing was changed.") }
            let had = session.accounts.contains { $0.token.key == account.token.key }
            if !had { session = try session.saving(merge([account],into:session.accounts)) }
            missing = DailyCopy.missing(all,from:session.accounts)
            said = had ? "\(account.site) is already in your list" : "\(account.site) is back in your list"
            problem = nil
            if let window = SettingsWindow.window {
                NSAccessibility.post(element:window,notification:.announcementRequested,userInfo:[.announcement:said,.priority:NSAccessibilityPriorityLevel.high.rawValue])
            }
        } catch { problem = error.localizedDescription }
    }
}

// Devices: this Mac with Rename, every other device with Remove after a question.
@MainActor struct DevicesPage: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var devices: DevicesModel
    var body: some View {
        SettingsPage(title:"Devices",text:DataWords.devicesNote) {
            ForEach(devices.devices) { device in card(device) }
            if let problem = devices.problem { ProblemLabel(problem) }
        } buttons: {
            if devices.renaming {
                BigButton("Cancel",kind:.plain) { devices.cancelRename() }
                BigButton("Save") { devices.save() }.keyboardShortcut(.defaultAction).disabled(DeviceName.tidy(devices.typed) == nil)
            } else {
                BigButton("Done") { model.page = nil }.keyboardShortcut(.defaultAction)
            }
        }
    }
    @ViewBuilder private func card(_ device: CloudDevice) -> some View {
        VStack(alignment:.leading,spacing:12) {
            if device.isThis && devices.renaming {
                GroupField(label:"Name of this Mac",text:$devices.typed,secret:false,first:true)
                    .background(Paper.ground,in:RoundedRectangle(cornerRadius:12,style:.continuous))
                Text(DataWords.renamedNote).font(.system(size:15)).foregroundColor(Paper.soft).fixedSize(horizontal:false,vertical:true)
            } else {
                VStack(alignment:.leading,spacing:2) {
                    Text(device.shownName).font(.system(size:17,weight:.semibold)).foregroundColor(Paper.ink)
                    Text(device.isThis ? "This device" : DataWords.seen(device,on:"Mac")).font(.system(size:15)).foregroundColor(Paper.soft)
                }
                .accessibilityElement(children:.combine)
                if device.isThis {
                    BigButton("Rename",symbol:"pencil",kind:.plain) { devices.startRename() }.accessibilityLabel("Rename \(device.shownName)")
                    Text(DataWords.stop("Mac")).font(.system(size:15)).foregroundColor(Paper.soft).fixedSize(horizontal:false,vertical:true)
                } else {
                    BigButton("Remove",kind:.plain) { model.question = .removeDevicePage(device) }
                        .disabled(devices.renaming).accessibilityLabel("Remove \(device.shownName)")
                }
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .padding(16).slab()
    }
}

// Daily Backups: the days, then the accounts of one day that are not in the list, each brought back with a click.
@MainActor struct DailyBackupsPage: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var backups: BackupsModel
    var body: some View {
        if let day = backups.day {
            SettingsPage(title:day.shown,text:"Click an account to put it back into your list.") {         // DataWords.dayNote says Touch, for the iPhone
                if let problem = backups.problem { ProblemLabel(problem) }
                if backups.missing.isEmpty { Text(DataWords.allThere).font(.system(size:17)).foregroundColor(Paper.ink) } else {
                    rows(backups.missing.map { ($0.id.uuidString,$0.site,$0.username) }) { id in
                        if let account = backups.missing.first(where:{ $0.id.uuidString == id }) { backups.takeBack(account) }
                    }
                }
                if !backups.said.isEmpty {
                    Label(backups.said,systemImage:"checkmark.circle").font(.system(size:15)).foregroundColor(Paper.ink).fixedSize(horizontal:false,vertical:true)
                }
            } buttons: {
                BigButton("Back",kind:.plain) { backups.back() }
                BigButton("Done") { model.page = nil }.keyboardShortcut(.defaultAction)
            }
        } else {
            SettingsPage(title:"Daily Backups",text:DataWords.backupsNote) {
                if let problem = backups.problem { ProblemLabel(problem) }
                if backups.copies.isEmpty { Text(DataWords.noCopies).font(.system(size:17)).foregroundColor(Paper.ink) } else {
                    rows(backups.copies.map { ($0.id,$0.shown,nil) }) { id in
                        if let copy = backups.copies.first(where:{ $0.id == id }) { backups.open(copy) }
                    }
                }
            } buttons: {
                BigButton("Done") { model.page = nil }.keyboardShortcut(.defaultAction)
            }
        }
    }
    // Rows in one group with hairlines between them, each leading on with a chevron.
    private func rows(_ rows: [(id: String,title: String,detail: String?)],_ action: @escaping (String) -> Void) -> some View {
        VStack(spacing:0) {
            ForEach(rows,id:\.id) { row in
                if row.id != rows.first?.id { Hairline().padding(.leading,16) }
                PageRow(title:row.title,detail:row.detail.flatMap { $0.isEmpty ? nil : $0 }) { action(row.id) }
            }
        }.slab()
    }
}
