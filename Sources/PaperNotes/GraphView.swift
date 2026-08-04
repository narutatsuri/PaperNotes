import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }
}

/// `openWindow` is only reachable from a View, so the menu item is one.
struct GraphCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Citation Graph") { openWindow(id: "graph") }
            .keyboardShortcut("g", modifiers: .command)
    }
}

/// Viridis. Perceptually uniform and colourblind-safe, which is why it reads as an
/// ordered scale rather than a rainbow — and it is close to the ramp Connected
/// Papers uses for publication year.
enum Viridis {
    private static let stops: [(Double, Double, Double)] = [
        (0.267, 0.005, 0.329), (0.254, 0.265, 0.530), (0.164, 0.471, 0.558),
        (0.135, 0.659, 0.518), (0.478, 0.821, 0.318), (0.993, 0.906, 0.144)
    ]

    static func color(_ t: Double) -> Color {
        let clamped = min(1, max(0, t))
        let scaled = clamped * Double(stops.count - 1)
        let i = min(stops.count - 2, Int(scaled))
        let f = scaled - Double(i)
        let a = stops[i], b = stops[i + 1]
        return Color(.sRGB,
                     red: a.0 + (b.0 - a.0) * f,
                     green: a.1 + (b.1 - a.1) * f,
                     blue: a.2 + (b.2 - a.2) * f,
                     opacity: 1)
    }
}

/// The library as a citation graph, in the Connected Papers idiom: node size is
/// citation count, node colour is publication year, edges are the relations.
struct GraphView: View {
    @Bindable var model: AppModel
    @Environment(\.colorScheme) private var scheme

    @State private var nodes: [String: ForceLayout.Node] = [:]
    @State private var edges: [(String, String, Double)] = []
    @State private var canvas: CGSize = .zero
    @State private var hovered: String?
    @State private var laidOutFor = -1

    private var years: (min: Int, max: Int) {
        let ys = model.papers.compactMap(\.year)
        guard let lo = ys.min(), let hi = ys.max() else { return (2020, 2026) }
        return lo == hi ? (lo - 1, hi) : (lo, hi)
    }

    private var maxCitations: Int {
        max(1, model.papers.map(\.citations).max() ?? 1)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Canvas { context, size in draw(in: context, size: size) }
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let p): hovered = node(at: p)
                        case .ended: hovered = nil
                        }
                    }
                    .gesture(DragGesture(minimumDistance: 0).onEnded { g in
                        if let id = node(at: g.location) { model.select(id) }
                    })

                legend
                if let hovered, let paper = model.papers.first(where: { $0.arxivID == hovered }) {
                    card(paper).padding(.top, 62).padding(.leading, 12)
                }
                if model.papers.isEmpty {
                    Text("Add papers and the graph appears here.")
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .onAppear { relayout(geo.size) }
            .onChange(of: geo.size) { _, new in relayout(new) }
            .onChange(of: model.papers.count) { _, _ in relayout(geo.size, force: true) }
        }
        .background(Color(hex: scheme == .dark ? 0x17181C : 0xFBFBFA))
    }

    // MARK: - Layout

    private func relayout(_ size: CGSize, force: Bool = false) {
        guard size.width > 80, size.height > 80 else { return }
        if !force, laidOutFor == model.papers.count, canvas == size, !nodes.isEmpty { return }
        canvas = size
        laidOutFor = model.papers.count
        edges = Relations.edges(in: model.papers)
        nodes = ForceLayout.layout(ids: model.papers.map(\.arxivID), edges: edges, size: size)
    }

    private func node(at point: CGPoint) -> String? {
        var best: (String, CGFloat)?
        for (id, n) in nodes {
            guard let paper = model.papers.first(where: { $0.arxivID == id }) else { continue }
            let d = hypot(n.position.x - point.x, n.position.y - point.y)
            let r = radius(paper) + 8
            if d <= r, best == nil || d < best!.1 { best = (id, d) }
        }
        return best?.0
    }

    /// Area proportional to citations, as Connected Papers does — so radius follows
    /// the square root, and a paper cited 100× is 10× the radius of one cited once,
    /// not 100×.
    private func radius(_ paper: Paper) -> CGFloat {
        let t = sqrt(Double(paper.citations)) / sqrt(Double(maxCitations))
        return 7 + CGFloat(t) * 19
    }

    private func tint(_ paper: Paper) -> Color {
        let (lo, hi) = years
        guard let y = paper.year else { return Viridis.color(0.5) }
        return Viridis.color(Double(y - lo) / Double(max(1, hi - lo)))
    }

    private func label(_ paper: Paper) -> String {
        // "Haskins 2026" — Connected Papers labels by first author and year.
        let surname = paper.authors.first.map { name -> String in
            name.contains(",") ? String(name.split(separator: ",")[0]) : (name.split(separator: " ").last.map(String.init) ?? name)
        } ?? paper.arxivID
        return paper.year.map { "\(surname) \($0)" } ?? surname
    }

    // MARK: - Drawing

    private func draw(in context: GraphicsContext, size: CGSize) {
        // Dimming follows the *hover*, not the selection. Connected Papers works this
        // way, and it matters: dimming on selection meant the graph sat permanently
        // faded, since a paper is always selected in the main window.
        let focus = hovered
        let selected = model.selectedID
        let neighbours: Set<String> = focus.map { id in
            Set(edges.filter { $0.0 == id || $0.1 == id }.flatMap { [$0.0, $0.1] })
        } ?? []

        for (a, b, weight) in edges {
            guard let pa = nodes[a]?.position, let pb = nodes[b]?.position else { continue }
            let touched = focus != nil && (a == focus || b == focus)
            let dim = focus != nil && !touched
            var path = Path()
            path.move(to: pa)
            path.addLine(to: pb)
            context.stroke(path,
                           with: .color(.secondary.opacity(dim ? 0.07 : 0.16 + weight * 0.34)),
                           lineWidth: touched ? 2.2 : 1.2)
        }

        for (id, n) in nodes {
            guard let paper = model.papers.first(where: { $0.arxivID == id }) else { continue }
            let r = radius(paper)
            let rect = CGRect(x: n.position.x - r, y: n.position.y - r, width: r * 2, height: r * 2)
            let isFocus = id == focus
            let isSelected = id == selected
            let dim = focus != nil && !isFocus && !neighbours.contains(id)
            let fill = tint(paper)

            // A ring in the surface colour keeps overlapping nodes readable.
            let halo = rect.insetBy(dx: -2, dy: -2)
            context.fill(Circle().path(in: halo),
                         with: .color(Color(hex: scheme == .dark ? 0x17181C : 0xFBFBFA)))
            context.fill(Circle().path(in: rect), with: .color(fill.opacity(dim ? 0.22 : 1.0)))

            if isSelected || isFocus {
                context.stroke(Circle().path(in: rect.insetBy(dx: -3.5, dy: -3.5)),
                               with: .color(.primary.opacity(isSelected ? 0.8 : 0.45)),
                               lineWidth: isSelected ? 2 : 1.5)
            }
            // Papers you have written up get a dark centre — the one piece of
            // information Connected Papers has no equivalent for.
            if paper.isSubstantive {
                let dot = rect.insetBy(dx: r * 0.62, dy: r * 0.62)
                context.fill(Circle().path(in: dot),
                             with: .color(.white.opacity(dim ? 0.3 : 0.92)))
            }

            let text = Text(label(paper))
                .font(.system(size: 9.5, weight: (isFocus || isSelected) ? .semibold : .regular))
                .foregroundStyle(dim ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
            context.draw(text, at: CGPoint(x: n.position.x, y: n.position.y + r + 7), anchor: .top)
        }
    }

    // MARK: - Chrome

    private var legend: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 3) {
                Text("YEAR").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
                HStack(spacing: 5) {
                    Text(String(years.min)).font(.system(size: 8)).foregroundStyle(.secondary)
                    LinearGradient(colors: (0...10).map { Viridis.color(Double($0) / 10) },
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: 92, height: 7)
                        .clipShape(Capsule())
                    Text(String(years.max)).font(.system(size: 8)).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("CITATIONS").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
                HStack(alignment: .center, spacing: 5) {
                    Circle().fill(.secondary.opacity(0.55)).frame(width: 7, height: 7)
                    Circle().fill(.secondary.opacity(0.55)).frame(width: 13, height: 13)
                    Circle().fill(.secondary.opacity(0.55)).frame(width: 19, height: 19)
                    Text("0 – \(maxCitations)").font(.system(size: 8)).foregroundStyle(.secondary)
                }
            }
            Text("\(model.papers.count) papers · \(edges.count) connections")
                .font(.system(size: 9)).foregroundStyle(.tertiary)
        }
        .padding(12)
    }

    private func card(_ paper: Paper) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(paper.title.isEmpty ? paper.arxivID : paper.title)
                .font(.system(size: 11, weight: .medium)).lineLimit(3)
            Text(paper.authors.prefix(3).joined(separator: ", ")
                 + (paper.authors.count > 3 ? " et al." : ""))
                .font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
            HStack(spacing: 8) {
                if let y = paper.year { Text(String(y)) }
                Text("\(paper.citations) citations")
                if paper.verdict != .unset {
                    Text(paper.verdict.label).fontWeight(.semibold)
                }
            }
            .font(.system(size: 9)).foregroundStyle(.tertiary)
        }
        .padding(9)
        .frame(width: 250, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(.regularMaterial))
        .allowsHitTesting(false)
    }
}
