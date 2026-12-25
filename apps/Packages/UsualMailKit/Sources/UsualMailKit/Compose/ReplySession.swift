import Foundation
import Observation

/// Answering one by one (docs/contract-drafting.md): the mails that wait for the person's answer, in To reply's order,
/// each with its composer and, where the server's AI writes answers, one already in it. The next mail gets ready while
/// the person reads this one. Sending goes on to the next; one that is skipped stays on its list; what the person
/// changed is kept as a draft, and what only the AI wrote isn't.
@MainActor
@Observable
public final class ReplySession: Identifiable {
    /// A mail to go through.
    public struct Item: Hashable, Sendable, Identifiable {
        public let threadId: String
        /// Whether the person owes an answer ("You owe a reply"). Else they put it under Reply later themselves.
        public let owed: Bool
        public var id: String { threadId }

        public init(threadId: String, owed: Bool) {
            self.threadId = threadId
            self.owed = owed
        }
    }

    @ObservationIgnored public let store: MailStore
    public let items: [Item]
    /// Which of them shows, counted from 0; their number once the last is behind.
    public private(set) var place = 0
    /// The answer being written. Nil before it starts, and once the last mail is behind.
    public private(set) var composer: ComposeModel?
    /// The conversations answered here, by the draft each answer went out from, which says whose it is when it is taken
    /// back.
    private var sent: [String: String] = [:]
    /// The mails the person said need no answer, in order.
    private var settled: [Item] = []
    /// A composer per mail seen or got ready, so one that was skipped comes back as it was.
    @ObservationIgnored private var composers: [String: ComposeModel] = [:]
    /// The mails the AI was asked about here: once each, so an answer the person took out stays out.
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored private var moving = false
    /// Its window is gone: no other mail shows any more.
    @ObservationIgnored private var ended = false
    /// Makes a mail's composer; the tests' own.
    @ObservationIgnored var makeComposer: @MainActor (ComposeTarget, MailStore) -> ComposeModel = {
        ComposeModel($0, store: $1)
    }

    public init(_ items: [Item], store: MailStore) {
        self.items = items
        self.store = store
    }

    /// The mail being answered. Nil once the last is behind.
    public var item: Item? { items.indices.contains(place) ? items[place] : nil }

    /// How many answers went out from here.
    public var sentCount: Int { sent.count }

    /// How many of its mails still wait: the ones skipped, once the last is behind.
    public var leftCount: Int { items.indices.count(where: isLeft) }

    // MARK: Going through them

    /// Shows the first mail, once.
    public func start() {
        guard composer == nil, place == 0 else { return }
        show(items.indices.first(where: isLeft))
    }

    /// Goes on to the next mail that still waits, or past the last.
    public func next() async {
        await go(to: items.indices.dropFirst(place + 1).first(where: isLeft))
    }

    public var hasPrevious: Bool { items.indices.prefix(place).contains(where: isLeft) }

    /// Back to the nearest mail before this one that still waits.
    public func previous() async {
        guard let index = items.indices.prefix(place).last(where: isLeft) else { return }
        await go(to: index)
    }

    /// Whether a mail still waits for the person's answer: not one answered here, or anywhere else meanwhile, nor one in the
    /// trash, which no list holds.
    private func isLeft(_ index: Int) -> Bool {
        let id = items[index].threadId
        guard !sent.values.contains(id), let thread = store.lists.thread(id: id) else { return false }
        return thread.stack == .replyLater || thread.answerOwedBy == .you
    }

    /// Leaves the mail that shows for another; nil: past the last. Not while its answer is on its way, nor when its
    /// changes can't be saved: it stays then, and says why.
    private func go(to index: Int?) async {
        guard !moving, !ended, composer?.phase != .sending else { return }
        moving = true
        defer { moving = false }
        if let composer, composer.phase == .writing, await !composer.save() { return }
        show(index)
    }

    private func show(_ index: Int?) {
        place = index ?? items.count
        guard let index else {
            composer = nil
            return
        }
        let item = items[index]
        settled.removeAll { $0.id == item.id }
        composer = composer(for: item)
        composer?.cameUp = store.now
        if store.lists.thread(id: item.threadId)?.unread == true {
            Task { await store.markRead(item.threadId) }
        }
        let next = items.indices.dropFirst(index + 1).first(where: isLeft)
        Task {
            // The one that shows first.
            await prepare(item)
            if let next { await prepare(items[next]) }
        }
    }

    private func composer(for item: Item) -> ComposeModel {
        if let open = composers[item.id] { return open }
        return keep(makeComposer(.reply(threadId: item.threadId), store), for: item.id)
    }

    @discardableResult
    private func keep(_ model: ComposeModel, for thread: String) -> ComposeModel {
        model.keepsUnchangedAnswer = false
        composers[thread] = model
        return model
    }

    /// Opens a mail's composer and has the AI write in it, unless the person has begun an answer.
    private func prepare(_ item: Item) async {
        let model = composer(for: item)
        await model.open()
        // Opened before the server was heard from, as right after the app is: whether it writes answers comes with that.
        if store.serverInfo == nil { await store.loadServerInfo() }
        guard writesByItself, model.body.isEmpty, model.canDraft, asked.insert(item.id).inserted else { return }
        model.draftAnswer()
    }

    /// Whether to ask the AI without the person asking: not one that is paused or can't work until something is done
    /// about it, which would say so on every mail.
    private var writesByItself: Bool {
        switch store.aiStatus?.state {
        case .working, .unavailable: true
        default: false
        }
    }

    // MARK: What the person does with a mail

    /// Sends the answer, now or at `date`, and goes on to the next mail. When it can't, it stays and says why.
    public func send(at date: Date? = nil) async {
        guard let item, let composer, await composer.send(at: date) else { return }
        if let draft = composer.draftId { sent[draft] = item.id }
        composers[item.id] = nil
        if self.item == item { await next() }
    }

    /// Needs no answer: an owed one leaves its list until newer mail comes, one under Reply later is done. Goes on to the
    /// next at once.
    public func settle() async {
        guard let item, !moving else { return }
        Task {
            await store.perform(item.owed ? .noAnswer : .done, on: [item.threadId])
            settled.append(item)
        }
        await next()
    }

    /// A mail that was said to need no answer and waits again: Undo brought it back, or the server refused.
    public var returned: Item? {
        settled.last { item in items.firstIndex(of: item).map(isLeft) ?? false }
    }

    /// Shows `returned` again.
    public func showReturned() async {
        guard let item = returned, let index = items.firstIndex(of: item) else { return }
        await go(to: index)
    }

    /// Shows a mail of this session again whose answer was taken back, or didn't go out. False for a draft that isn't
    /// from here.
    private func reopen(draft id: String) async -> Bool {
        guard let thread = sent[id], let index = items.firstIndex(where: { $0.id == thread }) else { return false }
        sent[id] = nil
        keep(makeComposer(.draft(id), store), for: thread)
        await go(to: index)
        return true
    }

    /// Shows the mail `target` writes, when that is one of these: being answered here, or answered here and taken back.
    /// False for any other, which gets a composer of its own.
    public func take(_ target: ComposeTarget) async -> Bool {
        if let draft = target.draftId, await reopen(draft: draft) { return true }
        let writing = items.firstIndex { item in
            guard let model = composers[item.id], model.phase == .writing else { return false }
            return model.target == target || (target.draftId != nil && target.draftId == model.draftId)
        }
        guard let writing else { return false }
        if writing != place { await go(to: writing) }
        return true
    }

    /// Leaves it: what the person changed stays as drafts. False when the mail that shows couldn't be saved; it stays
    /// then, and says why.
    public func close() async -> Bool {
        if let composer, composer.phase != .finished, await !composer.close() { return false }
        await closeOthers()
        return true
    }

    /// Its window or sheet is gone, however that happened. The composer that showed, which may have more to save or be on
    /// its way out, is the caller's to finish.
    public func end() async -> ComposeModel? {
        ended = true
        await closeOthers()
        return composer
    }

    private func closeOthers() async {
        for model in composers.values where model !== composer && model.phase != .finished { await model.close() }
        composers = [:]
    }
}
