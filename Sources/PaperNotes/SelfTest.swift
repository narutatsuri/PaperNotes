import Foundation

/// Exercises the parts that would fail silently: the markdown round-trip (a lossy
/// one would quietly eat your notes) and the citation graph (an empty one would look
/// like "no connections yet" rather than a bug). Run with --selftest.
enum SelfTest {
    static func run() -> Never {
        var fails = 0
        func check(_ label: String, _ ok: Bool, _ detail: String = "") {
            print("\(ok ? "PASS" : "FAIL")  \(label)\(detail.isEmpty ? "" : " — \(detail)")")
            if !ok { fails += 1 }
        }

        // --- markdown round-trip
        var p = Paper(arxivID: "2510.23966")
        p.title = "A Pragmatic Way to Measure Chain-of-Thought Monitorability"
        p.authors = ["Emmons, Scott", "Zimmermann, Roland S."]
        p.year = 2025
        p.venue = "arXiv"
        p.readOn = Date(timeIntervalSince1970: 1_785_000_000)
        p.verdict = .solid
        p.tags = ["cot", "monitoring"]
        p.refs = ["2401.05566", "2312.06942"]
        p.claim = "Monitorability can be measured without\nassuming faithfulness."
        p.confusions = "Why the proxy correlates at all."
        p.wrongIf = "If CoT were purely post-hoc."

        guard let back = Paper(markdown: p.markdown) else {
            print("FAIL  markdown round-trip — did not parse at all"); exit(1)
        }
        check("round-trip: identity", back.arxivID == p.arxivID && back.title == p.title)
        check("round-trip: metadata",
              back.year == p.year && back.venue == p.venue && back.verdict == p.verdict,
              "year/venue/verdict")
        check("round-trip: lists",
              back.authors == p.authors && back.tags == p.tags && back.refs == p.refs,
              "\(back.authors.count) authors, \(back.refs.count) refs")
        check("round-trip: prose survives",
              back.claim == p.claim && back.confusions == p.confusions && back.wrongIf == p.wrongIf,
              "multi-line body preserved")
        check("round-trip: read date", back.readOn.map {
            abs($0.timeIntervalSince(p.readOn!)) < 86400 } ?? false)

        // --- id handling
        check("version suffix stripped", PDFRefs.normalise("2510.23966v3") == "2510.23966")
        check("arXiv prefix stripped", PDFRefs.normalise("arXiv:2510.23966") == "2510.23966")
        check("id from descriptive filename",
              PDFRefs.idFromFilename("Adaptive_Attacks__2510.09462.pdf") == "2510.09462")
        check("id from bare filename",
              PDFRefs.idFromFilename("2412.04984v2.pdf") == "2412.04984")

        // --- the graph, on real papers
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads/ai_safety_papers")
        let pdfs = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "pdf" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .prefix(30)

        if pdfs.isEmpty {
            print("SKIP  citation graph — no PDFs at \(dir.path)")
        } else {
            var corpus: [Paper] = []
            for url in pdfs {
                guard let id = PDFRefs.idFromFilename(url.lastPathComponent) else { continue }
                var paper = Paper(arxivID: id)
                paper.title = url.deletingPathExtension().lastPathComponent
                    .replacingOccurrences(of: "_", with: " ")
                paper.refs = PDFRefs.references(in: url, excluding: id)
                corpus.append(paper)
            }
            let withRefs = corpus.filter { !$0.refs.isEmpty }.count
            check("references extracted", withRefs == corpus.count,
                  "\(withRefs)/\(corpus.count) papers yielded references")

            let edges = Relations.edges(in: corpus)
            check("graph is non-empty", !edges.isEmpty, "\(edges.count) edges across \(corpus.count) papers")

            // A star graph would mean the scoring collapsed to one hub.
            var degree: [String: Int] = [:]
            for (a, b, _) in edges { degree[a, default: 0] += 1; degree[b, default: 0] += 1 }
            let connected = degree.count
            check("graph is not a star", connected > corpus.count / 2,
                  "\(connected)/\(corpus.count) papers have at least one edge")

            // Direct citations are the strongest signal; confirm some exist.
            var direct = 0
            for paper in corpus {
                for r in Relations.related(to: paper, in: corpus, limit: 20)
                where r.kind == .cites || r.kind == .citedBy { direct += 1 }
            }
            check("direct citations found", direct > 0, "\(direct) cite/cited-by relations")

            print("\n  sample edges:")
            for paper in corpus.prefix(3) {
                let rel = Relations.related(to: paper, in: corpus, limit: 3)
                print("   \(paper.arxivID) \(String(paper.title.prefix(44)))")
                for r in rel {
                    print("      ├─ \(r.explanation.padding(toLength: 22, withPad: " ", startingAt: 0))\(r.other.arxivID)")
                }
                if rel.isEmpty { print("      └─ (none)") }
            }
        }

        print(fails == 0 ? "\nALL PASS" : "\n\(fails) FAILURE(S)")
        exit(fails == 0 ? 0 : 1)
    }
}
