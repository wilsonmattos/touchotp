import SwiftUI
import UniformTypeIdentifiers

// One form for adding and editing. It owns what is typed, so nothing is lost
// while its sheet is open: not by an error, not by a lock.
struct AccountForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var draft: AccountDraft
    @State private var problem: String?
    @State private var wayOut: LockStep?
    @State private var more = false
    @State private var saving = false
    @State private var leaving = false
    @FocusState private var spot: Spot?
    private let leaveTitle: String, warning: String?
    private let save: (AccountDraft) async throws -> Void, leave: () -> Void
    private enum Spot: Hashable { case site, username, key, url, login, tags, notes }
    private static let bottom = "bottom", pasteKey = "paste"

    // leave goes back without saving. After a save the sheet closes.
    init(_ draft: AccountDraft,leave title: String,warning: String? = nil,
         save: @escaping (AccountDraft) async throws -> Void,leave: @escaping () -> Void) {
        _draft = State(initialValue:draft)
        leaveTitle = title
        self.warning = warning
        self.save = save
        self.leave = leave
    }
    var body: some View {
        ScrollViewReader { page in
            Form {
                Section { main } header: { top }
                Section { moreRows } footer: { if more { moreNote } }
                if draft.isEdit {
                    note("To change the setup key, add the account again and test it before deleting this one.")
                }
                if let text = problem ?? warning {
                    VStack(spacing:12) {
                        ProblemLabel(text).frame(maxWidth:.infinity,alignment:.leading)
                        if let step = wayOut { WayOutButton(step,again:start) }
                    }
                    .padding(.vertical,6)
                    .id(Self.bottom)
                }
            }
            .environment(\.defaultMinListRowHeight,Metrics.target)
            .scrollDismissesKeyboard(.interactively)
            .disabled(saving)
            .safeAreaInset(edge:.bottom,spacing:0) {
                BigButton("Save",busy:saving) { start() }
                    .disabled(warning != nil)
                    .key(.defaultAction,when:!leaving)
                    .padding(.horizontal,Metrics.gap).padding(.vertical,12)
                    .background(.bar)
            }
            .onChange(of:problem) { _,text in
                guard let text = text else { return }
                AccessibilityNotification.Announcement(text).post()
                withAnimation { page.scrollTo(Self.bottom,anchor:.bottom) }
            }
            // iOS brings only the field above the keyboard, and Paste is just below it.
            .task(id:spot) {
                guard spot == .key, draft.key.isEmpty else { return }
                try? await Task.sleep(for:.seconds(0.4))
                if !Task.isCancelled { withAnimation { page.scrollTo(Self.pasteKey,anchor:.bottom) } }
            }
        }
        .onChange(of:draft) { problem = nil; wayOut = nil }
        .onChange(of:draft.key) { draft.readKey() }
        .onChange(of:draft.hasWork || saving,initial:true) { _,work in model.holdsWork = work }
        .onDisappear { model.holdsWork = false }
        .interactiveDismissDisabled(draft.hasWork || saving)       // a slip of the hand must not cost the typing
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement:.cancellationAction) {
                Button(leaveTitle) { if draft.hasWork { spot = nil; leaving = true } else { leave() } }.disabled(saving).tint(Theme.tint).key(.cancelAction,when:!leaving)
            }
        }
        .alert(draft.isEdit ? "Discard your changes?" : "Discard this account?",isPresented:$leaving) {
            Button("Keep Editing",role:.cancel) {}.takesReturn()
            Button("Discard") { leave() }
        } message: { Text("Nothing has been saved yet.") }
        .task {
            // With a name in place there is only Save left, and the keyboard would hide the rest.
            guard !draft.isEdit, draft.details.site.isEmpty else { return }
            try? await Task.sleep(for:.seconds(0.4))        // the sheet is still moving
            if !Task.isCancelled, !model.showsCover { spot = .site }
        }
    }

    // What the account will look like, and what to do here.
    private var top: some View {
        VStack(spacing:10) {
            if !draft.isTyped, !draft.details.site.trimmed.isEmpty { AccountIcon(preview,size:64) }
            if !draft.isEdit, !(draft.isTyped && textSize.isAccessibilitySize) {
                Text(draft.isTyped ? "Enter the site name and the setup key." : "Check the names, then tap Save.")
                    .font(.body).foregroundStyle(Color.primary).multilineTextAlignment(.center)
            }
        }
        .textCase(nil)
        .frame(maxWidth:.infinity)
        .padding(.bottom,12)
    }
    private var preview: Account {
        var icon: Data?
        if case .stored(let old) = draft.source { icon = old.icon }
        return Account(site:draft.details.site,username:"",url:"",tags:"",notes:"",token:Token(key:Data()),icon:icon)
    }

    @ViewBuilder private var main: some View {
        row("Site name",$draft.details.site,"GitHub",.site,next:.username) { $0.textInputAutocapitalization(.words) }
        row("Username",$draft.details.username,"Email or account name",.username,next:draft.isTyped ? .key : nil) {
            $0.textInputAutocapitalization(.never).keyboardType(.emailAddress).textContentType(.emailAddress)
        }
        if draft.isTyped {
            row("Setup key",$draft.key,"From the website",.key,next:nil,lines:4) {
                $0.font(.body.monospaced()).textInputAutocapitalization(.characters).keyboardType(.asciiCapable)
            }
            if draft.key.isEmpty {
                // Only for the key, so a wrong copy shows up in its field and nowhere else.
                BigPasteButton([.plainText,.url]) { copied in
                    Task {
                        guard let item = copied.first else { return }
                        let type: UTType = item.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) ? .plainText : .url
                        do { draft.key = ScanReading.tidy(try await model.unlessLocked { try await Pasted.text(item,type,otherwise:ScanReading.whatToCopy) }).trimmed }
                        catch LockProblem.canceled { problem = LateRead.Kind.copy.dropped }
                        catch { problem = error.localizedDescription }
                    }
                }
                .padding(.vertical,6)
                .id(Self.pasteKey)
            }
        }
    }
    @ViewBuilder private var moreRows: some View {
        Button { more.toggle() } label: {
            HStack {
                VStack(alignment:.leading,spacing:2) {
                    Text("More").font(.body.weight(.semibold)).foregroundStyle(Color.primary)
                    Text(draft.isTyped ? "Website, tags, notes, code settings" : "Website, tags, notes").font(.subheadline).foregroundStyle(Color.primary.opacity(0.75))
                }
                Spacer()
                Image(systemName:more ? "chevron.up" : "chevron.down").font(.body.weight(.semibold)).foregroundStyle(Theme.tint).accessibilityHidden(true)
            }
            .frame(minHeight:Metrics.target)
            .contentShape(Rectangle())
        }
        .accessibilityValue(more ? "Open" : "Closed")
        if more {
            row("Website",$draft.details.url,"github.com",.url,next:.login) { address($0) }
            row("Login address",$draft.details.login,"login.example.com/team",.login,next:.tags) { address($0) }
            row("Tags",$draft.details.tags,"Work, email",.tags,next:.notes) { $0.textInputAutocapitalization(.never) }
            row("Notes",$draft.details.notes,"Anything to search for",.notes,next:nil,lines:4) { $0.textInputAutocapitalization(.sentences) }
            if draft.isTyped {
                choice("Digits",$draft.digits,[6,7,8]) { "\($0)" }
                choice("New code every",$draft.period,AccountDraft.periods) { "\($0) seconds" }
                choice("Algorithm",$draft.algorithm,Algorithm.allCases) { $0.rawValue }
            }
        }
    }
    private var moreNote: some View {
        Text("The website gives the account its icon, and your Mac uses it to find the right code. The login address is only for a site that signs in somewhere else.")
            .font(.subheadline).foregroundStyle(Color.primary.opacity(0.75))
    }
    private func note(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(Color.primary.opacity(0.75)).fixedSize(horizontal:false,vertical:true)
            .listRowBackground(Color.clear)
    }
    private func address(_ field: some View) -> some View {
        field.textInputAutocapitalization(.never).keyboardType(.URL).textContentType(.URL)
    }

    // The name stays above the text, and the whole row takes the tap.
    private func row(_ title: String,_ text: Binding<String>,_ example: String,_ here: Spot,next: Spot?,lines: Int = 1,
                     _ style: (AnyView) -> some View) -> some View {
        let field = TextField(title,text:text,prompt:Text(example),axis:lines > 1 ? .vertical : .horizontal)
            .lineLimit(1...lines)
            .minimumScaleFactor(0.5)        // a long address shrinks before it is cut
            .accessibilityLabel(title)      // the example would be read instead
            .autocorrectionDisabled()
            .focused($spot,equals:here)
            .submitLabel(next == nil ? .done : .next)
            .onSubmit { spot = next }
            // In a field of several lines Return is a character. Here it means "done".
            .onChange(of:text.wrappedValue) { old,now in
                guard lines > 1, now.contains(where:\.isNewline) else { return }
                if now == old+"\n" { text.wrappedValue = old; spot = next }
                else { text.wrappedValue = now.split(whereSeparator:\.isNewline).joined(separator:" ") }
            }
        return VStack(alignment:.leading,spacing:4) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Color.primary.opacity(0.75)).accessibilityHidden(true)
            style(AnyView(field))
        }
        .padding(.vertical,6)
        .frame(maxWidth:.infinity,minHeight:Metrics.target,alignment:.leading)
        .contentShape(Rectangle())
        .onTapGesture { spot = here }
    }
    private func choice<T: Hashable>(_ title: String,_ value: Binding<T>,_ all: [T],_ words: @escaping (T) -> String) -> some View {
        Menu {
            Picker(title,selection:value) { ForEach(all,id:\.self) { Text(words($0)).tag($0) } }
        } label: {
            HStack {
                Text(title).foregroundStyle(Color.primary)
                Spacer()
                Text(words(value.wrappedValue)).foregroundStyle(Theme.tint)
                Image(systemName:"chevron.up.chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Theme.tint).accessibilityHidden(true)
            }
            .frame(minHeight:Metrics.target)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .accessibilityValue(words(value.wrappedValue))
    }

    private func start() {
        guard !saving else { return }
        spot = nil
        problem = nil
        wayOut = nil
        saving = true
        Task {      // ends with the vault's answer; Face ID may come first
            defer { saving = false }
            do {
                try await save(draft)
                dismiss()
            } catch let no as LockProblem {
                guard let text = model.reason(no) else { return }       // nothing at all for a cancel
                wayOut = model.wayOut(no)
                problem = text
                model.feel(.warning)
            } catch {
                if draft.troubleInMore { more = true }
                problem = error.localizedDescription
                model.feel(.warning)
            }
        }
    }
}
