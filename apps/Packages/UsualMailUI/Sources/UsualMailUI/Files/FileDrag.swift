#if os(macOS)
    import SwiftUI
    import UniformTypeIdentifiers
    import UsualMailKit

    /// Dragging a file out of a mail, to the Finder or another app.
    enum FileDrag {
        /// The most bytes asked for ahead, as the pointer comes over a file.
        static let ahead = 25_000_000

        /// What a drag carries: the file itself once it is on this Mac, which every app takes; until then the promise of
        /// it, which the Finder takes and which is fetched as it is dropped.
        @MainActor static func item(_ file: MailFile, from files: MailFiles) -> NSItemProvider {
            if let copy = files.copyAtHand(file), let item = NSItemProvider(contentsOf: copy) {
                item.suggestedName = file.name
                return item
            }
            let item = NSItemProvider()
            item.suggestedName = file.name
            item.registerFileRepresentation(
                forTypeIdentifier: type(of: file).identifier, fileOptions: [], visibility: .all
            ) { done in
                let done = Handed(done)
                Task { @MainActor in
                    let url = await files.copy(file)
                    done.call(url, false, url == nil ? CocoaError(.fileNoSuchFile) : nil)
                }
                return nil
            }
            return item
        }

        /// By the name's ending first, as the Finder would; senders often say only "some bytes".
        static func type(of file: MailFile) -> UTType {
            UTType(filenameExtension: (file.name as NSString).pathExtension) ?? UTType(mimeType: file.meta.mimeType)
                ?? .data
        }

        /// The system's answer closure, called once from the main actor.
        private struct Handed: @unchecked Sendable {
            let call: (URL?, Bool, (any Error)?) -> Void
            init(_ call: @escaping (URL?, Bool, (any Error)?) -> Void) { self.call = call }
        }
    }

    struct DraggedOut: ViewModifier {
        let file: MailFile
        let files: MailFiles
        @State private var over = false

        func body(content: Content) -> some View {
            content
                .onHover { over = $0 }
                .task(id: over) {
                    guard over, file.meta.size <= FileDrag.ahead else { return }
                    try? await Task.sleep(for: .milliseconds(200))
                    guard !Task.isCancelled else { return }
                    await files.fetch(file, quietly: true)
                }
                .onDrag { FileDrag.item(file, from: files) }
        }
    }
#endif
