import Foundation

/// Alerts for mail that matters (docs/contract-alerts.md): the senders the person chose for, handing each new alert to
/// whoever shows them on this device (`onAlerts`), and which of those shown have nothing left to tell.
extension MailStore {
    /// Whether this server raises alerts: it says so (`ServerInfo.alerts`), or its inboxes say what for, which the copy
    /// keeps, so it holds offline too. One before 0.4.0 has neither: the apps show nothing of them there.
    public var raisesAlerts: Bool {
        serverInfo?.alerts == true || lists.inboxes.contains { $0.alerts != nil }
    }

    // MARK: Senders chosen on their own

    /// What the person chose for a sender in an inbox; nil: they follow it.
    public func alerts(from address: String, in inboxId: String) -> SenderAlerts? {
        let key = SenderKey(inboxId: inboxId, address: address)
        return alertSenders?.first { $0.id == key }?.alerts
    }

    /// Chooses for a sender in an inbox, nil to let them follow it again. It shows at once; a refusal takes it back and
    /// returns its words. The sample, with no server to refuse it, just keeps it.
    @discardableResult
    public func setAlerts(_ alerts: SenderAlerts?, from sender: Address, in inboxId: String) async -> String? {
        let key = SenderKey(inboxId: inboxId, address: sender.email)
        let before = alertSenders?.first { $0.id == key }
        let chosen = alerts.map { AlertSender(inboxId: inboxId, address: key.address, alerts: $0, name: sender.name) }
        apply(AlertSenderChange(inboxId: inboxId, address: key.address, sender: chosen))
        guard !isSample else { return nil }
        let events = alertSenderEvents
        do {
            let kept = try await client.setAlerts(alerts, address: key.address, inboxId: inboxId)
            if alertSenderEvents == events {
                apply(AlertSenderChange(inboxId: inboxId, address: key.address, sender: kept))
            }
            return nil
        } catch {
            if alertSenderEvents == events {
                apply(AlertSenderChange(inboxId: inboxId, address: key.address, sender: before))
            }
            report(error)
            return (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    /// Fetches the senders chosen for, in every inbox, again when one changed meanwhile. Quiet when the server can't be
    /// reached, or has no alerts.
    public func loadAlertSenders() async {
        guard !isSample, raisesAlerts else { return }
        for _ in 0..<3 {
            let events = alertSenderEvents
            do {
                let senders = try await client.alertSenders()
                guard events == alertSenderEvents else { continue }
                alertSenders = senders
            } catch {
                reportPersonOnly(error)
            }
            return
        }
    }

    /// Puts a sender's choice in the list, once it is loaded, or takes it out.
    func apply(_ change: AlertSenderChange) {
        guard var senders = alertSenders else { return }
        let index = senders.firstIndex { $0.id == change.key }
        switch (index, change.sender) {
        case (let index?, let sender?): senders[index] = sender
        case (let index?, nil): senders.remove(at: index)
        case (nil, let sender?): senders.append(sender)
        case (nil, nil): return
        }
        alertSenders = senders
    }

    // MARK: Showing them

    /// `alert.raised`, each once, whether the event or the list below brought it.
    func take(_ alert: MailAlert) {
        guard alertsTold.insert(alert.id).inserted else { return }
        onAlerts?([alert])
    }

    /// After each connection: the alerts raised while the event stream was down, together. The first time they are only
    /// noted: they were raised before the app opened, and what they tell of is in the window.
    func loadMissedAlerts() async {
        guard onAlerts != nil, !isSample, raisesAlerts, let listed = try? await client.alerts() else { return }
        let missed = listed.filter { alertsTold.insert($0.id).inserted }
        if alertsAsked, !missed.isEmpty { onAlerts?(missed) }
        alertsAsked = true
    }

    /// Of the alerts a device shows, those with nothing left to tell: their mail was read, done or trashed, or their
    /// draft sent or deleted, here or elsewhere. One whose mail this device doesn't have is among them only when a
    /// refresh that began after it was shown didn't bring that mail.
    public func settled(_ shown: [ShownAlert]) async -> [ShownAlert] {
        var settled: [ShownAlert] = []
        for alert in shown where await isSettled(alert) { settled.append(alert) }
        return settled
    }

    private func isSettled(_ alert: ShownAlert) async -> Bool {
        let subject = alert.subject
        let refreshed = fetchedSince.map { $0 > alert.at } ?? false
        if subject.kind == .sendFailed {
            guard let id = subject.draftID, let draft = try? await local.draft(id: id) else { return refreshed }
            return draft.state != .failed
        }
        guard let id = subject.threadID, let thread = try? await local.thread(id: id) else { return refreshed }
        return subject.kind.isSettled(by: thread)
    }
}

/// An alert a device shows, or keeps in its list of them.
public struct ShownAlert: Hashable, Sendable {
    /// The name of its notification.
    public var id: String
    public var subject: AlertSubject
    /// When this device showed it.
    public var at: Date

    public init(id: String, subject: AlertSubject, at: Date) {
        self.id = id
        self.subject = subject
        self.at = at
    }
}

extension AlertKind {
    /// Whether an alert of this kind has nothing left to tell of `thread`, by the server's own rule for
    /// `GET /v1/alerts`: a code's or a chosen sender's mail may have been filed away as done before its alert, and a
    /// thread that comes back was read long ago.
    func isSettled(by thread: MailThread) -> Bool {
        if thread.trashed { return true }
        return switch self {
        case .comeBack: thread.done
        case .code, .sender: !thread.unread
        default: !thread.unread || thread.done
        }
    }
}
