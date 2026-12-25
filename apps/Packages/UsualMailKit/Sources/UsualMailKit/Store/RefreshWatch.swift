import Foundation
import Synchronization

/// Notes what changes while something is fetched (a refresh's lists, one thread's detail), so writing it doesn't remove
/// that for being missing from what was fetched earlier, or bring back what was removed meanwhile (`RefreshKeep`).
///
/// Inboxes, threads, records, drafts and rules carry versions, so a refresh never writes an older copy over a newer
/// one. What versions can't settle is removal: a list that no longer has something says nothing about when it went,
/// and a removal leaves no copy to compare. So the watch is only about removal: a thing made or brought back while
/// the lists were on their way isn't removed for being missing from them, and a thing removed meanwhile isn't brought
/// back. What was fetched is written by a transaction that reads these ids itself; every other write notes its ids
/// before it is queued, so nothing slips between the two.
final class RefreshWatch: Sendable {
    /// One fetch, from before it asks until it has written.
    struct Fetch: Hashable, Sendable {
        fileprivate let number: Int
    }

    private struct State {
        var begun = 0
        var changed: [Fetch: RefreshKeep] = [:]
    }

    private let state = Mutex(State())

    /// Starts noting changes. Called before anything is fetched.
    func begin() -> Fetch {
        state.withLock { state in
            state.begun += 1
            let fetch = Fetch(number: state.begun)
            state.changed[fetch] = RefreshKeep()
            return fetch
        }
    }

    /// Stops noting changes for it. Called once it has written.
    func end(_ fetch: Fetch) {
        state.withLock { $0.changed[fetch] = nil }
    }

    /// Notes ids that changed, for everything being fetched but the fetch that writes them itself.
    func note(_ ids: RefreshKeep, by own: Fetch? = nil) {
        state.withLock { state in
            for fetch in state.changed.keys where fetch != own { state.changed[fetch]?.formUnion(ids) }
        }
    }

    /// What changed since it began.
    func changed(since fetch: Fetch) -> RefreshKeep {
        state.withLock { $0.changed[fetch] ?? RefreshKeep() }
    }
}
