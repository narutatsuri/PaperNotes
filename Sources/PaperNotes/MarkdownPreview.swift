import SwiftUI
import WebKit

/// Live markdown + LaTeX preview. KaTeX and marked are bundled into the app rather
/// than loaded from a CDN, so this renders with no network — which matters when the
/// point is to sit and read.
struct MarkdownPreview: NSViewRepresentable {
    let markdown: String

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")   // let SwiftUI's surface show
        view.allowsMagnification = false

        guard let html = Bundle.main.url(forResource: "render", withExtension: "html",
                                         subdirectory: "web")
            ?? Bundle.main.url(forResource: "render", withExtension: "html") else {
            view.loadHTMLString("<p>render.html missing from the bundle</p>", baseURL: nil)
            return view
        }
        // Read access to the enclosing directory, so katex.min.js and the fonts resolve.
        view.loadFileURL(html, allowingReadAccessTo: html.deletingLastPathComponent())
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.pending = markdown
        context.coordinator.flush(into: view)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var pending: String = ""
        private var ready = false
        private weak var view: WKWebView?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            view = webView
            flush(into: webView)
        }

        /// Held until the page has loaded, otherwise the first keystrokes are lost.
        func flush(into webView: WKWebView) {
            guard ready else { self.view = webView; return }
            let data = (try? JSONSerialization.data(withJSONObject: [pending])) ?? Data()
            let json = String(data: data, encoding: .utf8) ?? "[\"\"]"
            // Passing through JSON avoids every quoting and newline hazard.
            webView.evaluateJavaScript("window.renderMarkdown(\(json)[0]);")
        }
    }
}
