import SwiftUI
import UsualMailKit

/// A month's receipts and invoices on their way out of the app, as one folder: every file they brought, the mails that
/// brought none as PDFs, and a list of the amounts. It leaves the app only when all of it is there, or once the person
/// said to go on without the rest, so nobody's books are short without a word.
@MainActor
@Observable
final class PapersSaving {
    enum Phase: Equatable {
        case ready
        /// So many of so many are here.
        case fetching(Int, of: Int)
        /// These didn't come, and nothing has left the app.
        case short([Missed])
        /// The Mac: in this folder. The iPhone's Files doesn't say where.
        case saved(URL?)
        /// The folder couldn't be made or put there, and why.
        case refused(String)
    }

    /// Where it goes.
    enum Way {
        /// The person's Downloads (the Mac).
        case downloads
        /// A place they choose in Files, or the share sheet as one packed file (the iPhone).
        case files, share
    }

    /// One thing that goes in: a file a mail brought, or a mail that brought none.
    struct Piece: Hashable, Identifiable {
        let paper: Paper
        let file: MailFile?
        var id: String { file?.id ?? paper.id }

        static func all(of paper: Paper) -> [Piece] {
            paper.files.isEmpty
                ? [Piece(paper: paper, file: nil)] : paper.mailFiles.map { Piece(paper: paper, file: $0) }
        }
    }

    struct Missed: Equatable {
        let name: String
        let why: String
    }

    private(set) var phase = Phase.ready
    /// The same whatever has come so far, for what moves with it.
    var step: Phase {
        if case .fetching(_, let all) = phase { .fetching(0, of: all) } else { phase }
    }
    /// The folder, while the person chooses where in Files it goes; and packed, while the share sheet has it.
    var moving: URL?
    var shared: URL?

    /// A mail as a PDF.
    typealias Print = @MainActor (Paper) async throws -> Data

    @ObservationIgnored private let files: MailFiles
    @ObservationIgnored private let print: Print
    /// A visitor's: there is no server to ask for a file.
    @ObservationIgnored private let sample: Bool
    @ObservationIgnored private let downloads: URL
    /// What has come, so that trying again asks only for the rest.
    @ObservationIgnored private var here: [Piece.ID: URL] = [:]
    @ObservationIgnored private var asked: (papers: [Paper], name: String, way: Way)?
    @ObservationIgnored private var work: Task<Void, Never>?

    /// How many are fetched at the same time.
    static let atOnce = 3

    init(
        files: MailFiles, sample: Bool = false, downloads: URL = .downloadsDirectory.resolvingSymlinksInPath(),
        print: @escaping Print
    ) {
        self.files = files
        self.sample = sample
        self.downloads = downloads
        self.print = print
    }

    convenience init(_ store: MailStore) {
        self.init(files: store.files, sample: store.isSample, print: store.printed)
    }

    /// Fetches what `papers` brought and gives it on as a folder called `name`.
    func save(_ papers: [Paper], named name: String, _ way: Way) {
        guard !sample else {
            phase = .refused(Onboarding.Sample.noServer)
            return
        }
        asked = (papers, name, way)
        start(without: false)
    }

    /// Asks again for what didn't come.
    func tryAgain() { start(without: false) }

    /// Goes on without what didn't come; the list says so.
    func saveWithoutThem() { start(without: true) }

    /// Another month, or the sheet closed.
    func callOff() {
        work?.cancel()
        (work, phase, moving, shared) = (nil, .ready, nil, nil)
    }

    /// The person chose a place in Files, or left it.
    func moved(_ result: Result<URL, any Error>?) {
        moving = nil
        switch result {
        case .success: phase = .saved(nil)
        case .failure(let error): phase = .refused(Self.refusal(error))
        case nil: phase = .ready
        }
    }

    /// Waits for the work under way.
    func finished() async { await work?.value }

    private func start(without: Bool) {
        guard let asked else { return }
        work?.cancel()
        let pieces = asked.papers.flatMap(Piece.all)
        phase = .fetching(pieces.count { here[$0.id] != nil }, of: pieces.count)
        work = Task {
            let missed = without ? [] : await fetch(pieces)
            guard !Task.isCancelled else { return }
            guard missed.isEmpty else {
                phase = .short(missed)
                return
            }
            do {
                let folder = try await fold(asked.papers, named: asked.name)
                try Task.checkCancellation()
                try await give(folder, asked.way)
            } catch is CancellationError {
            } catch {
                // What had come may be what is gone.
                here = [:]
                phase = .refused(Self.refusal(error))
            }
        }
    }

    // MARK: Fetching

    /// Fetches what isn't here yet, a few at a time, and says what didn't come, in the order it was asked for.
    private func fetch(_ pieces: [Piece]) async -> [Missed] {
        var reasons: [Piece.ID: String] = [:]
        await withTaskGroup(of: (Piece.ID, Result<URL, Reason>).self) { group in
            var waiting = pieces.filter { here[$0.id] == nil }.makeIterator()
            func next() {
                guard !Task.isCancelled, let piece = waiting.next() else { return }
                group.addTask { (piece.id, await self.fetch(piece)) }
            }
            for _ in 0..<Self.atOnce { next() }
            for await (id, result) in group {
                switch result {
                case .success(let url): here[id] = url
                case .failure(let reason): reasons[id] = reason.words
                }
                if !Task.isCancelled { phase = .fetching(pieces.count { here[$0.id] != nil }, of: pieces.count) }
                next()
            }
        }
        return pieces.compactMap { piece in
            reasons[piece.id].map { Missed(name: PapersWords.missed(piece), why: $0) }
        }
    }

    private struct Reason: Error { let words: String }

    private func fetch(_ piece: Piece) async -> Result<URL, Reason> {
        if let file = piece.file {
            if let url = await files.fetch(file) { return .success(url) }
            guard case .failed(let words)? = files.states[file.id] else { return .failure(Reason(words: Self.gone)) }
            return .failure(Reason(words: words))
        }
        do {
            let pdf = try await print(piece.paper)
            let place = files.outside
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            let url = place.appending(path: "Mail.pdf", directoryHint: .notDirectory)
            try pdf.write(to: url)
            return .success(url)
        } catch {
            return .failure(Reason(words: error.localizedDescription))
        }
    }

    // MARK: The folder

    private func fold(_ papers: [Paper], named name: String) async throws -> PaperFolder {
        let folder = try PaperFolder(named: name, in: files.outside)
        var lines: [PapersList.Line] = []
        for paper in papers {
            var names: [String] = []
            for piece in Piece.all(of: paper) {
                guard let url = here[piece.id] else {
                    names.append(PapersWords.left(piece))
                    continue
                }
                let wanted = piece.file.map { PapersWords.name($0, of: paper) } ?? PapersWords.name(of: paper)
                let there = try await folder.add(url, named: wanted)
                if !names.contains(there) { names.append(there) }
            }
            lines.append(PapersList.Line(paper: paper, files: names))
        }
        _ = try await folder.add(PapersList.csv(lines), named: "\(name).csv")
        return folder
    }

    private func give(_ folder: PaperFolder, _ way: Way) async throws {
        switch way {
        case .downloads:
            let place = try await folder.move(to: downloads)
            phase = .saved(place)
            #if os(macOS)
                // The Dock's Downloads stack hops, as after a download in Safari.
                DistributedNotificationCenter.default().post(
                    name: Notification.Name("com.apple.DownloadFileFinished"), object: place.path(percentEncoded: false)
                )
            #endif
        case .files: (moving, phase) = (folder.url, .ready)
        case .share: (shared, phase) = (try await folder.pack(), .ready)
        }
    }

    /// Why something didn't come when nothing says it better.
    nonisolated static let gone = "Your server couldn't give it."

    private static func refusal(_ error: any Error) -> String {
        "The folder couldn't be saved. \(error.localizedDescription)"
    }
}
