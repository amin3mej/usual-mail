import Foundation
import SwiftUI
import Testing
import UsualMailKit

/// A store over `data` (the sample unless given) whose server takes every request and never answers, so what the
/// lists show is what the app shows at once, before the server answers. Its clock is the sample's moment. Cancel the
/// tasks that wait on it when done.
@MainActor
func heldStore(_ data: SampleData = .bundled) async throws -> MailStore {
    let client = APIClient(
        server: try ServerAddress(parsing: "mail.example.com"), token: "held", transport: HeldTransport())
    let now = data.now
    let store = MailStore(client: client, local: try await LocalStore.sample(data), clock: { now })
    await store.loadFromDisk()
    return store
}

/// Polls until `condition` holds, for what a task the test started reaches without telling it.
@MainActor
func waitUntil(
    _ what: String, timeout: Duration = .seconds(10), every turn: Duration = .milliseconds(5), _ condition: () -> Bool
) async throws {
    guard try await holds(within: timeout, every: turn, condition) else {
        Issue.record("Timed out waiting until \(what)")
        throw CancellationError()
    }
}

/// Whether `condition` holds within `time`, or before. The time is counted in turns of the main actor: other suites in
/// the process can keep it busy for seconds, in which a window under test gets no turn to draw or scroll.
@MainActor
func holds(within time: Duration, every turn: Duration, _ condition: () -> Bool) async throws -> Bool {
    for _ in 0..<max(1, Int(time / turn)) {
        if condition() { return true }
        try await Task.sleep(for: turn)
    }
    return condition()
}

/// Waits `time`, counted the same way.
@MainActor
func pause(_ time: Duration) async throws {
    _ = try await holds(within: time, every: .milliseconds(25)) { false }
}

extension View {
    /// Shows every change at once, for a test that reads where things end up: on a busy Mac a reveal under way can
    /// stand still for as long as one waits for it.
    func unanimated() -> some View {
        transaction {
            $0.animation = nil
            $0.disablesAnimations = true
        }
    }
}

/// A server that never answers: each request waits until its task is cancelled.
private struct HeldTransport: HTTPTransport {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await Task.sleep(for: .seconds(600))
        throw URLError(.timedOut)
    }

    func stream(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>) {
        try await Task.sleep(for: .seconds(600))
        throw URLError(.timedOut)
    }
}
