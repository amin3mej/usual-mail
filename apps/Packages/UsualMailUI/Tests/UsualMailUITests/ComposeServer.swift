import Foundation

@testable import UsualMailKit

/// A server for the composer in a window: it keeps drafts, holds what is sent, writes the AI's answers and
/// translations, and finds people, each after `wait`, and notes what it was asked. With `silent`, it takes a request and never answers. Its
/// stores' clock moves only when told to (`advance`).
final class ComposeServer: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [String: Draft] = [:]
    private var made = 0
    private var asked: [String] = []
    private var quiet = false
    private var time = SampleData.bundled.now
    private let wait: Duration

    init(wait: Duration = .milliseconds(20)) {
        self.wait = wait
    }

    var requests: [String] { lock.withLock { asked } }
    var drafts: [Draft] { lock.withLock { kept.values.sorted { $0.id < $1.id } } }
    /// What went out, in order.
    var sent: [Draft] { drafts.filter { $0.state == .queued } }

    func silent(_ silent: Bool) { lock.withLock { quiet = silent } }
    func advance(by seconds: TimeInterval) { lock.withLock { time += seconds } }

    /// A store on it with this mail.
    @MainActor
    func store(_ data: SampleData = .bundled) async throws -> MailStore {
        let client = APIClient(server: try ServerAddress(parsing: "mail.example.com"), token: "none", transport: self)
        let store = MailStore(
            client: client, local: try await LocalStore.sample(data),
            clock: { [self] in lock.withLock { time } })
        await store.loadFromDisk()
        store.aiStatus = data.aiStatus
        store.serverInfo = ServerInfo(
            name: "usual-mail", version: "0.4.0", apiVersion: 1, sending: SendingInfo(maxFilesBytes: 25_000_000),
            drafting: true, translating: true)
        return store
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, let method = request.httpMethod else { throw URLError(.badURL) }
        let parts = url.path.split(separator: "/").map(String.init)
        lock.withLock { asked.append("\(method) \(url.path)") }
        try await Task.sleep(for: wait)
        while lock.withLock({ quiet }) { try await Task.sleep(for: .milliseconds(20)) }
        let body = request.httpBody ?? Data()
        switch (method, parts.dropFirst().first, parts.count) {
        case ("POST", "drafts", 3) where parts[2] == "ask":
            let input = try MailJSON.decoder().decode(DraftAskInput.self, from: body)
            return try answer(DraftAskResult(text: Self.answer(to: input.threadId), sentRead: 2), to: url)
        case ("POST", "messages", 4) where parts[3] == "translate":
            let input = try MailJSON.decoder().decode(TranslateInput.self, from: body)
            return try answer(
                Translation(messageId: parts[2], language: input.language ?? "en", text: Self.translation), to: url)
        case ("POST", "drafts", 2):
            return try answer(keep(try MailJSON.decoder().decode(DraftInput.self, from: body)), to: url)
        case ("POST", "drafts", 4) where parts[3] == "send":
            return try answer(try hold(parts[2]), to: url)
        default: throw URLError(.cannotConnectToHost)
        }
    }

    /// What the AI writes about a conversation.
    static func answer(to thread: String) -> String { "The AI's answer in \(thread)" }

    /// A mail in another language.
    static let translation = String(repeating: "Ein langer Satz aus Wörtern. ", count: 40)

    private func keep(_ input: DraftInput) -> Draft {
        lock.withLock {
            let old = input.id.flatMap { kept[$0] }
            if old == nil { made += 1 }
            let draft = Draft(
                id: old?.id ?? "drf_c\(made)", inboxId: input.inboxId, threadId: input.threadId,
                inReplyToMessageId: input.inReplyToMessageId, from: input.from, to: input.to, cc: input.cc ?? [],
                bcc: input.bcc ?? [], subject: input.subject, body: input.body, quote: input.quote,
                forwardOf: input.forwardOf, files: old?.files ?? [], createdBy: .person(deviceId: "dev_test"),
                state: .draft, updatedAt: SampleData.bundled.now, version: (old?.version ?? 0) + 1)
            kept[draft.id] = draft
            return draft
        }
    }

    private func hold(_ id: String) throws -> Draft {
        try lock.withLock {
            guard var draft = kept[id], draft.state == .draft else { throw URLError(.badServerResponse) }
            draft.state = .queued
            draft.sendAt = SampleData.bundled.now.addingTimeInterval(10)
            draft.version += 1
            kept[id] = draft
            return draft
        }
    }

    private func answer(_ body: some Encodable, to url: URL) throws -> (Data, HTTPURLResponse) {
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])
        guard let response else { throw URLError(.badServerResponse) }
        return (try MailJSON.encoder().encode(body), response)
    }

    func stream(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>) {
        throw URLError(.cannotConnectToHost)
    }
}
