import SwiftUI
import UIKit

@main struct TouchOTPApp: App {
    @State private var model = AppModel(Self.services)
    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .background(WindowFinder { Cover.shared.attach(to:$0,model) })
                .task { await model.start() }
                .onOpenURL { model.openLink($0) }
        }
    }
    // The simulator never opens a vault: it has no Secure Enclave and no iCloud.
    @MainActor private static var services: Services {
        Device.isPad = UIDevice.current.userInterfaceIdiom == .pad       // before anything has words
        #if DEBUG && targetEnvironment(simulator)
        var demo = Services.demo(Demo.scenario ?? .full)
        let icon = demo.phone.fetchIcon
        demo.phone = .live
        demo.phone.fetchIcon = icon
        return demo
        #else
        return .live
        #endif
    }
}
