import Foundation

extension MailStore {
    /// A thread with its messages, only to look at (the feed shows each newsletter's mail this way): the server's copy,
    /// stored on the device as `open` stores it, so the lists stay right, or the device's own copy when the server
    /// can't be asked. Unlike `open`, it never marks the thread read and leaves `openThreadID` and `openThread` alone.
    /// A failure raises no problem, since nobody asked for this thread; a lost connection or token still shows.
    public func detail(threadID: String) async -> ThreadDetail? {
        let stored = try? await local.detail(threadId: threadID)
        do {
            let fetched = try await keep { try await client.thread(id: threadID) }
            // The lists read threads and drafts, not messages: reload them only when one of those changed.
            if stored?.thread != fetched.thread || stored?.drafts != fetched.drafts { await reloadLists() }
            return fetched
        } catch {
            if let apiError = error as? APIError, apiError.isOffline || apiError.code == .unauthorized {
                report(apiError, quietlyIfOffline: true)
            }
            return stored
        }
    }

    /// Fetches a thread's detail and stores it. A draft saved, sent or deleted while it was on its way is newer than what
    /// it says, so it neither takes that draft away nor brings it back.
    func keep(_ fetch: () async throws -> ThreadDetail) async throws -> ThreadDetail {
        let watch = self.watch
        let fetching = watch.begin()
        defer { watch.end(fetching) }
        var detail = try await fetch()
        detail.thread = pendingThreads.serverSent(detail.thread, for: detail.thread.id)
        let fetched = detail
        let ids = RefreshKeep(threads: [fetched.thread.id], drafts: Set(fetched.drafts.map(\.id)))
        await write(ids, by: fetching) { try $0.save(fetched, keeping: watch.changed(since: fetching).drafts) }
        return fetched
    }

    /// Fetches the open thread's detail again after a newer copy of it arrived (`thread.changed`), or the server is
    /// back, as `open` does but without marking it read, unless it hadn't shown yet: its messages, and their sender
    /// pictures, come only with the detail. Nothing happens once the thread is closed; failing quietly, as
    /// `detail(threadID:)` does, leaves the copy shown.
    func reloadOpenThread(_ threadID: String) async {
        guard openThreadID == threadID, await detail(threadID: threadID) != nil, openThreadID == threadID else {
            return
        }
        try? await showOpenThread()
        // Opened while the server couldn't be asked, it is read now that it shows.
        guard unreadOnceShown == threadID, let shown = openThread?.thread, shown.id == threadID else { return }
        unreadOnceShown = nil
        if Self.opensUnread(shown) { await markRead(threadID) }
    }

    /// Shows the open thread as the copy has it now; one it doesn't have stays as it shows.
    func showOpenThread() async throws {
        guard let id = openThreadID else { return }
        let reading = openReadings.begin()
        let stored = try await local.detail(threadId: id)
        await hasRead(.openThread)
        // Overtaken, or the thread was left meanwhile.
        guard openReadings.shows(reading), openThreadID == id, let stored else { return }
        openThread = stored
    }
}
