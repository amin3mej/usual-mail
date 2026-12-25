import Foundation
import Observation

/// The state the interface shows, for one paired server.
///
/// It reads the on-device copy first, so the app opens instantly and works offline, then refreshes from the
/// server and follows its events. Actions show at once, take the threads the server answers with, and are
/// undone on screen if the server refuses them. Of two copies of an inbox, a thread, a record, a draft, a rule, the
/// counts or the AI's status or settings, the one with the higher version wins, wherever it came from. Everything runs on the main actor; the disk and the network
/// are awaited.
@MainActor
@Observable
public final class MailStore {
    public internal(set) var lists = MailLists.empty {
        didSet { listsRevision &+= 1 }
    }
    /// Rises with every new `lists`, so what is worked out from the lists can be kept until they change (the apps'
    /// Tasks row index, built once per change rather than on every redraw: the last check of 2026-12-05).
    public private(set) var listsRevision = 0
    public internal(set) var openThreadID: String?
    /// The open thread with its messages, from the copy, then from the server.
    public internal(set) var openThread: ThreadDetail?
    /// The open thread, while the server couldn't be asked for it and this device hasn't got it: to mark read once it
    /// shows.
    @ObservationIgnored var unreadOnceShown: String?
    /// A question to turn the person's correction into a rule.
    public internal(set) var teachPrompt: TeachPrompt?
    public internal(set) var lastAction: RecentAction?
    /// What came of the last undo that has to be said (`MailStore+Undo`).
    public internal(set) var undoneStep: UndoneStep?
    /// The last thing the person asked for that didn't happen, from the server's refusal or, later, the mailbox's.
    public internal(set) var refusedAsk: RefusedAsk?
    /// The mails sent from this device that the person hasn't seen off yet, oldest first: held so they can be taken
    /// back, on their way, just sent, or not sent (`MailStore+Outgoing`).
    public internal(set) var outgoing: [OutgoingMail] = []
    public internal(set) var connection = ConnectionState.connecting
    public internal(set) var problem: Problem?
    /// How many threads wait in each inbox's triage queue, from `triage.pending` events.
    public internal(set) var triagePending: [String: Int] = [:]
    /// How many threads each list holds, per inbox and in all, as the server counts them: from the refresh and
    /// `counts.changed`, the higher version kept, and from the copy on disk while offline. Tab badges and Home's New
    /// count come from here; nil until the server has answered once.
    public internal(set) var counts: Counts?
    /// Whether the server's AI works, and how much it still has to do: from the refresh and `ai.status.changed`, the
    /// higher version kept, and from the copy on disk while offline.
    public internal(set) var aiStatus: AiStatus?
    /// The AI's settings, without the key. Only a person's device gets them; nil until fetched, and a refusal leaves
    /// them as they were.
    public internal(set) var aiSettings: AiSettings?
    /// How many days back a new inbox's first sync reaches, the one setting for old mail: from the refresh,
    /// `loadFirstSyncWindow()` and `updateFirstSync(days:)`. Only a person's device gets it; nil until fetched. Not
    /// kept on disk.
    public internal(set) var firstSyncWindow: FirstSyncWindow?
    /// What the server's AI used of the person's account, cut in this Mac's time zone: from `loadAiUsage()`, which
    /// Settings calls. Only a person's device gets it; nil until fetched, so nothing is ever shown as zero. Not kept
    /// on disk.
    public internal(set) var aiUsage: AiUsage?
    /// The blocked senders in every inbox, newest block first: from `loadBlockedSenders()`, which Settings' Blocked tab
    /// calls, and `sender.changed`; loaded again on reconnecting once loaded. Only a person's device gets them; nil
    /// until fetched. Not kept on disk.
    public internal(set) var blockedSenders: BlockedSenderList?
    /// The senders the person chose alerts for on their own, in every inbox, in no order: from each connection and
    /// `alert.sender.changed`. Only a person's device gets them; nil until fetched. Not kept on disk.
    public internal(set) var alertSenders: [AlertSender]?
    /// What the server says it is (`/v1/info`): its version and API version, for Settings' About tab. Nil until
    /// `loadServerInfo()` hears from it. Not kept on disk.
    public internal(set) var serverInfo: ServerInfo?
    /// The newest one-time code, for the code pill: from `GET /v1/codes/recent` at each refresh (the app
    /// opening, coming back to the front on the iPhone, reconnecting) and from `code.changed`, and nil once it has
    /// been shown its five minutes (`RecentCode.endsAt`). Only a person's devices get it; nil from a server older than
    /// 0.1.6, which has no such route. Not kept on disk. Nil too while a newer sign-in link is shown (`recentLink`).
    public internal(set) var recentCode: RecentCode?
    /// The newest sign-in link, for the link pill (since 2026-12-01), as the code: only while it is newer than the
    /// code, and only one the pill shows (`RecentLink.shows`). Nil from a server that sends none.
    public internal(set) var recentLink: RecentLink?
    /// When the code or link shown stops being shown, by this device's clock: five minutes after its mail arrived by
    /// the server's, moved by how far the two clocks are apart. Nil while there is neither.
    public internal(set) var recentCodeEnd: Date?

    /// What the pill shows: the code, or the sign-in link when that is newer.
    public var recentPill: RecentPill? { RecentPill(code: recentCode, link: recentLink) }
    /// True for the sample (`MailStore.sample`), which has no server behind it.
    public internal(set) var isSample = false
    public internal(set) var isRefreshing = false
    /// Whether the copy may be behind the server: from the start, after the app went to the background or was away a
    /// long time, or the Mac woke (`markBehind()`, `reconnect()`), and from each time the event stream drops or
    /// (re)connects, until a refresh started after that has fetched and loaded its lists while the stream is up. So a
    /// refresh that ends before the stream's first connection, or during its wait to reconnect, leaves it set; the one
    /// that follows each connection clears it. The Feed holds the marks it would send meanwhile, since a post read and
    /// marked unread elsewhere would still look new to it (`FeedSeen`). False for the sample, which has no server to be
    /// behind.
    public internal(set) var mayBeBehind = true
    public internal(set) var hasLoadedFromDisk = false

    @ObservationIgnored let client: APIClient
    @ObservationIgnored let local: LocalStore
    @ObservationIgnored let events: EventStream?
    @ObservationIgnored let clock: @Sendable () -> Date
    /// Sender pictures, loaded through this store's server with its token and kept on the device by id.
    @ObservationIgnored public let senderPictures: SenderPictures
    /// The files of mail this device has fetched.
    @ObservationIgnored public let files: MailFiles
    /// Called when the server refuses this device's token.
    @ObservationIgnored public var onUnauthorized: (@MainActor () -> Void)?
    /// Shows alerts on this device, oldest first: one as it is raised, or those raised while the event stream was down.
    /// The Mac's; an iPhone's come from Apple, with the app closed too.
    @ObservationIgnored public var onAlerts: (@MainActor ([MailAlert]) -> Void)?

    @ObservationIgnored var pendingThreads = PendingChanges<MailThread>()
    @ObservationIgnored var pendingRecords = PendingChanges<ActionRecord>()
    /// Where each of the person's own actions found its thread, so undo can show it back at once.
    @ObservationIgnored var undoSnapshots: [String: ThreadPlacement] = [:]
    /// The person's own actions that can still be taken back, oldest first, `lastAction` among them; how many things
    /// they asked for so far, how many of those actions the server hasn't answered yet, and who waits for that; and the
    /// undo under way (`MailStore+Undo`).
    @ObservationIgnored var ownActions: [OwnAction] = []
    @ObservationIgnored var asksMade = 0
    @ObservationIgnored var asksOnTheirWay = 0
    @ObservationIgnored var askWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored var goingBack: Task<UndoneNewest, Never>?
    /// Threads `markRead(opening:)` is marking read, which opening one of them doesn't mark again.
    @ObservationIgnored var readsOnTheirWay: Set<String> = []
    /// The rows unblocking took away, by the record that unblocked them, so undoing it shows the row again at once.
    @ObservationIgnored var unblockedRows: [String: BlockedSender] = [:]
    /// How senders with a page open stood before the person let them in or blocked them, by that action's record, for
    /// undoing it.
    @ObservationIgnored var standingsBefore: [String: (sender: SenderKey, standing: SenderStanding)] = [:]
    /// `sender.changed` and `unsubscribe.changed` events that came while the blocked senders were being fetched, to
    /// apply on top of the answer; nil while no fetch is under way.
    @ObservationIgnored var senderChangesWhileLoading: [BlockedSenderChange]?
    /// How many `code.changed` events have come, so a fetch of the code that one overtook doesn't show an older code.
    @ObservationIgnored var codeEvents = 0
    /// How many `alert.sender.changed` events have come, so an answer one overtook doesn't replace it.
    @ObservationIgnored var alertSenderEvents = 0
    /// The alerts this launch has shown or noted, and whether it has asked for those it may have missed.
    @ObservationIgnored var alertsTold: Set<String> = []
    @ObservationIgnored var alertsAsked = false
    /// When the newest refresh that ended well began, by this device's clock.
    @ObservationIgnored var fetchedSince: Date?
    /// `start()`, running on its own (`keepFollowing()`).
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored let composers = OpenComposers()
    @ObservationIgnored let senderPages = OpenSenderPages()
    /// Takes the code away when its five minutes end.
    @ObservationIgnored var codeEnd: Task<Void, Never>?
    @ObservationIgnored let watch = RefreshWatch()
    @ObservationIgnored private var refreshAgain = false
    /// Fetches started so far, the newest that ended well, and the count when the copy last fell behind: only a fetch
    /// started after it can bring the copy level (`mayBeBehind`).
    @ObservationIgnored var fetchesStarted = 0
    @ObservationIgnored private var fetchedWell = 0
    @ObservationIgnored var behindMark: Int? = 0
    /// Whether the event stream is up, so changes on the server reach the copy as they happen; true without a stream,
    /// as there is then nothing to wait for.
    @ObservationIgnored var streamUp: Bool
    /// Whether the last fetch failed, or the lists after it didn't load, and the refresh trying again while the copy
    /// may be behind (`catchUp`).
    @ObservationIgnored var lastFetchFailed = false
    @ObservationIgnored var lastListsFailed = false
    /// How many stream restarts `reconnect()` has asked for, so a connection begun before the latest is known.
    @ObservationIgnored var restartsAsked = 0
    @ObservationIgnored var catchUpTask: Task<Void, Never>?
    @ObservationIgnored var catchUpTries = 0
    /// Waits before each try of `catchUp`; the tests' own.
    @ObservationIgnored var catchUpSleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    #if DEBUG
        /// Called before the lists are read from the copy, and once each part is; the tests' own, to make a reading
        /// fail or wait.
        @ObservationIgnored var readingLists: (@MainActor () async throws -> Void)?
        @ObservationIgnored var haveRead: (@MainActor (CopyPart) async -> Void)?
    #endif
    @ObservationIgnored var listReadings = Readings()
    @ObservationIgnored var openReadings = Readings()
    /// Waiting for the refresh under way to end, its lists loaded (`refreshed()`).
    @ObservationIgnored private var refreshWaiters: [CheckedContinuation<Void, Never>] = []
    /// Each thread's unread stamp (`unreadStamp(of:)`), the unread flag and version each thread had when the lists last
    /// held it, and the last stamp given.
    @ObservationIgnored var unreadStamps: [String: Int] = [:]
    @ObservationIgnored var unreadSeen: [String: UnreadSeen] = [:]
    /// The threads the lists held at the last reload; nil before the first.
    @ObservationIgnored var listedAtLastReload: Set<String>?
    @ObservationIgnored var unreadStampCount = 0
    @ObservationIgnored private var comeBackTimer: Task<Void, Never>?
    /// Whether Handled shows silent records; `lists.includesSilent` says what the lists hold.
    @ObservationIgnored var showsSilent = false

    /// - Parameters:
    ///   - senderPictures: where sender pictures come from; by default through `client`, kept in the app's caches folder
    ///     (`SenderPictures.defaultDirectory`).
    ///   - files: where the files of mail come from; by default through `client`, kept in the app's temporary folder.
    public init(
        client: APIClient, local: LocalStore, events: EventStream? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }, senderPictures: SenderPictures? = nil,
        files: MailFiles? = nil
    ) {
        self.client = client
        self.local = local
        self.events = events
        streamUp = events == nil
        self.clock = clock
        self.senderPictures = senderPictures ?? SenderPictures(client: client)
        self.files = files ?? MailFiles(client: client)
        self.files.words = { [weak self] error, file in
            self?.fileWords(error, file) ?? error.localizedDescription
        }
    }

    /// The server this store talks to, for building links to its attachment route.
    public var apiClient: APIClient { client }

    /// The store's "now": the Mac's clock, or the sample's moment in the sample mode, which shows the sample at its
    /// own times. The screens that say "today" read it, so the sample's notifications fall where the sample means.
    public var now: Date { clock() }

    /// Shows the copy on disk, refreshes from the server and follows its events until the calling task is
    /// cancelled. Without an event stream it refreshes once.
    public func start() async {
        if !hasLoadedFromDisk { await loadFromDisk() }
        guard let events else {
            await refresh()
            return
        }
        Task { await refresh() }
        for await updates in events.gathered() {
            guard await follow(updates) else { return }
        }
    }

    /// `start()` on a task of the store's own, for a window that may close while the app goes on: the Mac's, whose alerts
    /// come then too. Asked again, as by the window opened again, it changes nothing.
    public func keepFollowing() {
        guard following == nil else { return }
        following = Task { [weak self] in
            await self?.start()
            self?.following = nil
        }
    }

    /// Ends `keepFollowing()`: this device no longer belongs to the server.
    func stopFollowing() {
        following?.cancel()
    }

    public func loadFromDisk() async {
        await reloadLists()
        hasLoadedFromDisk = true
    }

    /// Fetches everything from the server and brings the copy in line. Events keep arriving meanwhile and are
    /// shown at once; versions keep the refresh from writing an older copy over them, and what changed while it
    /// fetched isn't removed for being missing from its lists (`RefreshWatch`). A refresh asked for while one runs
    /// makes it run again.
    public func refresh() async {
        guard beginRefresh() else { return }
        await runRefresh()
    }

    /// Starts a refresh, or asks the one running to run again, without waiting for it: `isRefreshing` is true when this
    /// returns. With `refreshed(within:)`, a wait for it that can end before it does.
    public func startRefresh() {
        guard beginRefresh() else { return }
        Task { await runRefresh() }
    }

    /// True when a refresh should run now; false when one is running, which is asked to run again.
    private func beginRefresh() -> Bool {
        // The code at once, on its own: it is wanted the moment the app opens, not after the lists (`codeEvents` keeps
        // an older answer from replacing an event).
        Task { await loadRecentCode() }
        if isRefreshing {
            refreshAgain = true
            return false
        }
        isRefreshing = true
        return true
    }

    /// Done only once the lists are loaded; a refresh asked for while they load runs again.
    private func runRefresh() async {
        repeat {
            await fetchAndReconcile()
            let loaded = await reloadLists()
            lastListsFailed = !loaded
            if loaded, !lastFetchFailed {
                await settleOutgoing()
                await followDrafts()
                senderPages.all.forEach { $0.refreshed() }
            }
            // Level again once a fetch started after it fell behind has ended well and its lists are loaded, with the
            // event stream up, so nothing that changes from now on is missed.
            if loaded, streamUp, let mark = behindMark, fetchedWell > mark {
                behindMark = nil
                if mayBeBehind { mayBeBehind = false }
            }
        } while refreshAgain
        isRefreshing = false
        catchUp()
        let waiters = refreshWaiters
        refreshWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// Returns once no refresh is under way: the one running, if any, has written what it fetched and the lists are
    /// loaded. `refresh()` itself returns at once when one is already running, having only asked it to run again.
    public func refreshed() async {
        guard isRefreshing else { return }
        await withCheckedContinuation { refreshWaiters.append($0) }
    }

    /// Starts a refresh, or asks the one running to run again, and waits for it for at most `limit`: whether it ended,
    /// its lists loaded, by then. The iPhone's return from the background, which mustn't wait on a stalled network.
    public func refresh(within limit: Duration) async -> Bool {
        startRefresh()
        return await refreshed(within: limit)
    }

    /// As `refreshed()`, but for at most `limit`: whether the refresh under way, if any, ended by then. On a stalled
    /// network it may not.
    public func refreshed(within limit: Duration) async -> Bool {
        let clock = ContinuousClock()
        let end = clock.now + limit
        while isRefreshing {
            guard clock.now < end, (try? await Task.sleep(for: .milliseconds(100))) != nil else { return false }
        }
        return true
    }

    /// One refresh's fetch and write, again while asked meanwhile.
    private func fetchAndReconcile() async {
        repeat {
            refreshAgain = false
            fetchesStarted += 1
            let fetch = fetchesStarted
            let fetching = watch.begin()
            let windowBefore = firstSyncWindow
            let began = clock()
            do {
                let snapshot = try await ServerFetch(client: client).snapshot()
                // A window saved while the refresh fetched is newer than the one it brings.
                if let window = snapshot.firstSyncWindow, firstSyncWindow == windowBefore, window != windowBefore {
                    firstSyncWindow = window
                }
                let shown = withPendingChanges(snapshot)
                let pending = RefreshKeep(threads: pendingThreads.ids, records: pendingRecords.ids)
                let watch = self.watch
                // A sent draft's note is kept for a day after it was sent; this covers a missed `draft.removed`.
                let sentCutoff = clock().addingTimeInterval(-Draft.sentNoteKept)
                try await local.write { writer in
                    var keep = watch.changed(since: fetching)
                    keep.formUnion(pending)
                    try writer.reconcile(shown, keeping: keep)
                    try writer.dropSentDrafts(sentBefore: sentCutoff)
                }
                // The server answered, so an earlier failed request no longer says anything.
                if case .offline = connection { connection = .live }
                fetchedWell = max(fetchedWell, fetch)
                fetchedSince = began
                lastFetchFailed = false
            } catch {
                lastFetchFailed = true
                report(error, quietlyIfOffline: true)
            }
            watch.end(fetching)
        } while refreshAgain
    }

    /// Opens a thread: the stored copy at once, then the server's. `nil` closes it. Opening an unread thread marks
    /// it read (not a trashed one, which takes no action but its undo); `markingRead: false` only looks.
    public func open(threadID: String?, markingRead: Bool = true) async {
        openThreadID = threadID
        unreadOnceShown = nil
        guard let threadID else {
            openThread = nil
            return
        }
        if openThread?.thread.id != threadID {
            try? await showOpenThread()
            // Left again meanwhile, or gone on to another.
            guard openThreadID == threadID else { return }
            // Not on this device yet.
            if openThread?.thread.id != threadID { openThread = nil }
        }
        var marked = false
        if markingRead, let shown = openThread?.thread, shown.id == threadID, Self.opensUnread(shown) {
            marked = true
            await markRead(threadID)
        }
        do {
            _ = try await keep { try await client.thread(id: threadID) }
            await reloadLists()
            // A thread this device didn't have is marked once the server has said it is unread (the copy shown
            // now is the newest this device has).
            if markingRead, !marked, let shown = openThread?.thread, shown.id == threadID, Self.opensUnread(shown) {
                await markRead(threadID)
            }
        } catch {
            if markingRead, openThreadID == threadID, openThread == nil { unreadOnceShown = threadID }
            report(error, quietlyIfOffline: true)
        }
    }

    /// Whether opening this thread marks it read.
    static func opensUnread(_ thread: MailThread) -> Bool {
        thread.unread && !thread.trashed
    }

    public func dismissProblem() {
        problem = nil
    }

    /// Shows or hides silent records in Handled: what rules and agents applied alone, and cleanly, in an
    /// `act_silently` inbox, and what the server's AI decided. Hidden by default, as the contract says; a record that
    /// went wrong is never silent.
    public func showSilent(_ show: Bool) async {
        showsSilent = show
        await reloadLists()
    }

    /// Every rule an inbox has learned, from the copy.
    public func rules(inboxId: String) async -> [Rule] {
        (try? await local.rules(inboxId: inboxId)) ?? []
    }

    /// The applied, undoable record that put a thread in the trash, if the copy holds one: a trashed thread's way
    /// back.
    public func trashRecord(threadId: String) async -> ActionRecord? {
        let records = (try? await local.actions(threadId: threadId)) ?? []
        return records.first { $0.action == .trash && $0.state == .applied && $0.undoable }
    }

    // MARK: Shared helpers

    /// Writes to the copy, noting the ids for whatever is being fetched, but `own`, the fetch this writes. Nil when it
    /// can't.
    @discardableResult
    func write<Result: Sendable>(
        _ ids: RefreshKeep, by own: RefreshWatch.Fetch? = nil,
        _ updates: @escaping @Sendable (LocalWriter) throws -> Result
    ) async -> Result? {
        watch.note(ids, by: own)
        do {
            return try await local.write(updates)
        } catch {
            report(error)
            return nil
        }
    }

    func save(threads: [MailThread] = [], actions: [ActionRecord] = []) async {
        guard !threads.isEmpty || !actions.isEmpty else { return }
        let kept = await write(RefreshKeep(threads: Set(threads.map(\.id)), records: Set(actions.map(\.id)))) {
            writer in
            try writer.upsert(actions: actions)
            return try writer.upsert(threads: threads)
        }
        // The server sent these again while a change was being made on the copy before: it goes on top of the newer one.
        let again = (kept ?? []).compactMap { pendingThreads.overtaken(by: $0, for: $0.id) }
        if !again.isEmpty { await save(threads: again) }
    }

    /// The thread as stored, which is the newest copy this device has, or as a list shows it.
    func currentThread(id: String) async -> MailThread? {
        await currentThreads(ids: [id])[id]
    }

    /// `currentThread` for several, by id; without those this device doesn't have.
    func currentThreads(ids: [String]) async -> [String: MailThread] {
        guard !ids.isEmpty else { return [:] }
        var threads = (try? await local.threads(ids: ids)) ?? [:]
        await hasRead(.threads)
        for id in ids where threads[id] == nil {
            threads[id] = openThread?.thread.id == id ? openThread?.thread : lists.thread(id: id)
        }
        return threads
    }

    func report(_ error: any Error, quietlyIfOffline: Bool = false) {
        if error is CancellationError { return }
        if let apiError = error as? APIError {
            if apiError.code == .unauthorized {
                onUnauthorized?()
                return
            }
            if apiError.isOffline {
                connection = .offline(apiError.message)
                if quietlyIfOffline { return }
            }
        }
        problem = Problem(message: (error as? APIError)?.message ?? error.localizedDescription)
    }

    /// Reports an error; a `conflict` for an inbox the copy holds as paused is said in words.
    func report(_ error: any Error, inboxId: String?, ifPaused refusal: PausedRefusal) {
        if (error as? APIError)?.code == .conflict, let inbox = inboxId.flatMap(lists.inbox(id:)), inbox.isPaused {
            problem = Problem(message: inbox.pausedWords(refusal))
            return
        }
        report(error)
    }

    /// The snapshot with this device's unconfirmed changes on top.
    private func withPendingChanges(_ snapshot: ServerSnapshot) -> ServerSnapshot {
        var snapshot = snapshot
        let thread = { (value: MailThread) in self.pendingThreads.serverSent(value, for: value.id) }
        let record = { (value: ActionRecord) in self.pendingRecords.serverSent(value, for: value.id) }
        snapshot.openThreads = snapshot.openThreads.map(thread)
        snapshot.listedThreads = snapshot.listedThreads.map(thread)
        snapshot.handled = snapshot.handled.map { HandledItem(record: record($0.record), thread: thread($0.thread)) }
        snapshot.proposals = snapshot.proposals.map {
            HandledItem(record: record($0.record), thread: thread($0.thread))
        }
        snapshot.attention = snapshot.attention.map {
            HandledItem(record: record($0.record), thread: thread($0.thread))
        }
        return snapshot
    }

    /// Reloads the lists when the next thread is due to come back into Home.
    func scheduleComeBack() {
        comeBackTimer?.cancel()
        let now = clock()
        let next = lists.waiting.compactMap(\.comeBackAt).filter { $0 > now }.min()
        guard let next else { return }
        comeBackTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(next.timeIntervalSince(now)))
            guard !Task.isCancelled else { return }
            await self?.reloadLists()
        }
    }
}

extension APIError {
    /// The description shown to a person.
    var message: String { localizedDescription }
}
