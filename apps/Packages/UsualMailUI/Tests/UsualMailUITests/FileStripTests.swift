import AppKit
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// The iPhone's line of files under a mail's words, laid out.
@MainActor
struct FileStripTests {
    /// A new mail whose server never answers, so what goes up stays on its way.
    private func mail() async throws -> (ComposeModel, MailStore) {
        let store = try await heldStore()
        let model = ComposeModel(.new(inboxId: "inb_harbor"), store: store)
        model.saveDelay = .seconds(600)
        await model.open()
        return (model, store)
    }

    @Test(arguments: [DynamicTypeSize.medium, .xxxLarge, .accessibility3])
    func whyAFileIsntOnTheMailIsWhole(size: DynamicTypeSize) async throws {
        let (model, _) = try await mail()
        model.refuse(.folder("Papers"))
        let file = try #require(model.files.first)
        func height(_ view: some View) -> CGFloat {
            NSHostingView(rootView: view.dynamicTypeSize(size)).fittingSize.height
        }
        var short = file
        short.state = .failed("Too large.")
        let chip = NSHostingView(rootView: ComposeFileChip(file: file) {}.dynamicTypeSize(size))
        let whole = height(ComposeFileChip(file: file) {}.frame(width: chip.fittingSize.width))
        #expect(whole > height(ComposeFileChip(file: short) {}), "its words take more than a line")
        #expect(height(FileStrip(model: model)) == whole)
    }

    @Test func theEndIsInSightAsFilesCome() async throws {
        let (model, store) = try await mail()
        // As in the composer, whose layout moves as files come.
        let window = ClickedWindow(
            FileStrip(model: model).animation(Motion.move, value: model.files).environment(store), width: 370,
            height: 60)
        defer { window.close() }
        func photos(_ numbers: ClosedRange<Int>) -> [NewFile] {
            numbers.map { NewFile(name: "Photo \($0).jpeg", data: Data(count: 4_000)) }
        }
        /// How much of the line lies before what is seen of it, and after.
        func hidden() -> (before: CGFloat, after: CGFloat)? {
            guard let scroll = window.views(NSScrollView.self).first, let line = scroll.documentView else { return nil }
            let seen = scroll.documentVisibleRect
            return (seen.minX, line.frame.width - seen.maxX)
        }
        // One alone stands where the line begins.
        model.add(photos(1...1))
        try await waitUntil("the first is there") { window.views(NSScrollView.self).first?.documentView != nil }
        #expect(hidden().map { $0.before == 0 } == true)
        model.add(photos(2...4))
        try await waitUntil("the newest is seen") { hidden().map { $0.before > 60 && abs($0.after) < 1 } == true }
        model.refuse(.folder("Papers"))
        try await waitUntil("the folder is seen") { hidden().map { $0.before > 300 && abs($0.after) < 1 } == true }
    }
}
