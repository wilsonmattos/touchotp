import PhotosUI
import SwiftUI

// The camera is on at once. A photo, the clipboard and typing are one tap away,
// and all four end in the same filled form.
struct AddView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: AccountDraft?         // the form starts with it and keeps its own copy
    @State private var problem: String?
    @State private var camera = Camera()
    @State private var photos = SystemPanel()
    @State private var reading = LateRead()
    private let linked: Bool

    init(link: String?) {
        linked = link != nil
        guard let link = link else { return }
        do { _draft = State(initialValue:try ScanReading.text(link)) }
        catch { _problem = State(initialValue:error.localizedDescription) }
    }
    var body: some View {
        Group {
            if let draft = draft {
                AccountForm(draft,leave:linked ? "Cancel" : "Back",save:{ try await model.add($0.account()) }) {
                    if linked { dismiss() } else { self.draft = nil }
                }
            } else { scanner }
        }
        .navigationTitle("Add account")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of:draft == nil && !photos.open && !model.showsCover,initial:true) { _,on in camera.run(on) }
        .onDisappear { camera.run(false) }
        // Whatever is on its way at a lock stays out of the form, which is there in the next opening.
        .onChange(of:model.visit) { if let dropped = reading.locked() { problem = dropped } }
        .onAppear {
            camera.found = { [model] link in
                guard !model.showsCover else { return }         // the camera starts again after the unlock
                reading.stop()
                take { try AccountDraft(link:link) }
            }
            #if DEBUG
            showDemo()
            #endif
        }
    }

    private var scanner: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing:Metrics.gap) {
                    CameraView(camera:camera)
                    words
                    VStack(spacing:12) {
                        BigButton("Choose Photo",symbol:"photo",kind:.plain,busy:reading.now == .photo) { problem = nil; photos.show(model) }
                        BigPasteButton([.image,.plainText,.url]) { copied in read(.copy) { try await ScanReading.text(Pasted.setup(in:copied)) } }
                        BigButton("Type It In",symbol:"keyboard",kind:.plain) { reading.stop(); problem = nil; draft = AccountDraft() }
                    }
                }
                .padding(Metrics.gap)
                .frame(minHeight:space.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .toolbar { ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() }.tint(Theme.tint).key(.cancelAction) } }
        .choosesPhoto($photos) { item in
            read(.photo) {
                // As long as iCloud Photos needs. The other ways stay open meanwhile.
                guard let data = try await item.loadTransferable(type:Data.self) else { throw Problem("This photo could not be opened. Try another one.") }
                return try await Self.draft(photo:data)
            }
        } late: { problem = LateRead.Kind.photo.dropped }
        .task(id:camera.hint) {
            while camera.hint != .point, !Task.isCancelled {
                try? await Task.sleep(for:.seconds(0.5))
                camera.quiet()
            }
        }
        .onChange(of:camera.hint) { _,hint in if hint != .point { AccessibilityNotification.Announcement(hint.rawValue).post() } }
        .onChange(of:problem) { _,text in if let text = text { AccessibilityNotification.Announcement(text).post() } }
    }
    // One place for everything there is to say, under the picture.
    @ViewBuilder private var words: some View {
        if reading.now == .copy { WorkingLabel("Reading what you copied…") }
        else if let problem = problem { ProblemLabel(problem) }
        else if camera.state == .on || camera.state == .starting {
            Text(camera.hint.rawValue).font(.headline).multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
        }
    }

    // Opens the form, or says why not.
    private func take(_ make: () throws -> AccountDraft) {
        do {
            draft = try make()
            problem = nil
            model.feel(.done)
        } catch {
            problem = error.localizedDescription
            model.feel(.warning)
        }
    }
    private func read(_ kind: LateRead.Kind,_ work: @escaping () async throws -> AccountDraft) {
        problem = nil
        reading.read(kind,model,work) { found in if draft == nil { take { try found.get() } } }
    }

    private static func draft(photo: Data) async throws -> AccountDraft {
        try await Task.detached(priority:.userInitiated) { try AccountDraft(link:ScanReading.photo(photo)) }.value
    }
    #if DEBUG
    private func showDemo() {
        guard draft == nil, problem == nil, !linked else { return }
        switch Demo.screen {
        case .manual: draft = AccountDraft()
        case .review: draft = try? AccountDraft(link:"otpauth://totp/Maple%20Demo:alex@example.com?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Maple%20Demo")
        default: break
        }
    }
    #endif
}
