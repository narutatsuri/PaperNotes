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
        p.pdfPath = "/tmp/example.pdf"
        // Deliberately exercises the characters that break naive round-trips:
        // math delimiters, backslashes, underscores and a blank line.
        p.body = """
        ## Claim, in my words

        Monitorability is measurable without assuming faithfulness, since
        $p(\\text{catch}) \\ge 1 - \\epsilon_{\\text{miss}}$ holds regardless.

        $$
        \\mathcal{L} = \\sum_{i=1}^{n} w_i \\log q_i
        $$

        ## What I didn't understand

        Why the proxy correlates at all.
        """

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
        check("round-trip: body byte-identical", back.body == p.body,
              "LaTeX, backslashes and blank lines all survive")
        check("round-trip: sections still parse",
              back.confusions == "Why the proxy correlates at all.",
              "headings still locate their text")
        check("round-trip: pdf path", back.pdfPath == p.pdfPath)
        check("template is not mistaken for a note",
              !Paper(arxivID: "1234.5678").isSubstantive,
              "an untouched template counts as unread")
        var written = Paper(arxivID: "1234.5678")
        written.body = Paper.template + "\nActually wrote something."
        check("prose counts as a note", written.isSubstantive)
        check("round-trip: read date", back.readOn.map {
            abs($0.timeIntervalSince(p.readOn!)) < 86400 } ?? false)

        // --- id handling
        check("version suffix stripped", PDFRefs.normalise("2510.23966v3") == "2510.23966")
        check("arXiv prefix stripped", PDFRefs.normalise("arXiv:2510.23966") == "2510.23966")
        check("id from descriptive filename",
              PDFRefs.idFromFilename("Adaptive_Attacks__2510.09462.pdf") == "2510.09462")
        check("id from bare filename",
              PDFRefs.idFromFilename("2412.04984v2.pdf") == "2412.04984")

        // --- the graph, on known inputs. Deterministic, so a failure here is a bug
        //     in the scoring rather than a property of whatever is in Downloads.
        func made(_ id: String, _ title: String, _ refs: [String]) -> Paper {
            var p = Paper(arxivID: id); p.title = title; p.refs = refs; return p
        }
        let a = made("1111.11111", "Sparse autoencoders for feature discovery",
                     ["2222.22222", "3333.33333", "4444.44444"])
        let b = made("2222.22222", "Probing latent directions in transformers",
                     ["3333.33333", "4444.44444", "5555.55555"])
        let c = made("9999.99999", "Photonic lattice fabrication", ["8888.88888"])
        let synthetic = [a, b, c]

        let fromA = Relations.related(to: a, in: synthetic)
        check("A cites B is detected",
              fromA.first { $0.other.arxivID == b.arxivID }?.kind == .citedBy,
              "direct citation beats weaker signals")
        let fromB = Relations.related(to: b, in: synthetic)
        check("the reverse edge appears on B",
              fromB.first { $0.other.arxivID == a.arxivID }?.kind == .cites)
        check("unrelated paper gets no edge",
              Relations.related(to: c, in: synthetic).isEmpty,
              "different topic, no shared refs")

        // Coupling without a direct citation.
        let d = made("7777.77777", "Curvature estimates on Riemannian manifolds",
                     ["1010.10101", "2020.20202", "3030.30303"])
        let e = made("6666.66666", "Discrete Ricci flow on graphs",
                     ["1010.10101", "2020.20202", "3030.30303"])
        let coupled = Relations.related(to: d, in: [d, e]).first
        check("shared references make an edge",
              coupled?.kind == .coupling && coupled?.shared == 3,
              "3 shared refs, neither cites the other")
        check("edges are undirected and deduplicated",
              Relations.edges(in: [a, b, c]).count == 1,
              "A–B counted once, not twice")

        // --- the graph, on real papers
        // Whichever of these has PDFs — directories get reorganised, and a test that
        // silently skips is worse than one that looks somewhere else.
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            home.appendingPathComponent("Downloads/ai_safety_papers"),
            home.appendingPathComponent("Downloads/papers_to_skim"),
            home.appendingPathComponent("Downloads"),
            home.appendingPathComponent("Papers")
        ]
        var found: [URL] = []
        for dir in candidates {
            let items = (try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil)) ?? []
            let pdfs = items.filter { $0.pathExtension.lowercased() == "pdf" }
            if pdfs.count >= 4 { found = pdfs; break }
        }
        let pdfs = found.sorted { $0.lastPathComponent < $1.lastPathComponent }.prefix(30)

        if pdfs.isEmpty {
            print("SKIP  citation graph — no PDF corpus found in \(candidates.map(\.lastPathComponent))")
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
            // This *is* a capability assertion: extraction working at all is the
            // thing the whole graph depends on.
            check("references extracted", withRefs == corpus.count,
                  "\(withRefs)/\(corpus.count) papers yielded references")

            // Density is deliberately NOT asserted. It depends on whether the corpus
            // is topically coherent, which is a property of the reading pile, not of
            // this code — an unrelated pile legitimately produces no edges.
            let edges = Relations.edges(in: corpus)
            var degree: [String: Int] = [:]
            for (a, b, _) in edges { degree[a, default: 0] += 1; degree[b, default: 0] += 1 }
            var direct = 0
            for paper in corpus {
                for r in Relations.related(to: paper, in: corpus, limit: 20)
                where r.kind == .cites || r.kind == .citedBy { direct += 1 }
            }
            print("""

              corpus observed (not asserted — density reflects the pile, not the code):
                papers      \(corpus.count)
                edges       \(edges.count)
                connected   \(degree.count)/\(corpus.count)
                direct cites \(direct)
            """)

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
