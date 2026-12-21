import SwiftUI

// The look of Settings and every page reached from it, the same as TouchSafe's: a gray ground, white groups,
// a large title, and what the page can do at the bottom, large and in reach of the thumb. No back arrows.

extension View {
    func paper() -> some View { background(Theme.paper.ignoresSafeArea()) }
    // A white group on the ground.
    func slab() -> some View {
        background(Theme.raised,in:RoundedRectangle(cornerRadius:Metrics.slab,style:.continuous))
            .clipShape(RoundedRectangle(cornerRadius:Metrics.slab,style:.continuous))
    }
    // What scrolls fades out above it, without a line.
    func fade(_ ground: Color) -> some View {
        overlay(alignment:.top) {
            LinearGradient(colors:[ground.opacity(0),ground],startPoint:.top,endPoint:.bottom)
                .frame(height:18).offset(y:-18).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

extension Text {
    func sectionTitle() -> some View {
        font(.headline).foregroundStyle(Theme.soft).accessibilityAddTraits(.isHeader).padding(.leading,16).padding(.top,20).padding(.bottom,8)
    }
    // The words of a page, below its title.
    func pageWords() -> some View { font(.title3).foregroundStyle(Theme.soft).fixedSize(horizontal:false,vertical:true) }
}

struct Hairline: View { var body: some View { Rectangle().fill(Theme.hairline).frame(height:1).accessibilityHidden(true) } }

// A row of a group: the whole row takes the touch, and shows it.
struct SlabRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background { if configuration.isPressed { RoundedRectangle(cornerRadius:Metrics.slab-5,style:.continuous).fill(Theme.quiet).padding(5) } }
            .hoverEffect(.highlight)
    }
}

// A row that opens something: a symbol in front when it has one, a second line when it has one, and an arrow.
struct SettingsRow: View {
    @ScaledMetric(relativeTo:.title3) private var sign: CGFloat = 28
    let title: String, detail: String?, symbol: String?, end: String?, action: () -> Void
    init(_ title: String,detail: String? = nil,symbol: String? = nil,end: String? = "chevron.right",action: @escaping () -> Void) {
        self.title = title; self.detail = detail; self.symbol = symbol; self.end = end; self.action = action
    }
    var body: some View {
        Button(action:action) {
            HStack(spacing:14) {
                if let symbol { Image(systemName:symbol).font(.title3.weight(.medium)).foregroundStyle(Theme.tint).frame(width:min(sign,62)).accessibilityHidden(true) }
                VStack(alignment:.leading,spacing:2) {
                    Text(title).font(.title3).foregroundStyle(Theme.ink)
                    if let detail { Text(detail).font(.body).foregroundStyle(Theme.soft) }
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
                if let end { Image(systemName:end).font(.body.weight(.semibold)).foregroundStyle(Theme.faint).accessibilityHidden(true) }
            }
            .padding(.horizontal,16).padding(.vertical,10).frame(minHeight:Metrics.row)
        }
        .buttonStyle(SlabRowStyle())
        .accessibilityLabel(title)
        .accessibilityValue(detail ?? "")
    }
}

// What a page can do, at the bottom. Beside each other while the words fit.
struct BottomBar<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var size
    let ground: Color, content: Content
    init(ground: Color = Theme.paper,@ViewBuilder _ content: () -> Content) { self.ground = ground; self.content = content() }
    var body: some View {
        Group { if size.isAccessibilitySize { VStack(spacing:10) { content } } else { HStack(spacing:12) { content } } }
            .padding(.horizontal,Metrics.gap)
            .column()
            .padding(.vertical,12)
            .background { ground.ignoresSafeArea() }
            .fade(ground)
            .environment(\.pageLook,true)
    }
}

// A page reached from Settings: its large title and words, and its buttons at the bottom. It covers the screen,
// so it has no title bar and no way back but its own buttons.
struct FullPage<Content: View,Buttons: View>: View {
    let title: String?, content: Content, buttons: Buttons
    init(_ title: String?,@ViewBuilder content: () -> Content,@ViewBuilder buttons: () -> Buttons) {
        self.title = title; self.content = content(); self.buttons = buttons()
    }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                if let title {
                    Text(title).font(.largeTitle.bold()).foregroundStyle(Theme.ink).fixedSize(horizontal:false,vertical:true).accessibilityAddTraits(.isHeader)
                }
                content
            }
            .foregroundStyle(Theme.ink)
            .frame(maxWidth:.infinity,alignment:.leading)
            .padding(.horizontal,Metrics.gap).padding(.top,28).padding(.bottom,Metrics.gap)
            .column()
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.basedOnSize)
        .paper()
        .safeAreaInset(edge:.bottom,spacing:0) { BottomBar { buttons } }
        .toolbar(.hidden,for:.navigationBar)
        .environment(\.pageLook,true)
    }
}

// Something done rarely, quiet below the rest of a page.
struct QuietChoice: View {
    let lead: String?, title: String, action: () -> Void
    init(lead: String? = nil,_ title: String,action: @escaping () -> Void) { self.lead = lead; self.title = title; self.action = action }
    var body: some View {
        VStack(spacing:0) {
            if let lead { Text(lead).font(.body).foregroundStyle(Theme.soft) }
            Button(action:action) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(Theme.tint)
                    .frame(maxWidth:.infinity,minHeight:Metrics.target).contentShape(Rectangle())
            }
            .buttonStyle(.plain).hoverEffect(.highlight)
        }
        .frame(maxWidth:.infinity)
        .padding(.top,8)
    }
}

// A question over the page, with buttons as large as everywhere else and at the same place. On a phone it sits at
// the bottom over the dimmed page; in a wide window in the middle.
struct Panel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.dynamicTypeSize) private var size
    let question: Question
    var body: some View {
        let wide = width == .regular
        ZStack(alignment:wide ? .center : .bottom) {
            Color.black.opacity(0.5).ignoresSafeArea().accessibilityHidden(true)
            VStack(spacing:0) {
                // Clipped, or the words would go on above the edge of the panel.
                ViewThatFits(in:.vertical) { words; ScrollView { words }.clipped() }
                buttons
                    .padding(.horizontal,Metrics.gap).padding(.bottom,wide ? Metrics.gap : 12)
                    .environment(\.pageLook,true)
            }
            .frame(maxWidth:wide ? 480 : .infinity)
            .background {
                // At the bottom of a phone it goes on to the edge of the screen.
                UnevenRoundedRectangle(topLeadingRadius:30,bottomLeadingRadius:wide ? 30 : 0,bottomTrailingRadius:wide ? 30 : 0,topTrailingRadius:30,style:.continuous)
                    .fill(Theme.panel).ignoresSafeArea(edges:wide ? [] : .bottom)
            }
        }
        .accessibilityElement(children:.contain)
        .accessibilityAddTraits(.isModal)
        .onAppear { AccessibilityNotification.Announcement("\(question.title) \(question.text)").post() }
    }
    private var words: some View {
        VStack(alignment:.leading,spacing:10) {
            Text(question.title).font(.title.bold()).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            Text(question.text).font(.title3).foregroundStyle(Theme.soft)
        }
        .fixedSize(horizontal:false,vertical:true)
        .frame(maxWidth:.infinity,alignment:.leading)
        .padding(.horizontal,22).padding(.vertical,24)
    }
    // One other answer: beside the strong one. More: one above the other, the strong one last.
    @ViewBuilder private var buttons: some View {
        let stay = BigButton(question.stay) { close(); question.onStay?() }.key(.cancelAction)
        if question.answers.count > 1 || size.isAccessibilitySize {
            VStack(spacing:10) { others; stay }
        } else {
            HStack(spacing:12) { others; stay }
        }
    }
    private var others: some View {
        ForEach(Array(question.answers.enumerated()),id:\.offset) { _,answer in
            BigButton(answer.title,kind:.plain) { close(); answer.act() }
        }
    }
    private func close() { if model.question == question { model.question = nil } }
}
