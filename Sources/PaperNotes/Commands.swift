import Foundation

/// `--recommend [n]` and `--grade <arxivID|all>`, both of which use the `claude` CLI
/// as a judge. Kept as commands rather than buttons so they can run unattended and
/// be checked before anything touches the library.
enum Commands {

    // MARK: - Metadata

    /// `--meta <id>…` resolves ids through exactly the path the app uses. Added
    /// because three of six recommender lookups came back blank and there was no way
    /// to tell a dead id from a throttled request without one.
    static func meta(_ args: [String]) -> Never {
        guard !args.isEmpty else { print("usage: --meta <arxiv-id> [...]"); exit(1) }
        var failures = 0
        for id in args {
            let done = DispatchSemaphore(value: 0)
            var result: Metadata.Result?
            Task.detached { result = await Metadata.fetch(arxivID: id); done.signal() }
            _ = done.wait(timeout: .now() + 60)
            if let r = result {
                print("✓ \(id)  \(r.title)")
                print("    \(r.authors.prefix(3).joined(separator: ", "))"
                      + "  ·  \(r.year.map(String.init) ?? "no year")"
                      + "  ·  \(r.citations) citations")
            } else {
                print("✗ \(id)  no metadata")
                failures += 1
            }
        }
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: - Appraise

    /// `--appraise [all|<id>…] [--force]` — grades papers on how interesting the
    /// idea is. New papers get this automatically; this exists to backfill a library
    /// that predates the feature, and to re-run one paper after a rubric change.
    static func appraise(_ args: [String]) -> Never {
        guard Judge.isAvailable else { print("claude CLI not found."); exit(1) }
        MainActor.assumeIsolated { Library.shared.bootstrap() }
        let all = MainActor.assumeIsolated { Library.shared.papers }
        let force = args.contains("--force")
        let ids = Set(args.filter { !$0.hasPrefix("--") && $0 != "all" }.map(PDFRefs.normalise))

        var targets = ids.isEmpty ? all : all.filter { ids.contains(PDFRefs.normalise($0.arxivID)) }
        // Re-grading a paper costs a minute and changes nothing, so by default skip
        // the ones already done.
        if !force { targets = targets.filter { $0.appraisal == .unset } }
        let skipped = targets.filter { $0.pdfPath.isEmpty }
        targets = targets.filter { !$0.pdfPath.isEmpty }

        print("\(all.count) papers · \(targets.count) to appraise"
              + (skipped.isEmpty ? "" : " · \(skipped.count) skipped, no PDF"))
        guard !targets.isEmpty else { exit(0) }

        var counts: [Verdict: Int] = [:]
        for (i, paper) in targets.enumerated() {
            guard let result = Judge.appraise(paper) else {
                print(String(format: "  %2d/%d  ??  %@ — no verdict",
                             i + 1, targets.count, paper.arxivID))
                continue
            }
            var updated = paper
            updated.appraisal = result.verdict
            updated.appraisalNote = result.note
            MainActor.assumeIsolated { Library.shared.save(updated) }
            counts[result.verdict, default: 0] += 1
            print(String(format: "  %2d/%d  %-7s %@", i + 1, targets.count,
                         (result.verdict.label as NSString).utf8String!,
                         String(paper.title.isEmpty ? paper.arxivID : paper.title).prefix(52)
                            + "\n            " + result.note))
        }

        print("\nspread: " + Verdict.allCases
            .filter { $0 != .unset && (counts[$0] ?? 0) > 0 }
            .map { "\($0.label) \(counts[$0] ?? 0)" }
            .joined(separator: " · "))
        // A rubric that grades everything the same has told you nothing.
        if counts.count == 1, let only = counts.keys.first {
            print("WARNING: every paper came back \(only.label) — the rubric is not discriminating.")
        }
        exit(0)
    }

    // MARK: - Recommend

    static func recommend(_ args: [String]) -> Never {
        let limit = args.first.flatMap(Int.init) ?? 15
        MainActor.assumeIsolated { Library.shared.bootstrap() }
        let library = MainActor.assumeIsolated { Library.shared.papers }
        guard !library.isEmpty else { print("Library is empty."); exit(1) }

        var candidates = Recommender.candidates(from: library)
        let starred = library.filter(\.starred).count
        print("\(library.count) papers (\(starred) starred) · \(candidates.count) candidates cited by 3+ of them")
        guard !candidates.isEmpty else {
            print("Nothing to recommend yet — import more papers first.")
            exit(0)
        }
        candidates = Array(candidates.prefix(limit))

        print("\nfetching metadata…")
        for i in candidates.indices {
            let done = DispatchSemaphore(value: 0)
            var meta: Metadata.Result?
            let id = candidates[i].arxivID
            Task.detached { meta = await Metadata.fetch(arxivID: id); done.signal() }
            _ = done.wait(timeout: .now() + 60)
            if let m = meta {
                candidates[i].title = m.title
                candidates[i].authors = m.authors
                candidates[i].year = m.year
                candidates[i].citations = m.citations
            }
            Thread.sleep(forTimeInterval: 0.3)
        }

        if Judge.isAvailable {
            print("judging with claude…")
            for i in candidates.indices {
                let prompt = Recommender.judgePrompt(candidates[i], library: library)
                guard let reply = Judge.ask(prompt, timeout: 120) else {
                    candidates[i].verdict = "UNRATED"
                    candidates[i].reason = "judge did not reply"
                    continue
                }
                let parsed = Recommender.parseVerdict(reply)
                candidates[i].verdict = parsed.verdict
                candidates[i].reason = parsed.reason
                print("  \(parsed.verdict.padding(toLength: 9, withPad: " ", startingAt: 0)) \(candidates[i].title.prefix(52))")
            }
            candidates.sort {
                let l = Recommender.ranking[$0.verdict] ?? 3, r = Recommender.ranking[$1.verdict] ?? 3
                return l == r ? $0.weight > $1.weight : l < r
            }
        } else {
            print("claude CLI not found — ranking by citation weight only.")
        }

        write(candidates, library: library)
        exit(0)
    }

    /// Written as markdown into the notes repo, so recommendations are versioned
    /// alongside the notes and readable without the app.
    private static func write(_ candidates: [Recommender.Candidate], library: [Paper]) {
        var out = "# Recommended reading\n\n"
        out += "Papers your library cites repeatedly but that you have not read.\n"
        out += "Generated from \(library.count) papers; starred papers count treble.\n\n"
        for c in candidates {
            let title = c.title.isEmpty ? "arXiv:\(c.arxivID)" : c.title
            out += "## \(c.verdict.isEmpty ? "" : c.verdict + " · ")\(title)\n\n"
            out += "- arXiv: [\(c.arxivID)](https://arxiv.org/abs/\(c.arxivID))\n"
            if !c.authors.isEmpty {
                out += "- \(c.authors.prefix(4).joined(separator: ", "))"
                    + (c.authors.count > 4 ? " et al." : "")
                    + (c.year.map { " · \($0)" } ?? "") + "\n"
            }
            out += "- cited by **\(c.citedByYours.count)** of your papers"
            out += c.citations > 0 ? " · \(c.citations) citations overall\n" : "\n"
            if !c.reason.isEmpty { out += "- \(c.reason)\n" }
            out += "\n"
        }
        let url = Library.root.appendingPathComponent("RECOMMENDATIONS.md")
        try? out.write(to: url, atomically: true, encoding: .utf8)
        Git.commit(at: Library.root, message: "recommendations: \(candidates.count) papers")
        print("\nwrote \(url.path)")
    }

    // MARK: - Grade

    /// Grades your *note*, not the paper. The point is whether you understood it and
    /// what you missed — a summary of the paper is something you can already get, and
    /// getting it is the habit worth breaking.
    static func grade(_ args: [String]) -> Never {
        guard Judge.isAvailable else { print("claude CLI not found."); exit(1) }
        MainActor.assumeIsolated { Library.shared.bootstrap() }
        let library = MainActor.assumeIsolated { Library.shared.papers }

        let target = args.first ?? "all"
        let subjects = target.lowercased() == "all"
            ? library.filter(\.isSubstantive)
            : library.filter { PDFRefs.normalise($0.arxivID) == PDFRefs.normalise(target) }

        guard !subjects.isEmpty else {
            print(target == "all"
                  ? "No notes with anything written in them yet."
                  : "No paper matching \(target).")
            exit(1)
        }

        for paper in subjects {
            print("\n── \(paper.arxivID)  \(paper.title.prefix(56))")
            let excerpt = Judge.excerpt(of: paper.pdfPath)
            guard !excerpt.isEmpty else {
                print("   no PDF text available — skipped")
                continue
            }
            let prompt = """
            A researcher wrote the notes below after reading this paper. Grade the
            NOTES, not the paper. You have the paper's opening pages for reference.

            Be specific and honest. Vague praise is useless to them. If the notes
            misstate the paper's claim, say so plainly and quote the paper.

            === PAPER (opening pages) ===
            \(excerpt)

            === THEIR NOTES ===
            \(paper.body)

            Reply in exactly this shape, no preamble:
            GRADE: one of SOLID, PARTIAL, THIN, WRONG
            MISSED: the single most important thing the paper argues that the notes
            do not engage with, one sentence.
            CHECK: one claim in the notes that is inaccurate or overstated, quoting
            the paper — or "nothing inaccurate" if there is none.
            ASK: one question they should be able to answer about this paper but
            probably cannot from these notes alone.
            """
            guard let reply = Judge.ask(prompt, timeout: 240) else {
                print("   judge did not reply")
                continue
            }
            for line in reply.components(separatedBy: "\n")
            where !line.trimmingCharacters(in: .whitespaces).isEmpty {
                print("   \(line)")
            }
        }
        exit(0)
    }
}
