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
    static let height: CGFloat = 108

    var body: some View {
        if !model.files.isEmpty {
            files
                .padding(.vertical, 8)
                .transition(.blurReveal)
        }
    }

    @ViewBuilder private var files: some View {
        #if os(iOS)
            ScrollView(.horizontal) {
                HStack(spacing: 6) { chips }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .defaultScrollAnchor(.trailing, for: .sizeChanges)
        #else
            ViewThatFits(in: .vertical) {
                wrapped
                ScrollView { wrapped }
            }
            .frame(maxHeight: Self.height, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
        #endif
    }

    private var chips: some View {
        ForEach(model.files) { file in
            FileChip(file: file) { Task { await model.remove(file) } }
        }
    }

    #if os(macOS)
        private var wrapped: some View {
            FlowLayout { chips }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    #endif
}

private struct FileChip: View {
    let file: ComposeFile
    let remove: () -> Void

    private var failure: String? {
        if case .failed(let words) = file.state { words } else { nil }
    }

    var body: some View {
        HStack(spacing: 6) {
            if file.state == .adding {
                ProgressView().controlSize(.mini).frame(width: 14, height: 14)
            } else {
                (file.mimeType.hasPrefix("image/") ? Icon.image : .file)
                    .view(size: 14, tint: failure == nil ? nil : UsualColor.danger)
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
                if let failure {
                    Text(verbatim: failure)
                        .font(Theme.sans(ComposeType.note))
                        .foregroundStyle(UsualColor.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(Theme.sans(ComposeType.field))
            Button(action: remove) {
                Icon.close.view(size: 10, tint: Theme.secondary)
                    .contentShape(Rectangle().inset(by: -8))
            }
            .buttonStyle(PlainControlStyle())
            .accessibilityLabel("Take off \(file.name)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 10)
        .padding(.vertical, 5)
        .frame(minHeight: ComposeType.chip + 4)
        .frame(maxWidth: 320)
        .background(Color.black.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
    }
}

enum FileWords {
    /// "120 KB", "2.4 MB".
    static func size(_ bytes: Int) -> String {
        bytes.formatted(.byteCount(style: .file))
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
                Task { await add(photos: picked) }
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

    #if os(iOS)
        private func add(photos picked: [PhotosPickerItem]) async {
            var files: [NewFile] = []
            for (index, item) in picked.enumerated() {
                let type = item.supportedContentTypes.first { $0.preferredMIMEType != nil }
                let kind = type?.conforms(to: .movie) == true ? "Video" : "Photo"
                let name = "\(kind) \(index + 1).\(type?.preferredFilenameExtension ?? "jpg")"
                guard let data = try? await item.loadTransferable(type: Data.self) else {
                    model.refuse(.unreadable(name))
                    continue
                }
                files.append(NewFile(name: name, mimeType: type?.preferredMIMEType, data: data))
            }
            model.add(files)
        }
    #endif
}

extension ComposeModel {
    /// Puts the files at `urls` on the mail; a folder, or one that can't be read, is said.
    func add(filesAt urls: [URL]) {
        var files: [NewFile] = []
        var refused: NewFile.Refused?
        for url in urls {
            do throws(NewFile.Refused) {
                files.append(try NewFile(at: url))
            } catch {
                refused = error
            }
        }
        add(files)
        if let refused { refuse(refused) }
    }
}

/// A file dropped on the composer, read while the system hands it over: the copy it gives is gone right after.
struct DroppedFile: Transferable, Sendable {
    let file: NewFile

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { received in
            let type = try? received.file.resourceValues(forKeys: [.contentTypeKey]).contentType
            return DroppedFile(
                file: NewFile(
                    name: received.file.lastPathComponent, mimeType: type?.preferredMIMEType,
                    data: try Data(contentsOf: received.file)))
        }
    }
}
