import Foundation
import Synchronization
import Testing

@testable import UsualMailKit

/// Reaching an iPhone (docs/contract-alerts.md, "Reaching an iPhone"): the relay's ticket, the phone's own key, and what
/// the server is given, at every opening.
struct PhonePushTests {
    /// A relay giving tickets in turn, or an answer of the test's.
    private final class Relay: HTTPTransport {
        let asked = Mutex<[URLRequest]>([])
        let refusal = Mutex<StubReply?>(nil)
        let unreachable = Mutex(false)

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            if unreachable.withLock({ $0 }) { throw URLError(.cannotFindHost) }
            let number = asked.withLock { asked in
                asked.append(request)
                return asked.count
            }
            let reply =
                refusal.withLock { $0 }
                ?? .json(["ticket": "ticket-\(number)", "expiresAt": "2027-05-15T09:30:00Z"])
            let response = HTTPURLResponse(
                url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
            return (reply.body, response)
        }

        func stream(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>) {
            throw URLError(.unsupportedURL)
        }
    }

    private final class Keep: PhoneReachStore {
        let kept = Mutex<PhoneReach?>(nil)
        func load() throws -> PhoneReach? { kept.withLock { $0 } }
        func save(_ reach: PhoneReach) throws { kept.withLock { $0 = reach } }
        func delete() throws { kept.withLock { $0 = nil } }
    }

    private let relay = Relay()
    private let keep = Keep()
    private let server = SampleServer()
    private let token = Data([0x0a, 0xff, 0x00])

    private func push(after days: Double = 0, host: String = "push.example") -> PhonePush {
        let now = SampleData.bundled.now + days * 24 * 60 * 60
        return PhonePush(relayHost: host, keep: keep, transport: relay, clock: { now })
    }

    private var given: [PushRegistration] { server.state.withLock { $0.alerts.given } }

    @Test func theFirstTimeItTakesATicketAndMakesAKeyTheRelayNeverSees() async throws {
        try await push().register(token: token, .development, with: server.client())
        let request = try #require(relay.asked.withLock { $0.first })
        #expect(request.httpMethod == "POST" && request.url?.absoluteString == "https://push.example/v1/tickets")
        #expect(request.jsonBody == json(#"{"token":"0aff00","environment":"development"}"#))
        let reach = try #require(try keep.load())
        #expect(reach.key.count == 32 && reach.ticket?.ticket == "ticket-1")
        #expect(
            given == [
                PushRegistration(
                    relay: "https://push.example", ticket: "ticket-1", key: reach.key.base64EncodedString())
            ])
        // The server is never told the token.
        #expect(!server.requests.contains { String(decoding: $0.httpBody ?? Data(), as: UTF8.self).contains("0aff00") })
    }

    @Test func eachOpeningGivesTheSameAgainUntilTheTicketIsOldOrTheTokenChanges() async throws {
        let client = server.client()
        try await push().register(token: token, .production, with: client)
        try await push(after: 29).register(token: token, .production, with: client)
        #expect(given.map(\.ticket) == ["ticket-1", "ticket-1"])
        try await push(after: 31).register(token: token, .production, with: client)
        try await push(after: 31).register(token: token + [1], .production, with: client)
        try await push(after: 31, host: "own.example").register(token: token + [1], .production, with: client)
        #expect(given.map(\.ticket) == ["ticket-1", "ticket-1", "ticket-2", "ticket-3", "ticket-4"])
        #expect(Set(given.map(\.key)).count == 1 && given.last?.relay == "https://own.example")
    }

    @Test func aRegistrationTheServerDroppedIsGivenWithAFreshTicket() async throws {
        let client = server.client()
        try await push().register(token: token, .production, with: client)
        // The relay or Apple refused it.
        server.state.withLock { $0.alerts.registration = nil }
        try await push(after: 1).register(token: token, .production, with: client)
        #expect(given.map(\.ticket) == ["ticket-1", "ticket-1", "ticket-2"])
        #expect(try keep.load()?.ticket?.ticket == "ticket-2")
        try await push(after: 2).register(token: token, .production, with: client)
        #expect(given.count == 4 && relay.asked.withLock { $0.count } == 2)
    }

    @Test func whyThereIsNoTicketIsSaidInWords() async throws {
        relay.refusal.withLock { $0 = .raw("busy", status: 503) }
        await #expect(throws: RelayError(words: "The alert relay answered 503, not a ticket for this iPhone.")) {
            try await push().register(token: token, .production, with: server.client())
        }
        relay.unreachable.withLock { $0 = true }
        let error = await #expect(throws: RelayError.self) {
            try await push().register(token: token, .production, with: server.client())
        }
        #expect(error?.words.hasPrefix("The alert relay couldn't be reached.") == true)
        #expect(try given.isEmpty && keep.load() == nil)
    }

    @Test func turnedOffTheServerAndThePhoneForgetIt() async throws {
        let client = server.client()
        try await push().register(token: token, .production, with: client)
        try await push().unregister(from: client)
        #expect(try keep.load() == nil && server.state.withLock { $0.alerts.registration } == nil)
        // On again: another key, so nothing sealed before opens.
        try await push().register(token: token, .production, with: client)
        #expect(Set(given.map(\.key)).count == 2)
    }
}
