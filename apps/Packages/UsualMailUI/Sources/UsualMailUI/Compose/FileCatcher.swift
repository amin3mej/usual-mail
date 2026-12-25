#if os(macOS)
    import AppKit
    import SwiftUI

    /// Takes the files dropped on what lies under it, and lets clicks through. A view of AppKit's own, and in front: the
    /// editor of the words is one too, which lies in front of SwiftUI's places to drop and writes a file's path into the
    /// mail.
    struct FileCatcher: NSViewRepresentable {
        /// Whether files are wanted now.
        let takes: Bool
        /// Whether files hang over it.
        let targeted: (Bool) -> Void
        let drop: ([URL]) -> Void

        func makeNSView(context: Context) -> Catcher { Catcher() }

        func updateNSView(_ view: Catcher, context: Context) {
            view.takes = takes
            view.targeted = targeted
            view.drop = drop
        }

        final class Catcher: NSView {
            var takes = false
            var targeted: (Bool) -> Void = { _ in }
            var drop: ([URL]) -> Void = { _ in }

            override init(frame: NSRect) {
                super.init(frame: frame)
                registerForDraggedTypes([.fileURL])
            }

            required init?(coder: NSCoder) { nil }

            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            override func draggingEntered(_ drag: any NSDraggingInfo) -> NSDragOperation {
                guard takes, !files(of: drag).isEmpty else { return [] }
                targeted(true)
                return .copy
            }

            override func draggingExited(_ drag: (any NSDraggingInfo)?) { targeted(false) }

            override func draggingEnded(_ drag: any NSDraggingInfo) { targeted(false) }

            override func performDragOperation(_ drag: any NSDraggingInfo) -> Bool {
                let files = files(of: drag)
                guard takes, !files.isEmpty else { return false }
                drop(files)
                return true
            }

            private func files(of drag: any NSDraggingInfo) -> [URL] {
                drag.draggingPasteboard.readObjects(
                    forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            }
        }
    }
#endif
