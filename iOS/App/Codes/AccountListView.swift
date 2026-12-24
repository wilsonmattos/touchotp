import SwiftUI

struct AccountListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.hasRoom) private var hasRoom
    @FocusState private var searching: Bool
    var body: some View {
        @Bindable var model = model
        Group {
            // A locked app has no accounts to show. That is not an empty vault.
            if model.isOpen && model.accounts.isEmpty { empty } else {
                list.searchable(text:$model.query,placement:.navigationBarDrawer(displayMode:.always),prompt:"Search accounts")
                    .searchFocused($searching)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit(of:.search,copyTheOne)
                    .unseenKey("Search",.init("f"),when:model.sheet == nil) { searching = true }
                    .unseenKey("Clear Search",.cancelAction,when:model.sheet == nil && (searching || !model.query.isEmpty)) { model.query = ""; searching = false }
            }
        }
        // The name is in the row of the two buttons, so the codes begin higher up. Bars grow no further than this either.
        .navigationTitle("TouchOTP")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.principal) {
                Text("TouchOTP").font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.7)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge).accessibilityAddTraits(.isHeader)
            }
            ToolbarItem(placement:.topBarLeading) { tool("Settings","gearshape") { model.sheet = .settings }.key(.init(","),when:model.sheet == nil) }
            ToolbarItem(placement:.topBarTrailing) { tool("Add account","plus") { model.sheet = .add(link:nil) }.key(.init("n"),when:model.sheet == nil) }
        }
        #if DEBUG
        .task(id:model.isOpen) { if model.isOpen, Demo.screen == .search { model.query = model.trash.isEmpty ? "no such site" : "willow" } }
        #endif
    }
    // Return, with one account left. With more it would be a guess.
    private func copyTheOne() {
        guard Device.isPad, !model.query.trimmed.isEmpty, model.results.count == 1, let only = model.results.first else { return }
        model.choose(only,beside:hasRoom)
    }
    private func tool(_ title: String,_ symbol: String,_ action: @escaping () -> Void) -> some View {
        Button(action:action) {
            Image(systemName:symbol).font(.system(size:21,weight:.semibold))
                .frame(minWidth:Metrics.target,minHeight:Metrics.target)
                .contentShape(Rectangle())
        }
        .tint(Theme.tint)
        .accessibilityLabel(title)
    }

    private var list: some View {
        let found = model.results
        let searches = !model.query.trimmed.isEmpty, offers = model.offersCloud && !searches
        // In the largest letters the offer fills the whole screen. The codes come first.
        let below = type.isAccessibilitySize
        return List {
            if offers && !below { Section { offer.listRowBackground(card()) } }
            Section {
                ForEach(found) { account in
                    AccountRow(account:account).listRowInsets(EdgeInsets())
                        .listRowBackground(card(chosen:model.path.last == account.id))
                }
            }
            if offers && below { Section { offer.listRowBackground(card()) } }
            if !searches && !model.trash.isEmpty { Section { trash.listRowBackground(card()) } }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(Device.isPad ? .hidden : .automatic)
        .background(Device.isPad ? Color(uiColor:.systemGroupedBackground) : .clear)
        .listSectionSpacing(Metrics.gap)
        .contentMargins(.top,8,for:.scrollContent)
        .scrollDismissesKeyboard(.immediately)
        .refreshable { await refresh() }
        .overlay {
            if found.isEmpty && model.isOpen {
                nothing(inTrash:model.foundInTrash)
            }
        }
    }
    // iPadOS draws a list on the left in gray on gray, and a folded one with white stripes.
    // These are the colors a list has everywhere else.
    private func card(chosen: Bool = false) -> Color? {
        guard Device.isPad else { return nil }
        let plain = Color(uiColor:.secondarySystemGroupedBackground)
        return chosen && hasRoom ? plain.mix(with:Theme.tint,by:0.18) : plain
    }
    // It scrolls, because two buttons in the largest letters do not fit above the keyboard.
    private func nothing(inTrash count: Int) -> some View {
        GeometryReader { space in
            ScrollView {
                EmptyState("No matching accounts",symbol:"magnifyingglass",text:TrashWords.found(count)) {
                    if count > 0 { BigButton("Open Trash",symbol:"trash") { model.sheet = .trash } }
                    BigButton("Clear Search",kind:.plain) { model.query = "" }
                }
                .frame(minHeight:space.size.height)
            }
            .scrollDismissesKeyboard(.immediately)
        }
    }
    private var trash: some View {
        Button { model.sheet = .trash } label: {
            HStack(spacing:12) {
                TrashLabel(count:model.trash.count)
                Image(systemName:"chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.primary.opacity(0.45))
                    .accessibilityHidden(true)
            }
            .frame(minHeight:Metrics.target)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Trash")
        .accessibilityValue(TrashWords.count(model.trash.count))
    }
    // A pull is a question, so it gets an answer when iCloud has a problem. The
    // task of its own finishes even when the list is redrawn in the middle.
    private func refresh() async {
        await Task {
            await model.refresh()
            if model.isOpen, model.cloud.problem != nil { model.say("iCloud has a problem. See Settings.") }
        }.value
    }

    private var offer: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:10) {
                Image(systemName:"icloud").foregroundStyle(Theme.tint).accessibilityHidden(true)
                Text("Keep a copy in iCloud").accessibilityAddTraits(.isHeader)
            }
            .font(.headline)
            Text("If this \(Device.name) is lost, your accounts are lost with it. iCloud keeps them encrypted and shares them with your other devices.")
                .font(.subheadline)
            let buttons = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing:12)) : AnyLayout(HStackLayout(spacing:12))
            buttons {
                BigButton("Turn On") { model.sheet = .connect }
                BigButton("Not Now",kind:.plain) { model.declineCloud() }
            }
        }
        .padding(.vertical,8)
    }

    private var empty: some View {
        ScrollView {
            Group { if model.awaitsAccounts { coming } else { first } }.padding(.top,24).column()
        }
        .scrollBounceBehavior(model.syncing ? .always : .basedOnSize)      // or there is nothing to pull
        .refreshable { await refresh() }
    }
    // Connected, and the other devices' files are not here yet.
    private var coming: some View {
        EmptyState("Getting your accounts…",symbol:"icloud.and.arrow.down",
                   text:"iCloud can take a few minutes. Your accounts appear here by themselves.") {
            trouble
            check("Check Again",.main)
            add(.plain)
            openTrash(.plain)
        }
    }
    // Somebody who just deleted the only account is not new here. The way back comes first.
    private var first: some View {
        let deleted = model.trash.count
        return EmptyState(deleted > 0 ? TrashWords.noneLeft : "Add your first account",symbol:deleted > 0 ? "trash" : "qrcode.viewfinder",
                          text:deleted > 0 ? TrashWords.waiting(deleted) : "Scan the QR code that a website shows when you turn on two-factor sign-in.") {
            openTrash(.main)
            trouble
            add(deleted > 0 ? .plain : .main)
            if model.syncing { check("Check iCloud Again",.plain) }
            else { BigButton("Connect to iCloud",symbol:"icloud",kind:.plain) { model.sheet = .connect } }
        }
    }
    @ViewBuilder private func openTrash(_ kind: BigButton.Kind) -> some View {
        if !model.trash.isEmpty { BigButton("Open Trash",symbol:"trash",kind:kind) { model.sheet = .trash } }
    }
    @ViewBuilder private var trouble: some View {
        if model.syncing, let problem = model.cloud.problem { ProblemLabel(problem) }
    }
    private func check(_ title: String,_ kind: BigButton.Kind) -> some View {
        BigButton(title,symbol:"arrow.clockwise",kind:kind,busy:model.refreshing) { Task { await refresh() } }
    }
    @ViewBuilder private func add(_ kind: BigButton.Kind) -> some View {
        BigButton("Scan QR Code",symbol:"camera",kind:kind) { model.sheet = .add(link:nil) }
        BigPasteButton([.image,.plainText,.url]) { take($0) }
    }
    // What was copied is checked here, so a wrong copy gets its answer at once.
    private func take(_ copied: [NSItemProvider]) {
        Task {
            do {
                let found = try await model.unlessLocked { try await Pasted.setup(in:copied) }
                if model.isOpen, model.sheet == nil { model.sheet = .add(link:found) }
            } catch { model.explain(error,"Nothing to add") }
        }
    }
}
