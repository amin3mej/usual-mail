import Foundation

/// The sample mode's stand-in for `GET /v1/papers`: the rules of docs/contract-papers.md, as far as the sample's mail
/// needs them. The thread's payment is its last paper's; which mails say the amount isn't looked for.
struct SamplePapers {
    let data: SampleData

    func page(_ parameters: [String: String]) -> PapersPage {
        let inboxId = parameters["inboxId"]
        let after = parameters["after"].flatMap(MailJSON.parseTime) ?? .distantPast
        let before = parameters["before"].flatMap(MailJSON.parseTime) ?? .distantFuture
        let messages = Dictionary(grouping: data.messages.filter { $0.inboxId == inboxId }, by: \.threadId)
        var page = PapersPage(items: [], missing: PapersMissing())
        for thread in data.threads where !thread.trashed {
            let sent = (messages[thread.id] ?? []).filter { !$0.outgoing }.sorted { $0.date < $1.date }
            let inside = sent.filter { $0.date >= after && $0.date < before }
            guard let newest = inside.last else { continue }
            let isPaper = thread.category == .receipt || thread.category == .invoice
            if thread.screened {
                if isPaper { page.missing?.screened += 1 }
            } else if isPaper {
                let withFiles = inside.filter { $0.attachments.contains(where: Paper.keeps) }
                let papers = withFiles.isEmpty ? [newest] : withFiles
                page.items += papers.map { message in
                    let payment =
                        message.id == papers.last?.id ? thread.payment : thread.payment.map { Payment(party: $0.party) }
                    return Paper(
                        messageId: message.id, threadId: thread.id, inboxId: thread.inboxId, date: message.date,
                        from: message.from, subject: message.subject, category: thread.category, payment: payment,
                        files: message.attachments.filter(Paper.keeps))
                }
            } else if thread.category.isUncategorized {
                page.missing?.unsorted += 1
            }
        }
        page.missing?.heldSince = messages.values.joined().map(\.date).min()
        return page
    }
}
