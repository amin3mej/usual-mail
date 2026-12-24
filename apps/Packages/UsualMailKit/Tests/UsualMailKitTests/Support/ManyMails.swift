import Foundation

@testable import UsualMailKit

/// The sample with much more mail from one sender, for what is done to many mails at once.
extension SampleData {
    /// Bulk Offers, who writes to Northwind.
    static let bulkSender = SenderKey(inboxId: "inb_northwind", address: "offers@bulk.example")

    /// `count` mails of theirs, unread and in Reads: `many_1` the newest, a minute old, each a minute older than the
    /// one before.
    static func many(_ count: Int) -> SampleData {
        var data = SampleData.bundled
        for number in 1...count {
            let from = Address(name: "Bulk Offers", email: bulkSender.address)
            let at = data.now.addingTimeInterval(-60 * Double(number))
            data.threads.append(
                MailThread(
                    id: "many_\(number)", inboxId: bulkSender.inboxId, subject: "Offer \(number)",
                    participants: [from], lastMessageAt: at, unread: true, category: .newsletter,
                    sender: bulkSender.address))
            data.messages.append(
                Message(
                    id: "msg_many_\(number)", threadId: "many_\(number)", inboxId: bulkSender.inboxId, from: from,
                    date: at, subject: "Offer \(number)", unread: true))
        }
        return data
    }

    static func manyIDs(_ numbers: ClosedRange<Int>) -> [String] { numbers.map { "many_\($0)" } }
}

extension SampleServer {
    /// The bodies of the requests to `route`, in order.
    func bodies(_ route: String) -> [JSONValue] {
        requests.filter { "\($0.httpMethod ?? "GET") \($0.url!.path)" == route }.compactMap(\.jsonBody)
    }

    /// How many requests to `route` were made, answered or not.
    func asked(_ route: String) -> Int {
        requests.filter { "\($0.httpMethod ?? "GET") \($0.url!.path)" == route }.count
    }
}

/// A store on `server`, its copy holding what the server does.
@MainActor
func filledStore(_ server: SampleServer) async throws -> MailStore {
    let store = try await makeStore(server, local: try await LocalStore.sample(server.data))
    await store.loadFromDisk()
    await store.loadServerInfo()
    return store
}

extension MailStore {
    /// The bulk sender's mails the category's list shows.
    var offers: Set<String> {
        Set((lists.categories[.newsletter] ?? []).map(\.id).filter { $0.hasPrefix("many_") })
    }
}
