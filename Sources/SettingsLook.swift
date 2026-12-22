import AppKit
import SwiftUI

// The look of Settings and its pages: a light gray ground, white groups, large buttons, and TouchOTP's green
// for whatever can be clicked. The same look as TouchSafe's Settings, in TouchOTP's own window and colors.
// No red anywhere: it cannot be read on dark by everybody.
enum Paper {
    private static func pair(_ light: UInt32,_ dark: UInt32) -> Color {
        func rgb(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed:CGFloat(hex >> 16 & 255)/255,green:CGFloat(hex >> 8 & 255)/255,blue:CGFloat(hex & 255)/255,alpha:1)
        }
        return Color(nsColor:NSColor(name:nil) { $0.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua ? rgb(dark) : rgb(light) })
    }
    static let ground = pair(0xF2F2F7,0x1C1C1E)     // the window
    static let raised = pair(0xFFFFFF,0x2C2C2E)     // the groups on it
    static let panel = pair(0xFFFFFF,0x2C2C2E)      // a question over the page
    static let hairline = pair(0xDCDCE1,0x48484B)
    static let ink = pair(0x0B0D0E,0xFFFFFF)
    static let soft = pair(0x565B62,0xB6BAC0)       // labels and explanations
    static let faint = pair(0xA9AEB6,0x6C7077)      // arrows that only decorate
    static let track = pair(0xD1D1D6,0x4A4A4E)      // a switch that is off
    // TouchOTP's green (accent, 1F9182) for fills. Green words and signs take it as it is on light, and a lighter
    // step of it on dark, where the plain one would be too dim to read.
    static let green = pair(0x1F9182,0x45BFAD)
    static let quiet = pair(0xDDEEEC,0x1F3B39)      // behind green words: the green, faint, on the group's white or gray
    // Main buttons and rows that can be clicked are as tall as the ISA asks: 56 points (TargetSize).
    static let gap: CGFloat = 16, corner: CGFloat = 16, button: CGFloat = 56
}

extension View {
    // A white group on the ground.
    func slab() -> some View {
        background(Paper.raised,in:RoundedRectangle(cornerRadius:Paper.corner,style:.continuous))
            .clipShape(RoundedRectangle(cornerRadius:Paper.corner,style:.continuous))
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size:15,weight:.semibold)).foregroundColor(Paper.soft).accessibilityAddTraits(.isHeader)
            .padding(.leading,16).padding(.top,20).padding(.bottom,8)
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Paper.hairline).frame(height:1).accessibilityHidden(true) }
}

// A large button: filled for the main answer, quiet for the other.
struct BigButton: View {
    enum Kind { case main, plain }
    let title: String, symbol: String?, kind: Kind, action: () -> Void
    init(_ title: String,symbol: String? = nil,kind: Kind = .main,action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.kind = kind; self.action = action
    }
    var body: some View {
        Button(action:action) {
            HStack(spacing:10) {
                if let symbol = symbol { Image(systemName:symbol).accessibilityHidden(true) }
                Text(title).lineLimit(1).minimumScaleFactor(0.7)
            }.font(.system(size:17,weight:.semibold))
        }
        .buttonStyle(BigStyle(kind:kind))
        .target(title,main:true)
        .accessibilityLabel(title)
    }
}

struct BigStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var kind = BigButton.Kind.main
    var fill = true             // as wide as there is room; false: as wide as its words, for a button inside a row
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal,fill ? 14 : 20).padding(.vertical,10)
            .frame(maxWidth:fill ? .infinity : nil,minHeight:Paper.button)
            .foregroundColor(kind == .plain ? Paper.green : .white)
            .background(kind == .main ? accent : Paper.quiet,in:RoundedRectangle(cornerRadius:Paper.button/2,style:.continuous))
            .contentShape(RoundedRectangle(cornerRadius:Paper.button/2,style:.continuous))
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
    }
}

// A switch in TouchOTP's green when on, drawn here so it keeps that color in every window state.
struct GreenSwitch: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            ZStack(alignment:configuration.isOn ? .trailing : .leading) {
                Capsule().fill(configuration.isOn ? accent : Paper.track).frame(width:60,height:36)
                Circle().fill(Color.white).shadow(color:.black.opacity(0.25),radius:1.5,y:1).frame(width:32,height:32).padding(2)
            }
            .animation(.easeOut(duration:0.15),value:configuration.isOn)
            // The whole place answers a click, not only the drawn switch.
            .frame(width:68,height:TargetSize.least)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .target("switch")
        .opacity(enabled ? 1 : 0.55)
        .accessibilityRepresentation { Toggle(isOn:configuration.$isOn) { configuration.label } }
    }
}

// A quiet choice in green words, such as Change Recovery Key, with an optional lead in gray before it.
struct QuietLink: View {
    var lead: String?
    let title: String, action: () -> Void
    var body: some View {
        HStack(spacing:6) {
            if let lead = lead { Text(lead).foregroundColor(Paper.soft) }
            Button(action:action) {
                Text(title).fontWeight(.semibold).foregroundColor(Paper.green)
                    .padding(.horizontal,12).frame(minHeight:TargetSize.least).contentShape(Rectangle())
            }.buttonStyle(.plain).target(title)
        }
        .font(.system(size:15))
        .frame(maxWidth:.infinity)
    }
}

// The row of a group that leads to a page. A row is pressed with a light green veil.
struct RowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle()).background {
            if configuration.isPressed { RoundedRectangle(cornerRadius:Paper.corner-5,style:.continuous).fill(Paper.quiet).padding(4) }
        }
    }
}

struct PageRow: View {
    var symbol: String?
    let title: String
    var detail: String?
    let action: () -> Void
    var body: some View {
        Button(action:action) {
            HStack(spacing:14) {
                if let symbol = symbol { Image(systemName:symbol).font(.system(size:17,weight:.medium)).foregroundColor(Paper.green).frame(width:28).accessibilityHidden(true) }
                VStack(alignment:.leading,spacing:2) {
                    Text(title).font(.system(size:17)).foregroundColor(Paper.ink)
                    if let detail = detail { Text(detail).font(.system(size:15)).foregroundColor(Paper.soft) }
                }.frame(maxWidth:.infinity,alignment:.leading)
                Image(systemName:"chevron.right").font(.system(size:15,weight:.semibold)).foregroundColor(Paper.faint).accessibilityHidden(true)
            }
            .padding(.horizontal,16).padding(.vertical,10).frame(minHeight:Paper.button+6)
        }
        .buttonStyle(RowStyle())
        .target(title)
        .accessibilityLabel([title,detail].compactMap { $0 }.joined(separator:", "))
    }
}

// A warning in the normal text color.
struct ProblemLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Label { Text(text).fixedSize(horizontal:false,vertical:true) } icon: { Image(systemName:"exclamationmark.triangle.fill") }
            .font(.system(size:15,weight:.medium)).foregroundColor(Paper.ink)
            .frame(maxWidth:.infinity,alignment:.leading)
    }
}

// What a page can do is at its bottom, large: one button, or two beside each other.
struct BottomBar<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        HStack(spacing:12) { content }
            .padding(.horizontal,Paper.gap).padding(.top,12).padding(.bottom,Paper.gap)
            .background(Paper.ground)
            .overlay(alignment:.top) {
                LinearGradient(colors:[Paper.ground.opacity(0),Paper.ground],startPoint:.top,endPoint:.bottom)
                    .frame(height:18).offset(y:-18).allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}

// A page of Settings: a large title, its words, what it holds, and its buttons at the bottom.
struct SettingsPage<Content: View,Buttons: View>: View {
    let title: String
    var text: String?
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons
    var body: some View {
        VStack(spacing:0) {
            ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    Text(title).font(.system(size:28,weight:.bold)).foregroundColor(Paper.ink).accessibilityAddTraits(.isHeader)
                    if let text = text { Text(text).font(.system(size:17)).foregroundColor(Paper.soft).fixedSize(horizontal:false,vertical:true) }
                    content
                }
                .frame(maxWidth:.infinity,alignment:.leading)
                .padding(.horizontal,Paper.gap).padding(.top,8).padding(.bottom,Paper.gap)
            }
            BottomBar { buttons }
        }
    }
}

// A question over the page, which stays dimmed below it. The safe answer is the filled button.
struct QuestionPanel<Buttons: View>: View {
    let title: String, text: String
    var stacked = false
    @ViewBuilder let buttons: Buttons
    var body: some View {
        ZStack {
            Color.black.opacity(0.35).contentShape(Rectangle()).onTapGesture {}.accessibilityHidden(true)
            // On a screen too short for it, the question scrolls.
            ViewThatFits(in:.vertical) { panel; ScrollView { panel } }
        }
        .accessibilityElement(children:.contain).accessibilityAddTraits(.isModal)
    }
    private var panel: some View {
        VStack(alignment:.leading,spacing:14) {
            Text(title).font(.system(size:22,weight:.bold)).foregroundColor(Paper.ink).accessibilityAddTraits(.isHeader)
            Text(text).font(.system(size:16)).foregroundColor(Paper.soft).fixedSize(horizontal:false,vertical:true)
            Group {
                if stacked { VStack(spacing:10) { buttons } } else { HStack(spacing:12) { buttons } }
            }.padding(.top,6)
        }
        .padding(20)
        .frame(width:440)
        .background(Paper.panel,in:RoundedRectangle(cornerRadius:22,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:22,style:.continuous).strokeBorder(Paper.hairline,lineWidth:1))     // its edge, also on dark
        .shadow(color:.black.opacity(0.3),radius:24,y:8)
    }
}

// A field in a white group, with its name above it, for a PIN, a key or a password. The first field of a page
// takes the typing when the page opens.
struct GroupField: View {
    let label: String
    @Binding var text: String
    var secret = true
    var shown = false
    var first = false
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            Text(label).font(.system(size:13)).foregroundColor(Paper.soft)
            Group {
                if secret && !shown { SecureField("",text:$text) } else { TextField("",text:$text) }
            }
            .textFieldStyle(.plain).font(.system(size:17)).foregroundColor(Paper.ink)
            .frame(maxWidth:.infinity,alignment:.leading)
            .focused($focused)
            .accessibilityLabel(label)
        }
        .padding(.horizontal,16).padding(.vertical,12)
        .frame(minHeight:Paper.button+10)
        // A click anywhere in the group, its name too, puts the typing there: the whole group is what is clicked.
        .contentShape(Rectangle()).onTapGesture { focused = true }
        .target(label)
        .onAppear { if first { DispatchQueue.main.async { focused = true } } }
    }
}

// The ISA's sizes for anything that can be clicked: at least 52 points on its smaller side, and main buttons at least 56
// points tall. Every control of Settings and the sharing pages wears `.target`, which reports its laid-out size to `seen`
// when a check listens (the off-screen window checks); the app itself never sets it.
enum TargetSize {
    static let least: CGFloat = 52, main: CGFloat = 56
    @MainActor static var seen: ((_ name: String,_ size: CGSize,_ main: Bool) -> Void)?
}
private struct TargetReport: ViewModifier {
    let name: String, main: Bool
    func body(content: Content) -> some View {
        content.background {
            if TargetSize.seen != nil {
                GeometryReader { box in
                    Color.clear
                        .onAppear { TargetSize.seen?(name,box.size,main) }
                        .onChange(of:box.size) { size in TargetSize.seen?(name,size,main) }
                }
            }
        }
    }
}
extension View {
    func target(_ name: String,main: Bool = false) -> some View { modifier(TargetReport(name:name,main:main)) }
}
