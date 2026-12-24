import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// The system's panels on a page: a file to choose, a place for a file, a photo. A page opens one with `show`, and what it
// answers comes in here alone, through SystemPanel.answer (Logic/AppModel.swift). A lock closes it. `late`: something was chosen,
// and the app locked before it arrived.
extension View {
    func choosesFile(_ panel: Binding<SystemPanel>,_ types: [UTType],_ use: @escaping (Result<URL,Error>) -> Void,late: @escaping () -> Void) -> some View {
        modifier(Panels(panel:panel,kind:.file(types,use),late:late))
    }
    func savesFile(_ panel: Binding<SystemPanel>,_ file: BackupFile?,named name: String,_ use: @escaping (Result<URL,Error>) -> Void) -> some View {
        modifier(Panels(panel:panel,kind:.save(file,name,use),late:{}))
    }
    func choosesPhoto(_ panel: Binding<SystemPanel>,_ use: @escaping (PhotosPickerItem) -> Void,late: @escaping () -> Void) -> some View {
        modifier(Panels(panel:panel,kind:.photo(use),late:late))
    }
}

private enum PanelKind {
    case file([UTType],(Result<URL,Error>) -> Void)
    case save(BackupFile?,String,(Result<URL,Error>) -> Void)
    case photo((PhotosPickerItem) -> Void)
}

private struct Panels: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var panel: SystemPanel
    let kind: PanelKind, late: () -> Void
    func body(content: Content) -> some View {
        content
            .background { if panel.number > 0 { OnePanel(asked:panel,open:$panel.open,kind:kind,late:late).id(panel.number) } }
            .onChange(of:model.visit) { panel.open = false }
    }
}

// One panel. Each is a view of its own that keeps what it was asked with, so an answer that comes late speaks for its own
// panel and never for the one that is open by then. It stays until the next one: the system closes a panel first and answers
// after that.
private struct OnePanel: View {
    @Environment(AppModel.self) private var model
    let asked: SystemPanel
    @Binding var open: Bool
    let kind: PanelKind, late: () -> Void
    @State private var shown = false
    @State private var photo: PhotosPickerItem?
    var body: some View {
        panel.accessibilityHidden(true)
            .onAppear { shown = open }
            .onChange(of:open) { _,now in if !now { shown = false } }
            .onChange(of:shown) { _,now in if !now { open = false } }
    }
    @ViewBuilder private var panel: some View {
        switch kind {
        case .file(let types,let use):
            Color.clear.fileImporter(isPresented:$shown,allowedContentTypes:types) { answer in
                if !asked.answer(model,{ use(answer) }), case .success = answer { late() }
            }
        case .save(let file,let name,let use):
            Color.clear.fileExporter(isPresented:$shown,document:file,contentTypes:[.touchOTPBackup],defaultFilename:name,
                                     onCompletion:{ answer in asked.answer(model) { use(answer) } },onCancellation:{ shown = false })
        case .photo(let use):
            Color.clear.photosPicker(isPresented:$shown,selection:$photo,matching:.images)
                .onChange(of:photo) { _,item in
                    guard let item else { return }
                    photo = nil
                    if !asked.answer(model,{ use(item) }) { late() }
                }
        }
    }
}
