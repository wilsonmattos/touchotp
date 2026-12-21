import SwiftUI
import UniformTypeIdentifiers

// Reads what the paste button hands over. iOS always answers these, also when
// the other device of a shared clipboard is gone.
enum Pasted {
    static func text(_ item: NSItemProvider,_ type: UTType = .plainText,otherwise: String) async throws -> String {
        try await withCheckedThrowingContinuation { answer in
            let done: @Sendable ((any NSItemProviderReading)?,(any Error)?) -> Void = { value,_ in
                if let text = value as? String ?? (value as? URL)?.absoluteString { answer.resume(returning:text) }
                else { answer.resume(throwing:Problem(otherwise)) }
            }
            _ = type == .url ? item.loadObject(ofClass:NSURL.self,completionHandler:done) : item.loadObject(ofClass:NSString.self,completionHandler:done)
        }
    }
    static func password(in copied: [NSItemProvider],called name: String) async throws -> String {
        let nothing = "Nothing could be pasted. Copy the \(name) again."
        guard let item = copied.first(where:{ $0.canLoadObject(ofClass:NSString.self) }) else { throw Problem(nothing) }
        let text = try await text(item,otherwise:nothing).trimmed
        guard !text.isEmpty else { throw Problem(nothing) }
        return text
    }
    // A setup link or a setup key. A picture comes first: copying one on a
    // website often brings its address along.
    static func setup(in copied: [NSItemProvider]) async throws -> String {
        var first: Error?
        for type in [UTType.image,.plainText,.url] {
            for item in copied where item.hasItemConformingToTypeIdentifier(type.identifier) {
                do {
                    if type == .image { return try await link(in:item) }
                    let text = try await text(item,type,otherwise:ScanReading.whatToCopy)
                    _ = try ScanReading.text(text)
                    return text
                } catch { first = first ?? error }
            }
        }
        throw first ?? Problem(ScanReading.whatToCopy)
    }
    private static func link(in picture: NSItemProvider) async throws -> String {
        let data: Data = try await withCheckedThrowingContinuation { answer in
            _ = picture.loadDataRepresentation(for:.image) { data,_ in
                answer.resume(with:data.map { .success($0) } ?? .failure(Problem(ScanReading.whatToCopy)))
            }
        }
        return try await Task.detached(priority:.userInitiated) { try ScanReading.photo(data) }.value
    }
}

// The system's own paste button, which is why iOS asks no question. SwiftUI's
// PasteButton is the same control but always small, so this one sets the size.
struct BigPasteButton: View {
    @Environment(\.self) private var surroundings
    @ScaledMetric(relativeTo:.headline) private var height: CGFloat = Metrics.button
    private let types: [UTType], paste: ([NSItemProvider]) -> Void
    init(_ types: [UTType],paste: @escaping ([NSItemProvider]) -> Void) { self.types = types; self.paste = paste }
    var body: some View {
        // The colors of BigButton. They cannot be see-through: iOS ignores a paste button it calls hard to read.
        let back = Color(uiColor:.systemBackground).mix(with:Theme.tint,by:0.13,in:.device).resolve(in:surroundings)
        PasteControl(types:types.map(\.identifier),front:UIColor(cgColor:Theme.tint.resolve(in:surroundings).cgColor),
                     back:UIColor(cgColor:back.cgColor),paste:paste)
            .id(back)           // its colors are fixed once it is made
            .frame(maxWidth:.infinity)
            .frame(height:max(Metrics.button,height))
    }
}

// Beside every paste button for a password, because the copy may be on another device.
struct PasswordField: View {
    @Environment(\.pageLook) private var page        // on a page of Settings: white on the gray ground, with an edge
    let name: String                // "Recovery Key" or "File Password"
    @Binding var text: String
    let done: () -> Void            // Return, because the button may be behind the keyboard
    @FocusState private var typing: Bool
    var body: some View {
        TextField(name,text:$text,prompt:Text("Or type it here").foregroundStyle(Color.primary.opacity(0.65)),axis:.vertical)
            .focused($typing)
            .submitLabel(.go)
            // In a field of several lines Return is a character.
            .onChange(of:text) { _,now in
                guard now.contains(where:\.isNewline) else { return }
                text = now.filter { !$0.isNewline }
                typing = false
                if !text.trimmed.isEmpty { done() }
            }
            .font(.system(.body,design:.monospaced))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(Metrics.gap)
            .frame(minHeight:Metrics.button)
            .background(page ? Theme.raised : Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:Metrics.corner,style:.continuous))
            .overlay { if page { RoundedRectangle(cornerRadius:Metrics.corner,style:.continuous).strokeBorder(Theme.hairline,lineWidth:1) } }
            .accessibilityLabel(name)
    }
}

private struct PasteControl: UIViewRepresentable {
    let types: [String], front: UIColor, back: UIColor, paste: ([NSItemProvider]) -> Void
    func makeUIView(context: Context) -> Holder { Holder(self) }
    func updateUIView(_ view: Holder,context: Context) { view.paste = paste }
    final class Holder: UIView {
        var paste: ([NSItemProvider]) -> Void
        init(_ look: PasteControl) {
            paste = look.paste
            super.init(frame:.zero)
            pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers:look.types)
            let style = UIPasteControl.Configuration()
            style.displayMode = .iconAndLabel
            style.cornerStyle = .fixed
            style.cornerRadius = Metrics.corner
            style.baseForegroundColor = look.front
            style.baseBackgroundColor = look.back
            let control = UIPasteControl(configuration:style)
            control.target = self
            control.frame = bounds
            control.autoresizingMask = [.flexibleWidth,.flexibleHeight]
            addSubview(control)
        }
        required init?(coder: NSCoder) { nil }
        override func paste(itemProviders: [NSItemProvider]) { paste(itemProviders) }
    }
}
