import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Registers the "Add to Paper Notes" entry that appears under a PDF's
        // right-click → Services menu in Finder.
        NSApp.servicesProvider = ServiceProvider()
        NSUpdateDynamicServices()
    }

    /// Finder's "Open With → Paper Notes", and files opened via `open -a`.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            for url in urls { AppModel.shared.ingest(fileURL: url) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// Target for the Services menu entry declared in Info.plist.
final class ServiceProvider: NSObject {
    @objc func addToPaperNotes(_ pasteboard: NSPasteboard,
                               userData: String?,
                               error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        MainActor.assumeIsolated {
            for url in urls where url.pathExtension.lowercased() == "pdf" {
                AppModel.shared.ingest(fileURL: url)
            }
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

@main
struct PaperNotesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    init() {
        if CommandLine.arguments.contains("--selftest") { SelfTest.run() }
    }

    var body: some Scene {
        WindowGroup("Paper Notes") {
            ContentView(model: model)
        }
        .defaultSize(width: 1120, height: 700)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Add Paper…") { model.showingAdd = true }
                    .keyboardShortcut("n", modifiers: .command)
                Divider()
                Button("Open PDF for Reading") {
                    if let d = model.draft { model.startReading(d) }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(model.draft?.pdfPath.isEmpty ?? true)
                Button("Move Window to Next Display") { Reading.moveNotesToNextScreen() }
                    .keyboardShortcut("d", modifiers: [.command, .control])
                Divider()
                Button("Push Now") { model.pushIfEnabled() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
            }
        }
    }
}
