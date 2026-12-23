import UserNotifications
import UsualMailKit

/// Whether the system lets this app show alerts.
enum AlertPermission: Equatable, Sendable {
    /// Not looked up yet.
    case unknown
    /// The system asks the person once the app wants to.
    case notAsked
    case allowed
    case refused
}

/// The system's notification centre, as far as alerts use it. A protocol, because the system's works only in an app,
/// which a test run isn't.
@MainActor
protocol AlertCentre: AnyObject {
    /// From now on `desk` hears what the person presses.
    func report(to desk: AlertDesk)
    func permission() async -> AlertPermission
    /// Asks the person. The system does so once; after that this is `permission()`.
    func ask() async -> AlertPermission
    func show(_ alert: MailAlert, sound: Bool)
    /// This app's alerts still in the system's list.
    func shown() async -> [ShownAlert]
    func remove(_ ids: [String])
    func removeAll()
}

final class SystemAlertCentre: NSObject, AlertCentre {
    private var centre: UNUserNotificationCenter { .current() }
    private weak var desk: AlertDesk?

    func report(to desk: AlertDesk) {
        self.desk = desk
        centre.delegate = self
        centre.setNotificationCategories(AlertCategory.all)
    }

    func permission() async -> AlertPermission {
        switch await centre.notificationSettings().authorizationStatus {
        case .notDetermined: .notAsked
        case .denied: .refused
        default: .allowed
        }
    }

    func ask() async -> AlertPermission {
        _ = try? await centre.requestAuthorization(options: [.alert, .sound])
        return await permission()
    }

    func show(_ alert: MailAlert, sound: Bool) {
        let content = UNMutableNotificationContent()
        content.tell(alert)
        if !sound { content.sound = nil }
        centre.add(
            UNNotificationRequest(identifier: AlertSubject(alert).notificationID, content: content, trigger: nil))
    }

    func shown() async -> [ShownAlert] {
        await withCheckedContinuation { continuation in
            centre.getDeliveredNotifications { delivered in
                continuation.resume(
                    returning: delivered.compactMap { notification in
                        AlertSubject(userInfo: notification.request.content.userInfo).map {
                            ShownAlert(id: notification.request.identifier, subject: $0, at: notification.date)
                        }
                    })
            }
        }
    }

    func remove(_ ids: [String]) {
        centre.removeDeliveredNotifications(withIdentifiers: ids)
    }

    func removeAll() {
        centre.removeAllDeliveredNotifications()
    }
}

extension SystemAlertCentre: UNUserNotificationCenterDelegate {
    /// An alert arrives while the app is in front. The Mac's desk has seen to that before showing one (`AlertDesk.show`);
    /// on the iPhone the mail is on the screen already, so only the test alert shows.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        #if os(iOS)
            guard AlertSubject(userInfo: notification.request.content.userInfo)?.isTest == true else {
                return completionHandler([])
            }
        #endif
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let subject = AlertSubject(userInfo: response.notification.request.content.userInfo)
        let button = AlertButton(rawValue: response.actionIdentifier)
        // The system wants it called on the main thread, once what was asked is done.
        nonisolated(unsafe) let finished = completionHandler
        Task { @MainActor in
            if let subject { await desk?.pressed(subject, button) }
            finished()
        }
    }
}
