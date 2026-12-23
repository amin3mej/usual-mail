import Foundation

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// Opening a web address outside the app, in the person's browser.
enum Links {
    /// Where the system keeps whether this app may show alerts.
    static var notificationSettings: URL {
        #if os(macOS)
            let app = Bundle.main.bundleIdentifier ?? ""
            return URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(app)")!
        #else
            return URL(string: UIApplication.openNotificationSettingsURLString)!
        #endif
    }

    @MainActor
    static func open(_ url: URL) {
        #if os(macOS)
            NSWorkspace.shared.open(url)
        #else
            UIApplication.shared.open(url)
        #endif
    }
}
