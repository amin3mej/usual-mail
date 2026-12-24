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

    /// The initials are under it: dimmed each on its own, they show through.
    @Test func aDimmedPictureHidesTheInitialsUnderIt() async throws {
        #expect(
            try await picture(dims: true).count(in: avatar) { $0.luma < 240 } > 20, "its initials, and their ground")
        #expect(try await picture(dims: true, withPicture: true).count(in: avatar) { $0.luma < 240 } == 0)
    }
}
