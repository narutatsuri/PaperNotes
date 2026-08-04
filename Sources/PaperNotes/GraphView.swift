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

/// The library as a citation graph. Nodes are papers, edges are the relations; a
/// filled node has a note written, a hollow one is only catalogued.
struct GraphView: View {
    @Bindable var model: AppModel
    @Environment(\.colorScheme) private var scheme

    @State private var nodes: [String: ForceLayout.Node] = [:]
    @State private var edges: [(String, String, Double)] = []
    @State private var canvas: CGSize = .zero
    @State private var hovered: String?
    @State private var laidOutFor = 0          // paper count the layout was computed for

    private var accent: Color { Color(hex: scheme == .dark ? 0x3987E5 : 0x2A78D6) }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    draw(in: context, size: size)
                }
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
                    tooltip(paper)
                }
                if model.papers.count < 2 {
                    Text("Add a couple of papers and the graph appears here.")
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .onAppear { relayout(geo.size) }
            .onChange(of: geo.size) { _, new in relayout(new) }
            .onChange(of: model.papers.count) { _, _ in relayout(geo.size, force: true) }
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.5))
    }

    // MARK: - Layout

    private func relayout(_ size: CGSize, force: Bool = false) {
        guard size.width > 100, size.height > 100 else { return }
        // Recomputing on every redraw would make the graph twitch; only when the
        // library or the canvas actually changed.
        if !force, laidOutFor == model.papers.count, canvas == size, !nodes.isEmpty { return }
        canvas = size
        laidOutFor = model.papers.count
        let ids = model.papers.map(\.arxivID)
        edges = Relations.edges(in: model.papers)
        nodes = ForceLayout.layout(ids: ids, edges: edges, size: size)
    }

    private func node(at point: CGPoint) -> String? {
        var best: (String, CGFloat)?
        for (id, n) in nodes {
            let d = hypot(n.position.x - point.x, n.position.y - point.y)
            let r = radius(for: n) + 6
            if d <= r, best == nil || d < best!.1 { best = (id, d) }
        }
        return best?.0
    }

    private func radius(for node: ForceLayout.Node) -> CGFloat {
        4 + min(9, sqrt(CGFloat(node.degree)) * 2.6)
    }

    // MARK: - Drawing

    private func draw(in context: GraphicsContext, size: CGSize) {
        let selected = model.selectedID
        let neighbours: Set<String> = selected.map { id in
            Set(edges.filter { $0.0 == id || $0.1 == id }.flatMap { [$0.0, $0.1] })
        } ?? []

        for (a, b, weight) in edges {
            guard let pa = nodes[a]?.position, let pb = nodes[b]?.position else { continue }
            var path = Path()
            path.move(to: pa)
            path.addLine(to: pb)
            let touchesSelection = selected != nil && (a == selected || b == selected)
            let dim = selected != nil && !touchesSelection
            context.stroke(path,
                           with: .color(.secondary.opacity(dim ? 0.06 : 0.10 + weight * 0.30)),
                           lineWidth: touchesSelection ? 1.6 : 1.0)
        }

        for (id, n) in nodes {
            guard let paper = model.papers.first(where: { $0.arxivID == id }) else { continue }
            let r = radius(for: n)
            let rect = CGRect(x: n.position.x - r, y: n.position.y - r, width: r * 2, height: r * 2)
            let isSelected = id == selected
            let related = neighbours.contains(id)
            let dim = selected != nil && !isSelected && !related

            let fill: Color = paper.isSubstantive ? accent : .secondary
            context.fill(Circle().path(in: rect),
                         with: .color(fill.opacity(dim ? 0.18 : (paper.isSubstantive ? 0.95 : 0.30))))
            if !paper.isSubstantive {
                context.stroke(Circle().path(in: rect),
                               with: .color(.secondary.opacity(dim ? 0.25 : 0.7)), lineWidth: 1)
            }
            if isSelected {
                let ring = rect.insetBy(dx: -4, dy: -4)
                context.stroke(Circle().path(in: ring), with: .color(accent), lineWidth: 2)
            }
            // Only label what the eye can actually use: the hub papers.
            if n.degree >= 3 || isSelected || id == hovered {
                let label = Text(paper.title.isEmpty ? paper.arxivID : String(paper.title.prefix(28)))
                    .font(.system(size: 9))
                    .foregroundStyle(dim ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
                context.draw(label, at: CGPoint(x: n.position.x, y: n.position.y + r + 8), anchor: .top)
            }
        }
    }

    // MARK: - Chrome

    private var legend: some View {
        HStack(spacing: 12) {
            HStack(spacing: 5) {
                Circle().fill(accent).frame(width: 8, height: 8)
                Text("note written").font(.system(size: 9)).foregroundStyle(.secondary)
            }
            HStack(spacing: 5) {
                Circle().strokeBorder(.secondary, lineWidth: 1).frame(width: 8, height: 8)
                Text("catalogued only").font(.system(size: 9)).foregroundStyle(.secondary)
            }
            Text("· \(model.papers.count) papers, \(edges.count) connections")
                .font(.system(size: 9)).foregroundStyle(.tertiary)
        }
        .padding(10)
    }

    private func tooltip(_ paper: Paper) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(paper.title.isEmpty ? paper.arxivID : paper.title)
                .font(.system(size: 11, weight: .medium)).lineLimit(2)
            HStack(spacing: 6) {
                Text(paper.arxivID).font(.system(size: 9).monospaced())
                if let y = paper.year { Text(String(y)).font(.system(size: 9)) }
                if paper.verdict != .unset {
                    Text(paper.verdict.label).font(.system(size: 9, weight: .semibold))
                }
            }
            .foregroundStyle(.secondary)
        }
        .padding(8)
        .frame(maxWidth: 260, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(.regularMaterial))
        .padding(.top, 34).padding(.leading, 10)
        .allowsHitTesting(false)
    }
}
