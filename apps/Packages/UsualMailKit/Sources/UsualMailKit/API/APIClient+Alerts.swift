import Foundation

/// Alerts for mail that matters (docs/contract-alerts.md). All a person's: an agent's token is answered `needs_person`.
extension APIClient {
    /// The last hour's alerts that still tell of something, oldest first: what `alert.raised` may have missed.
    public func alerts() async throws -> [MailAlert] {
        try await send(request(.get, "/v1/alerts"))
    }

    /// The senders the person chose for, in every inbox.
    public func alertSenders() async throws -> [AlertSender] {
        try await send(request(.get, "/v1/alerts/senders"))
    }

    /// Chooses for a sender in an inbox; nil lets them follow the inbox again, and is answered with nil.
    public func setAlerts(_ alerts: SenderAlerts?, address: String, inboxId: String) async throws -> AlertSender? {
        struct Body: Encodable {
            var inboxId: String
            var address: String
            var alerts: String
        }
        let body = Body(inboxId: inboxId, address: address, alerts: alerts?.rawValue ?? "default")
        return try await sendOptional(request(.put, "/v1/alerts/senders", body: body))
    }

    // MARK: Reaching this phone

    /// Alerts reach this device through a relay from now on.
    public func registerPush(_ registration: PushRegistration) async throws -> PushRegistered {
        try await send(request(.put, "/v1/devices/me/push", body: registration))
    }

    /// None reaches it that way any more.
    public func removePush() async throws {
        try await sendWithoutReply(request(.delete, "/v1/devices/me/push"))
    }

    /// Sends one alert to this device and says how handing it over went. `conflict` when it isn't registered.
    public func testPush() async throws -> PushTest {
        try await send(request(.post, "/v1/devices/me/push/test"))
    }
}
