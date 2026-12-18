import Foundation
import WebKit

/// Saves a self-contained offline `.html` copy of a web page so it can be opened
/// locally in the user's browser with no network (e.g. on a plane).
///
/// Stored in `Library.webStore` (Application Support, never inside the git notes
/// repo) and keyed deterministically by the entry's id, matching `Library.pdfStore`.
///
/// Pipeline:
/// 1. LessWrong / Alignment Forum / EA Forum use their public GraphQL API's
///    `contents.html`, wrapped in a clean readable HTML5 shell.
/// 2. Interactive/animated non-SPA pages (e.g. Canvas/SVG animations, Distill
///    articles with clickable tabs) are archived from pristine HTML with local/
///    library `<script src>` inlined as `data:text/javascript;base64,…` (keeping
///    `defer` and `onload` intact) so animations and widgets stay live offline.
/// 3. SPAs (Next.js/Nuxt/etc.), MathJax pages, and static blogs render in an
///    offscreen `WKWebView` that scrolls through the entire page to trigger
///    `IntersectionObserver`, lazy images, and reveal animations before
///    serializing live DOM + `<canvas>` snapshots + Declarative Shadow DOM.
/// 4. Swift inlines all external stylesheets (with recursive `@import` and CSS
///    `url(...)` fonts/images/SVG stacks), `<img>` (and lazy `data-src`),
///    `<video>`/`<audio>`/`<source>`/`poster`, SVG `<image>` and external SVG
///    `<use>` sprites, and favicons as `<style>` blocks and `data:` URIs.
enum WebArchive {
    typealias Fetcher = @Sendable (URL) async -> (data: Data, mimeType: String?)?

    /// Maximum single embedded asset size (30 MB) so explainer MP4 animations
    /// embed cleanly while stray multi-hundred-MB downloads are bounded.
    static let maxAssetBytes = 30 * 1024 * 1024

    /// Safe filename stem for a library key (`arxivID`), preventing path traversal.
    static func safeName(for id: String) -> String {
        let base = PDFRefs.normalise(id)
        let cleaned = base.map { ch -> Character in
            (ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == ".") ? ch : "-"
        }
        var s = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        while s.contains("..") { s = s.replacingOccurrences(of: "..", with: "-") }
        return s.isEmpty ? "page" : s
    }

    static func fileURL(for id: String) -> URL {
        Library.webStore.appendingPathComponent("\(safeName(for: id)).html")
    }

    static func existingFile(for id: String) -> URL? {
        let url = fileURL(for: id)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    @discardableResult
    static func save(_ html: String, for id: String) -> URL? {
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let fm = FileManager.default
        try? fm.createDirectory(at: Library.webStore, withIntermediateDirectories: true)
        let target = fileURL(for: id)
        do {
            try html.write(to: target, atomically: true, encoding: .utf8)
            return target
        } catch {
            return nil
        }
    }

    static func remove(for id: String) {
        let url = fileURL(for: id)
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - High-level capture

    /// Captures a self-contained offline HTML string for `url` and saves it to
    /// `Library.webStore` under `id`. Returns the saved file URL on success.
    static func archive(url: URL, for id: String,
                        forumMagnum: WebIngest.Result? = nil,
                        useWebView: Bool = true) async -> URL? {
        guard let html = await capture(url, forumMagnum: forumMagnum, useWebView: useWebView)
        else { return nil }
        return save(html, for: id)
    }

    /// Captures a self-contained offline HTML document for `url`.
    static func capture(_ url: URL,
                        forumMagnum: WebIngest.Result? = nil,
                        useWebView: Bool = true,
                        fetcher: Fetcher? = nil) async -> String? {
        let fetch = fetcher ?? defaultFetcher

        // 1. ForumMagnum (LessWrong / Alignment Forum / EA Forum): public GraphQL API.
        if WebIngest.forumMagnumPostID(url) != nil {
            let meta: WebIngest.Result?
            if let existing = forumMagnum, !(existing.bodyHTML ?? "").isEmpty {
                meta = existing
            } else {
                meta = await WebIngest.fetch(url)
            }
            if let meta, let bodyHTML = meta.bodyHTML, !bodyHTML.isEmpty {
                let doc = forumMagnumDocument(result: meta, url: url)
                return await inlineAssets(html: doc, baseURL: url, sourceURL: url,
                                          preserveScripts: false, fetcher: fetch)
            }
        }

        // 2. Fetch raw HTML first to inspect whether this is a self-contained
        //    interactive/animated page (Mode A) or an SPA / MathJax / static page (Mode B).
        let fetchedRaw: String? = await fetch(url).flatMap { decodeHTML($0.data) }

        if let raw = fetchedRaw, shouldPreserveScripts(in: raw) {
            return await inlineAssets(html: raw, baseURL: url, sourceURL: url,
                                      preserveScripts: true, fetcher: fetch)
        }

        // 3. Full-scroll WKWebView capture for SPAs, MathJax, and static blogs.
        var renderedHTML: String?
        var baseURL = url

        if useWebView {
            if let rendered = await renderInWebView(url) {
                renderedHTML = rendered.html
                baseURL = rendered.baseURL
            }
        }

        let html = renderedHTML ?? fetchedRaw
        guard let html, !html.isEmpty else { return nil }
        return await inlineAssets(html: html, baseURL: baseURL, sourceURL: url,
                                  preserveScripts: false, fetcher: fetch)
    }

    /// True when raw HTML is a complete, non-SPA page with self-contained
    /// client-side animations or interactive figures (e.g. `<canvas>` animations,
    /// SVG draw-on effects, Distill articles with clickable tabs) whose scripts
    /// should be inlined and kept alive offline rather than flattened.
    static func shouldPreserveScripts(in html: String) -> Bool {
        let lower = html.lowercased()
        guard lower.contains("<body"), lower.contains("<title") else { return false }

        // SPA frameworks break on file:// routing and dynamic chunk imports.
        let spaMarkers = [
            "/_next/static/", "id=\"__next\"", "id='__next'",
            "/_nuxt/", "window.__nuxt__", "___gatsby",
            "sveltekit", "ng-version="
        ]
        if spaMarkers.contains(where: { lower.contains($0) }) { return false }

        // External ES modules and MathJax dynamically load chunks/fonts over HTTP.
        for tag in allMatches(in: html, pattern: #"<script\b[^>]*>"#) {
            let src = (attribute("src", in: tag) ?? "").lowercased()
            let type = (attribute("type", in: tag) ?? "").lowercased()
            if src.contains("mathjax") { return false }
            if type == "module" && !src.isEmpty { return false }
        }

        // Ensure the raw HTML already carries real prose (not an empty SPA mount).
        let stripped = replaceRegex(in: html, pattern: #"<script\b[^>]*>[\s\S]*?</script\s*>"#, with: "")
        let noStyle = replaceRegex(in: stripped, pattern: #"<style\b[^>]*>[\s\S]*?</style\s*>"#, with: "")
        let visibleText = replaceRegex(in: noStyle, pattern: #"<[^>]+>"#, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard visibleText.count >= 400 else { return false }

        // Only preserve scripts when the page actually has interactive or animated
        // content that benefits from live client-side JS.
        let interactiveMarkers = ["<canvas", "requestanimationframe", "role=\"tab\"", "role='tab'", "<d-article"]
        return interactiveMarkers.contains(where: { lower.contains($0) })
    }

    // MARK: - ForumMagnum standalone HTML shell

    static func forumMagnumDocument(result: WebIngest.Result, url: URL) -> String {
        let title = escapeHTML(result.title.isEmpty ? (url.host ?? "Post") : result.title)
        let authors = result.authors.map(escapeHTML).joined(separator: ", ")
        let dateStr: String = {
            guard let d = result.published else { return "" }
            let f = DateFormatter()
            f.dateStyle = .long
            f.timeStyle = .none
            return f.string(from: d)
        }()
        let host = escapeHTML(url.host?.replacingOccurrences(of: "www.", with: "") ?? "")
        let href = escapeHTML(url.absoluteString)
        let metaParts = [authors, dateStr].filter { !$0.isEmpty }.joined(separator: " · ")

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(title)</title>
        <style>
        :root {
            color-scheme: light dark;
            --bg: #ffffff;
            --fg: #1d1d1f;
            --muted: #6e6e73;
            --border: #e5e5ea;
            --code-bg: #f5f5f7;
            --link: #0066cc;
        }
        @media (prefers-color-scheme: dark) {
            :root {
                --bg: #16171a;
                --fg: #e8e8ed;
                --muted: #98989d;
                --border: #2c2c2e;
                --code-bg: #222328;
                --link: #5ea3ff;
            }
        }
        body {
            background: var(--bg);
            color: var(--fg);
            font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Georgia, serif;
            font-size: 17px;
            line-height: 1.65;
            max-width: 740px;
            margin: 0 auto;
            padding: 40px 24px 80px;
            overflow-wrap: break-word;
        }
        header.pn-header {
            border-bottom: 1px solid var(--border);
            padding-bottom: 18px;
            margin-bottom: 28px;
        }
        header.pn-header h1 {
            font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
            font-size: 2rem;
            line-height: 1.2;
            margin: 0 0 10px;
        }
        .pn-meta {
            font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
            font-size: 0.9rem;
            color: var(--muted);
        }
        a { color: var(--link); }
        img, svg, video { max-width: 100%; height: auto; }
        figure { margin: 1.5em 0; text-align: center; }
        figcaption { font-size: 0.88rem; color: var(--muted); margin-top: 6px; }
        blockquote {
            border-left: 3px solid var(--border);
            margin: 1.2em 0;
            padding: 0.2em 1.2em;
            color: var(--muted);
        }
        pre, code {
            font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, monospace;
            background: var(--code-bg);
            border-radius: 4px;
        }
        code { padding: 0.15em 0.35em; font-size: 0.88em; }
        pre { padding: 14px 16px; overflow-x: auto; }
        pre code { padding: 0; background: none; }
        table { border-collapse: collapse; width: 100%; margin: 1.4em 0; font-size: 0.95rem; }
        th, td { border: 1px solid var(--border); padding: 8px 10px; text-align: left; }
        hr { border: 0; border-top: 1px solid var(--border); margin: 2em 0; }
        </style>
        </head>
        <body>
        <header class="pn-header">
          <h1>\(title)</h1>
          <div class="pn-meta">\(metaParts)\(metaParts.isEmpty ? "" : " · ")<a href="\(href)">\(host)</a></div>
        </header>
        <article>
        \(result.bodyHTML ?? "")
        </article>
        </body>
        </html>
        """
    }

    private static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - Offscreen WKWebView DOM capture

    @MainActor
    private static func renderInWebView(_ url: URL) async -> (html: String, baseURL: URL)? {
        let loader = WebViewCapture()
        return await loader.capture(url)
    }

    /// Loads a URL in a hidden WKWebView, scrolls through the entire page so
    /// lazy images, `IntersectionObserver` illustrations, and MathJax finish
    /// rendering, snapshots canvases and shadow DOM, and returns serialized HTML.
    @MainActor
    private final class WebViewCapture: NSObject, WKNavigationDelegate {
        private var webView: WKWebView?
        private var continuation: CheckedContinuation<Bool, Never>?
        private var timeoutTask: Task<Void, Never>?

        func capture(_ url: URL) async -> (html: String, baseURL: URL)? {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.mediaTypesRequiringUserActionForPlayback = .all

            let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900),
                                 configuration: config)
            view.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
            view.navigationDelegate = self
            self.webView = view

            var req = URLRequest(url: url, timeoutInterval: 20)
            req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
                         forHTTPHeaderField: "Accept")
            view.load(req)

            let loaded = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                self.continuation = cont
                self.timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(20))
                    self?.finish(false)
                }
            }

            defer {
                view.stopLoading()
                view.navigationDelegate = nil
                self.webView = nil
            }

            guard loaded else { return nil }

            // Promote lazy images, then scroll down the page to trigger
            // IntersectionObserver, lazy media, and reveal animations.
            _ = try? await view.evaluateJavaScript(Self.prepareScript)
            let scrollHeight = (try? await view.evaluateJavaScript(
                "Math.max(document.body ? document.body.scrollHeight : 0, document.documentElement.scrollHeight || 0)"
            ) as? Double) ?? 900
            let step = max(650.0, scrollHeight / 30.0)
            var y = 0.0
            while y < scrollHeight {
                y = min(scrollHeight, y + step)
                _ = try? await view.evaluateJavaScript("window.scrollTo(0, \(Int(y))); true;")
                try? await Task.sleep(for: .milliseconds(110))
            }
            try? await Task.sleep(for: .milliseconds(600))
            _ = try? await view.evaluateJavaScript("window.scrollTo(0, 0); true;")

            // Wait for any triggered images to finish loading (up to 3s).
            for _ in 0..<15 {
                let pending = (try? await view.evaluateJavaScript(
                    "Array.from(document.images).filter(function(i){ return i.src && !i.complete; }).length"
                ) as? Int) ?? 0
                if pending == 0 { break }
                try? await Task.sleep(for: .milliseconds(200))
            }

            guard let raw = try? await view.evaluateJavaScript(Self.serializeScript) as? String,
                  let data = raw.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let html = json["html"] as? String,
                  !html.isEmpty else {
                return nil
            }
            let baseStr = (json["baseURI"] as? String) ?? url.absoluteString
            let resolvedBase = URL(string: baseStr) ?? url
            return (html, resolvedBase)
        }

        private func finish(_ ok: Bool) {
            timeoutTask?.cancel()
            timeoutTask = nil
            if let cont = continuation {
                continuation = nil
                cont.resume(returning: ok)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finish(true)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            finish(false)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            finish(false)
        }

        private static let prepareScript = """
        (function() {
            document.querySelectorAll('img').forEach(function(img) {
                if (img.loading === 'lazy') img.loading = 'eager';
                var lazy = img.getAttribute('data-src') || img.getAttribute('data-lazy-src')
                    || img.getAttribute('data-original');
                if (lazy && (!img.getAttribute('src') || img.getAttribute('src').startsWith('data:image/gif')
                             || img.getAttribute('src').startsWith('data:image/svg'))) {
                    img.setAttribute('src', lazy);
                }
            });
            return true;
        })();
        """

        private static let serializeScript = """
        (function() {
            // 1. Materialize CSSOM-only <style> sheets (styled-components, emotion, etc.).
            document.querySelectorAll('style').forEach(function(style) {
                try {
                    if (style.sheet && style.sheet.cssRules && style.sheet.cssRules.length > 0) {
                        var rulesText = Array.from(style.sheet.cssRules).map(function(r) {
                            return r.cssText;
                        }).join('\\n');
                        if (rulesText.length > (style.textContent || '').length) {
                            style.textContent = rulesText;
                        }
                    }
                } catch (e) {}
            });

            // 2. Snapshot <canvas> elements to PNG <img> tags so plots survive offline.
            document.querySelectorAll('canvas').forEach(function(canvas) {
                try {
                    if (canvas.width > 0 && canvas.height > 0) {
                        var dataURL = canvas.toDataURL('image/png');
                        if (dataURL && dataURL.length > 100) {
                            var img = document.createElement('img');
                            img.src = dataURL;
                            if (canvas.id) img.id = canvas.id;
                            if (canvas.className) img.className = canvas.className;
                            var cs = canvas.getAttribute('style');
                            if (cs) img.setAttribute('style', cs);
                            img.width = canvas.offsetWidth || canvas.width;
                            img.height = canvas.offsetHeight || canvas.height;
                            canvas.parentNode && canvas.parentNode.replaceChild(img, canvas);
                        }
                    }
                } catch (e) {}
            });

            // 3. Preserve resolved image URLs from srcset/<picture> before stripping.
            document.querySelectorAll('img').forEach(function(img) {
                try {
                    if (img.currentSrc && !img.currentSrc.startsWith('data:')) {
                        img.setAttribute('src', img.currentSrc);
                    }
                } catch (e) {}
            });

            // 4. Serialize open Shadow DOM via Declarative Shadow DOM so Web Components
            //    render offline with zero JS.
            function inlineShadowRoots(root) {
                var els = root.querySelectorAll('*');
                for (var i = 0; i < els.length; i++) {
                    var el = els[i];
                    if (el.shadowRoot) {
                        inlineShadowRoots(el.shadowRoot);
                        var css = '';
                        try {
                            if (el.shadowRoot.adoptedStyleSheets) {
                                css = Array.from(el.shadowRoot.adoptedStyleSheets).map(function(s) {
                                    try {
                                        return '<style>' + Array.from(s.cssRules).map(function(r) {
                                            return r.cssText;
                                        }).join('\\n') + '</style>';
                                    } catch (e) { return ''; }
                                }).join('');
                            }
                        } catch (e) {}
                        var tpl = document.createElement('template');
                        tpl.setAttribute('shadowrootmode', 'open');
                        tpl.innerHTML = css + el.shadowRoot.innerHTML;
                        el.insertBefore(tpl, el.firstChild);
                    }
                }
            }
            try { inlineShadowRoots(document); } catch (e) {}

            // 5. Strip scripts, CSP, preload hints, and <base> before serializing.
            document.querySelectorAll('script').forEach(function(n) { n.remove(); });
            document.querySelectorAll('meta[http-equiv]').forEach(function(m) {
                if ((m.getAttribute('http-equiv') || '').toLowerCase() === 'content-security-policy') {
                    m.remove();
                }
            });
            document.querySelectorAll('link[rel]').forEach(function(l) {
                var rel = (l.getAttribute('rel') || '').toLowerCase().split(/\\s+/);
                if (rel.includes('preload') || rel.includes('modulepreload') || rel.includes('prefetch')
                    || rel.includes('dns-prefetch') || rel.includes('preconnect')) {
                    l.remove();
                }
            });

            var baseURI = document.baseURI;
            document.querySelectorAll('base').forEach(function(b) { b.remove(); });

            var dt = document.doctype
                ? '<!DOCTYPE ' + document.doctype.name
                  + (document.doctype.publicId ? ' PUBLIC "' + document.doctype.publicId + '"' : '')
                  + (document.doctype.systemId ? ' "' + document.doctype.systemId + '"' : '') + '>\\n'
                : '<!DOCTYPE html>\\n';

            return JSON.stringify({
                html: dt + document.documentElement.outerHTML,
                baseURI: baseURI
            });
        })();
        """
    }

    // MARK: - Default HTTP fetcher

    static let defaultFetcher: Fetcher = { url in
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
                     + "(KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                     forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: req) else {
            return nil
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            return nil
        }
        guard data.count <= maxAssetBytes else { return nil }
        return (data, response.mimeType)
    }

    private static func decodeHTML(_ data: Data) -> String? {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    // MARK: - Asset inlining (pure & testable)

    private actor AssetCache {
        private var store: [URL: (data: Data, mime: String)?] = [:]
        private let fetcher: Fetcher

        init(fetcher: @escaping Fetcher) {
            self.fetcher = fetcher
        }

        func get(_ url: URL) async -> (data: Data, mime: String)? {
            // Strip #fragment before fetching so sprite/stack URLs deduplicate.
            let key = Self.withoutFragment(url)
            if let cached = store[key] { return cached }
            guard let got = await fetcher(key), got.data.count <= WebArchive.maxAssetBytes else {
                store[key] = nil
                return nil
            }
            let mime = WebArchive.resolveMIME(reported: got.mimeType, url: key, data: got.data)
            let value = (got.data, mime)
            store[key] = value
            return value
        }

        func prefetch(_ urls: [URL], maxConcurrent: Int = 8) async {
            let unique = Array(Set(urls.map(Self.withoutFragment))).filter { store[$0] == nil }
            guard !unique.isEmpty else { return }
            await withTaskGroup(of: Void.self) { group in
                var iterator = unique.makeIterator()
                for _ in 0..<min(maxConcurrent, unique.count) {
                    if let next = iterator.next() {
                        group.addTask { _ = await self.get(next) }
                    }
                }
                while await group.next() != nil {
                    if let next = iterator.next() {
                        group.addTask { _ = await self.get(next) }
                    }
                }
            }
        }

        private static func withoutFragment(_ url: URL) -> URL {
            guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: true),
                  comps.fragment != nil else { return url }
            comps.fragment = nil
            return comps.url ?? url
        }
    }

    private static let trackingHosts = [
        "googletagmanager.com", "google-analytics.com", "doubleclick.net",
        "cloudflareinsights.com", "plausible.io", "stats.wp.com",
        "connect.facebook.net", "platform.twitter.com", "disqus.com",
        "hotjar.com", "segment.com", "intercom.io", "clarity.ms",
        "s0.wp.com"
    ]

    private static func isTrackingURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return trackingHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Rewrites `html` into a self-contained single HTML file by inlining external
    /// stylesheets, CSS `@import` and `url(...)` assets, `<img>`, `<video>`/`<audio>`/
    /// `poster`, SVG `<image>` and external SVG `<use>` sprites, favicons, and
    /// (when `preserveScripts` is true) non-tracking `<script src>` as data URIs.
    static func inlineAssets(html rawHTML: String,
                             baseURL initialBase: URL,
                             sourceURL: URL? = nil,
                             preserveScripts: Bool = false,
                             fetcher: @escaping Fetcher = defaultFetcher) async -> String {
        let cache = AssetCache(fetcher: fetcher)
        var html = rawHTML
        var effectiveBase = initialBase

        // Extract any <base href="..."> before removing it.
        if let baseMatch = firstRegexMatch(in: html, pattern: #"<base\b[^>]*>"#) {
            if let href = attribute("href", in: baseMatch),
               let resolved = resolveURL(href, relativeTo: initialBase) {
                effectiveBase = resolved
            }
            html = replaceRegex(in: html, pattern: #"<base\b[^>]*>"#, with: "")
        }

        // Strip CSP metas, network-only link hints, and third-party tracking/social iframes.
        html = replaceRegex(in: html,
                            pattern: #"<meta\b[^>]*http-equiv\s*=\s*["']?content-security-policy["']?[^>]*>"#,
                            with: "")
        html = replaceMatches(in: html, pattern: #"<link\b[^>]*>"#) { tag in
            let rel = (attribute("rel", in: tag) ?? "").lowercased()
                .split(whereSeparator: \.isWhitespace).map(String.init)
            let drop = ["preload", "modulepreload", "prefetch", "dns-prefetch", "preconnect"]
            return rel.contains(where: { drop.contains($0) }) ? "" : tag
        }
        html = replaceMatches(in: html, pattern: #"<iframe\b[^>]*>[\s\S]*?</iframe\s*>"#) { tag in
            let lower = tag.lowercased()
            if lower.contains("facebook") || lower.contains("twitter") || lower.contains("doubleclick")
                || lower.contains("googletagmanager") || lower.contains("visibility: hidden") {
                return ""
            }
            return tag
        }

        // Handle <script> tags: either inline external scripts as data: URIs (preserving
        // defer/onload/execution order for animations & widgets) or strip all scripts.
        if preserveScripts {
            var scriptURLs: [URL] = []
            for tag in allMatches(in: html, pattern: #"<script\b[^>]*>"#) {
                if let src = attribute("src", in: tag),
                   !src.lowercased().hasPrefix("data:"),
                   let u = resolveURL(src, relativeTo: effectiveBase),
                   !isTrackingURL(u) {
                    scriptURLs.append(u)
                }
            }
            await cache.prefetch(scriptURLs)

            html = await replaceMatchesAsync(in: html,
                                             pattern: #"<script\b[^>]*>[\s\S]*?</script\s*>"#) { block in
                guard let openEnd = block.range(of: ">") else { return block }
                let openTag = String(block[..<openEnd.upperBound])
                guard let src = attribute("src", in: openTag) else {
                    // Inline script: drop pure analytics snippets, keep local animations/widgets.
                    let lower = block.lowercased()
                    if lower.contains("gtag(") || lower.contains("google-analytics")
                        || lower.contains("googletagmanager") || lower.contains("fbq(") {
                        return ""
                    }
                    return block
                }
                guard !src.lowercased().hasPrefix("data:"),
                      let u = resolveURL(src, relativeTo: effectiveBase) else { return block }
                if isTrackingURL(u) { return "" }
                guard let asset = await cache.get(u) else { return "" }
                let dataURI = makeDataURI(data: asset.data, mime: "text/javascript")
                var updatedOpen = setAttribute("src", to: dataURI, in: openTag)
                updatedOpen = removeAttributes(["integrity", "crossorigin"], in: updatedOpen)
                return updatedOpen + "</script>"
            }
        } else {
            html = replaceRegex(in: html, pattern: #"<script\b[^>]*>[\s\S]*?</script\s*>"#, with: "")
            html = replaceRegex(in: html, pattern: #"<script\b[^>]*/>"#, with: "")
        }

        // 1. Collect & prefetch external stylesheets and icons.
        let linkTags = allMatches(in: html, pattern: #"<link\b[^>]*>"#)
        var linkURLs: [URL] = []
        for tag in linkTags {
            let rels = (attribute("rel", in: tag) ?? "").lowercased()
                .split(whereSeparator: \.isWhitespace).map(String.init)
            if (rels.contains("stylesheet") || rels.contains("icon")),
               let href = attribute("href", in: tag),
               let u = resolveURL(href, relativeTo: effectiveBase) {
                linkURLs.append(u)
            }
        }
        await cache.prefetch(linkURLs)

        // Replace stylesheet <link> tags with inlined <style> blocks, and inline favicons.
        html = await replaceMatchesAsync(in: html, pattern: #"<link\b[^>]*>"#) { tag in
            let rels = (attribute("rel", in: tag) ?? "").lowercased()
                .split(whereSeparator: \.isWhitespace).map(String.init)
            if rels.contains("stylesheet"),
               let href = attribute("href", in: tag),
               let u = resolveURL(href, relativeTo: effectiveBase),
               let asset = await cache.get(u),
               let cssText = decodeHTML(asset.data) {
                let inlined = await inlineCSS(cssText, baseURL: u, cache: cache, depth: 0)
                let safeCSS = inlined.replacingOccurrences(of: "</style", with: "<\\/style",
                                                           options: .caseInsensitive)
                if let media = attribute("media", in: tag), !media.isEmpty {
                    return "<style media=\"\(escapeHTML(media))\">\n\(safeCSS)\n</style>"
                }
                return "<style>\n\(safeCSS)\n</style>"
            }
            if rels.contains("icon"),
               let href = attribute("href", in: tag),
               !href.lowercased().hasPrefix("data:"),
               let u = resolveURL(href, relativeTo: effectiveBase),
               let asset = await cache.get(u) {
                let dataURI = makeDataURI(data: asset.data, mime: asset.mime)
                var updated = setAttribute("href", to: dataURI, in: tag)
                updated = removeAttributes(["integrity", "crossorigin"], in: updated)
                return updated
            }
            return tag
        }

        // 2. Inline @import and url(...) inside existing <style> blocks.
        html = await replaceMatchesAsync(in: html,
                                         pattern: #"(<style\b[^>]*>)([\s\S]*?)(</style\s*>)"#) { full in
            guard let openEnd = full.range(of: ">"),
                  let closeStart = full.range(of: "</style", options: [.backwards, .caseInsensitive])
            else { return full }
            let openTag = String(full[..<openEnd.upperBound])
            let cssBody = String(full[openEnd.upperBound..<closeStart.lowerBound])
            let closeTag = String(full[closeStart.lowerBound...])
            guard cssBody.contains("url(") || cssBody.lowercased().contains("@import") else {
                return full
            }
            let inlined = await inlineCSS(cssBody, baseURL: effectiveBase, cache: cache, depth: 0)
            let safeCSS = inlined.replacingOccurrences(of: "</style", with: "<\\/style",
                                                       options: .caseInsensitive)
            return openTag + safeCSS + closeTag
        }

        // 3. Prefetch all <img>, <video>, <audio>, <source>, SVG <image>, SVG <use>,
        //    and inline style="...url(...)..." assets in parallel.
        var mediaURLs: [URL] = []
        for tag in allMatches(in: html, pattern: #"<img\b[^>]*>"#) {
            if let raw = bestImageURL(in: tag),
               !raw.lowercased().hasPrefix("data:"),
               let u = resolveURL(raw, relativeTo: effectiveBase) {
                mediaURLs.append(u)
            }
        }
        for tag in allMatches(in: html, pattern: #"<video\b[^>]*>"#) {
            if let src = attribute("src", in: tag), !src.lowercased().hasPrefix("data:"),
               let u = resolveURL(src, relativeTo: effectiveBase) {
                mediaURLs.append(u)
            }
            if let poster = attribute("poster", in: tag), !poster.lowercased().hasPrefix("data:"),
               let u = resolveURL(poster, relativeTo: effectiveBase) {
                mediaURLs.append(u)
            }
        }
        for tag in allMatches(in: html, pattern: #"<audio\b[^>]*>"#) {
            if let src = attribute("src", in: tag), !src.lowercased().hasPrefix("data:"),
               let u = resolveURL(src, relativeTo: effectiveBase) {
                mediaURLs.append(u)
            }
        }
        for tag in allMatches(in: html, pattern: #"<source\b[^>]*>"#) {
            if let src = attribute("src", in: tag), !src.lowercased().hasPrefix("data:"),
               let u = resolveURL(src, relativeTo: effectiveBase) {
                mediaURLs.append(u)
            }
        }
        for tag in allMatches(in: html, pattern: #"<image\b[^>]*>"#) {
            if let raw = attribute("href", in: tag) ?? attribute("xlink:href", in: tag),
               !raw.lowercased().hasPrefix("data:"),
               let u = resolveURL(raw, relativeTo: effectiveBase) {
                mediaURLs.append(u)
            }
        }
        for tag in allMatches(in: html, pattern: #"<use\b[^>]*>"#) {
            if let raw = attribute("href", in: tag) ?? attribute("xlink:href", in: tag),
               !raw.hasPrefix("#"), !raw.lowercased().hasPrefix("data:"),
               let u = resolveURL(raw, relativeTo: effectiveBase) {
                mediaURLs.append(u)
            }
        }
        for match in allMatches(in: html, pattern: #"\bstyle\s*=\s*(?:"[^"]*url\([^"]*"|'[^']*url\([^']*')"#) {
            mediaURLs.append(contentsOf: cssURLs(in: match, relativeTo: effectiveBase))
        }
        await cache.prefetch(mediaURLs)

        // Inline <img> tags.
        html = await replaceMatchesAsync(in: html, pattern: #"<img\b[^>]*>"#) { tag in
            guard let raw = bestImageURL(in: tag),
                  !raw.lowercased().hasPrefix("data:"),
                  let u = resolveURL(raw, relativeTo: effectiveBase),
                  let asset = await cache.get(u) else { return tag }
            let dataURI = makeDataURI(data: asset.data, mime: asset.mime)
            var updated = setAttribute("src", to: dataURI, in: tag)
            updated = removeAttributes(["srcset", "sizes", "loading", "decoding",
                                        "data-src", "data-lazy-src", "data-original",
                                        "integrity", "crossorigin"], in: updated)
            return updated
        }

        // Inside <picture> blocks whose <img> is now a data: URI, drop <source>
        // elements so the browser does not try to fetch an external srcset offline.
        html = replaceMatches(in: html, pattern: #"<picture\b[^>]*>[\s\S]*?</picture\s*>"#) { block in
            guard block.contains("data:") else { return block }
            return replaceRegex(in: block, pattern: #"<source\b[^>]*>"#, with: "")
        }

        // Inline <video src="..." poster="..."> and <video><source src="..."></video>.
        html = await replaceMatchesAsync(in: html, pattern: #"<video\b[^>]*>"#) { tag in
            var updated = tag
            if let src = attribute("src", in: updated), !src.lowercased().hasPrefix("data:"),
               let u = resolveURL(src, relativeTo: effectiveBase),
               let asset = await cache.get(u) {
                updated = setAttribute("src", to: makeDataURI(data: asset.data, mime: asset.mime), in: updated)
            }
            if let poster = attribute("poster", in: updated), !poster.lowercased().hasPrefix("data:"),
               let u = resolveURL(poster, relativeTo: effectiveBase),
               let asset = await cache.get(u) {
                updated = setAttribute("poster", to: makeDataURI(data: asset.data, mime: asset.mime), in: updated)
            }
            // If scripts were stripped and a video has neither controls nor autoplay,
            // ensure controls are visible so the user can play it offline.
            if !preserveScripts {
                let lower = updated.lowercased()
                let hasControls = lower.contains(" controls")
                let hasAutoplay = lower.contains(" autoplay")
                if !hasControls && !hasAutoplay, updated.hasSuffix(">") {
                    updated = String(updated.dropLast()) + " controls>"
                }
            }
            return updated
        }
        html = await replaceMatchesAsync(in: html, pattern: #"<audio\b[^>]*>"#) { tag in
            guard let src = attribute("src", in: tag), !src.lowercased().hasPrefix("data:"),
                  let u = resolveURL(src, relativeTo: effectiveBase),
                  let asset = await cache.get(u) else { return tag }
            return setAttribute("src", to: makeDataURI(data: asset.data, mime: asset.mime), in: tag)
        }
        html = await replaceMatchesAsync(in: html, pattern: #"<source\b[^>]*>"#) { tag in
            guard let src = attribute("src", in: tag), !src.lowercased().hasPrefix("data:"),
                  let u = resolveURL(src, relativeTo: effectiveBase),
                  let asset = await cache.get(u) else { return tag }
            return setAttribute("src", to: makeDataURI(data: asset.data, mime: asset.mime), in: tag)
        }

        // Inline SVG <image href="..."> / <image xlink:href="...">.
        html = await replaceMatchesAsync(in: html, pattern: #"<image\b[^>]*>"#) { tag in
            let attrName = attribute("href", in: tag) != nil ? "href" : "xlink:href"
            guard let raw = attribute(attrName, in: tag),
                  !raw.lowercased().hasPrefix("data:"),
                  let u = resolveURL(raw, relativeTo: effectiveBase),
                  let asset = await cache.get(u) else { return tag }
            return setAttribute(attrName, to: makeDataURI(data: asset.data, mime: asset.mime), in: tag)
        }

        // Inline external SVG <use href="/icons/foo.svg#bar"> into an embedded sprite sheet.
        var spriteSymbols: [String] = []
        var spriteIDs: [String: String] = [:]
        html = await replaceMatchesAsync(in: html, pattern: #"<use\b[^>]*>"#) { tag in
            let attrName = attribute("href", in: tag) != nil ? "href" : "xlink:href"
            guard let raw = attribute(attrName, in: tag),
                  !raw.hasPrefix("#"), !raw.lowercased().hasPrefix("data:"),
                  let u = resolveURL(raw, relativeTo: effectiveBase),
                  let asset = await cache.get(u),
                  let svgText = decodeHTML(asset.data) else { return tag }
            let cacheKey = u.absoluteString
            let localID: String
            if let existing = spriteIDs[cacheKey] {
                localID = existing
            } else {
                localID = "pn-sprite-\(spriteIDs.count + 1)"
                if let symbol = extractSVGSymbol(from: svgText, fragment: u.fragment, newID: localID) {
                    spriteIDs[cacheKey] = localID
                    spriteSymbols.append(symbol)
                } else {
                    return tag
                }
            }
            return setAttribute(attrName, to: "#\(localID)", in: tag)
        }
        if !spriteSymbols.isEmpty {
            let sheet = "\n<svg xmlns=\"http://www.w3.org/2000/svg\" style=\"display:none\" aria-hidden=\"true\">\n"
                + spriteSymbols.joined(separator: "\n") + "\n</svg>\n"
            if let bodyOpen = firstRegexMatchRange(in: html, pattern: #"<body\b[^>]*>"#) {
                html.insert(contentsOf: sheet, at: bodyOpen.upperBound)
            } else {
                html = sheet + html
            }
        }

        // Inline url(...) inside inline style="..." attributes.
        html = await replaceMatchesAsync(in: html,
                                         pattern: #"\bstyle\s*=\s*(?:"[^"]*url\([^"]*"|'[^']*url\([^']*')"#) { attr in
            let quote: Character = attr.contains("=\"") ? "\"" : "'"
            return await inlineCSSURLs(attr, baseURL: effectiveBase, cache: cache,
                                       escapeQuotesForHTMLAttr: quote == "\"")
        }

        // 4. Rewrite relative <a href="..."> to absolute URLs while keeping #anchors local.
        html = replaceMatches(in: html, pattern: #"<a\b[^>]*>"#) { tag in
            guard let href = attribute("href", in: tag) else { return tag }
            let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !trimmed.hasPrefix("#"),
                  !trimmed.lowercased().hasPrefix("http://"),
                  !trimmed.lowercased().hasPrefix("https://"),
                  !trimmed.lowercased().hasPrefix("mailto:"),
                  !trimmed.lowercased().hasPrefix("tel:"),
                  !trimmed.lowercased().hasPrefix("javascript:"),
                  !trimmed.lowercased().hasPrefix("data:"),
                  let resolved = resolveURL(trimmed, relativeTo: effectiveBase) else {
                return tag
            }
            return setAttribute("href", to: resolved.absoluteString, in: tag)
        }

        // 5. Ensure UTF-8 charset declaration so local file:// never mis-decodes symbols.
        if firstRegexMatch(in: html, pattern: #"<meta\b[^>]*charset\s*="#) == nil {
            if let headMatch = firstRegexMatchRange(in: html, pattern: #"<head\b[^>]*>"#) {
                html.insert(contentsOf: "\n<meta charset=\"utf-8\">", at: headMatch.upperBound)
            } else {
                html = "<meta charset=\"utf-8\">\n" + html
            }
        }

        // 6. Add provenance comment.
        if let src = sourceURL {
            let stamp = ISO8601DateFormatter().string(from: Date())
            let comment = "<!-- Archived by Paper Notes from \(src.absoluteString) on \(stamp) -->\n"
            if let dt = firstRegexMatchRange(in: html, pattern: #"<!DOCTYPE\b[^>]*>\s*"#) {
                html.insert(contentsOf: comment, at: dt.upperBound)
            } else {
                html = comment + html
            }
        }

        return html
    }

    /// Extracts a `<symbol>` (or matching `id="fragment"` element, or the root `<svg>`)
    /// from an external SVG sprite file and re-keys it under `newID` for inline `<use>`.
    private static func extractSVGSymbol(from svg: String, fragment: String?, newID: String) -> String? {
        if let frag = fragment, !frag.isEmpty {
            let escaped = NSRegularExpression.escapedPattern(for: frag)
            // Prefer an existing <symbol id="frag">…</symbol>.
            if let sym = firstRegexMatch(in: svg,
                    pattern: #"<symbol\b[^>]*\bid\s*=\s*["']"# + escaped + #"["'][^>]*>[\s\S]*?</symbol\s*>"#) {
                return setAttribute("id", to: newID, in: sym)
            }
            // Or an inner <svg id="frag" ...>…</svg> (common in icon stacks).
            if let inner = firstRegexMatch(in: svg,
                    pattern: #"<svg\b[^>]*\bid\s*=\s*["']"# + escaped + #"["'][^>]*>[\s\S]*?</svg\s*>"#),
               let openEnd = inner.range(of: ">"),
               let closeStart = inner.range(of: "</svg", options: [.backwards, .caseInsensitive]) {
                let openTag = String(inner[..<openEnd.upperBound])
                let body = String(inner[openEnd.upperBound..<closeStart.lowerBound])
                let vb = attribute("viewBox", in: openTag).map { " viewBox=\"\(escapeHTML($0))\"" } ?? ""
                return "<symbol id=\"\(newID)\"\(vb)>\(body)</symbol>"
            }
        }
        // Fallback: wrap the whole SVG root as a symbol.
        guard let root = firstRegexMatch(in: svg, pattern: #"<svg\b[^>]*>[\s\S]*?</svg\s*>"#),
              let openEnd = root.range(of: ">"),
              let closeStart = root.range(of: "</svg", options: [.backwards, .caseInsensitive]) else {
            return nil
        }
        let openTag = String(root[..<openEnd.upperBound])
        let body = String(root[openEnd.upperBound..<closeStart.lowerBound])
        let vb = attribute("viewBox", in: openTag).map { " viewBox=\"\(escapeHTML($0))\"" } ?? ""
        return "<symbol id=\"\(newID)\"\(vb)>\(body)</symbol>"
    }

    // MARK: - CSS inlining (@import + url(...))

    private static func inlineCSS(_ css: String, baseURL: URL, cache: AssetCache, depth: Int) async -> String {
        var out = css

        // Resolve @import rules recursively (up to depth 3 to prevent cycles).
        if depth < 3, out.lowercased().contains("@import") {
            let importPattern = #"@import\s+(?:url\(\s*(?:"([^"]+)"|'([^']+)'|([^)\s]+))\s*\)|"([^"]+)"|'([^']+)')([^;]*);"#
            let importMatches = allMatches(in: out, pattern: importPattern)
            var importURLs: [URL] = []
            for m in importMatches {
                if let raw = extractImportURL(from: m), let u = resolveURL(raw, relativeTo: baseURL) {
                    importURLs.append(u)
                }
            }
            await cache.prefetch(importURLs)

            out = await replaceMatchesAsync(in: out, pattern: importPattern) { rule in
                guard let raw = extractImportURL(from: rule),
                      let u = resolveURL(raw, relativeTo: baseURL),
                      let asset = await cache.get(u),
                      let importedCSS = decodeHTML(asset.data) else { return rule }
                let resolved = await inlineCSS(importedCSS, baseURL: u, cache: cache, depth: depth + 1)
                let media = extractImportMedia(from: rule)
                return media.isEmpty ? resolved : "@media \(media) {\n\(resolved)\n}"
            }
        }

        return await inlineCSSURLs(out, baseURL: baseURL, cache: cache)
    }

    /// Extracts a single icon (`<svg id="frag">` or `<symbol id="frag">`) from an
    /// SVG stack as a standalone `<svg>` document for CSS `url("data:image/svg+xml;…")`.
    /// Avoids repeating a 100 KB sprite sheet for every icon and works in browsers
    /// that ignore `#fragment` on SVG data URIs.
    private static func extractStandaloneSVG(from svg: String, fragment: String) -> Data? {
        let escaped = NSRegularExpression.escapedPattern(for: fragment)
        if let sym = firstRegexMatch(in: svg,
                pattern: #"<symbol\b[^>]*\bid\s*=\s*["']"# + escaped + #"["'][^>]*>[\s\S]*?</symbol\s*>"#),
           let openEnd = sym.range(of: ">"),
           let closeStart = sym.range(of: "</symbol", options: [.backwards, .caseInsensitive]) {
            let openTag = String(sym[..<openEnd.upperBound])
            let body = String(sym[openEnd.upperBound..<closeStart.lowerBound])
            let vb = attribute("viewBox", in: openTag).map { " viewBox=\"\(escapeHTML($0))\"" } ?? ""
            return Data("<svg xmlns=\"http://www.w3.org/2000/svg\"\(vb)>\(body)</svg>".utf8)
        }
        if let inner = firstRegexMatch(in: svg,
                pattern: #"<svg\b[^>]*\bid\s*=\s*["']"# + escaped + #"["'][^>]*>[\s\S]*?</svg\s*>"#),
           let openEnd = inner.range(of: ">"),
           let closeStart = inner.range(of: "</svg", options: [.backwards, .caseInsensitive]) {
            let openTag = String(inner[..<openEnd.upperBound])
            let body = String(inner[openEnd.upperBound..<closeStart.lowerBound])
            let vb = attribute("viewBox", in: openTag).map { " viewBox=\"\(escapeHTML($0))\"" } ?? ""
            return Data("<svg xmlns=\"http://www.w3.org/2000/svg\"\(vb)>\(body)</svg>".utf8)
        }
        return nil
    }

    private static func inlineCSSURLs(_ css: String, baseURL: URL, cache: AssetCache,
                                      escapeQuotesForHTMLAttr: Bool = false) async -> String {
        guard css.contains("url(") else { return css }
        let urls = cssURLs(in: css, relativeTo: baseURL)
        await cache.prefetch(urls)
        let pattern = #"url\(\s*(?:"([^"]+)"|'([^']+)'|([^)\s"']+))\s*\)"#
        return await replaceMatchesAsync(in: css, pattern: pattern) { expr in
            guard let raw = extractCSSURL(from: expr),
                  shouldInlineCSSURL(raw),
                  let u = resolveURL(raw, relativeTo: baseURL),
                  let asset = await cache.get(u) else { return expr }
            var data = asset.data
            var fragment = u.fragment.map { "#\($0)" } ?? ""
            if asset.mime == "image/svg+xml", let frag = u.fragment, !frag.isEmpty,
               let svgText = decodeHTML(asset.data),
               let extracted = extractStandaloneSVG(from: svgText, fragment: frag) {
                data = extracted
                fragment = ""
            }
            let dataURI = makeDataURI(data: data, mime: asset.mime) + fragment
            return escapeQuotesForHTMLAttr ? "url('\(dataURI)')" : "url(\"\(dataURI)\")"
        }
    }

    private static func cssURLs(in css: String, relativeTo baseURL: URL) -> [URL] {
        let pattern = #"url\(\s*(?:"([^"]+)"|'([^']+)'|([^)\s"']+))\s*\)"#
        return allMatches(in: css, pattern: pattern).compactMap { expr in
            guard let raw = extractCSSURL(from: expr), shouldInlineCSSURL(raw) else { return nil }
            return resolveURL(raw, relativeTo: baseURL)
        }
    }

    private static func shouldInlineCSSURL(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty,
              !lower.hasPrefix("data:"),
              !lower.hasPrefix("#"),
              !lower.hasPrefix("%23"),
              !lower.hasPrefix("about:"),
              !lower.hasPrefix("blob:") else { return false }
        return true
    }

    private static func extractCSSURL(from expr: String) -> String? {
        guard let open = expr.firstIndex(of: "("),
              let close = expr.lastIndex(of: ")"),
              open < close else { return nil }
        // Unescape HTML entities first so `url(&quot;/static/...&quot;)` inside
        // inline `style="..."` attributes has its quotes stripped cleanly.
        var inner = WebIngest.unescape(String(expr[expr.index(after: open)..<close]))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if (inner.hasPrefix("\"") && inner.hasSuffix("\""))
            || (inner.hasPrefix("'") && inner.hasSuffix("'")) {
            inner = String(inner.dropFirst().dropLast())
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return inner.isEmpty ? nil : inner
    }

    private static func extractImportURL(from rule: String) -> String? {
        if let u = extractCSSURL(from: rule) { return u }
        guard let re = try? NSRegularExpression(pattern: #"@import\s+["']([^"']+)["']"#,
                                                options: .caseInsensitive) else { return nil }
        let range = NSRange(rule.startIndex..., in: rule)
        guard let m = re.firstMatch(in: rule, range: range),
              let r = Range(m.range(at: 1), in: rule) else { return nil }
        return WebIngest.unescape(String(rule[r]))
    }

    private static func extractImportMedia(from rule: String) -> String {
        let pattern = #"@import\s+(?:url\([^)]+\)|"[^"]+"|'[^']+')([^;]*);"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = re.firstMatch(in: rule, range: NSRange(rule.startIndex..., in: rule)),
              let r = Range(m.range(at: 1), in: rule) else { return "" }
        return String(rule[r]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - HTML attribute helpers

    private static func bestImageURL(in tag: String) -> String? {
        let src = attribute("src", in: tag) ?? ""
        let lowerSrc = src.lowercased()
        let isPlaceholder = src.isEmpty
            || lowerSrc.hasPrefix("data:image/gif")
            || lowerSrc.hasPrefix("data:image/svg")
        if !isPlaceholder {
            return src
        }
        for key in ["data-src", "data-lazy-src", "data-original"] {
            if let val = attribute(key, in: tag), !val.isEmpty { return val }
        }
        if !src.isEmpty { return src }
        if let srcset = attribute("srcset", in: tag),
           let first = srcset.split(separator: ",").first?
               .trimmingCharacters(in: .whitespacesAndNewlines)
               .split(whereSeparator: \.isWhitespace).first {
            return String(first)
        }
        return nil
    }

    static func attribute(_ name: String, in tag: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let pattern = #"(?:^|\s)"# + escaped + #"\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return nil
        }
        let range = NSRange(tag.startIndex..., in: tag)
        guard let m = re.firstMatch(in: tag, range: range) else { return nil }
        for idx in 1...3 {
            let mr = m.range(at: idx)
            if mr.location != NSNotFound, let r = Range(mr, in: tag) {
                return WebIngest.unescape(String(tag[r]))
            }
        }
        return nil
    }

    private static func setAttribute(_ name: String, to value: String, in tag: String) -> String {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let pattern = #"((?:^|\s))"# + escaped + #"\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+)"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return tag
        }
        let range = NSRange(tag.startIndex..., in: tag)
        if let m = re.firstMatch(in: tag, range: range),
           let fullRange = Range(m.range, in: tag),
           let leadRange = Range(m.range(at: 1), in: tag) {
            let lead = String(tag[leadRange])
            var out = tag
            out.replaceSubrange(fullRange, with: "\(lead)\(name)=\"\(value)\"")
            return out
        }
        // Insert before closing "/>" or ">".
        if tag.hasSuffix("/>") {
            return String(tag.dropLast(2)) + " \(name)=\"\(value)\"/>"
        }
        if tag.hasSuffix(">") {
            return String(tag.dropLast(1)) + " \(name)=\"\(value)\">"
        }
        return tag
    }

    private static func removeAttributes(_ names: [String], in tag: String) -> String {
        var out = tag
        for name in names {
            let escaped = NSRegularExpression.escapedPattern(for: name)
            let pattern = #"\s+"# + escaped + #"(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+))?"#
            out = replaceRegex(in: out, pattern: pattern, with: "")
        }
        return out
    }

    // MARK: - URL & MIME helpers

    static func resolveURL(_ raw: String, relativeTo base: URL) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let resolved: URL?
        if trimmed.hasPrefix("//") {
            let scheme = base.scheme ?? "https"
            resolved = URL(string: "\(scheme):\(trimmed)")
        } else {
            resolved = URL(string: trimmed, relativeTo: base)?.absoluteURL
        }
        guard let u = resolved,
              let scheme = u.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return u
    }

    static func resolveMIME(reported: String?, url: URL, data: Data) -> String {
        let ext = url.pathExtension.lowercased()
        let byExt: [String: String] = [
            "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg",
            "gif": "image/gif", "webp": "image/webp", "avif": "image/avif",
            "svg": "image/svg+xml", "ico": "image/x-icon",
            "mp4": "video/mp4", "m4v": "video/x-m4v", "webm": "video/webm",
            "mov": "video/quicktime", "ogv": "video/ogg",
            "mp3": "audio/mpeg", "wav": "audio/wav", "ogg": "audio/ogg", "m4a": "audio/mp4",
            "woff2": "font/woff2", "woff": "font/woff", "ttf": "font/ttf",
            "otf": "font/otf", "eot": "application/vnd.ms-fontobject",
            "css": "text/css", "js": "text/javascript", "html": "text/html",
        ]
        if let reported = reported?.lowercased(), !reported.isEmpty,
           reported != "application/octet-stream", reported != "binary/octet-stream",
           !(reported == "text/plain" && byExt[ext] != nil) {
            return reported
        }
        if let mapped = byExt[ext] { return mapped }
        // Sniff common magic bytes when extension and header are both unhelpful.
        if data.count >= 4 {
            let b = [UInt8](data.prefix(4))
            if b == [0x89, 0x50, 0x4E, 0x47] { return "image/png" }
            if b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF { return "image/jpeg" }
            if b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 { return "image/gif" }
            if b == [0x77, 0x4F, 0x46, 0x32] { return "font/woff2" }
        }
        return "application/octet-stream"
    }

    private static func makeDataURI(data: Data, mime: String) -> String {
        "data:\(mime);base64,\(data.base64EncodedString())"
    }

    // MARK: - Regex utilities

    private static func firstRegexMatch(in text: String, pattern: String) -> String? {
        guard let r = firstRegexMatchRange(in: text, pattern: pattern) else { return nil }
        return String(text[r])
    }

    private static func firstRegexMatchRange(in text: String, pattern: String) -> Range<String.Index>? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return Range(m.range, in: text)
    }

    private static func allMatches(in text: String, pattern: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }

    private static func replaceRegex(in text: String, pattern: String, with replacement: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }
        return re.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                           withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
    }

    private static func replaceMatches(in text: String, pattern: String,
                                       transform: (String) -> String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }
        let matches = re.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !matches.isEmpty else { return text }
        var out = ""
        var cursor = text.startIndex
        for m in matches {
            guard let r = Range(m.range, in: text) else { continue }
            out += text[cursor..<r.lowerBound]
            out += transform(String(text[r]))
            cursor = r.upperBound
        }
        out += text[cursor...]
        return out
    }

    private static func replaceMatchesAsync(in text: String, pattern: String,
                                            transform: (String) async -> String) async -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }
        let matches = re.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !matches.isEmpty else { return text }
        var out = ""
        var cursor = text.startIndex
        for m in matches {
            guard let r = Range(m.range, in: text) else { continue }
            out += text[cursor..<r.lowerBound]
            out += await transform(String(text[r]))
            cursor = r.upperBound
        }
        out += text[cursor...]
        return out
    }
}
