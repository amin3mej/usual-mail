import CoreGraphics
import PDFKit
import UsualMailKit
import WebKit

/// A mail as a PDF on A4, for one that is itself the receipt: over it who it is from, to whom and when, then the mail as
/// the app shows it, its words selectable and its links leading where they do there. A web view nobody sees lays it out
/// under the same walls as on the mail page (`HTMLMail`). No page ends in the middle of a line, a picture or a table's
/// row that fits on one, and a mail wider than the paper is made smaller.
@MainActor
final class MailPrinter: NSObject, WKNavigationDelegate {
    /// A4 as a page of the web is laid out, 96 pixels to the inch, and its margin; and in a PDF's points, 72 to the inch.
    static let page = CGSize(width: 794, height: 1123)
    static let margin: CGFloat = 48
    static let paper = CGSize(width: 595, height: 842)
    /// A mail longer than this many pages ends there: a broken one can be endless.
    static let mostPages = 200

    private let message: Message
    private let timeZone: TimeZone
    private let webView: WKWebView
    /// How long its pictures may take; it is printed without those still on their way.
    private let patience: Duration
    private var loading: CheckedContinuation<Void, any Error>?

    init(_ message: Message, client: APIClient, timeZone: TimeZone = .current, patience: Duration = .seconds(20)) {
        self.message = message
        self.timeZone = timeZone
        self.patience = patience
        let size = CGSize(width: Self.page.width - 2 * Self.margin, height: Self.page.height - 2 * Self.margin)
        webView = WKWebView(
            frame: CGRect(origin: .zero, size: size),
            configuration: HTMLMail.configuration(handler: AttachmentSchemeHandler(client: client, message: message)))
        super.init()
        webView.navigationDelegate = self
        #if os(macOS)
            webView.appearance = NSAppearance(named: .aqua)
        #else
            webView.overrideUserInterfaceStyle = .light
        #endif
    }

    func pdf() async throws -> Data {
        try await load()
        let layout = try await layout()
        var parts: [Data] = []
        for (top, bottom) in layout.pages {
            try Task.checkCancellation()
            let part = WKPDFConfiguration()
            part.rect = CGRect(x: 0, y: top, width: layout.width, height: bottom - top)
            parts.append(try await webView.pdf(configuration: part))
        }
        return try Self.bound(parts, width: layout.width, title: message.subject)
    }

    // MARK: Loading

    private func load() async throws {
        let page = Self.document(for: message, timeZone: timeZone)
        let limit = Task { [patience] in
            // Without its words there is nothing to print, however slow the device is.
            repeat {
                guard (try? await Task.sleep(for: patience)) != nil else { return }
            } while await !hasItsWords()
            webView.stopLoading()
            loaded(.success(()))
        }
        defer { limit.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                loading = $0
                webView.loadHTMLString(page, baseURL: nil)
            }
        } onCancel: {
            Task { @MainActor in self.loaded(.failure(CancellationError())) }
        }
    }

    /// Whether all of the page is read, and only what it loads may be missing. The empty page before it has no `meta`.
    private func hasItsWords() async -> Bool {
        let script = "document.readyState != 'loading' && !!document.querySelector('meta')"
        return (try? await webView.evaluateJavaScript(script, in: nil, contentWorld: .defaultClient)) as? Bool == true
    }

    private func loaded(_ result: Result<Void, any Error>) {
        loading?.resume(with: result)
        loading = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded(.success(())) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        loaded(.failure(Unprintable()))
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) {
        loaded(.failure(Unprintable()))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { loaded(.failure(Unprintable())) }

    /// Nothing in it leads anywhere.
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        HTMLMail.decide(url: action.request.url, followedLink: false) == .load ? .allow : .cancel
    }

    struct Unprintable: LocalizedError {
        var errorDescription: String? { "It couldn't be made into a PDF." }
    }

    // MARK: Its pages

    /// How wide it is laid out, and where each page begins and ends.
    private struct Layout {
        let width: CGFloat
        let pages: [(CGFloat, CGFloat)]
    }

    private func layout() async throws -> Layout {
        let answer = try await webView.evaluateJavaScript(Self.script, in: nil, contentWorld: .defaultClient)
        guard let numbers = (answer as? [NSNumber])?.map({ CGFloat($0.doubleValue) }), numbers.count >= 3 else {
            throw Unprintable()
        }
        let edges = numbers.dropFirst()
        return Layout(width: numbers[0], pages: Array(zip(edges, edges.dropFirst())))
    }

    /// Gives the width, then the edge of each page. What scrolls sideways on a screen shows all of it on paper, and a
    /// mail wider than the page has a page as much wider, up to twice. Only a table's low rows are kept whole: many a
    /// mail is laid out as one tall row, whose lines say where a page can end.
    private static let script = """
        (() => {
          const body = document.body, page = innerWidth;
          for (const e of body.querySelectorAll('*'))
            if (e.scrollWidth > e.clientWidth + 1 && /auto|scroll/.test(getComputedStyle(e).overflowX))
              e.style.setProperty('overflow', 'visible', 'important');
          const wide = Math.max(document.documentElement.scrollWidth, body.scrollWidth);
          const width = Math.min(Math.max(wide, page), 2 * page);
          if (width > page) body.style.setProperty('width', width + 'px', 'important');
          const height = \(Int(page.height - 2 * margin)) * width / page, boxes = [];
          const add = (r, most = height) => {
            if (r.width > 0 && r.height > 0 && r.height < most) boxes.push([r.top + scrollY, r.bottom + scrollY]);
          };
          const range = document.createRange(), words = document.createTreeWalker(body, NodeFilter.SHOW_TEXT);
          for (let n = words.nextNode(); n; n = words.nextNode())
            if (n.data.trim()) { range.selectNodeContents(n); for (const r of range.getClientRects()) add(r); }
          for (const e of body.querySelectorAll('img, svg')) add(e.getBoundingClientRect());
          for (const e of body.querySelectorAll('tr')) add(e.getBoundingClientRect(), height / 5);
          boxes.sort((a, b) => a[0] - b[0]);
          const end = Math.max(1, Math.ceil(Math.max(body.getBoundingClientRect().bottom + scrollY,
            ...boxes.slice(-1000).map(b => b[1]))));
          const edges = [0];
          for (let top = 0; end - top > height && edges.length < \(mostPages);) {
            let edge = top + height;
            for (let i = boxes.length - 1; i >= 0; i--)
              if (boxes[i][0] < edge && boxes[i][1] > edge) edge = boxes[i][0];
            top = edge > top ? edge : top + height;
            edges.push(top);
          }
          edges.push(Math.min(end, edges[edges.length - 1] + height));
          return [width, ...edges];
        })()
        """

    /// The parts on pages of paper, each at the top of its own.
    private static func bound(_ parts: [Data], width: CGFloat, title: String) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: paper)
        let about = [kCGPDFContextTitle: title, kCGPDFContextCreator: "Usual Mail"] as CFDictionary
        guard let consumer = CGDataConsumer(data: data),
            let context = CGContext(consumer: consumer, mediaBox: &box, about)
        else { throw Unprintable() }
        // From a pixel of its own page to a point of the paper.
        let scale = paper.width / page.width * (page.width - 2 * margin) / width
        let edge = margin * paper.width / page.width
        for part in parts {
            guard let whole = PDFDocument(data: part), let page = whole.page(at: 0), let drawing = page.pageRef else {
                throw Unprintable()
            }
            let size = page.bounds(for: .mediaBox)
            let place = CGAffineTransform(translationX: edge, y: paper.height - edge - size.height * scale)
                .scaledBy(x: scale, y: scale)
            context.beginPDFPage(nil)
            // A link stands beside the drawing, which has none, and where it is on the paper.
            for link in page.annotations {
                if let url = link.url { context.setURL(url as CFURL, for: link.bounds.applying(place)) }
            }
            context.concatenate(place)
            // What a mail has behind several pages is drawn whole on each of them.
            context.clip(to: size)
            context.drawPDFPage(drawing)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    // MARK: The document

    /// The mail's page (`HTMLMail.document`) with its head over it, in a tree of its own, so that nothing the mail
    /// styles reaches it.
    static func document(for message: Message, timeZone: TimeZone = .current) -> String {
        var shown = message
        if (message.html ?? "").allSatisfy(\.isWhitespace) {
            shown.html = "<div style=\"white-space:pre-wrap\">\(escaped(message.text ?? ""))</div>"
        }
        return HTMLMail.document(for: shown, over: head(of: message, timeZone: timeZone))
    }

    private static func head(of message: Message, timeZone: TimeZone) -> String {
        let lines = [
            ("From", people([message.from])), ("To", people(message.to)), ("Cc", people(message.cc)),
            ("Date", MessageDetailsWords.date(message.date, timeZone: timeZone)),
        ]
        let subject = message.subject.allSatisfy(\.isWhitespace) ? "(no subject)" : message.subject
        return """
            <div><template shadowrootmode="open"><style>
            :host{all:initial!important;display:block!important;font:13px/1.5 'Usual Geist',-apple-system!important;\
            color:rgba(0,0,0,.6)!important;overflow-wrap:anywhere!important;-webkit-text-size-adjust:100%!important}
            h1{font-size:19px;line-height:1.3;color:black;margin:0 0 8px}p{margin:0}
            hr{border:0;border-top:1px solid rgba(0,0,0,.15);margin:16px 0 20px}
            </style><h1>\(escaped(subject))</h1>\
            \(lines.filter { !$0.1.isEmpty }.map { "<p>\($0.0): \(escaped($0.1))</p>" }.joined())<hr></template></div>
            """
    }

    private static func people(_ addresses: [Address]) -> String {
        addresses.map { MessageDetailsWords.Person($0, ownAddresses: []) }
            .map { person in person.name.map { "\($0) <\(person.email)>" } ?? person.email }
            .joined(separator: ", ")
    }

    private static func escaped(_ text: String) -> String {
        text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
    }
}

extension MailStore {
    /// The mail that is a receipt or an invoice itself, as a PDF.
    func printed(_ paper: Paper) async throws -> Data {
        guard let message = await detail(threadID: paper.threadId)?.messages.first(where: { $0.id == paper.messageId })
        else { throw Unfetched() }
        return try await MailPrinter(message, client: apiClient).pdf()
    }

    private struct Unfetched: LocalizedError {
        var errorDescription: String? { PapersSaving.gone }
    }
}
