import Foundation
import UniformTypeIdentifiers

/// Whether a file is a web page, whatever it is called. The Mac's preview shows one with the pictures and styles it names
/// on the web, which tells whoever sent it that it was opened, and from where; it does the same with a ".doc" or an
/// ".xls" that is a web page inside (seen on macOS 27: html, xhtml, svg, web archives, and such documents; not docx, rtf,
/// eml, mht, vcf, md or xml). So the Mac doesn't preview these. The iPhone's preview loads nothing from the web (iOS
/// 27.1).
enum WebPage {
    /// How much of a file is read to tell.
    static let head = 4096

    private static let endings: Set<String> = [
        "html", "htm", "shtml", "shtm", "xhtml", "xht", "svg", "svgz", "webarchive",
    ]
    /// What a page has near its start.
    private static let marks = [
        "<!doctype html", "<html", "<head", "<body", "<meta", "<script", "<style", "<table", "<img", "<div", "<svg",
        "<iframe", "<link",
    ]

    static func isOne(named name: String, head: Data) -> Bool {
        let ending = (name as NSString).pathExtension.lowercased()
        let type = UTType(filenameExtension: ending)
        if endings.contains(ending) || type?.conforms(to: .html) == true { return true }
        // Shown as the text it is.
        if type?.conforms(to: .plainText) == true { return false }
        // Two bytes a letter reads the same without the empty ones.
        let start = String(decoding: head.prefix(Self.head).filter { $0 != 0 }, as: UTF8.self).lowercased()
        return marks.contains(where: start.contains)
            // A page and its parts in one file, as Word saves one, under a document's name.
            || (["doc", "dot", "xls", "xlt", "ppt", "pps"].contains(ending) && start.contains("mime-version:"))
    }

    /// `isOne` for a file on disk. One that can't be read is taken for one.
    @concurrent static func isOne(at url: URL) async -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return true }
        defer { try? handle.close() }
        return isOne(named: url.lastPathComponent, head: (try? handle.read(upToCount: head)) ?? Data())
    }
}
