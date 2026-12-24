import Foundation

@testable import UsualMailKit

/// A server with these agents and, for each of them, the same log a page at a time. With `refuse` it answers with those
/// words instead, and it notes what it was asked.
final class AgentServer: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let agents: [Device]
    private let pages: [[AgentLogEntry]]
    private var asked: [String] = []
    private var refusal: String?

    init(_ agents: [Device], log pages: [[AgentLogEntry]] = [[]]) {
        self.agents = agents
        self.pages = pages
    }

    func refuse(_ words: String?) { lock.withLock { refusal = words } }

    /// How often `route` was asked, its query included.
    func asked(_ route: String) -> Int { lock.withLock { asked.count { $0 == route } } }

    /// A store of the sample's mail; without `limits` its server is older than 0.4.0.
    @MainActor
    func store(limits: Bool = true, connect: String? = "https://mail.example/mcp") async throws -> MailStore {
        let client = APIClient(server: try ServerAddress(parsing: "mail.example.com"), token: "none", transport: self)
        let now = SampleData.bundled.now
        let store = MailStore(client: client, local: try await LocalStore.sample(.bundled), clock: { now })
        await store.loadFromDisk()
        store.serverInfo = ServerInfo(
            name: "usual-mail", version: "0.4.0", apiVersion: 1, agents: limits ? AgentsInfo(connect: connect) : nil)
        return store
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, let method = request.httpMethod else { throw URLError(.badURL) }
        let query = url.query().map { "?\($0)" } ?? ""
        let refused = lock.withLock {
            asked.append("\(method) \(url.path)\(query)")
            return refusal
        }
        if let refused {
            return try answer(["error": ["code": "invalid", "message": refused]], to: url, status: 400)
        }
        switch (method, url.path) {
        case ("GET", "/v1/devices"): return try answer(agents, to: url)
        case ("GET", "/v1/inboxes"): return try answer(SampleData.bundled.inboxes, to: url)
        case ("GET", let path) where path.hasSuffix("/log"):
            let cursor = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "cursor" }?.value
            let page = cursor.flatMap(Int.init) ?? 0
            return try answer(
                Page(items: pages[page], nextCursor: page + 1 < pages.count ? "\(page + 1)" : nil), to: url)
        default: throw URLError(.cannotConnectToHost)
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
