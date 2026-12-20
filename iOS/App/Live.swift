import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension Services {
    @MainActor static var live: Services {
        let cloud = PhoneCloud()
        return Services(vault:DeviceVaultService(cloud:cloud),cloud:cloud,phone:.live)
    }
}

extension PhoneActions {
    @MainActor static var live: PhoneActions {
        var actions = PhoneActions()
        // Apple Universal Clipboard may carry a code or the Recovery Key to a Mac, never any other password: localOnly
        // keeps that here. iOS itself removes the copy after 30 seconds, also when the app is
        // closed by then. The two marks ask a Mac's clipboard manager
        // not to record it, in case they travel along.
        actions.copy = { text,reach in
            let mark = Data([1])
            UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier:text,"org.nspasteboard.ConcealedType":mark,"org.nspasteboard.TransientType":mark]],
                                          options:[.localOnly:reach == .thisDevice,.expirationDate:Date().addingTimeInterval(30)])
        }
        actions.feel = { haptic in
            UINotificationFeedbackGenerator().notificationOccurred(haptic == .done ? .success : .warning)
        }
        actions.keepRunning = { name in
            let time = BackgroundTime(name)
            return { time.end() }
        }
        actions.openSettings = {
            if let url = URL(string:UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        }
        actions.openPage = { url in UIApplication.shared.open(url) }
        actions.fetchIcon = { account in
            guard SiteIcon.enabled, let host = account.host else { return nil }
            return await SiteIcon.fetch(host)
        }
        return actions
    }
}

// iOS stops the app for good when this time is not handed back, so it ends
// once, by whichever comes first: the work or the limit.
@MainActor private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid
    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName:name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
