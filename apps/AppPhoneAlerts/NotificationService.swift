import UserNotifications
import UsualMailAlerts

/// iOS starts this for each alert that comes from the server, before it shows (docs/contract-alerts.md, "Reaching an
/// iPhone"). Apple and the relay carry the alert sealed; here it is opened, with the key only this iPhone and its server
/// have. One that can't be opened, such as one that comes before the phone was first unlocked after starting, keeps the
/// words it came with, "New mail".
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(
        _ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let key = try? KeychainPhoneReach()?.load()?.key
        contentHandler(key.flatMap(request.content.opened(with:)) ?? request.content)
    }
}
