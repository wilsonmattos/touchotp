import SwiftUI

struct EditView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    // Taken once. A lock empties the model's list, and the form must outlive that.
    @State private var draft: AccountDraft?
    private var current: Account? { model.account(id) }
    private var gone: Bool { model.isOpen && current == nil }
    private var goneText: String { deletedElsewhere(inTrash:model.trash.contains { $0.id == id }) }
    var body: some View {
        Group {
            if let draft = draft {
                AccountForm(draft,leave:"Cancel",warning:gone ? goneText : nil,save:save) { dismiss() }
            } else if gone {
                EmptyState("Nothing to edit",symbol:"person.crop.circle.badge.questionmark",text:goneText) {
                    BigButton("Close") { dismiss() }.key(.cancelAction)
                }
            } else { Color(uiColor:.systemGroupedBackground).ignoresSafeArea() }
        }
        .navigationTitle("Edit account")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of:current,initial:true) { _,account in
            if draft == nil, let account = account { draft = AccountDraft(editing:account) }
        }
    }
    private func save(_ draft: AccountDraft) async throws {
        guard let (old,new) = try draft.edit(of:current), old != new else { return }
        try await model.replace(old,with:new)
    }
}
