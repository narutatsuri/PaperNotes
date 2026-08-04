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
        // The paper with the most relations, not simply the first: the related strip
        // is only present when there are relations, so selecting an unconnected paper
        // measures the one case that cannot show the fault.
        let richest = model.papers.max {
            Relations.related(to: $0, in: model.papers).count
                < Relations.related(to: $1, in: model.papers).count
        }
        if let richest {
            model.select(richest.arxivID)
            print("selected \(richest.arxivID) with \(model.related.count) relation(s)")
        }

        // The editor pane, not ContentView: NavigationSplitView rasterises as a
        // prohibition glyph under ImageRenderer, and the layout under test is in here.
        let width0 = Binding.constant(CGFloat(width * 0.45))

        // height <= 0 measures instead of clamping: constrain only the width and see
        // what height the layout *demands*. A demand far above the window is exactly
        // what pushes content out of view, and clamping the frame hides it.
        if height <= 0 {
            // Every paper, because the reported fault appears when the selection
            // changes. A height that varies between papers is the layout shifting
            // under the reader; a constant one means the pane is stable.
            var heights: [Double] = []
            for paper in model.papers {
                model.select(paper.arxivID)
                let probe = EditorPane(model: model, leftWidth: width0).frame(width: width)
                let sizer = ImageRenderer(content: probe)
                sizer.scale = 1
                let h = Double(sizer.nsImage?.size.height ?? 0)
                heights.append(h)
                print(String(format: "  %-12s %4.0f pt  %2d relation(s)  %@",
                             (paper.arxivID as NSString).utf8String!, h,
                             model.related.count, String(paper.title.prefix(38))))
            }
            let spread = (heights.max() ?? 0) - (heights.min() ?? 0)
            print(String(format: "\nspread across papers: %.0f pt", spread))
            print(spread < 1
                  ? "stable — selection does not move the layout"
                  : "UNSTABLE — the pane resizes when you click a different paper")
            exit(0)
        }

        let wantsGraph = arguments.contains("graph")
        let view = AnyView(
            wantsGraph
                ? AnyView(GraphView(model: model).frame(width: width, height: height))
                : AnyView(EditorPane(model: model, leftWidth: width0).frame(width: width, height: height))
        )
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
