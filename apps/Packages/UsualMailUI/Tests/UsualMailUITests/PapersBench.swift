import Foundation

@testable import UsualMailKit
@testable import UsualMailUI

extension Paper {
    /// One of Harbor & Pine's, from Kestrel Roasters unless given, that brought `files`.
    static func made(
        _ id: String, on date: String = "2026-11-15T10:00:00Z",
        from: Address = Address(name: "Kestrel Roasters", email: "accounts@kestrel.example"),
        subject: String = "Invoice 2026-118", category: UsualMailKit.Category = .invoice, payment: Payment? = nil,
        files: [String] = []
    ) -> Paper {
        Paper(
            messageId: id, threadId: "thr_\(id)", inboxId: "inb_harbor", date: try! Date(date, strategy: .iso8601),
            from: from, subject: subject, category: category, payment: payment,
            files: files.map {
                AttachmentMeta(id: "\(id)-\($0)", filename: $0, mimeType: "application/pdf", size: 9, inline: false)
            })
    }

    /// A mail that is the receipt itself.
    static func refund(_ id: String = "msg_refund") -> Paper {
        made(
            id, on: "2026-11-14T10:00:00Z", from: Address(name: "Lumen Outdoor", email: "orders@lumenoutdoor.example"),
            subject: "Your refund for order 5512", category: .receipt,
            payment: Payment(
                party: "Lumen Outdoor", amount: .init(minor: 1_200, currency: "EUR"), refund: true, state: .paid,
                what: "The returned rain jacket"))
    }
}

/// Stand-ins for the mailbox that gives the files of papers and for the person's Downloads, both gone with it.
@MainActor
final class PapersBench {
    nonisolated static let name = "Harbor & Pine, November 2026"

    private let folder = FileManager.default.temporaryDirectory
        .appending(path: "papers-\(UUID().uuidString)", directoryHint: .isDirectory)
    let downloads: URL
    /// Where the month's folder goes, as the file system names it.
    var place: URL { downloads.appending(path: Self.name, directoryHint: .notDirectory) }
    private(set) lazy var files = MailFiles(directory: folder.appending(path: "Kept")) { [weak self] file in
        try await self?.give(file.name) ?? AttachmentData(data: Data())
    }

    /// What was asked for, a mail to print by its id; and how many of them at the same time.
    var asked: [String] = []
    private(set) var most = 0
    private var now = 0
    /// Why these don't come.
    var refused: [String: String] = [:]
    /// Something is given only once `give()` or `giveAll()` lets it go.
    var holds = false
    private var held: [CheckedContinuation<Void, Never>] = []

    init() throws {
        downloads = folder.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func saving() -> PapersSaving {
        PapersSaving(files: files, downloads: downloads) { paper in
            try await self.give(paper.id).data
        }
    }

    /// Lets the first of those that wait go.
    func giveOne() { held.removeFirst().resume() }

    func giveAll() {
        holds = false
        while !held.isEmpty { giveOne() }
    }

    private func give(_ name: String) async throws -> AttachmentData {
        asked.append(name)
        now += 1
        most = max(most, now)
        defer { now -= 1 }
        if holds { await withCheckedContinuation { held.append($0) } }
        if let words = refused[name] { throw Refusal(errorDescription: words) }
        return AttachmentData(data: Data(name.utf8))
    }

    struct Refusal: LocalizedError { let errorDescription: String? }

    /// What is in Downloads, by its folder.
    var saved: [String: [String]] {
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(atPath: downloads.path(percentEncoded: false))) ?? []
        return Dictionary(uniqueKeysWithValues: folders.map { ($0, Self.names(in: downloads.appending(path: $0))) })
    }

    static func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []).sorted()
    }

    /// The lines of the list in a folder, its columns' names left out.
    static func list(in folder: URL) throws -> [String] {
        let list = folder.appending(path: "\(name).csv")
        return try String(contentsOf: list, encoding: .utf8).split(separator: "\r\n").dropFirst().map(String.init)
    }
}
