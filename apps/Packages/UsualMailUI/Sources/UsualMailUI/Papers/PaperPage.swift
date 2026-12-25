import CoreGraphics
import UsualMailKit
import WebKit

/// A page of the web laid out for paper by a web view nobody sees, under the same walls as on the mail page
/// (`HTMLMail`), and printed stretch by stretch: no stretch ends in the middle of a line, a picture or a table's row
/// that fits on one sheet. One wider than the paper is made smaller.
@MainActor
final class PaperPage: NSObject, WKNavigationDelegate {
    /// What goes on one sheet.
    struct Stretch {
        let pdf: Data
        /// From a pixel of the page to one of the sheet.
        let scale: CGFloat
        /// On the sheet.
        let height: CGFloat
    }

    /// The room on a sheet, in the pixels a page of the web is laid out in.
    let room: CGSize
    /// A page longer than this many sheets ends there: a broken one can be endless.
    static let mostSheets = 200

    private let html: String
    private let webView: WKWebView
    /// How long its pictures may take; it is printed without those still on their way.
    private let patience: Duration
    private var loading: CheckedContinuation<Void, any Error>?

    init(_ html: String, room: CGSize, pictures: AttachmentSchemeHandler, patience: Duration) {
        self.html = html
        self.room = room
        self.patience = patience
        webView = WKWebView(
            frame: CGRect(origin: .zero, size: room), configuration: HTMLMail.configuration(handler: pictures))
        super.init()
        webView.navigationDelegate = self
        #if os(macOS)
            webView.appearance = NSAppearance(named: .aqua)
        #else
            webView.overrideUserInterfaceStyle = .light
        #endif
    }

    /// Loads it and prints it. Of its first sheet, `taken` is another's already; nil when nothing of it fits below that.
    func stretches(under taken: CGFloat = 0) async throws -> [Stretch?] {
        try await load()
        let layout = try await layout(under: taken)
        let scale = room.width / layout.width
        var stretches: [Stretch?] = []
        for (top, bottom) in layout.stretches {
            try Task.checkCancellation()
            guard bottom > top else {
                stretches.append(nil)
                continue
            }
            let part = WKPDFConfiguration()
            part.rect = CGRect(x: 0, y: top, width: layout.width, height: bottom - top)
            let pdf = try await webView.pdf(configuration: part)
            stretches.append(Stretch(pdf: pdf, scale: scale, height: (bottom - top) * scale))
        }
        return stretches
    }

    // MARK: Loading

    private func load() async throws {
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
                webView.loadHTMLString(html, baseURL: nil)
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

    // MARK: Its sheets

    /// How wide it is laid out, and where each stretch begins and ends.
    private struct Layout {
        let width: CGFloat
        let stretches: [(CGFloat, CGFloat)]
    }

    private func layout(under taken: CGFloat) async throws -> Layout {
        let script = Self.script(height: room.height, first: max(0, room.height - taken))
        let answer = try await webView.evaluateJavaScript(script, in: nil, contentWorld: .defaultClient)
        guard let numbers = (answer as? [NSNumber])?.map({ CGFloat($0.doubleValue) }), numbers.count >= 3 else {
            throw Unprintable()
        }
        let edges = numbers.dropFirst()
        return Layout(width: numbers[0], stretches: Array(zip(edges, edges.dropFirst())))
    }

    /// Gives the width, then the edge of each stretch; two edges in the same place when nothing fits on the first sheet.
    /// What scrolls sideways on a screen shows all of it on paper, and a mail wider than the page has a page as much
    /// wider, up to twice. Only a table's low rows are kept whole: many a mail is laid out as one tall row, whose lines
    /// say where a sheet can end.
    private static func script(height: CGFloat, first: CGFloat) -> String {
        """
        (() => {
          const body = document.body, page = innerWidth;
          for (const e of body.querySelectorAll('*'))
            if (e.scrollWidth > e.clientWidth + 1 && /auto|scroll/.test(getComputedStyle(e).overflowX))
              e.style.setProperty('overflow', 'visible', 'important');
          const wide = Math.max(document.documentElement.scrollWidth, body.scrollWidth);
          const width = Math.min(Math.max(wide, page), 2 * page);
          if (width > page) body.style.setProperty('width', width + 'px', 'important');
          const height = \(Int(height)) * width / page, boxes = [];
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
          let room = \(Int(first)) * width / page;
          for (let top = 0; end - top > room && edges.length < \(mostSheets);) {
            let edge = top + room;
            for (let i = boxes.length - 1; i >= 0; i--)
              if (boxes[i][0] < edge && boxes[i][1] > edge) edge = boxes[i][0];
            top = edge > top ? edge : room < height ? top : top + room;
            edges.push(top);
            room = height;
          }
          edges.push(Math.min(end, edges[edges.length - 1] + room));
          return [width, ...edges];
        })()
        """
    }
}
