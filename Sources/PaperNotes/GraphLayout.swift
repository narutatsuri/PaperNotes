import Foundation
import CoreGraphics

/// Fruchterman–Reingold force-directed layout.
///
/// Pure and deterministic: initial positions come from a hash of the paper id, not
/// from a random generator, so the same library always lays out the same way. A graph
/// that rearranges itself every time you open it is one you can never learn.
enum ForceLayout {
    struct Node {
        let id: String
        var position: CGPoint
        var degree: Int = 0
    }

    /// Stable pseudo-random in 0..<1 from a string — the seed for initial placement.
    private static func hashUnit(_ s: String, salt: UInt64) -> Double {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325 ^ salt
        for byte in s.utf8 {
            h = (h ^ UInt64(byte)) &* 0x1000_0000_01b3
        }
        return Double(h % 10_000) / 10_000.0
    }

    static func layout(ids: [String],
                       edges: [(String, String, Double)],
                       size: CGSize,
                       iterations: Int = 320) -> [String: Node] {
        guard !ids.isEmpty else { return [:] }

        var nodes: [String: Node] = [:]
        // Seed on a circle rather than uniformly: a uniform scatter in a box tends to
        // settle into a blob, while a ring unfolds cleanly.
        let radius = min(size.width, size.height) * 0.34
        for (i, id) in ids.enumerated() {
            let jitter = hashUnit(id, salt: 7) * 0.6 + 0.7
            let angle = (Double(i) / Double(ids.count)) * 2 * .pi + hashUnit(id, salt: 13) * 0.4
            nodes[id] = Node(id: id, position: CGPoint(
                x: size.width / 2 + cos(angle) * radius * jitter,
                y: size.height / 2 + sin(angle) * radius * jitter))
        }
        for (a, b, _) in edges {
            nodes[a]?.degree += 1
            nodes[b]?.degree += 1
        }

        let area = Double(size.width * size.height)
        let k = sqrt(area / Double(ids.count))          // ideal edge length
        var temperature = Double(min(size.width, size.height)) / 8

        for _ in 0..<iterations {
            var displacement: [String: CGPoint] = [:]

            // Repulsion, every pair. O(n²) is fine for a personal library; if this
            // ever holds thousands of papers it wants a quadtree.
            for a in ids {
                var dx = 0.0, dy = 0.0
                guard let pa = nodes[a]?.position else { continue }
                for b in ids where a != b {
                    guard let pb = nodes[b]?.position else { continue }
                    var vx = Double(pa.x - pb.x), vy = Double(pa.y - pb.y)
                    var dist = sqrt(vx * vx + vy * vy)
                    if dist < 0.01 {
                        // Coincident nodes would divide by zero; nudge deterministically.
                        vx = hashUnit(a, salt: 3) - 0.5
                        vy = hashUnit(a, salt: 5) - 0.5
                        dist = 0.01
                    }
                    let force = (k * k) / dist
                    dx += (vx / dist) * force
                    dy += (vy / dist) * force
                }
                displacement[a] = CGPoint(x: dx, y: dy)
            }

            // Attraction along edges, weighted by how strong the relation is.
            for (a, b, weight) in edges {
                guard let pa = nodes[a]?.position, let pb = nodes[b]?.position else { continue }
                let vx = Double(pa.x - pb.x), vy = Double(pa.y - pb.y)
                let dist = max(0.01, sqrt(vx * vx + vy * vy))
                let force = (dist * dist) / k * (0.4 + weight)
                let fx = (vx / dist) * force, fy = (vy / dist) * force
                displacement[a] = CGPoint(x: (displacement[a]?.x ?? 0) - fx,
                                          y: (displacement[a]?.y ?? 0) - fy)
                displacement[b] = CGPoint(x: (displacement[b]?.x ?? 0) + fx,
                                          y: (displacement[b]?.y ?? 0) + fy)
            }

            for id in ids {
                guard var node = nodes[id], let d = displacement[id] else { continue }
                let magnitude = max(0.01, sqrt(Double(d.x * d.x + d.y * d.y)))
                let limited = min(magnitude, temperature)
                var x = Double(node.position.x) + (Double(d.x) / magnitude) * limited
                var y = Double(node.position.y) + (Double(d.y) / magnitude) * limited
                // Keep everything on the canvas.
                x = min(max(24, x), Double(size.width) - 24)
                y = min(max(24, y), Double(size.height) - 24)
                guard x.isFinite, y.isFinite else { continue }
                node.position = CGPoint(x: x, y: y)
                nodes[id] = node
            }
            temperature = max(0.6, temperature * 0.975)   // cool
        }
        return nodes
    }
}
