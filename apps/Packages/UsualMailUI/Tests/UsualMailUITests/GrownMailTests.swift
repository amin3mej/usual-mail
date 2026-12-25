import AppKit
import Foundation
import SwiftUI
import Testing
import UsualMailKit
import WebKit

@testable import UsualMailUI

/// A mail's own page at the app's text size, measured by WebKit: on the Mac the page is zoomed as a browser's is, on
/// the iPhone its text alone grows.
@MainActor
struct GrownMailTests {
    /// A mail whose page is a box 300 wide and 100 high, without a margin around it.
    private func box() throws -> Message {
        var message = try #require(SampleData.bundled.messages.first { $0.html != nil })
        message.html =
            "<style>body{margin:0!important;padding:0!important}</style>"
            + "<div style=\"width:300px;height:100px;background:#000\"></div>"
        return message
    }

    /// The page in a web view 400 wide, loaded and measured; `heights` are what the app was told of it.
    private func page(_ message: Message) async throws -> (mail: MailWebView, page: HTMLMailCoordinator, Heights) {
        let coordinator = HTMLMailCoordinator(
            client: APIClient(server: try ServerAddress(parsing: "mail.example.com")), message: message)
        let mail = MailWebView(
            frame: CGRect(x: 0, y: 0, width: 400, height: 600),
            configuration: HTMLMail.configuration(handler: coordinator.attachments))
        mail.navigationDelegate = coordinator
        let heights = Heights()
        coordinator.onHeight = { height, _ in heights.told.append(height) }
        coordinator.willLoad(mail, key: "page")
        mail.loadHTMLString(HTMLMail.document(for: message), baseURL: nil)
        try await waitUntil("the page is measured", timeout: .seconds(60)) {
            mail.pageWidth != nil && !heights.told.isEmpty
        }
        return (mail, coordinator, heights)
    }

    private final class Heights {
        var told: [CGFloat] = []
    }

    @Test func theMacZoomsThePageAndItsHeightWithIt() async throws {
        let (mail, coordinator, heights) = try await page(try box())
        #expect(heights.told.last == 100 && !mail.keepsSideways, "\(heights.told), \(mail.pageWidth ?? 0) wide")
        // Its text twice as large: the box is 300 of the page's pixels still, and the view as high as it is drawn.
        let growth = TextSize.growth(.accessibility3)
        coordinator.zoom(mail, to: growth)
        try await waitUntil("it is measured again", timeout: .seconds(60)) { heights.told.last != 100 }
        #expect(heights.told.last == (100 * growth).rounded(.up), "\(heights.told)")
        // Its 706 points don't fit the view's 400, so it can be scrolled to the end of its lines.
        try await waitUntil("it scrolls sideways") { mail.keepsSideways }
        // Asked for the size it has, it measures nothing.
        let measured = heights.told.count
        coordinator.zoom(mail, to: growth)
        try await pause(.milliseconds(300))
        #expect(heights.told.count == measured)
        coordinator.zoom(mail, to: 1)
        try await waitUntil("it is as it was", timeout: .seconds(60)) {
            heights.told.last == 100 && !mail.keepsSideways
        }
    }

    @Test func theIPhoneGrowsTheTextOverTheMailsOwnSizes() throws {
        #expect(HTMLMail.textStyle(1).isEmpty)
        #expect(HTMLMail.textStyle(40 / 17) == "*{-webkit-text-size-adjust:235%!important}")
        let message = try box()
        #expect(HTMLMail.document(for: message, growth: 1) == HTMLMail.document(for: message))
        // After the app's own rules, and in the head: before the mail's.
        let page = HTMLMail.document(for: message, growth: TextSize.growth(.xLarge))
        let rule = try #require(page.range(of: "*{-webkit-text-size-adjust:112%!important}</style></head>"))
        #expect(rule.lowerBound < (try #require(page.range(of: "width:300px"))).lowerBound)
    }
}
