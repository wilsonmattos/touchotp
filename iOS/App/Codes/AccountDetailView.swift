import SwiftUI

struct AccountDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.hasRoom) private var hasRoom
    @State private var last: Account?           // what stays in view while its deletion is saved
    @State private var removing = false
    @State private var askedToRemove = false
    @State private var askedToShow = false
    let id: UUID
    private var account: Account? { model.account(id) ?? (removing ? last : nil) }
    var body: some View {
        ScrollView {
            if let account = account { page(account) }
        }
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        .background(Color(uiColor:.systemGroupedBackground).ignoresSafeArea())
        .onChange(of:model.account(id),initial:true) { _,now in if let now = now { last = now } }
        // A lock also empties the list, so only an open app can tell.
        .onChange(of:model.isOpen && model.account(id) == nil,initial:true) { _,gone in if gone && !removing { leave() } }
        .onChange(of:model.isOpen) { _,open in if !open { askedToRemove = false; askedToShow = false } }
        .alert("Show setup QR for 30 seconds?",isPresented:$askedToShow) {
            Button("Cancel",role:.cancel) {}.takesReturn()
            Button("Show") { if let account = model.account(id) { Task { await model.showSetupQR(account) } } }
        } message: {
            Text("Anyone who scans or photographs it can make your codes from then on. Stop screen sharing first.")
        }
        .alert("Delete \(last?.site ?? "account")?",isPresented:$askedToRemove) {
            Button("Cancel",role:.cancel) {}.takesReturn()
            Button("Delete") { remove() }
        } message: {
            if let account = last { Text(removalText(account,syncing:model.syncing)) }
        }
        #if DEBUG
        .task {
            guard Demo.screen == .remove else { return }
            try? await Task.sleep(for:.seconds(0.8))        // an alert is lost while the page slides in
            askedToRemove = model.account(id) != nil
        }
        #endif
    }
    private func page(_ account: Account) -> some View {
        VStack(spacing:Metrics.gap) {
            VStack(spacing:6) {
                AccountIcon(account,size:64).padding(.bottom,4)
                Text(account.site).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                if !account.username.trimmed.isEmpty { Text(account.username).font(.body).foregroundStyle(Color.primary.opacity(0.75)) }
            }
            .multilineTextAlignment(.center)
            LiveCode(account.token) { code,left in
                VStack(spacing:12) {
                    LargeCode(code,size:hasRoom ? 80 : 58)
                    Countdown(left:left,period:account.token.period,size:40)
                }
            }
            .padding(.vertical,8)
            BigButton(model.copied == id ? "Copied" : "Copy code",symbol:model.copied == id ? "checkmark" : "doc.on.doc") { model.copyCode(account) }
            facts(account)
            BigButton("Edit",symbol:"pencil",kind:.plain) { model.sheet = .edit(id) }
            BigButton("Show setup QR",symbol:"qrcode",kind:.plain) { askedToShow = true }
            if model.canShare { BigButton("Share via TouchOTP",symbol:"person.line.dotted.person",kind:.plain) { model.startShare(account) } }
            // Far from everything used often.
            BigButton("Delete account",symbol:"trash",kind:.plain,busy:removing) { askedToRemove = true }
                .padding(.top,56)
        }
        .padding(Metrics.gap)
        .column()
    }
    @ViewBuilder private func facts(_ account: Account) -> some View {
        let all = [("Website",account.url),("Login address",account.customLoginURL ?? ""),("Tags",account.tags),("Notes",account.notes)]
            .filter { !$0.1.trimmed.isEmpty }
        if !all.isEmpty {
            VStack(alignment:.leading,spacing:0) {
                ForEach(all,id:\.0) { name,value in
                    if name != all[0].0 { Divider().padding(.leading,Metrics.gap) }
                    VStack(alignment:.leading,spacing:2) {
                        Text(name).font(.subheadline).foregroundStyle(Color.primary.opacity(0.75))
                        Text(value).font(.body).textSelection(.enabled)
                    }
                    .accessibilityElement(children:.combine)
                    .padding(.horizontal,Metrics.gap)
                    .padding(.vertical,12)
                }
            }
            .frame(maxWidth:.infinity,alignment:.leading)
            .background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:Metrics.corner,style:.continuous))
        }
    }

    private func remove() {
        guard let account = model.account(id), !removing else { return }
        removing = true
        Task {
            do {
                try await model.remove(account)
                model.path.removeAll { $0 == id }
            } catch {
                removing = false
                model.explain(error,"\(account.site) was not deleted")
            }
        }
    }
    private func leave() {
        askedToRemove = false
        askedToShow = false
        model.path.removeAll { $0 == id }
        if model.sheet == .edit(id) { return }      // the form says it itself
        model.notice = Notice(title:last?.site ?? "Account deleted",text:deletedElsewhere(inTrash:model.trash.contains { $0.id == id }))
    }
}

// Larger than any text style, for reading from an arm's length.
private struct LargeCode: View {
    @ScaledMetric private var size: CGFloat
    let code: String
    init(_ code: String,size: CGFloat) { self.code = code; _size = ScaledMetric(wrappedValue:size,relativeTo:.largeTitle) }
    var body: some View {
        Text(grouped(code))
            .font(.system(size:size,weight:.semibold,design:.monospaced))
            .lineLimit(1)
            .minimumScaleFactor(0.3)        // a smaller code is readable, a cut one is useless
            .accessibilityLabel(spoken(code))
    }
}
