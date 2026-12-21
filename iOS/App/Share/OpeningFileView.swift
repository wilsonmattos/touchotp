import SwiftUI

// What stands in front of the codes from the unlock until the page of a share or a card that opened the app is up, so that the
// list never sits there waiting. Plain on purpose: it says nothing about the file.
struct OpeningFileView: View {
    var body: some View {
        ZStack {
            Color(uiColor:.systemBackground).ignoresSafeArea()
            WorkingLabel("Opening the file securely…").font(.title3).foregroundStyle(Theme.ink)
        }
        .transition(.identity)
        .accessibilityAddTraits(.isModal)
    }
}
