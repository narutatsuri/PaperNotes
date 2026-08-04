import SwiftUI
import AppKit

/// `--snapshot <path.png> [width height]`
///
/// Renders the editor offscreen with ImageRenderer. Screen recording is not permitted
/// on this machine, so `screencapture` cannot verify layout; this can. Every layout
/// bug so far — the title overlapping the note, the editor pushed off the top — was
/// invisible to every other check available.
enum Snapshot {
    @MainActor
    static func run(_ arguments: [String]) -> Never {
        let path = arguments.first ?? "/tmp/papernotes.png"
        let width = arguments.count > 1 ? Double(arguments[1]) ?? 1200 : 1200
        let height = arguments.count > 2 ? Double(arguments[2]) ?? 800 : 800

        Library.shared.bootstrap()
        let model = AppModel.shared
        model.refresh()
        if let first = model.papers.first { model.select(first.arxivID) }

        // The editor pane, not ContentView: NavigationSplitView rasterises as a
        // prohibition glyph under ImageRenderer, and the layout under test is in here.
        let width0 = Binding.constant(CGFloat(width * 0.45))

        // height <= 0 measures instead of clamping: constrain only the width and see
        // what height the layout *demands*. A demand far above the window is exactly
        // what pushes content out of view, and clamping the frame hides it.
        if height <= 0 {
            let probe = EditorPane(model: model, leftWidth: width0).frame(width: width)
            let sizer = ImageRenderer(content: probe)
            sizer.scale = 1
            let demanded = sizer.nsImage?.size ?? .zero
            print(String(format: "intrinsic height at width %.0f: %.0f pt", width, demanded.height))
            if demanded.height > 1200 {
                print("  ^ far taller than any window — this is the overflow")
            }
            exit(0)
        }

        let view = EditorPane(model: model, leftWidth: width0)
            .frame(width: width, height: height)
            .background(Color(nsColor: .windowBackgroundColor))

        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            print("render failed"); exit(1)
        }
        do {
            try png.write(to: URL(fileURLWithPath: path))
            print("wrote \(path)  \(Int(width))x\(Int(height))  papers=\(model.papers.count)")
        } catch {
            print("write failed: \(error.localizedDescription)"); exit(1)
        }
        exit(0)
    }
}
