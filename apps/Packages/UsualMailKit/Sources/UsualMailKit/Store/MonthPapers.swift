import Foundation
import Observation

/// One inbox's receipts and invoices of a month (docs/contract-papers.md), all of them: each company has its own books.
@MainActor
@Observable
public final class MonthPapers: Identifiable {
    /// Another inbox or month has its papers once `load()` was asked for them.
    public var inboxId: String {
        didSet { if inboxId != oldValue { forget() } }
    }
    public var month: Month {
        didSet { if month != oldValue { forget() } }
    }
    /// The oldest first, as books go. Nil until they are here.
    public private(set) var papers: [Paper]?
    /// What may be missing from them.
    public private(set) var missing: PapersMissing?
    /// Why they couldn't be had, in words.
    public private(set) var failure: String?

    @ObservationIgnored private let store: MailStore
    @ObservationIgnored private let timeZone: TimeZone
    /// Since when the server holds mail, by inbox.
    private var heldSince: [String: Date] = [:]

    /// How many threads one page asks for: the most the server gives.
    static let pageSize = 200

    init(inboxId: String, month: Month, store: MailStore, timeZone: TimeZone) {
        self.inboxId = inboxId
        self.month = month
        self.store = store
        self.timeZone = timeZone
    }

    /// The months to choose from, the newest first: a year of them, more where the server holds older mail.
    public var months: [Month] {
        let newest = Month(store.now, in: timeZone)
        let held = heldSince[inboxId].map { Month($0, in: timeZone) } ?? newest
        let oldest = min(newest.back(11), held, month)
        return (0...).lazy.map(newest.back).prefix { $0 >= oldest }.map(\.self)
    }

    /// Asks for the month's papers. Asked again, it starts over.
    public func load() async {
        let asked = (inboxId, month)
        failure = nil
        do {
            var found: [Paper] = []
            var missing: PapersMissing?
            var cursor: String?
            repeat {
                let page = try await store.client.papers(
                    inboxId: asked.0, in: asked.1.time(in: timeZone), cursor: cursor, limit: Self.pageSize)
                found += page.items
                missing = missing ?? page.missing
                cursor = page.nextCursor
            } while cursor != nil
            guard asked == (inboxId, month) else { return }
            papers = found.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
            self.missing = missing
            if let since = missing?.heldSince { heldSince[asked.0] = since }
        } catch is CancellationError {
        } catch {
            guard asked == (inboxId, month) else { return }
            store.report(error, quietlyIfOffline: true)
            failure = error.localizedDescription
        }
    }

    private func forget() {
        (papers, missing, failure) = (nil, nil, nil)
    }
}

extension MailStore {
    /// Whether a month's receipts and invoices can be asked for: not on a server before 0.4.0.
    public var hasPapers: Bool { isSample || serverInfo?.papers == true }

    /// The papers of `inbox`, or of the first there is, in `month`, or the one whose books are done now. Nil without an
    /// inbox.
    public func monthPapers(of inbox: String? = nil, in month: Month? = nil, timeZone: TimeZone = .current)
        -> MonthPapers?
    {
        guard let inbox = lists.inbox(id: inbox ?? "") ?? lists.inboxes.first else { return nil }
        return MonthPapers(
            inboxId: inbox.id, month: month ?? .ofBooks(at: now, in: timeZone), store: self, timeZone: timeZone)
    }
}
