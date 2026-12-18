import AppKit

/// Opening PDFs and saved offline web pages for reading.
enum Reading {
    /// Opens in whatever handles PDFs — Preview unless it's been changed.
    static func openPDF(_ path: String) {
        guard !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        NSWorkspace.shared.open(url)
    }

    /// Opens a saved local `.html` file in the user's default web browser.
    ///
    /// Resolves the browser from `https://` rather than the `.html` file extension:
    /// on developer Macs `.html` is often associated with an editor (VS Code, Cursor),
    /// whereas reading an archived web page should always open in the browser.
    static func openHTML(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        if let probe = URL(string: "https://example.com"),
           let browser = NSWorkspace.shared.urlForApplication(toOpen: probe) {
            let config = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([url], withApplicationAt: browser, configuration: config)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// Moves our window one display along — the manual escape hatch, since with
    /// three screens no automatic rule is right for everyone.
    static func moveNotesToNextScreen() {
        let screens = NSScreen.screens
        guard screens.count > 1,
              let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }),
              let current = window.screen,
              let index = screens.firstIndex(of: current) else { return }
        let next = screens[(index + 1) % screens.count]
        let visible = next.visibleFrame
        let size = window.frame.size
        window.setFrame(NSRect(x: visible.midX - size.width / 2,
                               y: visible.midY - size.height / 2,
                               width: min(size.width, visible.width - 40),
                               height: min(size.height, visible.height - 40)),
                        display: true, animate: true)
    }
}
