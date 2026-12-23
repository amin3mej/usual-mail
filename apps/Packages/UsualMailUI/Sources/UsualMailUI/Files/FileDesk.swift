import QuickLook
import SwiftUI
import UsualMailKit

/// What is done with the files of one place on the page: previewed, saved, handed to another app.
@MainActor
@Observable
final class FileDesk {
    /// The file in the system's preview.
    var shown: URL?
    /// Copies the person is choosing a folder for, and one on the share sheet (the iPhone).
    var moving: [URL] = []
    var isChoosingFolder = false
    var shared: SharedFile?
    /// Where files were saved from here (the Mac), whose button then shows them there.
    private(set) var saved: [MailFile.ID: URL] = [:]
    /// The files pressed that aren't previewed (`WebPage`, the Mac), which say so.
    private(set) var webPages: Set<MailFile.ID> = []

    /// The file pressed last: one that took longer doesn't open over it.
    @ObservationIgnored private var wanted: MailFile.ID?

    struct SharedFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    func preview(_ file: MailFile, from files: MailFiles) async {
        wanted = file.id
        guard let url = await files.fetch(file) else { return }
        #if os(macOS)
            guard await !WebPage.isOne(at: url) else {
                webPages.insert(file.id)
                return
            }
        #endif
        guard wanted == file.id else { return }
        shown = url
    }

    #if os(macOS)
        /// Saves copies to `folder`, the person's Downloads, one after another.
        func save(
            _ list: [MailFile], from files: MailFiles, in folder: URL = .downloadsDirectory.resolvingSymlinksInPath()
        ) async {
            for file in list {
                guard let url = await files.save(file, in: folder) else { continue }
                saved[file.id] = url
                // The Dock's Downloads stack hops, as after a download in Safari.
                DistributedNotificationCenter.default().post(
                    name: Notification.Name("com.apple.DownloadFileFinished"), object: url.path(percentEncoded: false))
            }
        }

        func show(_ url: URL) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }

        /// Saves a copy where the person says.
        func saveAs(_ file: MailFile, from files: MailFiles) async {
            guard await files.fetch(file) != nil else { return }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = file.name
            panel.canCreateDirectories = true
            let answer =
                if let window = NSApp.keyWindow { await panel.beginSheetModal(for: window) } else {
                    await panel.begin()
                }
            guard answer == .OK, let target = panel.url, await files.save(file, at: target) else { return }
            saved[file.id] = target
        }

        /// The system's share menu, where the pointer is.
        func share(_ file: MailFile, from files: MailFiles) async {
            guard let url = await files.copy(file), let window = NSApp.keyWindow, let view = window.contentView else {
                return
            }
            let place = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            NSSharingServicePicker(items: [url])
                .show(
                    relativeTo: CGRect(origin: place, size: CGSize(width: 1, height: 1)), of: view, preferredEdge: .maxY
                )
        }
    #else
        /// Asks which folder copies go to, in Files.
        func save(_ list: [MailFile], from files: MailFiles) async {
            var copies: [URL] = []
            for file in list {
                if let copy = await files.copy(file) { copies.append(copy) }
            }
            guard !copies.isEmpty else { return }
            moving = copies
            isChoosingFolder = true
        }

        func share(_ file: MailFile, from files: MailFiles) async {
            shared = await files.copy(file).map(SharedFile.init)
        }
    #endif
}

/// A place on the page with files in it, and what the system shows for them.
struct FileShelf<Content: View>: View {
    @ViewBuilder let content: (FileDesk) -> Content
    @State private var desk = FileDesk()

    var body: some View {
        content(desk)
            .quickLookPreview($desk.shown)
            #if os(iOS)
                .fileMover(isPresented: $desk.isChoosingFolder, files: desk.moving) { _ in desk.moving = [] }
                .sheet(item: $desk.shared) { file in
                    ShareSheet(url: file.url)
                    .presentationDetents([.medium, .large])
                    .ignoresSafeArea()
                }
            #endif
    }
}

#if os(iOS)
    private struct ShareSheet: UIViewControllerRepresentable {
        let url: URL

        func makeUIViewController(context: Context) -> UIActivityViewController {
            UIActivityViewController(activityItems: [url], applicationActivities: nil)
        }

        func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
    }
#endif
