import Foundation

@testable import UsualMailKit

/// The stand-in server's alerts (docs/contract-alerts.md): whether `GET /v1/info` says it raises them, those
/// `GET /v1/alerts` lists (tests add them as raised), the senders chosen for, and this phone's registration, which tests
/// can drop as the server does when the relay or Apple refuses it.
extension SampleServer {
    struct AlertState {
        var raises = true
        var listed: [MailAlert] = []
        var registration: PushRegistration?
        /// Every registration given, in order.
        var given: [PushRegistration] = []
    }

    func alertsReply(method: String, parts: [String], body: Data) throws -> StubReply? {
        guard parts.first == "v1", state.withLock({ $0.alerts.raises }) else { return nil }
        switch (method, parts.dropFirst().joined(separator: "/")) {
        case ("GET", "alerts"):
            return .json(state.withLock { $0.alerts.listed })
        case ("GET", "alerts/senders"):
            return .json(data.alertSenders)
        case ("PUT", "alerts/senders"):
            return .json(choose(try JSONDecoder().decode([String: String].self, from: body)))
        case ("PUT", "devices/me/push"):
            let registration = try MailJSON.decoder().decode(PushRegistration.self, from: body)
            return state.withLock { state in
                let kept = state.alerts.registration == registration
                state.alerts.registration = registration
                state.alerts.given.append(registration)
                return .json(PushRegistered(kept: kept))
            }
        case ("DELETE", "devices/me/push"):
            state.withLock { $0.alerts.registration = nil }
            return .noContent
        case ("POST", "devices/me/push/test"):
            guard state.withLock({ $0.alerts.registration }) != nil else {
                return .error("conflict", "Alerts don't reach this device yet", status: 409)
            }
            return .json(PushTest(result: .sent))
        default: return nil
        }
    }

    /// Has the server list an alert, and returns the event it sends.
    func raise(_ alert: MailAlert) -> MailEvent {
        state.withLock { $0.alerts.listed.append(alert) }
        return .alertRaised(alert)
    }

    private func choose(_ input: [String: String]) -> AlertSender? {
        let key = SenderKey(inboxId: input["inboxId"] ?? "", address: input["address"] ?? "")
        return state.withLock { state in
            state.data.alertSenders.removeAll { $0.id == key }
            guard let alerts = input["alerts"], alerts != "default" else { return nil }
            let sender = AlertSender(
                inboxId: key.inboxId, address: key.address, alerts: SenderAlerts(rawValue: alerts), name: "Their name")
            state.data.alertSenders.append(sender)
            return sender
        }
    }
}
