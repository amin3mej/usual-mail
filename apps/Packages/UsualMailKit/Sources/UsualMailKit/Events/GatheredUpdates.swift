import Foundation
import Synchronization

/// An event stream's updates, all that came since the last were taken together. After an action on thousands of mails
/// the server says thousands of times what changed, and taken one by one each would write the copy and read every list.
public struct GatheredUpdates: AsyncSequence, Sendable {
    public typealias Element = [EventStream.Update]

    fileprivate final class Pile: Sendable {
        private let updates = Mutex<[EventStream.Update]>([])

        func add(_ update: EventStream.Update) {
            updates.withLock { $0.append(update) }
        }

        func take() -> [EventStream.Update] {
            updates.withLock { updates in
                defer { updates = [] }
                return updates
            }
        }
    }

    private let pile = Pile()
    /// One signal at most waits: whoever comes for it takes the whole pile.
    private let signals: AsyncStream<Void>

    init(_ updates: AsyncStream<EventStream.Update>) {
        let (signals, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        self.signals = signals
        let pump = Task { [pile] in
            for await update in updates {
                pile.add(update)
                signal.yield()
            }
            signal.finish()
        }
        signal.onTermination = { _ in pump.cancel() }
    }

    public struct AsyncIterator: AsyncIteratorProtocol {
        fileprivate let pile: Pile
        fileprivate var signals: AsyncStream<Void>.Iterator

        public mutating func next() async -> Element? {
            while await signals.next() != nil {
                let updates = pile.take()
                if !updates.isEmpty { return updates }
            }
            return nil
        }
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(pile: pile, signals: signals.makeAsyncIterator())
    }
}
