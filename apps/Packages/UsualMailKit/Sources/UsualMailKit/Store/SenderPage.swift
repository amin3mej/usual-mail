import Foundation
import Observation

/// One sender's page (docs/contract-senders.md): how much they sent an inbox, that mail listed, and one action for all
/// of it. Follows what happens to their mail, here and elsewhere, while it is open.
@MainActor
@Observable
public final class SenderPage {
    public let key: SenderKey
    /// Why it couldn't be loaded, in words; nil while it loads and once it has.
    public private(set) var failure: String?
    /// Their mail as far as it is loaded, newest first, done and screened ones too, trashed ones left out.
    public private(set) var threads: [MailThread] = []
    /// Whether the server has more than `threads`.
    public private(set) var hasMore = false
    /// Why the next of it couldn't be loaded, in words, until it is asked for again.
    public private(set) var moreFailure: String?
    /// What is being done to all of it.
    public private(set) var acting: SenderAction?

    @ObservationIgnored let store: MailStore
    private var counted: SenderMail?
    /// Every thread the page has had, as last seen, so one that comes back from the trash is known.
    @ObservationIgnored private var seen: [String: MailThread] = [:]
    @ObservationIgnored private var cursor: String?
    /// How far back `threads` goes: mail older than this is on a page still to be loaded.
    @ObservationIgnored private var reach = Date.distantFuture
    @ObservationIgnored private var isLoadingMore = false
    @ObservationIgnored private var recounting: Task<Void, Never>?
    @ObservationIgnored private var readings = Readings()
    #if DEBUG
        /// Called once their threads are read from the copy; the tests' own, to make it wait.
        @ObservationIgnored var haveRead: (@MainActor () async -> Void)?
    #endif

    /// How long their mail stays as it is before the server is asked again how much it is.
    static let quiet = Duration.milliseconds(300)
    static let pageSize = 50

    init(_ key: SenderKey, store: MailStore) {
        self.key = key
        self.store = store
    }

    /// How much it is, what is being done to all of it counted as done; nil until the server has said.
    public var mail: SenderMail? {
        guard var mail = counted else { return nil }
        switch acting {
        case .done: mail.open = 0
        case .read: mail.unread = 0
        case .trash: (mail.threads, mail.open, mail.unread, mail.messages) = (0, 0, 0, 0)
        case nil: break
        }
        return mail
    }

    /// One of `threads`.
    public func thread(id: String) -> MailThread? {
        access(keyPath: \.threads)
        return seen[id].flatMap { $0.trashed ? nil : $0 }
    }

    /// Loads how much it is and the newest of it. Loaded again, it starts over.
    public func load() async {
        (failure, moreFailure) = (nil, nil)
        do {
            if store.isSample {
                let (mail, threads) = try await store.local.mail(from: key)
                seen = [:]
                add(threads, cursor: nil)
                counted = store.standing(of: mail, in: threads)
            } else {
                async let mail = store.client.senderMail(key)
                async let page = store.client.senderThreads(key, limit: Self.pageSize)
                let (counts, first) = try await (mail, page)
                await add(first, startingOver: true)
                count(counts)
            }
        } catch is CancellationError {
        } catch {
            store.report(error, quietlyIfOffline: true)
            failure = error.localizedDescription
        }
    }

    /// Loads the next of their mail, when there is more.
    public func loadMore() async {
        guard let cursor, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        moreFailure = nil
        do {
            let page = try await store.client.senderThreads(key, cursor: cursor, limit: Self.pageSize)
            if self.cursor == cursor { await add(page) }
        } catch is CancellationError {
        } catch {
            store.report(error, quietlyIfOffline: true)
            if self.cursor == cursor { moreFailure = error.localizedDescription }
        }
    }

    /// Does `action` to all of it, loaded or not (`MailStore.act(_:onAllFrom:)`).
    public func act(_ action: SenderAction) async {
        guard acting == nil, let mail else { return }
        acting = action
        await store.act(action, onAllFrom: mail)
        acting = nil
    }

    /// Lets them in, or unblocks them.
    public func letIn() async {
        if let counted { await store.decide(.allowSender, about: counted) }
    }

    /// Blocks them: what is there is archived, and what they send from now on.
    public func block() async {
        if let counted { await store.decide(.blockSender, about: counted) }
    }

    /// Blocks them and asks them to stop. Not while they are being asked, nor with none of their mail left to answer.
    public func unsubscribe() async {
        guard let newest = threads.first else { return }
        await store.unsubscribe(threadID: newest.id)
    }

    // MARK: Following

    /// After the copy changed: their threads as it has them now, and new mail of theirs the lists show.
    func follow() async {
        guard counted != nil || !seen.isEmpty else { return }
        let reading = readings.begin()
        let asked = Array(seen.keys)
        let copies = (try? await store.local.threads(ids: asked)) ?? seen
        #if DEBUG
            await haveRead?()
        #endif
        guard readings.shows(reading) else { return }
        var change = Tally()
        // What was loaded meanwhile stays as it came.
        var now = seen
        for id in asked where seen[id] != nil {
            change += Tally(copies[id])
            change -= Tally(seen[id])
            now[id] = copies[id]
        }
        for thread in store.lists.everyThread
        where thread.senderKey == key && seen[thread.id] == nil && thread.lastMessageAt >= reach {
            now[thread.id] = thread
            change += Tally(thread)
        }
        show(now)
        guard var mail = counted, change != Tally() else { return }
        mail.threads = max(0, mail.threads + change.threads)
        mail.open = max(0, mail.open + change.open)
        mail.unread = max(0, mail.unread + change.unread)
        counted = mail
    }

    /// Something changed in their mail that this device may not have: asks again how much it is once that has settled.
    func recount() {
        guard counted != nil, !store.isSample else { return }
        recounting?.cancel()
        recounting = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.quiet)) != nil, let self else { return }
            guard let mail = try? await store.client.senderMail(key), !Task.isCancelled else { return }
            count(mail)
        }
    }

    private func count(_ mail: SenderMail) {
        var mail = mail
        // With none of their mail left the server can't tell what they are called.
        if mail.threads == 0 {
            mail.name = mail.name ?? counted?.name
            mail.avatar = mail.avatar ?? counted?.avatar
        }
        counted = mail
    }

    /// The copy has caught up with the server, which may have done more than it says to this mail, or answers again.
    func refreshed() {
        guard failure == nil else {
            Task { await load() }
            return
        }
        recount()
        if moreFailure != nil { Task { await loadMore() } }
    }

    /// The server's own word on how much it is.
    func take(_ mail: SenderMail) {
        recounting?.cancel()
        count(mail)
    }

    /// Returns how they stood.
    @discardableResult
    func take(_ standing: SenderStanding) -> SenderStanding? {
        defer { counted?.standing = standing }
        return counted?.standing
    }

    func take(_ unsubscribe: Unsubscribe) {
        guard unsubscribe.version >= counted?.unsubscribe?.version ?? 0 else { return }
        counted?.unsubscribe = unsubscribe
    }

    private func add(_ page: Page<MailThread>, startingOver: Bool = false) async {
        // Kept on the device, as any mail looked at is, so an action on one shows at once and it opens offline.
        await store.save(threads: page.items.map { store.pendingThreads.serverSent($0, for: $0.id) })
        let copies = (try? await store.local.threads(ids: page.items.map(\.id))) ?? [:]
        if startingOver { seen = [:] }
        add(page.items.map { copies[$0.id] ?? $0 }, cursor: page.nextCursor)
    }

    private func add(_ threads: [MailThread], cursor: String?) {
        self.cursor = cursor
        hasMore = cursor != nil
        reach = hasMore ? threads.last?.lastMessageAt ?? reach : .distantPast
        show(seen.merging(threads.map { ($0.id, $0) }) { $1 })
    }

    private func show(_ copies: [String: MailThread]) {
        // One no longer on the device stays known, so its return is.
        seen.merge(copies) { $1 }
        for id in seen.keys where copies[id] == nil { seen[id]?.trashed = true }
        let listed = copies.values.filter { !$0.trashed }.sorted {
            $0.lastMessageAt != $1.lastMessageAt ? $0.lastMessageAt > $1.lastMessageAt : $0.id > $1.id
        }
        if threads != listed { threads = listed }
    }
}

/// What threads add to a sender's counts.
private struct Tally: Equatable {
    var threads = 0
    var open = 0
    var unread = 0

    init() {}

    init(_ thread: MailThread?) {
        guard let thread, !thread.trashed else { return }
        threads = 1
        open = thread.done ? 0 : 1
        unread = thread.unread ? 1 : 0
    }

    static func += (sum: inout Tally, more: Tally) {
        sum.threads += more.threads
        sum.open += more.open
        sum.unread += more.unread
    }

    static func -= (sum: inout Tally, less: Tally) {
        sum.threads -= less.threads
        sum.open -= less.open
        sum.unread -= less.unread
    }
}

/// The senders' pages open now, which follow what happens to their mail.
@MainActor
final class OpenSenderPages {
    private struct Entry {
        weak var page: SenderPage?
    }

    private var entries: [Entry] = []

    nonisolated init() {}

    var all: [SenderPage] { entries.compactMap(\.page) }

    func add(_ page: SenderPage) {
        entries.removeAll { $0.page == nil }
        entries.append(Entry(page: page))
    }

    func changed(_ threads: [MailThread]) {
        let pages = all
        guard !pages.isEmpty else { return }
        let senders = Set(threads.compactMap(\.senderKey))
        for page in pages where senders.contains(page.key) { page.recount() }
    }

    func changed(_ change: SenderChange) {
        for page in pages(of: change.key) { page.take(change.blocked ? .blocked : .letIn) }
    }

    func changed(_ unsubscribe: Unsubscribe) {
        for page in pages(of: unsubscribe.key) { page.take(unsubscribe) }
    }

    /// The person did `action` to these senders' mail: if it lets them in or blocks them, their pages say so. Returns
    /// how those with a page open stood before.
    func decide(_ action: ActionInput, about senders: @autoclosure () -> Set<SenderKey>) -> [SenderKey: SenderStanding]
    {
        guard let standing = SenderStanding(action), !all.isEmpty else { return [:] }
        let senders = senders()
        var before: [SenderKey: SenderStanding] = [:]
        for page in all where senders.contains(page.key) { before[page.key] = page.take(standing) }
        return before
    }

    func take(_ standings: [SenderKey: SenderStanding]) {
        for page in all { if let standing = standings[page.key] { page.take(standing) } }
    }

    func recount(_ sender: SenderKey) {
        for page in pages(of: sender) { page.recount() }
    }

    func pages(of sender: SenderKey) -> [SenderPage] {
        all.filter { $0.key == sender }
    }
}

extension SenderStanding {
    /// How the sender stands after `action`, when it decides about them.
    init?(_ action: ActionInput) {
        switch action {
        case .allowSender: self = .letIn
        case .blockSender: self = .blocked
        default: return nil
        }
    }
}
