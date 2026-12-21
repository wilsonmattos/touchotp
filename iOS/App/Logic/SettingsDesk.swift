import Foundation

// What Settings has in front on iPhone and iPad. Settings covers the whole screen; each of its pages covers Settings,
// and Export and Import take the place of its contents. The screens are in iOS/App/Setup. Devices and Daily Backups
// are pages too, kept with their lists in DataDesk (DataPages.swift).
enum SettingsPage: String, Identifiable, Sendable {
    case connect, recoveryKey, pin, erase, eraseRest, trash, people
    var id: String { rawValue }
}

enum SettingsBackup: String, Identifiable, Sendable {
    case export, restore
    var id: String { rawValue }
}

// A question over the page in front, with large buttons at the bottom. The safe answer is the strong one and only
// closes the question; each other answer closes it and then does its work.
struct Question: Identifiable, Equatable {
    struct Answer {
        let title: String
        let act: @MainActor () -> Void
    }
    let id = UUID()
    let title: String
    let text: String
    let answers: [Answer]       // the quiet ones, top to bottom
    let stay: String            // the strong one
    let onStay: (@MainActor () -> Void)?     // what the strong one does besides closing the question, if anything
    init(_ title: String,_ text: String,stay: String,onStay: (@MainActor () -> Void)? = nil,_ answers: Answer...) {
        self.title = title; self.text = text; self.stay = stay; self.onStay = onStay; self.answers = answers
    }
    static func == (a: Question,b: Question) -> Bool { a.id == b.id }
}
