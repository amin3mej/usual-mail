import Foundation

@testable import UsualMailKit

/// A server that keeps the rules it is given, says `fits` mails are each match's, and sorts them all when asked to.
/// With `refuse` it answers every change with those words instead, and with `hold` no change until it is let go.
final class RuleServer: HTTPTransport, @unchecked Sendable {
    struct Ask: Equatable {
        let route: String
        let body: JSONValue?
    }

    private let lock = NSLock()
    private var rules = SampleData.bundled.rules
    private let fits: Int
    private var asked: [Ask] = []
    private var refusal: String?
    private var isHeld = false

    init(fits: Int = 0) {
        self.fits = fits
    }

    /// What was changed through it, in order.
    var changes: [Ask] { lock.withLock { asked } }
    var routes: [String] { changes.map(\.route) }

    func refuse(_ words: String?) { lock.withLock { refusal = words } }
    func hold(_ held: Bool) { lock.withLock { isHeld = held } }

    @MainActor
    func store(_ data: SampleData = .bundled, tasks: Bool = true) async throws -> MailStore {
        let client = APIClient(server: try ServerAddress(parsing: "mail.example.com"), token: "none", transport: self)
        let store = MailStore(client: client, local: try await LocalStore.sample(data))
        await store.loadFromDisk()
        store.serverInfo = ServerInfo(
            name: "usual-mail", version: "0.4.0", apiVersion: 1, tasks: tasks, ruleMatches: true)
        return store
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, let method = request.httpMethod else { throw URLError(.badURL) }
        let parts = url.path.split(separator: "/").map(String.init)
        if method == "GET", parts.suffix(2) == ["rules", "matches"] {
            let mail = SampleData.bundled.threads.filter { $0.id == "thr_4" }
            return try answer(RuleMatches(threads: fits, newest: fits > 0 ? mail : []), to: url)
        }
        guard method != "GET", parts.contains("rules") else { throw URLError(.cannotConnectToHost) }
        let body = try request.httpBody.map { try MailJSON.decoder().decode(JSONValue.self, from: $0) }
        let refused = lock.withLock {
            asked.append(Ask(route: "\(method) \(url.path)", body: body))
            return refusal
        }
        while lock.withLock({ isHeld }) { try await Task.sleep(for: .milliseconds(5)) }
        if let refused {
            return try answer(["error": ["code": "invalid", "message": refused]], to: url, status: 400)
        }
        return try lock.withLock { try change(method, parts, request.httpBody ?? Data(), url) }
    }

    private func change(_ method: String, _ parts: [String], _ body: Data, _ url: URL) throws -> (
        Data, HTTPURLResponse
    ) {
        let index = rules.firstIndex { $0.id == parts[2] }
        switch (method, parts.last) {
        case ("POST", "rules"):
            let made = try MailJSON.decoder().decode(RulePatch.self, from: body)
            guard let text = made.text, let match = made.match, let then = made.then else { throw URLError(.badURL) }
            rules.append(
                Rule(
                    id: "rul_new", inboxId: parts[2], text: text, match: match, then: then, source: .person,
                    createdBy: .person(deviceId: "dev_1"), createdAt: SampleData.bundled.now))
            return try answer(rules[rules.count - 1], to: url)
        case ("POST", "apply"):
            guard let index else { throw URLError(.fileDoesNotExist) }
            return try answer(ApplyRuleResult(batch: "bat_1", changed: fits, rule: rules[index]), to: url)
        case ("PATCH", _):
            guard let index else { throw URLError(.fileDoesNotExist) }
            let patch = try MailJSON.decoder().decode(RulePatch.self, from: body)
            rules[index].text = patch.text ?? rules[index].text
            rules[index].match = patch.match ?? rules[index].match
            rules[index].then = patch.then ?? rules[index].then
            rules[index].enabled = patch.enabled ?? rules[index].enabled
            rules[index].version += 1
            return try answer(rules[index], to: url)
        case ("DELETE", _):
            if let index { rules.remove(at: index) }
            return try answer([String](), to: url)
        default: throw URLError(.badURL)
        }
    }

    private func answer(_ body: some Encodable, to url: URL, status: Int = 200) throws -> (Data, HTTPURLResponse) {
        let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])
        guard let response else { throw URLError(.badServerResponse) }
        return (try MailJSON.encoder().encode(body), response)
    }

    func stream(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>) {
        throw URLError(.cannotConnectToHost)
    }
}
