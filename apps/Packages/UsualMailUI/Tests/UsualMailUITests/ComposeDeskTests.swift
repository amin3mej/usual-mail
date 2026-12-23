import Foundation
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// The mails being written, apart from their windows: one that closes while the server can't be reached comes back
/// with its words; another server's never do.
@MainActor
struct ComposeDeskTests {
    @Test func withoutAStoreNothingIsWritten() {
        #expect(ComposeDesk().model(for: .new()) == nil)
    }

    @Test func oneThatCouldNotBeSavedComesBackWithItsWords() async throws {
        let desk = ComposeDesk()
        desk.take(try await unreachableStore())
        let target = ComposeTarget.new(inboxId: "inb_harbor")
        let model = try #require(desk.model(for: target))
        await model.open()
        model.body = "Half a thought"
        #expect(await desk.closed(model))
        let again = try #require(desk.model(for: target))
        #expect(again === model && again.body == "Half a thought")
        // Taken once: the next one asked for is new.
        let fresh = try #require(desk.model(for: target))
        #expect(fresh !== model)
    }

    @Test func anEmptyOneIsGoneWithItsWindow() async throws {
        let desk = ComposeDesk()
        desk.take(try await unreachableStore())
        let model = try #require(desk.model(for: .new(inboxId: "inb_harbor")))
        await model.open()
        #expect(await desk.closed(model) == false)
    }

    @Test func anotherServerNeverGetsThem() async throws {
        let desk = ComposeDesk()
        desk.take(try await unreachableStore())
        let target = ComposeTarget.new(inboxId: "inb_harbor")
        let model = try #require(desk.model(for: target))
        await model.open()
        model.body = "Half a thought"
        let other = try await unreachableStore()
        desk.take(other)
        #expect(await desk.closed(model) == false)
        let fresh = try #require(desk.model(for: target))
        #expect(fresh.store === other)
        desk.clear()
        #expect(desk.store == nil && desk.model(for: target) == nil)
    }

    /// A store whose server can't be reached.
    private func unreachableStore() async throws -> MailStore {
        let client = APIClient(
            server: try ServerAddress(parsing: "mail.example.com"), token: "held", transport: DownTransport())
        let store = MailStore(
            client: client, local: try await LocalStore.sample(.bundled), clock: { SampleData.bundled.now })
        await store.loadFromDisk()
        return store
    }

    private struct DownTransport: HTTPTransport {
        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            throw URLError(.cannotConnectToHost)
        }

        func stream(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>) {
            throw URLError(.cannotConnectToHost)
        }
    }
}
