import Foundation
import UserNotifications

/// What a shown alert is about, kept with its notification, so that pressing it, its buttons and tidying up find its mail.
public struct AlertSubject: Hashable, Sendable {
    public let alertID: String
    public let kind: AlertKind
    public let threadID: String?
    public let draftID: String?
    /// The code its alert says, to copy.
    public let code: String?

    public init(_ alert: MailAlert) {
        alertID = alert.id
        kind = alert.kind
        threadID = alert.threadId
        draftID = alert.draftId
        code = alert.code
    }

    private enum Key: String {
        case alert, kind, thread, draft, code
    }

    /// The subject a notification of this app's carries; nil for any other, such as one the phone couldn't open.
    public init?(userInfo: [AnyHashable: Any]) {
        func value(_ key: Key) -> String? { userInfo[key.rawValue] as? String }
        guard let alertID = value(.alert), let kind = value(.kind) else { return nil }
        self.alertID = alertID
        self.kind = AlertKind(rawValue: kind)
        threadID = value(.thread)
        draftID = value(.draft)
        code = value(.code)
    }

    /// The alert a person asks for to see that they come: about no mail.
    public var isTest: Bool { threadID == nil && draftID == nil }

    public var userInfo: [String: String] {
        let values: [Key: String?] = [
            .alert: alertID, .kind: kind.rawValue, .thread: threadID, .draft: draftID, .code: code,
        ]
        return Dictionary(uniqueKeysWithValues: values.compactMap { key, value in value.map { (key.rawValue, $0) } })
    }

    /// The name of its notification on the Mac: a thread's newer alert takes the place of its older one. On the iPhone
    /// the server names it, in a way that tells nothing (`RelaySend.collapse` in core).
    public var notificationID: String {
        if let threadID { return "thread.\(threadID)" }
        if let draftID { return "draft.\(draftID)" }
        return "alert.\(alertID)"
    }
}

/// A button on an alert.
public enum AlertButton: String, CaseIterable, Sendable {
    /// Marks the thread done, without opening the app.
    case done
    /// Opens the app on an answer to it. Nothing is sent from an alert.
    case reply
    case copyCode = "copy_code"

    var title: String {
        switch self {
        case .done: "Done"
        case .reply: "Reply"
        case .copyCode: "Copy Code"
        }
    }

    private var symbol: String {
        switch self {
        case .done: "checkmark"
        case .reply: "arrowshape.turn.up.left"
        case .copyCode: "doc.on.doc"
        }
    }

    private var options: UNNotificationActionOptions {
        switch self {
        // Someone else holding the locked phone can't.
        case .done: .authenticationRequired
        case .reply: .foreground
        case .copyCode:
            #if os(macOS)
                []
            #else
                // iOS lets an app write to the pasteboard only while it is in front.
                .foreground
            #endif
        }
    }

    var action: UNNotificationAction {
        UNNotificationAction(
            identifier: rawValue, title: title, options: options,
            icon: UNNotificationActionIcon(systemImageName: symbol))
    }
}

/// Which buttons an alert has, by its kind. The app tells the system of them as it starts (`all`).
public enum AlertCategory: String, CaseIterable, Sendable {
    case person, code
    /// Mail nobody answers, or that comes back: only Done.
    case mail

    public init?(_ kind: AlertKind) {
        switch kind {
        case .person: self = .person
        case .code: self = .code
        case .sender, .comeBack: self = .mail
        default: return nil
        }
    }

    var buttons: [AlertButton] {
        switch self {
        case .person: [.done, .reply]
        case .code: [.copyCode]
        case .mail: [.done]
        }
    }

    public static var all: Set<UNNotificationCategory> {
        Set(
            allCases.map {
                UNNotificationCategory(
                    identifier: $0.rawValue, actions: $0.buttons.map(\.action), intentIdentifiers: [])
            })
    }
}

extension UNNotificationContent {
    /// What an alert that came sealed says once `key` opens it: a push carries it beside the words "New mail"
    /// (docs/contract-alerts.md, "Reaching an iPhone"). Nil when there is none, or this isn't its key.
    public func opened(with key: Data) -> UNNotificationContent? {
        guard let sealed = userInfo["sealed"] as? String, let alert = try? MailAlert(opening: sealed, key: key),
            let content = mutableCopy() as? UNMutableNotificationContent
        else { return nil }
        content.tell(alert)
        return content
    }
}

extension UNMutableNotificationContent {
    /// Says what `alert` says, the same on the Mac and the iPhone, with its kind's buttons. Each inbox's are together.
    public func tell(_ alert: MailAlert) {
        title = alert.title
        subtitle = alert.subtitle ?? ""
        body = alert.body
        sound = .default
        // A sign-in link has nothing to copy.
        let category = alert.kind == .code && alert.code == nil ? nil : AlertCategory(alert.kind)
        categoryIdentifier = category?.rawValue ?? ""
        threadIdentifier = alert.inboxId
        userInfo = AlertSubject(alert).userInfo
    }
}
