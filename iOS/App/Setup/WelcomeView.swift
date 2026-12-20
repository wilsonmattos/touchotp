import SwiftUI

// The first screen on a new iPhone. It looks in iCloud at once, because most
// people who come here already have their accounts on a Mac.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        CloudSteps {
            VStack(spacing:12) {
                AppMark(size:88)
                Text("TouchOTP").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text("Your sign-in codes. Only you can open them, with \(model.unlockName) or an Access PIN you choose.").font(.body).foregroundStyle(Color.primary.opacity(0.8))
                    .multilineTextAlignment(.center)
            }
            .padding(.top,24)
        } footer: {
            BigButton("Add an account",symbol:"qrcode.viewfinder",kind:.plain) { model.sheet = .add(link:nil) }
            BigButton("Open a backup file",symbol:"square.and.arrow.down",kind:.plain) { model.sheet = .restore }
        }
        .toolbar(.hidden,for:.navigationBar)
    }
}
