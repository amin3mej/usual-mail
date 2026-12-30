import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers
import UsualMailDesign
import UsualMailKit

#if os(iOS)
    import PhotosUI
#endif

/// A mail's files under its words: each with its name and weight, one on its way up with a spinner, one that didn't get
/// there in red with the reason. The x takes it off. On the iPhone they are on one line that scrolls sideways, as the
/// keyboard leaves no room for more.
struct ComposeFiles: View {
    let model: ComposeModel

    /// The most height the Mac's files take before they scroll.
    @Grown private var height: CGFloat = 108

    var body: some View {
        if !model.files.isEmpty {
            files
                .padding(.vertical, 8)
                .transition(.blurReveal)
        }
    }

    @ViewBuilder private var files: some View {
        #if os(iOS)
            FileStrip(model: model)
        #else
            ViewThatFits(in: .vertical) {
                wrapped
                ScrollView { wrapped }
            }
            .frame(maxHeight: height, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
        #endif
    }

    #if os(macOS)
        private var wrapped: some View {
            FlowLayout {
                ForEach(model.files) { file in
                    ComposeFileChip(file: file) { Task { await model.remove(file) } }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    #endif
}

/// The iPhone's line of files. It shows its end, as files come and as one tells why it isn't on the mail: those are last.
struct FileStrip: View {
    let model: ComposeModel
    @State private var seen = ScrollPosition()

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(model.files) { file in
                    // As tall as its words are at its width: a line that scrolls sideways would ask for one line.
                    FlowLayout {
                        ComposeFileChip(file: file) { Task { await model.remove(file) } }
                    }
                }
            }
        }
        .scrollPosition($seen)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        // Once it has grown: asked for as a file comes, it goes to where that one would have been.
        .onScrollGeometryChange(for: CGFloat.self) {
            $0.contentSize.width
        } action: { _, _ in
            seen.scrollTo(edge: .trailing)
        }
        // The composer moves as files come. A line that still grows is scrolled no further than it has come.
        .animation(nil, value: model.files)
    }
}

struct ComposeFileChip: View {
    let file: ComposeFile
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if file.state == .adding {
                ProgressView().controlSize(.mini).grownFrame(width: 14, height: 14)
            } else {
                (file.mimeType.hasPrefix("image/") ? Icon.image : .file)
                    .view(size: 14, tint: file.failure == nil ? nil : UsualColor.danger)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(verbatim: file.name)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if file.size > 0 {
                        Text(verbatim: FileWords.size(file.size))
                            .foregroundStyle(Theme.time)
                            .fixedSize()
                    }
                }
                if let failure = file.failure {
                    Text(verbatim: failure)
                        .sans(ComposeType.note)
                        .foregroundStyle(UsualColor.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .sans(ComposeType.field)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: remove) {
                Icon.close.view(size: 10, tint: Theme.secondary)
                    .contentShape(Rectangle().inset(by: -8))
                    // As far as the next file.
                    .touchRoom(atMost: 14)
            }
            .buttonStyle(PlainControlStyle())
            .accessibilityLabel("Take off \(file.name)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 10)
        .padding(.vertical, 5)
        .grownFrame(maxWidth: 320, minHeight: ComposeType.chip + 4)
        .paper(in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
    }
}

/// The paperclip: on the Mac the system's file panel; on the iPhone a menu of photos and files.
struct AttachButton: View {
    let model: ComposeModel
    @State private var choosingFiles = false
    #if os(iOS)
        @State private var choosingPhotos = false
        @State private var photos: [PhotosPickerItem] = []
    #endif

    var body: some View {
        #if os(iOS)
            Menu {
                Button("Photo Library", systemImage: "photo.on.rectangle") { choosingPhotos = true }
                Button("Choose Files", systemImage: "folder") { choosingFiles = true }
            } label: {
                FootIcon(icon: .attachment)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Attach files")
            .fileImporter(
                isPresented: $choosingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true
            ) { add($0) }
            // As JPEG rather than HEIC, which many people's computers don't open.
            .photosPicker(
                isPresented: $choosingPhotos, selection: $photos, matching: .any(of: [.images, .videos]),
                preferredItemEncoding: .compatible
            )
            .onChange(of: photos) { _, picked in
                guard !picked.isEmpty else { return }
                photos = []
                model.add(photos: picked)
            }
        #else
            Button {
                choosingFiles = true
            } label: {
                FootIcon(icon: .attachment)
            }
            .buttonStyle(PlainControlStyle())
            .tooltip("Attach files", edge: .top)
            .accessibilityLabel("Attach files")
            .fileImporter(
                isPresented: $choosingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true
            ) { add($0) }
        #endif
    }

    private func add(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result else { return }
        model.add(filesAt: urls)
    }
}

#if os(iOS)
    extension NewFile {
        /// One of the photos and videos picked together, the `number`th.
        init(_ item: PhotosPickerItem, number: Int) {
            let type = item.supportedContentTypes.first { $0.preferredMIMEType != nil }
            let kind = type?.conforms(to: .movie) == true ? "Video" : "Photo"
            let name = "\(kind) \(number).\(type?.preferredFilenameExtension ?? "jpg")"
            self.init(name: name, mimeType: type?.preferredMIMEType) {
                guard let file = try await item.loadTransferable(type: HandedFile.self) else {
                    throw Refused.unreadable(name)
                }
                return file.data
            }
        }
    }

    extension ComposeModel {
        /// Puts photos and videos picked together on the mail, numbered on from those there.
        func add(photos picked: [PhotosPickerItem]) {
            let there = files.count { $0.name.hasPrefix("Photo ") || $0.name.hasPrefix("Video ") }
            add(picked.enumerated().map { NewFile($1, number: there + $0 + 1) })
        }
    }
#endif

extension ComposeModel {
    /// Puts the files at `urls` on the mail. A folder, or one that can't be read, says so in its place.
    func add(filesAt urls: [URL]) {
        for url in urls {
            do throws(NewFile.Refused) {
                add([try NewFile(at: url)])
            } catch {
                refuse(error)
            }
        }
    }
}

/// A file the system hands over, from the photo library or dropped on the composer. The copy it gives is gone right
/// after, so its bytes are taken at once; mapped, as a long video that is too large for a mail needn't be read for that.
struct HandedFile: Transferable, Sendable {
    let name: String
    let mimeType: String?
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { received in
            let type = try? received.file.resourceValues(forKeys: [.contentTypeKey]).contentType
            return HandedFile(
                name: received.file.lastPathComponent, mimeType: type?.preferredMIMEType,
                data: try Data(contentsOf: received.file, options: .mappedIfSafe))
        }
    }
}
