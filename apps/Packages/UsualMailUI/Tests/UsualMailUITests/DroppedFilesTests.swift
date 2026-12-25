#if os(macOS)
    import AppKit
    import SwiftUI
    import Testing

    @testable import UsualMailKit
    @testable import UsualMailUI

    /// Files dropped on the Mac's composer, on the words too, whose editor would write their path into the mail. In the
    /// keys' suite, one after another with them: a window being written in takes the keyboard from the others.
    extension ComposeKeysTests {
        /// A new mail in a window, `body` typed into it.
        private func writing(_ body: String) async throws -> (ComposeModel, ClickedWindow, NSTextView) {
            let store = try await heldStore()
            let model = ComposeModel(.new(inboxId: "inb_harbor"), store: store)
            model.saveDelay = .seconds(600)
            let window = ClickedWindow(
                ComposeView(model: model) {}.environment(store), width: 640, height: 620, own: false)
            try await waitUntil("it is open") { model.phase == .writing }
            let editor = { window.views(NSTextView.self).first { $0.isEditable && !$0.isFieldEditor } }
            try await waitUntil("the words can be written") { editor() != nil }
            let words = try #require(editor())
            window.focus(words)
            window.type(body)
            try await waitUntil("they are written") { model.body == body }
            return (model, window, words)
        }

        /// A folder of the test's own with `names` in it.
        private func files(_ names: [String]) throws -> (folder: URL, files: [URL]) {
            let folder = FileManager.default.temporaryDirectory.appending(path: "dropped-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let files = names.map { folder.appending(path: $0) }
            for file in files { try Data("pdf".utf8).write(to: file) }
            return (folder, files)
        }

        @Test func aFileDroppedOnTheWordsIsAttached() async throws {
            let (model, window, words) = try await writing("Here is the contract:")
            defer { window.close() }
            let (folder, files) = try files(["Contract.pdf", "Terms.txt"])
            defer { try? FileManager.default.removeItem(at: folder) }
            let drag = Drag(files + [folder], over: words)
            // The editor would take it, once something is written.
            try await waitUntil("the editor takes files") { drag.isTaken(by: words) }
            let taker = try #require(drag.taker(in: window.host))
            #expect(taker !== words && taker.draggingEntered(drag) == .copy)
            #expect(taker.performDragOperation(drag))
            taker.draggingEnded(drag)
            #expect(model.files.map(\.name) == ["Contract.pdf", "Terms.txt", folder.lastPathComponent])
            #expect(model.files.map { $0.failure != nil } == [false, false, true])
            #expect(model.body == "Here is the contract:")
            // It is no part of a click there.
            let inside = words.convert(NSPoint(x: words.bounds.midX, y: 10), to: window.host)
            #expect(window.host.hitTest(window.host.convert(inside, to: window.host.superview)) === words)
        }

        @Test func nothingIsTakenOnceTheMailIsOnItsWay() async throws {
            let (model, window, words) = try await writing("Here is the contract:")
            defer { window.close() }
            let (folder, files) = try files(["Contract.pdf"])
            defer { try? FileManager.default.removeItem(at: folder) }
            model.to = [Address(email: "dana@quay.example")]
            let sending = Task { await model.send() }
            defer { sending.cancel() }
            try await waitUntil("it is being sent") { model.phase == .sending }
            let drag = Drag(files, over: words)
            try await waitUntil("no file is wanted") {
                drag.taker(in: window.host)?.draggingEntered(drag) == NSDragOperation()
            }
            #expect(model.files.isEmpty)
        }
    }

    /// The set-up of the Google client takes its file as the Finder drags it: by its address, no JSON.
    @MainActor
    struct DroppedClientFileTests {
        @Test func theClientsFileIsTaken() async throws {
            let setup = try await GoogleSetupLayoutTests().loadedSetup(path: .byHand)
            let window = ClickedWindow(ClientFileDrop(setup: setup), width: 400, height: 260)
            defer { window.close() }
            let folder = FileManager.default.temporaryDirectory.appending(path: "client-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appending(path: "client_secret_1.json")
            try Data(count: 16_385).write(to: file)
            let area = try #require(window.views(FileCatcher.Catcher.self).first)
            let drag = Drag([file], over: area)
            let taker = try #require(drag.taker(in: window.host))
            #expect(taker.draggingEntered(drag) == .copy && taker.performDragOperation(drag))
            taker.draggingEnded(drag)
            try await waitUntil("the app has read it") {
                setup.giving == .refused(Onboarding.GoogleClient.tooLarge)
            }
        }
    }

    /// Files dragged over the middle of a view's first line.
    @MainActor
    private final class Drag: NSObject, @preconcurrency NSDraggingInfo {
        let draggingPasteboard = NSPasteboard(name: .init("test-\(UUID().uuidString)"))
        let draggingDestinationWindow: NSWindow?
        let draggingLocation: NSPoint

        init(_ files: [URL], over view: NSView) {
            draggingDestinationWindow = view.window
            draggingLocation = view.convert(NSPoint(x: view.bounds.midX, y: 10), to: nil)
            super.init()
            draggingPasteboard.clearContents()
            draggingPasteboard.writeObjects(files.map { $0 as NSURL })
        }

        /// Whom AppKit asks: the deepest view there that takes such a type, those in front first, whoever takes clicks.
        func taker(in view: NSView) -> NSView? {
            guard view.bounds.contains(view.convert(draggingLocation, from: nil)), !view.isHidden else { return nil }
            for inner in view.subviews.reversed() {
                if let taker = taker(in: inner) { return taker }
            }
            return isTaken(by: view) ? view : nil
        }

        func isTaken(by view: NSView) -> Bool {
            !Set(draggingPasteboard.types ?? []).isDisjoint(with: view.registeredDraggedTypes)
        }

        var draggingSourceOperationMask: NSDragOperation { [.copy, .generic, .link] }
        var draggedImageLocation: NSPoint { draggingLocation }
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 1 }
        var draggingFormation = NSDraggingFormation.default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        func resetSpringLoading() {}
        func enumerateDraggingItems(
            options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
            searchOptions: [NSPasteboard.ReadingOptionKey: Any],
            using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {}
    }
#endif
