import SwiftUI
import UIKit

// The saved icon, or a colored letter. The same colors as on the Mac.
struct AccountIcon: View {
    let account: Account, size: CGFloat
    init(_ account: Account,size: CGFloat = 44) { self.account = account; self.size = size }
    private var color: Color {
        let (r,g,b) = LetterIcon.color(account.site)
        return Color(red:r,green:g,blue:b)
    }
    var body: some View {
        ZStack {
            if let data = account.icon, let image = UIImage(data:data) {
                Color.white     // so a dark logo still shows in dark mode
                Image(uiImage:image).resizable().interpolation(.high).scaledToFit().padding(size*0.08)
            } else {
                color
                Text(LetterIcon.letter(account.site)).font(.system(size:size*0.5,weight:.medium,design:.rounded)).foregroundStyle(.white)
            }
        }
        .frame(width:size,height:size)
        .clipShape(RoundedRectangle(cornerRadius:size*0.22,style:.continuous))
        .accessibilityHidden(true)
    }
}

// The app's own icon, for the cover, the lock screen and the welcome.
struct AppMark: View {
    let size: CGFloat
    init(size: CGFloat = 96) { self.size = size }
    var body: some View {
        Image("AppMark").resizable().interpolation(.high).frame(width:size,height:size)
            .clipShape(RoundedRectangle(cornerRadius:size*0.225,style:.continuous))
            .accessibilityHidden(true)
    }
}

// Redraws once a second, on the second.
struct LiveCode<Content: View>: View {
    let token: Token, content: (_ code: String,_ left: Int) -> Content
    init(_ token: Token,@ViewBuilder content: @escaping (_ code: String,_ left: Int) -> Content) { self.token = token; self.content = content }
    var body: some View {
        TimelineView(.periodic(from:Date(timeIntervalSince1970:0),by:1)) { clock in
            let now = token.current(clock.date.timeIntervalSince1970)
            content(now.code,now.left)
        }
    }
}

struct CodeText: View {
    let code: String, style: Font.TextStyle
    init(_ code: String,_ style: Font.TextStyle = .title) { self.code = code; self.style = style }
    var body: some View {
        Text(grouped(code))
            .font(.system(style,design:.monospaced).weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.4)        // a smaller code is readable, a cut one is useless
            .accessibilityLabel(code.map(String.init).joined(separator:" "))
    }
}

struct Countdown: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @ScaledMetric(relativeTo:.body) private var scale: CGFloat = 1
    let left: Int, period: Int, size: CGFloat
    init(left: Int,period: Int,size: CGFloat = 26) { self.left = left; self.period = period; self.size = size }
    var body: some View {
        let side = size*min(scale,2), line = max(2.5,side*0.1)
        ZStack {
            Circle().stroke(Color.primary.opacity(0.15),lineWidth:line)
            Circle().trim(from:0,to:CGFloat(left)/CGFloat(max(period,1)))
                .stroke(Theme.tint,style:StrokeStyle(lineWidth:line,lineCap:.round))
                .rotationEffect(.degrees(-90))
                // A new code fills the ring at once. It must never look used up.
                .animation(still || left == period ? nil : .linear(duration:1),value:left)
            Text("\(left)").font(.system(size:side*0.46,weight:.semibold,design:.rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.5).padding(line)
        }
        .frame(width:side,height:side)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(left == 1 ? "1 second left" : "\(left) seconds left")
    }
}

struct BigButton: View {
    enum Kind { case main, plain }
    let title: String, symbol: String?, kind: Kind, busy: Bool, action: () -> Void
    init(_ title: String,symbol: String? = nil,kind: Kind = .main,busy: Bool = false,action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.kind = kind; self.busy = busy; self.action = action
    }
    var body: some View {
        Button { if !busy { action() } } label: {
            HStack(spacing:10) {
                if busy { ProgressView().tint(kind == .main ? .white : Theme.tint) }
                else if let symbol = symbol { Image(systemName:symbol).accessibilityHidden(true) }
                Text(title).multilineTextAlignment(.center)
            }
        }
        .buttonStyle(BigButtonStyle(kind:kind))
        .accessibilityValue(busy ? "Working" : "")
    }
}

extension EnvironmentValues {
    // Settings and its pages, as TouchSafe draws them: buttons round at the ends with larger words, and fields white on the gray ground.
    @Entry var pageLook = false
}

private struct BigButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.pageLook) private var round
    let kind: BigButton.Kind
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius:round ? Metrics.button/2 : Metrics.corner,style:.continuous)
        configuration.label
            .font(round ? .title3.weight(.semibold) : .headline)
            .padding(.horizontal,round ? 14 : Metrics.gap)
            .padding(.vertical,round ? 10 : 12)
            .frame(maxWidth:.infinity,minHeight:Metrics.button)
            .foregroundStyle(kind == .main ? Color.white : Theme.tint)
            .background(kind == .main ? Theme.fill : round ? Theme.quiet : Theme.tint.opacity(0.13),in:shape)
            .contentShape(shape)
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
            .hoverEffect(.highlight)        // a pointer on the iPad
    }
}

// A warning triangle in the normal text color. Never red.
struct ProblemLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Label { Text(text).fixedSize(horizontal:false,vertical:true) } icon: { Image(systemName:"exclamationmark.triangle.fill") }
            .font(.callout)
            .foregroundStyle(.primary)
            .accessibilityElement(children:.combine)
    }
}

// The way out of a Face ID problem, right below its words. After the passcode the
// page asks its own question again.
struct WayOutButton: View {
    @Environment(AppModel.self) private var model
    @State private var busy = false
    let step: LockStep, again: () -> Void
    init(_ step: LockStep,again: @escaping () -> Void) { self.step = step; self.again = again }
    var body: some View {
        BigButton(step.title,symbol:step.symbol(model.unlockName),busy:busy) {
            busy = true
            Task {
                let solved = await model.solve(step)
                busy = false
                if solved { again() }
            }
        }
    }
}

struct WorkingLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Label { Text(text).fixedSize(horizontal:false,vertical:true) } icon: { ProgressView() }
            .accessibilityElement(children:.combine)
    }
}

struct EmptyState<Actions: View>: View {
    let title: String, symbol: String, text: String, actions: Actions
    init(_ title: String,symbol: String,text: String,@ViewBuilder actions: () -> Actions) {
        self.title = title; self.symbol = symbol; self.text = text; self.actions = actions()
    }
    var body: some View {
        VStack(spacing:Metrics.gap) {
            Image(systemName:symbol).font(.system(size:52,weight:.regular)).foregroundStyle(Theme.tint).accessibilityHidden(true)
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if !text.isEmpty { Text(text).font(.body).foregroundStyle(Color.primary.opacity(0.75)) }
            VStack(spacing:12) { actions }.padding(.top,8)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth:.infinity)
        .padding(Metrics.gap)
    }
}

extension View {
    // For a screen that shows a secret. Calls hide when the app locks or leaves
    // the front, when the screen is recorded or mirrored, and after lifetime seconds.
    func secretScreen(lifetime: Int? = nil,hide: @escaping @MainActor () -> Void) -> some View {
        modifier(SecretScreen(lifetime:lifetime,hide:hide))
    }
}

private struct SecretScreen: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.isSceneCaptured) private var captured
    let lifetime: Int?, hide: @MainActor () -> Void
    func body(content: Content) -> some View {
        content
            .onChange(of:captured,initial:true) { _,now in if now { hide() } }
            .onChange(of:model.isOpen) { _,open in if !open { hide() } }
            // Our own Face ID question also covers the app, also a moment after it answered. That is not leaving.
            .onChange(of:model.covered) { _,covered in if covered && !model.asking && !model.justConfirmed { hide() } }
            .task {
                guard let lifetime = lifetime else { return }
                try? await Task.sleep(for:.seconds(lifetime))
                if !Task.isCancelled { hide() }
            }
    }
}
