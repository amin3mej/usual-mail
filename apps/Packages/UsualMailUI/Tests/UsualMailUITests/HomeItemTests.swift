import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// How a row is drawn (`HomeItem`), pixel by pixel: dimmed among others, and its sender's picture dimmed as one.
@MainActor
struct HomeItemTests {
    /// Every sender's picture is all white.
    private final class White: NSCache<NSString, CGImage>, @unchecked Sendable {
        override func object(forKey key: NSString) -> CGImage? {
            let context = CGContext(
                data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.setFillColor(.white)
            context?.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            return context?.makeImage()
        }
    }

    private func picture(dims: Bool, withPicture: Bool = false) async throws -> Picture {
        #expect(Theme.registerFonts().isEmpty)
        let store = try await MailStore.sample(.bundled)
        var thread = try #require(store.lists.thread(id: "thr_1"))
        thread.avatar =
            withPicture
            ? SenderPicture(picture: "/v1/avatars/" + String(repeating: "a", count: 32), fit: .fill, size: 64) : nil
        let pictures = SenderPictures(
            directory: .temporaryDirectory.appending(path: "none"), stills: White(),
            loader: { _ in throw URLError(.cannotConnectToHost) })
        let row = HomeItem(thread: thread, inbox: store.lists.inbox(id: thread.inboxId), dims: dims) {}
        return try Picture(
            of: row.environment(store).environment(\.senderPictures, pictures).frame(width: 400).background(.white))
    }

    /// Where the title and the line under it are, past the sender's picture.
    private let words = CGRect(x: 24, y: 0, width: 376, height: 60)
    private let avatar = CGRect(x: 0, y: 0, width: Avatar.side, height: Avatar.side)

    @Test func aDimmedRowHasNoInkInItsWords() async throws {
        #expect(try await picture(dims: false).count(in: words) { $0.luma < 100 } > 100)
        let dimmed = try await picture(dims: true)
        #expect(dimmed.count(in: words) { $0.luma < 140 } == 0)
        #expect(dimmed.count(in: words) { $0.luma < 200 } > 100, "still there to be read")
    }

    /// The owner's words of 2026-12-29: "Seen items should have lower opacity, like seen and done notifications".
    @Test func homeDimsWhatHasBeenSeen() async throws {
        let store = try await MailStore.sample(keepsActions: true)
        let window = ClickedWindow(
            HomeView(inboxId: nil, open: { _ in })
                .modifier(TaskRowIndexing(cache: TaskRowIndex.Cache()))
                .environment(store)
                .background(.white),
            width: 400, height: 800, own: false)
        defer { window.close() }
        func ink() throws -> Int {
            try Picture(window).count(in: CGRect(x: 0, y: 0, width: 400, height: 800)) { $0.luma < 130 }
        }
        // Few looks: each draws the whole page.
        let turn = Duration.milliseconds(250)
        try await waitUntil("the new mail is drawn dark", every: turn) { ((try? ink()) ?? 0) > 1_000 }
        let new = HomeList(store.lists, inbox: nil).new.map(\.id)
        #expect(new.contains("thr_1"), "it has a task, whose mark is dimmed with its row")
        await store.markRead(opening: new)
        #expect(HomeList(store.lists, inbox: nil).new.isEmpty)
        try await waitUntil("all of it is seen, and dimmed", every: turn) { (try? ink()) == 0 }
    }

    /// The initials are under it: dimmed each on its own, they show through.
    @Test func aDimmedPictureHidesTheInitialsUnderIt() async throws {
        #expect(
            try await picture(dims: true).count(in: avatar) { $0.luma < 240 } > 20, "its initials, and their ground")
        #expect(try await picture(dims: true, withPicture: true).count(in: avatar) { $0.luma < 240 } == 0)
    }
}
