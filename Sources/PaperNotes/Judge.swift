import Foundation

/// Runs the `claude` CLI as a judge. The app has no model inside it, but the CLI is
/// on this machine and already authenticated, so it can be shelled out to the same
/// way `git` is.
enum Judge {
    static var cliPath: String? {
        let candidates = [
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".local/bin/claude").path,
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var isAvailable: Bool { cliPath != nil }

    /// Sends `prompt` on stdin and returns the reply. Synchronous on purpose — both
    /// callers are already off the main thread, and streaming buys nothing here.
    static func ask(_ prompt: String, timeout: TimeInterval = 240) -> String? {
        guard let cli = cliPath else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cli)
        p.arguments = ["-p"]

        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = stderr

        do { try p.run() } catch { return nil }
        stdin.fileHandleForWriting.write(Data(prompt.utf8))
        stdin.fileHandleForWriting.closeFile()

        // Read on a background queue: a full pipe buffer would deadlock a judge that
        // writes more than 64 KB before we start reading.
        var output = Data()
        let lock = NSLock()
        let reader = DispatchQueue(label: "judge.read")
        reader.async {
            let d = stdout.fileHandleForReading.readDataToEndOfFile()
            lock.lock(); output = d; lock.unlock()
        }

        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        if p.isRunning { p.terminate(); return nil }
        reader.sync {}

        lock.lock(); let data = output; lock.unlock()
        let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (text?.isEmpty ?? true) ? nil : text
    }

    /// The grading prompt, shared by the CLI and the button so they cannot drift.
    static func gradeNote(_ paper: Paper) -> String? {
        let excerpt = excerpt(of: paper.pdfPath)
        guard !excerpt.isEmpty else { return "No PDF text available for this paper." }
        return ask("""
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
        """, timeout: 240)
    }

    /// Grades the *paper*, on whether the idea in it is worth your attention.
    ///
    /// Deliberately not a quality review. Rigour is what referees are for, and a
    /// referee's scale would sort this library exactly backwards: a ten-seed
    /// confirmation of the expected would outrank a one-seed result that overturns
    /// something. The rubric below is written to fight that, because the default
    /// behaviour of any model asked to "grade a paper" is to grade the execution.
    static func appraise(_ paper: Paper) -> (verdict: Verdict, note: String)? {
        let excerpt = excerpt(of: paper.pdfPath, pages: 8)
        guard !excerpt.isEmpty else { return nil }
        guard let reply = ask("""
        Grade this paper for a researcher who reads to find ideas — surprising
        results, new framings, directions worth working on. Grade the IDEA and what
        it teaches, not how well the work was executed or written.

        Weigh heavily:
        - Does it change how you would frame the problem?
        - Is a result here genuinely surprising — something you would have bet
          against before reading?
        - Does it name a phenomenon the field had no word for?
        - Does it open work: can you immediately see experiments you would want to
          run next?
        - Is the mechanism insightful as science, rather than as engineering?

        Explicitly do NOT weigh:
        - Seeds, error bars, ablations, benchmark breadth. A single-seed result with
          a startling implication beats a thoroughly-validated confirmation of what
          everyone already assumed.
        - Compute, model scale, or dataset size.
        - Writing quality, structure, or how well the paper sells itself.
        - Whether the claim is fully established. An interesting claim on thin
          evidence is still interesting — note the weakness in your reason, do not
          let it lower the grade.
        - Leaderboard numbers on their own. A state-of-the-art result carrying no
          idea is THIN however large the margin.

        The scale, in the reader's own vocabulary:
        GOLD    — changes how you would think about the problem. Rare; a handful a year.
        SOLID   — a real insight you would raise in conversation with a colleague.
        MIXED   — one good idea inside routine work, or an idea you cannot yet tell is right.
        THIN    — competent and unsurprising; you could have predicted the result.
        GARBAGE — nothing was learned; numbers moved and no idea is present.

        === PAPER (opening pages) ===
        \(excerpt)

        Reply in exactly two lines, no preamble:
        VERDICT: one of GOLD, SOLID, MIXED, THIN, GARBAGE
        WHY: one sentence, at most 30 words, naming the specific idea and why it is
        or is not interesting. Name it concretely — "interesting approach" is useless.
        """, timeout: 240) else { return nil }
        return parseAppraisal(reply)
    }

    /// Split out from `appraise` so the parsing is testable without a model call.
    static func parseAppraisal(_ reply: String) -> (verdict: Verdict, note: String)? {
        var verdict = Verdict.unset
        var note = ""
        for line in reply.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            let upper = t.uppercased()
            if upper.hasPrefix("VERDICT:") {
                // Tolerates a qualified label ("SOLID (leaning MIXED)") by taking the
                // first word, the same way the recommender does.
                let raw = t.dropFirst(8).trimmingCharacters(in: .whitespaces).lowercased()
                let head = raw.split(whereSeparator: { $0 == " " || $0 == "(" })
                    .first.map(String.init) ?? raw
                verdict = Verdict(rawValue: head) ?? .unset
            } else if upper.hasPrefix("WHY:") {
                note = String(t.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            }
        }
        // An unrecognised grade is dropped rather than defaulted, and `unset` is not
        // a grade the judge may return. A wrong label on a shelf is worse than none.
        guard verdict != .unset else { return nil }
        return (verdict, note)
    }

    /// First page or so of a PDF — enough for a judge to see the abstract and claims
    /// without pushing a 50-page paper through the CLI.
    static func excerpt(of path: String, pages: Int = 6, limit: Int = 24_000) -> String {
        guard !path.isEmpty else { return "" }
        let text = PDFRefs.text(of: URL(fileURLWithPath: path), pages: pages)
        return String(text.prefix(limit))
    }
}
