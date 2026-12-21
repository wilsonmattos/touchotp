import SwiftUI

// The Devices and Daily Backups pages, full screen over Settings in the look of every Settings page (Pages.swift): a large
// title, white groups on the gray ground, and the buttons at the bottom. Settings shows them with .dataPages() and opens
// them with model.openDevices() and model.openDailyBackups(). What they do is in AppModel, at the end of AppModel.swift.

extension View {
    // Once, on Settings: each page covers it until its Done, and a lock closes it.
    func dataPages() -> some View { modifier(DataPagesCover()) }
}

private struct DataPagesCover: ViewModifier {
    @Environment(AppModel.self) private var model
    func body(content: Content) -> some View {
        @Bindable var desk = model.data
        content.fullScreenCover(item:$desk.page) { page in
            Group {
                switch page {
                case .devices: DevicesView()
                case .dailyBackups: DailyBackupsView()
                }
            }
            .tint(Theme.ofViews)
            .messages(when:!model.showsCover)
        }
    }
}

// Every device in iCloud. This one can be renamed, and the name reaches the others in its own file. Another one can be
// removed, after Face ID or Touch ID and a question; this one turns iCloud off instead.
struct DevicesView: View {
    @Environment(AppModel.self) private var model
    @State private var renaming = false
    @State private var typed = ""
    @FocusState private var typing: Bool
    private var desk: DataDesk { model.data }
    var body: some View {
        FullPage("Devices") {
            Text(DataWords.devicesNote).pageWords()
            if desk.devices.isEmpty && desk.loading { WorkingLabel("Looking at your devices in iCloud…").font(.title3).foregroundStyle(Theme.soft) }
            ForEach(desk.devices) { device in card(device) }
            if let problem = desk.problem { ProblemLabel(problem) }
        } buttons: {
            if renaming {
                BigButton("Cancel",kind:.plain) { (renaming,typing,desk.problem) = (false,false,nil) }.disabled(desk.working).key(.cancelAction)
                BigButton("Save",symbol:"checkmark",busy:desk.working) { save() }.disabled(DeviceName.tidy(typed) == nil)
            } else {
                BigButton("Done") { model.closeData() }.key(.cancelAction,when:desk.removing == nil)
            }
        }
        // The question of Remove, as every question of Settings: at the bottom over the dimmed page, Keep It the strong answer.
        .overlay {
            if let device = desk.removing {
                Panel(question:Question(DataWords.removeTitle(device),DataWords.removeText(device),stay:"Keep It",onStay:{ [model] in model.keepDevice() },
                                        .init(title:"Remove") { [model] in Task { await model.removeChosen(device) } }))
            }
        }
        .task { if desk.devices.isEmpty { await model.reloadData() } }
    }
    @ViewBuilder private func card(_ device: CloudDevice) -> some View {
        VStack(alignment:.leading,spacing:12) {
            if device.isThis && renaming { field } else {
                VStack(alignment:.leading,spacing:2) {
                    Text(device.shownName).font(.title3.weight(.semibold)).fixedSize(horizontal:false,vertical:true)
                    Text(device.isThis ? "This device" : DataWords.seen(device,on:Device.name)).font(.body).foregroundStyle(Theme.soft)
                }
                .accessibilityElement(children:.combine)
            }
            if device.isThis {
                if !renaming {
                    BigButton("Rename",symbol:"pencil",kind:.plain) { (typed,renaming,typing) = (device.shownName,true,true) }
                        .accessibilityLabel("Rename \(device.shownName)")
                    Text(DataWords.stop(Device.name)).font(.body).foregroundStyle(Theme.soft).fixedSize(horizontal:false,vertical:true)
                }
            } else {
                BigButton("Remove",kind:.plain) { Task { await model.askRemove(device) } }
                    .disabled(desk.working || renaming)
                    .accessibilityLabel("Remove \(device.shownName)")
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .padding(16)
        .slab()
    }
    private var field: some View {
        VStack(alignment:.leading,spacing:6) {
            Text("Name of this \(Device.name)").font(.body.weight(.semibold)).foregroundStyle(Theme.soft)
            TextField("",text:$typed,prompt:Text("Name").foregroundStyle(Theme.soft))
                .textFieldStyle(.plain).font(.title3).foregroundStyle(Theme.ink)
                .autocorrectionDisabled().textInputAutocapitalization(.words).submitLabel(.done).onSubmit(save)
                .focused($typing)
                .onChange(of:typed) { if typed.count > DeviceName.longest { typed = String(typed.prefix(DeviceName.longest)) } }
                .padding(.horizontal,16).frame(minHeight:Metrics.button)
                .background(Theme.raised,in:RoundedRectangle(cornerRadius:Metrics.corner,style:.continuous))
                .overlay(RoundedRectangle(cornerRadius:Metrics.corner,style:.continuous).strokeBorder(Theme.hairline,lineWidth:1))
                .accessibilityLabel("Name of this \(Device.name)")
            Text(DataWords.renamedNote).font(.body).foregroundStyle(Theme.soft).fixedSize(horizontal:false,vertical:true)
        }
    }
    private func save() {
        guard renaming, !desk.working else { return }
        Task { if await model.renameDevice(typed) { (renaming,typing) = (false,false) } }
    }
}

// This device's daily backups by day, the newest first. A day shows by name what it has and the list does not; a touch
// puts that account back as an import would.
struct DailyBackupsView: View {
    @Environment(AppModel.self) private var model
    private var desk: DataDesk { model.data }
    var body: some View {
        FullPage(desk.day?.shown ?? "Daily Backups") {
            Text(desk.day == nil ? DataWords.backupsNote : DataWords.dayNote).pageWords()
            if let problem = desk.problem { ProblemLabel(problem) }
            if desk.day != nil {
                if desk.missing.isEmpty { Text(DataWords.allThere).font(.title3) } else {
                    rows(desk.missing.map { ($0.id.uuidString,$0.site,$0.username) }) { id in
                        if let account = desk.missing.first(where:{ $0.id.uuidString == id }) { Task { await model.takeBack(account) } }
                    }
                }
            } else if desk.copies.isEmpty {
                if desk.loading { WorkingLabel("Looking for daily backups in iCloud…").font(.title3).foregroundStyle(Theme.soft) }
                else { Text(DataWords.noCopies).font(.title3) }
            } else {
                rows(desk.copies.map { ($0.id,$0.shown,nil) }) { id in
                    if let copy = desk.copies.first(where:{ $0.id == id }) { Task { await model.openDay(copy) } }
                }
            }
        } buttons: {
            if desk.day != nil { BigButton("Back",kind:.plain) { model.closeDay() }.key(.cancelAction) }
            BigButton("Done",busy:desk.working) { model.closeData() }.key(.cancelAction,when:desk.day == nil)
        }
        .disabled(desk.working)
        .task { if desk.copies.isEmpty { await model.reloadData() } }
    }
    // Rows in one group, a line between them, each with an arrow.
    private func rows(_ rows: [(id: String,title: String,detail: String?)],_ action: @escaping (String) -> Void) -> some View {
        VStack(spacing:0) {
            ForEach(rows,id:\.id) { row in
                if row.id != rows.first?.id { Hairline().padding(.leading,16) }
                SettingsRow(row.title,detail:row.detail.flatMap { $0.isEmpty ? nil : $0 }) { action(row.id) }
            }
        }
        .slab()
    }
}
