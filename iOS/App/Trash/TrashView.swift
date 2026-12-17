import SwiftUI

// Accounts that were deleted in the last 30 days. One tap puts one back. The app
// is open, so nothing here asks for Face ID again, and no code can be shown: a
// TrashItem has no setup key.
struct TrashView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var type
    @State private var question: TrashQuestion?     // stays while its alert moves away
    @State private var asks = false
    @State private var askedAt = Date.distantPast
    @State private var working: UUID?
    @State private var erasing: TrashQuestion?
    @State private var resting = false
    var isSheet = false         // from the codes list. In Settings it is a page with a way back
    var body: some View {
        ScrollView {
            // A locked app has nothing to show. That is not an empty trash.
            if model.isOpen { if model.trash.isEmpty { empty } else { list } }
        }
        .frame(maxWidth:.infinity)
        .background(Color(uiColor:.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("Trash")
        .navigationBarTitleDisplayMode(.inline)
        // Down here, because a button in the title bar takes touches on 44 points at most.
        .safeAreaInset(edge:.bottom,spacing:0) {
            if isSheet {
                BigButton("Done",kind:.plain) { model.sheet = nil }.key(.cancelAction,when:!asks)
                    .padding(.horizontal,Metrics.gap).padding(.vertical,12)
                    .background(Color(uiColor:.systemGroupedBackground))
            }
        }
        .alert(question?.title ?? "",isPresented:$asks,presenting:question) { shown in
            Button("Cancel",role:.cancel) {}.takesReturn()
            Button(shown.button) { erase(shown) }
        } message: { Text($0.text(syncing:model.syncing)) }
        .onChange(of:model.isOpen) { _,open in if !open { asks = false } }
        // Put back or deleted on another device while the question was open.
        .onChange(of:model.trash) { _,now in
            if let items = question?.items, !now.contains(where:{ each in items.contains { $0.id == each.id } }) { asks = false }
        }
    }
    private var empty: some View {
        EmptyState(TrashWords.empty,symbol:"trash",text:TrashWords.emptyText) {}.padding(.top,24)
    }
    private var list: some View {
        VStack(spacing:Metrics.gap) {
            Text(TrashWords.about).font(.body).foregroundStyle(Color.primary.opacity(0.75))
                .fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:.infinity,alignment:.leading)
                .padding(.horizontal,4)
            ForEach(model.trash) { card($0) }
            // Far from everything used often.
            BigButton("Empty Trash",symbol:"trash",kind:.plain,busy:emptying) { ask(.all(model.trash)) }
                .padding(.top,56)
        }
        .padding(Metrics.gap)
        .animation(.easeOut(duration:0.2),value:model.trash.map(\.id))
    }
    private func card(_ item: TrashItem) -> some View {
        let large = type.isAccessibilitySize, name = spokenName(item.account)
        let top = large ? AnyLayout(VStackLayout(alignment:.leading,spacing:8)) : AnyLayout(HStackLayout(spacing:12))
        let buttons = large ? AnyLayout(VStackLayout(spacing:12)) : AnyLayout(HStackLayout(spacing:12))
        return VStack(alignment:.leading,spacing:14) {
            top {
                AccountIcon(item.account,size:large ? 52 : 44)
                VStack(alignment:.leading,spacing:3) {
                    Text(item.account.site).font(.body.weight(.semibold))
                    if !item.account.username.trimmed.isEmpty {
                        Text(item.account.username).font(.subheadline).foregroundStyle(Color.primary.opacity(0.75))
                    }
                    Text(TrashWords.left(item.daysLeft)).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.tint)
                }
                .fixedSize(horizontal:false,vertical:true)
            }
            .accessibilityElement(children:.combine)
            buttons {
                BigButton("Put Back",busy:working == item.id) { putBack(item) }.accessibilityLabel("Put Back \(name)")
                BigButton("Delete for Good",kind:.plain) { ask(.one(item)) }.accessibilityLabel("Delete for Good \(name)")
            }
        }
        .padding(Metrics.gap)
        .frame(maxWidth:.infinity,alignment:.leading)
        .background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:Metrics.corner,style:.continuous))
    }

    private var busy: Bool { working != nil || erasing != nil || resting }
    private var emptying: Bool { if case .all = erasing { return true } else { return false } }
    private func ask(_ next: TrashQuestion) {
        guard !busy, !next.items.isEmpty else { return }
        question = next
        askedAt = Date()
        asks = true
    }
    private func putBack(_ item: TrashItem) {
        guard !busy else { return }
        working = item.id
        Task {
            do { try await model.putBack(item) } catch { model.explain(error,"\(item.account.site) was not put back") }
            working = nil
            await rest()
        }
    }
    private func erase(_ asked: TrashQuestion) {
        guard !busy, TrashQuestion.wasRead(after:Date().timeIntervalSince(askedAt)) else { return }
        erasing = asked
        Task {
            do { try await model.erase(asked.items) } catch { model.explain(error,problem(asked)) }
            erasing = nil
            await rest()
        }
    }
    private func problem(_ asked: TrashQuestion) -> String {
        switch asked { case .one(let item): return "\(item.account.site) was not deleted"; case .all: return "The Trash was not emptied" }
    }
    // The next card moves up to where the finger still is. A second, unmeant tap must not reach it.
    private func rest() async {
        resting = true
        try? await Task.sleep(for:.seconds(0.6))
        resting = false
    }
}

// The row on the codes list and in Settings.
struct TrashLabel: View {
    let count: Int
    var body: some View {
        HStack(spacing:12) {
            Label { Text("Trash").foregroundStyle(Color.primary) } icon: { Image(systemName:"trash").foregroundStyle(Theme.tint) }
            Spacer(minLength:0)
            Text("\(count)").monospacedDigit().foregroundStyle(Color.primary.opacity(0.75))
        }
    }
}
