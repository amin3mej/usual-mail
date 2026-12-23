import CryptoKit
import Foundation

/// Which of Apple's two push services a build's device token belongs to.
public enum PushEnvironment: String, Codable, Sendable {
    case development, production
}

/// Makes this iPhone reachable for its server's alerts (docs/contract-alerts.md, "Reaching an iPhone"): takes a ticket
/// from the relay for the device token Apple gave, makes the key the alerts are sealed with, and gives both to the
/// person's server. The relay never gets the key; the server never gets the token.
public struct PhonePush: Sendable {
    /// `https://` and the relay's host.
    let relay: String
    let keep: any PhoneReachStore
    let transport: any HTTPTransport
    let clock: @Sendable () -> Date

    /// From when a kept ticket is replaced. The relay takes one for 180 days.
    static let ticketAge: TimeInterval = 30 * 24 * 60 * 60

    public init(
        relayHost: String, keep: any PhoneReachStore, transport: any HTTPTransport = URLSessionTransport(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        relay = "https://\(relayHost)"
        self.keep = keep
        self.transport = transport
        self.clock = clock
    }

    /// Gives the server this phone's registration, as the app does each time it opens. The kept ticket serves while it is
    /// for this token and relay and not too old; when the server had dropped it, because the relay or Apple refused it, a
    /// fresh one is given.
    public func register(token: Data, _ environment: PushEnvironment, with client: APIClient) async throws {
        var reach = (try? keep.load()) ?? PhoneReach(key: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
        let kept = reach.ticket.flatMap { serves($0, token) ? $0 : nil }
        let ticket: PhoneReach.Ticket
        if let kept { ticket = kept } else { ticket = try await askRelay(for: token, environment) }
        if try await give(ticket, &reach, to: client).kept || kept == nil { return }
        _ = try await give(try await askRelay(for: token, environment), &reach, to: client)
    }

    /// Alerts stop reaching this phone: the server forgets it, and so does the phone.
    public func unregister(from client: APIClient) async throws {
        try await client.removePush()
        try keep.delete()
    }

    private func serves(_ ticket: PhoneReach.Ticket, _ token: Data) -> Bool {
        ticket.token == token && ticket.relay == relay && clock().timeIntervalSince(ticket.madeAt) < Self.ticketAge
    }

    /// Kept here first, so the phone can open whatever the server seals from now on.
    private func give(
        _ ticket: PhoneReach.Ticket, _ reach: inout PhoneReach, to client: APIClient
    ) async throws -> PushRegistered {
        reach.ticket = ticket
        try keep.save(reach)
        return try await client.registerPush(
            PushRegistration(relay: relay, ticket: ticket.ticket, key: reach.key.base64EncodedString()))
    }

    private func askRelay(for token: Data, _ environment: PushEnvironment) async throws -> PhoneReach.Ticket {
        struct Input: Encodable {
            var token: String
            var environment: PushEnvironment
        }
        struct Answer: Decodable {
            var ticket: String
        }
        var request = URLRequest(url: URL(string: "\(relay)/v1/tickets")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let hex = token.map { String(format: "%02x", $0) }.joined()
        request.httpBody = try JSONEncoder().encode(Input(token: hex, environment: environment))
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch let error as URLError where error.code != .cancelled {
            throw RelayError(words: "The alert relay couldn't be reached. \(error.localizedDescription)")
        }
        guard response.statusCode == 200, let answer = try? JSONDecoder().decode(Answer.self, from: data) else {
            throw RelayError(words: "The alert relay answered \(response.statusCode), not a ticket for this iPhone.")
        }
        return PhoneReach.Ticket(ticket: answer.ticket, relay: relay, token: token, madeAt: clock())
    }
}

/// Why the relay gave no ticket, in words.
public struct RelayError: LocalizedError, Hashable, Sendable {
    public let words: String

    public var errorDescription: String? { words }
}
