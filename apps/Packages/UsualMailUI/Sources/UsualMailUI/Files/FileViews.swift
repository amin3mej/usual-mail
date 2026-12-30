import SwiftUI
import UsualMailDesign
import UsualMailKit

/// The files that came with a message, over its words: each with its name and size. A press previews one; the Mac's
/// button saves it to Downloads, and it can be dragged out; the rest is in its menu.
struct MessageFiles: View {
    let files: [MailFile]

    var body: some View {
        if !files.isEmpty {
            FileShelf { desk in
                FlowLayout {
                    ForEach(files) { FileChip(file: $0, desk: desk) }
                    if files.count > 1 { SaveAllButton(files: files, desk: desk) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Every file of a conversation in one list (`MailFileList.conversation`), folded to a line that says how many.
struct ConversationFiles: View {
    let files: [MailFile]
    @State private var open: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(files: [MailFile], open: Bool = false) {
        self.files = files
        _open = State(initialValue: open)
    }

    var body: some View {
        FileShelf { desk in
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(DetailsToggle.animation(reduceMotion: reduceMotion)) { open.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Icon.attachment.view(size: 14, tint: Theme.secondary)
                        Text(verbatim: FileWords.count(files.count))
                            .sans(12)
                            .foregroundStyle(Theme.secondary)
                        Spacer(minLength: 8)
                        DetailsChevron(expanded: open)
                    }
                    .grownFrame(minHeight: FileSize.row)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainControlStyle())
                .accessibilityValue(open ? "Expanded" : "Collapsed")
                if open {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(files) { FileRow(file: $0, desk: desk) }
                        if files.count > 1 {
                            SaveAllButton(files: files, desk: desk).padding(.vertical, 6)
                        }
                    }
                    .transition(.blurReveal)
                }
            }
            .padding(.horizontal, 10)
            .background(.white, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.hairline, lineWidth: 1))
            .accessibilityElement(children: .contain)
        }
    }
}

enum FileSize {
    #if os(iOS)
        static let chip: CGFloat = 40
        static let row: CGFloat = 44
    #else
        static let chip: CGFloat = 32
        static let row: CGFloat = 34
    #endif
}

private struct FileChip: View {
    let file: MailFile
    let desk: FileDesk

    var body: some View {
        HStack(spacing: 8) {
            FileButton(file: file, desk: desk) {
                Text(verbatim: file.name)
                    .foregroundStyle(Theme.ink)
                    .lines(1)
                    .truncationMode(.middle)
                Text(verbatim: FileWords.size(file.meta.size))
                    .foregroundStyle(Theme.time)
                    .fixedSize()
            }
            #if os(macOS)
                SaveButton(file: file, desk: desk)
            #endif
        }
        .padding(.horizontal, 10)
        .grownFrame(minHeight: FileSize.chip)
        .grownFrame(maxWidth: 340)
        .background(.white, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 1))
        .fileActions(file, desk: desk)
    }
}

private struct FileRow: View {
    let file: MailFile
    let desk: FileDesk

    var body: some View {
        HStack(spacing: 8) {
            FileButton(file: file, desk: desk) {
                #if os(iOS)
                    VStack(alignment: .leading, spacing: 2) {
                        name
                        Text(verbatim: "\(FileWords.size(file.meta.size)) · \(FileWords.source(file))")
                            .sans(11)
                            .foregroundStyle(Theme.time)
                            .lines(1)
                    }
                    Spacer(minLength: 0)
                #else
                    name
                    Text(verbatim: FileWords.size(file.meta.size))
                        .foregroundStyle(Theme.time)
                        .fixedSize()
                    LineSpacer(minLength: 12)
                    Text(verbatim: FileWords.source(file))
                        .foregroundStyle(Theme.time)
                        .lines(1)
                #endif
            }
            #if os(macOS)
                SaveButton(file: file, desk: desk)
            #endif
        }
        .grownFrame(minHeight: FileSize.row)
        .overlay(alignment: .top) { Divider().opacity(0.5) }
        .fileActions(file, desk: desk)
    }

    private var name: some View {
        Text(verbatim: file.name)
            .foregroundStyle(Theme.ink)
            .lines(1)
            .truncationMode(.middle)
    }
}

/// A file's part that previews it: its glyph, a spinner while it is on its way, and what `label` says of it; under it,
/// why it didn't come, in red, or isn't previewed.
private struct FileButton<Label: View>: View {
    let file: MailFile
    let desk: FileDesk
    @ViewBuilder let label: () -> Label
    @Environment(MailStore.self) private var store: MailStore?

    var body: some View {
        let state = store?.files.states[file.id]
        let failure: String? = if case .failed(let words) = state { words } else { nil }
        let note = failure ?? (desk.webPages.contains(file.id) ? FileWords.webPage : nil)
        Button {
            guard let files = store?.files else { return }
            Task { await desk.preview(file, from: files) }
        } label: {
            HStack(spacing: 6) {
                if state == .fetching {
                    ProgressView().controlSize(.mini).grownFrame(width: 14, height: 14)
                } else {
                    (file.isPicture ? Icon.image : .file)
                        .view(size: 14, tint: failure == nil ? Theme.secondary : UsualColor.danger)
                }
                VStack(alignment: .leading, spacing: 2) {
                    LineOrStack(spacing: 6) { label() }
                    if let note {
                        Text(verbatim: note)
                            .sans(11)
                            .foregroundStyle(failure == nil ? Theme.secondary : UsualColor.danger)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 6)
                    }
                }
                .padding(.top, note == nil ? 0 : 6)
            }
            .sans(12)
            .contentShape(Rectangle().inset(by: -8))
            .touchRoom()
        }
        .buttonStyle(PlainControlStyle())
        .accessibilityLabel(
            "\(file.name), \(FileWords.size(file.meta.size)), \(FileWords.source(file))"
                + (note.map { ". \($0)" } ?? "")
        )
        .accessibilityHint("Opens a preview")
    }
}

#if os(macOS)
    /// Saves a file to Downloads; once saved, a tick that shows it there.
    private struct SaveButton: View {
        let file: MailFile
        let desk: FileDesk
        @Environment(MailStore.self) private var store: MailStore?

        var body: some View {
            let saved = desk.saved[file.id]
            Button {
                if let saved { return desk.show(saved) }
                guard let files = store?.files else { return }
                Task { await desk.save([file], from: files) }
            } label: {
                (saved == nil ? Icon.download : .seen)
                    .view(size: 14, tint: Theme.secondary)
                    .contentShape(Rectangle().inset(by: -8))
            }
            .buttonStyle(PlainControlStyle())
            .help(saved == nil ? "Save to Downloads" : "Show in Finder")
            .accessibilityLabel(saved == nil ? "Save \(file.name) to Downloads" : "Show \(file.name) in Finder")
        }
    }
#endif

private struct SaveAllButton: View {
    let files: [MailFile]
    let desk: FileDesk
    @Environment(MailStore.self) private var store: MailStore?

    var body: some View {
        Button {
            guard let store else { return }
            Task { await desk.save(files, from: store.files) }
        } label: {
            Text(verbatim: "Save all")
                .sans(12)
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, 6)
                .grownFrame(minHeight: FileSize.chip)
                .contentShape(Rectangle())
                .touchRoom()
                .rowHover()
        }
        .buttonStyle(PlainControlStyle())
        .accessibilityLabel("Save all \(files.count) files")
    }
}

extension View {
    /// What else can be done with a file: its menu, and on the Mac dragging it out.
    fileprivate func fileActions(_ file: MailFile, desk: FileDesk) -> some View {
        modifier(FileActions(file: file, desk: desk))
    }
}

private struct FileActions: ViewModifier {
    let file: MailFile
    let desk: FileDesk
    @Environment(MailStore.self) private var store: MailStore?

    func body(content: Content) -> some View {
        if let files = store?.files {
            #if os(macOS)
                content
                    .modifier(DraggedOut(file: file, files: files))
                    .contextMenu {
                        Button("Preview") { Task { await desk.preview(file, from: files) } }
                        Divider()
                        Button("Save to Downloads") { Task { await desk.save([file], from: files) } }
                        Button("Save As…") { Task { await desk.saveAs(file, from: files) } }
                        if let saved = desk.saved[file.id] {
                            Button("Show in Finder") { desk.show(saved) }
                        }
                        Divider()
                        Button("Share…") { Task { await desk.share(file, from: files) } }
                    }
            #else
                content
                    .contextMenu {
                        Button("Preview", systemImage: "eye") { Task { await desk.preview(file, from: files) } }
                        Button("Save to Files…", systemImage: "folder") {
                            Task { await desk.save([file], from: files) }
                        }
                        Button("Share…", systemImage: "square.and.arrow.up") {
                            Task { await desk.share(file, from: files) }
                        }
                    }
            #endif
        } else {
            content
        }
    }
}
