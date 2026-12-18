import Foundation

/// Reuses the vocabulary already established in the existing summary rubric, so the
/// two systems speak the same language rather than inventing a second scale.
enum Verdict: String, CaseIterable, Codable {
    case unset, gold, solid, mixed, thin, garbage

    var label: String {
        switch self {
        case .unset: return "—"
        default: return rawValue.uppercased()
        }
    }
}

/// One paper, one markdown file. The file is the source of truth; this struct is a
/// view of it, so notes stay readable and greppable without the app.
///
/// The note body is edited as raw markdown rather than as separate fields — the
/// prompts survive as headings. That keeps LaTeX and markdown working anywhere in
/// the note, and matches how you'd write in any other editor.
struct Paper: Identifiable, Equatable {
    /// The paper's key: an arXiv id for most of the library, but not necessarily —
    /// ACL Anthology work has no arXiv id at all, and keying strictly by arXiv
    /// locked nine written notes out of the library entirely. The name stays
    /// `arxivID` because it is the identity everywhere (graph edges, filenames,
    /// queue); `isArxiv` says which registry, if any, the key belongs to.
    var arxivID: String              // "2510.23966", "2021.emnlp-main.70", "rivest-sloan-1994"
    var title: String = ""
    var authors: [String] = []
    var year: Int?
    var venue: String = ""
    var readOn: Date?
    /// When the paper entered the library, to the millisecond. Set once, by
    /// whatever added it, and never touched again. "Recently added" used to sort
    /// on `readOn`, which is a day with no time (so a day's additions tied and
    /// came out in arbitrary order), is cleared when a paper is queued, and is
    /// restamped when a note is first written.
    var addedAt: Date?
    /// Yours. Never written by the app.
    var verdict: Verdict = .unset
    /// Claude's, written when the paper is added. Kept in a separate field rather
    /// than filling `verdict` in: overwriting your judgement with a machine's is the
    /// one thing a reading tool must not do, and once they are separate you can also
    /// see where you disagreed.
    var appraisal: Verdict = .unset
    var appraisalNote: String = ""
    /// 0–100, from the per-paper pass. Retained only as a tiebreaker for papers the
    /// ranking has not reached: measured across the library it clusters hard
    /// (p25 66, median 72, p75 74), so it cannot carry an ordering by itself.
    var appraisalScore: Int = -1
    /// Position in the last whole-library ranking, 1 = most interesting. This is the
    /// signal that actually orders the shelf; the band is derived from it.
    var appraisalRank: Int = -1
    /// Position in the reading queue, 1-based. -1 means not queued.
    ///
    /// An ordered position rather than a flag: "read these next" is a list, and
    /// once there is more than one paper in it the order is the whole point.
    var queuePosition: Int = -1
    var tags: [String] = []
    /// The project this paper belongs to, by name — a key into `projects.txt`.
    /// Empty for most papers: a project tag is for the papers you are reading
    /// *for* something, not a field every paper must fill in.
    var project: String = ""
    /// arXiv ids extracted from this paper's bibliography. The graph is built from
    /// these, because the free APIs have no reference lists for recent preprints.
    var refs: [String] = []
    /// Everything below the frontmatter, verbatim.
    var body: String = Paper.template
    /// Set when the note came from a PDF, so it can be reopened for reading.
    var pdfPath: String = ""
    /// Where a web entry (a blog post, say) came from. Empty for papers —
    /// their link is derived from the id's shape. When set, this wins.
    var sourceURL: String = ""
    /// The publication date a web page declared for itself. Papers carry
    /// their date inside the arXiv id; a blog post has to be told.
    var publishedOn: Date?
    /// Times cited, from OpenAlex. Drives node size in the graph, the way
    /// Connected Papers sizes by citation count.
    var citations: Int = 0
    /// Thumbs-up. Starred papers count for more when ranking recommendations, so
    /// "more like this" has something concrete to work from.
    var starred: Bool = false

    /// Read, kept, and no longer part of the current picture.
    ///
    /// A library accumulates two kinds of paper: the ones you are thinking with
    /// now, and the ones you read on the way here. Older multilingual-embedding
    /// and summarization-evaluation work is not less good, it is simply not what
    /// the graph is a map of — and left in, it dominates the layout and drags
    /// recommendations toward a field the reading has moved on from. Archived
    /// papers keep their notes and stay searchable; they are out of the graph and
    /// out of the recommender unless asked for.
    var archaic: Bool = false

    var id: String { arxivID }

    var isQueued: Bool { queuePosition > 0 }

    /// New-style arXiv: four digits, a dot, four or five digits, optionally "v2".
    /// Parsed by hand — a Swift regex literal chokes on `{2}` in this toolchain.
    static func isArxivID(_ id: String) -> Bool {
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 4, parts[0].allSatisfy(\.isNumber)
        else { return false }
        var tail = parts[1]
        if let v = tail.firstIndex(of: "v") {
            guard tail[tail.index(after: v)...].allSatisfy(\.isNumber),
                  tail.index(after: v) < tail.endIndex else { return false }
            tail = tail[..<v]
        }
        return (4...5).contains(tail.count) && tail.allSatisfy(\.isNumber)
    }

    /// ACL Anthology, either era: "2021.emnlp-main.70" or "P17-1042".
    static func isACLID(_ id: String) -> Bool {
        let new = id.split(separator: ".", omittingEmptySubsequences: false)
        if new.count == 3, new[0].count == 4, new[0].allSatisfy(\.isNumber),
           !new[1].isEmpty, new[1].allSatisfy({ $0.isLowercase || $0.isNumber || $0 == "-" }),
           !new[2].isEmpty, new[2].allSatisfy(\.isNumber) {
            // Distinguish from an arXiv id, which the 3-part split already has.
            return true
        }
        let old = id.split(separator: "-", omittingEmptySubsequences: false)
        return old.count == 2 && old[0].count == 3
            && (old[0].first?.isUppercase ?? false)
            && old[0].dropFirst().allSatisfy(\.isNumber)
            && (3...4).contains(old[1].count) && old[1].allSatisfy(\.isNumber)
    }

    var isArxiv: Bool { Self.isArxivID(arxivID) }

    /// Where the paper lives on the open web, keyed off the id's shape. Nil for a
    /// hand-made key — a 1994 journal paper has no page worth guessing at.
    var externalURL: URL? {
        if !sourceURL.isEmpty { return URL(string: sourceURL) }
        if isArxiv { return URL(string: "https://arxiv.org/abs/\(arxivID)") }
        if Self.isACLID(arxivID) { return URL(string: "https://aclanthology.org/\(arxivID)/") }
        return nil
    }

    var externalLinkLabel: String {
        if !sourceURL.isEmpty {
            return URL(string: sourceURL)?.host?
                .replacingOccurrences(of: "www.", with: "") ?? "source"
        }
        return isArxiv ? "arXiv" : "ACL Anthology"
    }

    /// What the badge shows. Yours wins whenever you have one; otherwise Claude's
    /// stands in, which is the whole point — the shelf is labelled without you
    /// having to label it.
    var effectiveVerdict: Verdict { verdict != .unset ? verdict : appraisal }

    /// True once you have disagreed with the appraisal in writing. Worth surfacing:
    /// the papers where your read diverges from a first-pass machine read are the
    /// ones you actually thought about.
    var overridesAppraisal: Bool {
        verdict != .unset && appraisal != .unset && verdict != appraisal
    }

    /// The shape the notes actually settled into — five recent notes were
    /// written this way by hand before it became the template. The original
    /// five-prompt template lives on in dozens of files, and everything that
    /// parses notes still understands both.
    static let template = """
    ## Summary

    ## Questions/Comments

    """

    var slug: String {
        let base = title.isEmpty ? arxivID : title
        let stripped = base.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9 ]"#, with: "", options: .regularExpression)
        let words: [Substring] = stripped.split(separator: " ").prefix(6).map { $0 }
        let joined = words.joined(separator: "-")
        return joined.isEmpty ? arxivID : "\(arxivID)--\(joined)"
    }

    var filename: String { "\(slug).md" }

    /// When this was published, to the month, for ordering.
    ///
    /// The arXiv id carries it — 2507.14805 is July 2025 — which makes it a
    /// better sort key than the `year` field in two ways: it is a month rather
    /// than a year, and it exists even when the metadata fetch failed. Three
    /// papers had no year at all and sorted below a 2016 paper as a result,
    /// which is the kind of wrong that looks like the list is simply broken.
    ///
    /// Old-style ids (cs/0601001) carry no date, so those fall back to `year`.
    var published: (year: Int, month: Int) {
        // A declared date wins — that is how a blog post sorts among the
        // papers of its month instead of falling to the bottom.
        if let p = publishedOn {
            let c = Calendar.current.dateComponents([.year, .month], from: p)
            return (c.year ?? 0, c.month ?? 0)
        }
        let digits = arxivID.prefix { $0.isNumber }
        if digits.count == 4, arxivID.dropFirst(4).first == ".",
           let yy = Int(digits.prefix(2)), let mm = Int(digits.suffix(2)),
           (1...12).contains(mm) {
            return (2000 + yy, mm)
        }
        return (year ?? 0, 0)
    }

    /// The PDF, wherever it actually is.
    ///
    /// `pdfPath` is stored absolute, which was fine until the library moved out
    /// of the home folder and every one of them pointed at a directory that no
    /// longer existed — sixty-four notes that had quietly lost their papers.
    /// The store is content-addressed by arXiv id, so the recorded path is only
    /// a hint: if it is gone, look for the file where it would be now.
    var resolvedPDF: URL? {
        let manager = FileManager.default
        if !pdfPath.isEmpty, manager.fileExists(atPath: pdfPath) {
            return URL(fileURLWithPath: pdfPath)
        }
        let expected = Library.pdfStore
            .appendingPathComponent("\(PDFRefs.normalise(arxivID)).pdf")
        return manager.fileExists(atPath: expected.path) ? expected : nil
    }

    var isWebEntry: Bool { !sourceURL.isEmpty }

    /// The saved self-contained offline HTML copy for a web entry, if archived.
    var resolvedHTML: URL? {
        WebArchive.existingFile(for: arxivID)
    }

    /// True when this entry has something the Read action can open (a PDF, a saved
    /// offline web copy, or a source URL that can be archived on demand).
    var canOpen: Bool {
        resolvedPDF != nil || resolvedHTML != nil || isWebEntry
    }

    /// A note counts as written only once there is prose that isn't scaffolding.
    var isSubstantive: Bool {
        for raw in body.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("<!--") { continue }
            return true
        }
        return false
    }

    /// Text under a heading, for search and for showing a preview in the list.
    func section(_ headingPrefix: String) -> String {
        let lines = body.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: {
            $0.hasPrefix("## ") && $0.dropFirst(3).hasPrefix(headingPrefix)
        }) else { return "" }
        var collected: [String] = []
        for line in lines[(start + 1)...] {
            if line.hasPrefix("## ") { break }
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("<!--") { continue }
            collected.append(line)
        }
        return collected.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var confusions: String { section("What I didn't understand") }

    /// What the website's graph shows on hover: the summary of the paper, and
    /// nothing else. The claim section where one was written; for a free-form
    /// note with no template headings — 79 of them were imported verbatim from
    /// the site's old paper-summaries page — the whole prose *is* the summary.
    /// A note that kept the template but left the claim empty has no summary,
    /// however much sits under the other headings: evidence, confusions and
    /// would-be-wrong-ifs are working notes, and they stay off the web.
    var webSummary: String {
        // Both templates this library has used, newest first.
        let summary = section("Summary")
        if !summary.isEmpty { return summary }
        let claim = section("Claim, in my words")
        if !claim.isEmpty { return claim }
        // Template detection keys on the templates' own headings, not on any
        // heading: imported summaries carry `##` sections of their own, and
        // "contains ## " silently withheld 26 of them from the site. A
        // templated note whose summary is unwritten exports nothing — the
        // Questions/Comments section holds candid working notes (one begins
        // "this paper studies a degenerate version"), and exporting whole
        // prose was quietly carrying them toward the web.
        if body.contains("## Summary") || body.contains("## Claim, in my words") {
            return ""
        }
        return prose
    }

    /// The note with its scaffolding removed — headings and the template's own
    /// comment prompts are furniture, not your writing. Searching the raw body
    /// means every paper in the library matches "as you'd tell a colleague".
    var prose: String {
        body.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("<!--") }
            .joined(separator: "\n")
    }

    /// What you asked yourself while reading, for the grader to answer.
    ///
    /// The question-collecting sections count whole, punctuation or not — the
    /// current template's "Questions/Comments" and the old template's "What I
    /// didn't understand" both exist for exactly this, and "no idea why the
    /// proxy correlates" is a question with a full stop on it. Anything ending
    /// in a question mark elsewhere in the note counts too, since the good
    /// questions tend to arrive while writing about something else.
    struct Questions: Equatable {
        var confusionSection = ""
        var elsewhere: [String] = []
        var isEmpty: Bool { confusionSection.isEmpty && elsewhere.isEmpty }

        /// How many things were actually asked. The confusion section is one field
        /// but usually several questions, so counting it as one under-reports what
        /// the grader is about to answer.
        var count: Int {
            confusionSection.components(separatedBy: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
                + elsewhere.count
        }
    }

    var questions: Questions {
        let collected = [section("Questions/Comments"), confusions]
            .filter { !$0.isEmpty }.joined(separator: "\n")
        let inCollected = Set(collected.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) })
        var elsewhere: [String] = []
        for raw in body.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasSuffix("?") else { continue }
            // Headings and the template's own comment prompts are not your questions.
            guard !line.hasPrefix("#"), !line.hasPrefix("<!--"), !inCollected.contains(line)
            else { continue }
            elsewhere.append(line)
        }
        return Questions(confusionSection: collected, elsewhere: elsewhere)
    }
}

// MARK: - Duplicate ids

extension Dictionary {
    /// `init(uniqueKeysWithValues:)` without the trap: a repeated key keeps
    /// its first value. Keys here are paper ids, and two note files can carry
    /// the same id (a hand copy, a sync conflict); that must never crash the
    /// queue, the graph or the website export.
    init<S: Sequence>(firstWins pairs: S) where S.Element == (Key, Value) {
        self.init(pairs, uniquingKeysWith: { first, _ in first })
    }
}

// MARK: - Markdown round-trip

extension Paper {
    /// `added:` is an instant, not a day: ISO 8601 with milliseconds and offset.
    private static let instant: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = .current
        return f
    }()

    private static var lastStamp = Date.distantPast
    private static let stampLock = NSLock()

    /// The add time for a paper entering the library now. Strictly increasing
    /// within the process, so a batch import keeps the order it ran in even
    /// when two papers land in the same millisecond.
    static func addStamp() -> Date {
        stampLock.lock(); defer { stampLock.unlock() }
        let ms = (Date().timeIntervalSince1970 * 1000).rounded(.down) / 1000
        var now = Date(timeIntervalSince1970: ms)
        if now <= lastStamp { now = lastStamp.addingTimeInterval(0.001) }
        lastStamp = now
        return now
    }

    private static let iso: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = .current
        return f
    }()

    /// Every free-text value goes through `escape`: one line per field is the
    /// whole format, so a newline inside a value — an author scraped from a web
    /// page, a hand-typed tag — would end the field and start another. A value
    /// carrying "\nverdict: gold" set a verdict, and "\n---" ended the
    /// frontmatter early, spilling the rest into the note's body.
    var markdown: String {
        var out = "---\n"
        // Calling a hand-made key "arxiv:" in a file meant to outlive the app
        // would be a small lie that compounds; non-arXiv keys are written as "id:".
        out += (isArxiv ? "arxiv" : "id") + ": \(Self.escape(arxivID))\n"
        out += "title: \(Self.escape(title))\n"
        if !authors.isEmpty { out += "authors: \(authors.map(Self.escape).joined(separator: "; "))\n" }
        if let year { out += "year: \(year)\n" }
        if !venue.isEmpty { out += "venue: \(Self.escape(venue))\n" }
        if let readOn { out += "read: \(Self.iso.string(from: readOn))\n" }
        if let addedAt { out += "added: \(Self.instant.string(from: addedAt))\n" }
        if verdict != .unset { out += "verdict: \(verdict.rawValue)\n" }
        if appraisal != .unset { out += "appraisal: \(appraisal.rawValue)\n" }
        if !appraisalNote.isEmpty { out += "appraisal_note: \(Self.escape(appraisalNote))\n" }
        if appraisalScore >= 0 { out += "appraisal_score: \(appraisalScore)\n" }
        if appraisalRank > 0 { out += "appraisal_rank: \(appraisalRank)\n" }
        if !tags.isEmpty { out += "tags: \(tags.map(Self.escape).joined(separator: ", "))\n" }
        if !project.isEmpty { out += "project: \(Self.escape(project))\n" }
        if !refs.isEmpty { out += "refs: \(refs.map(Self.escape).joined(separator: ", "))\n" }
        if !pdfPath.isEmpty { out += "pdf: \(Self.escape(pdfPath))\n" }
        if !sourceURL.isEmpty { out += "url: \(Self.escape(sourceURL))\n" }
        if let p = publishedOn { out += "published: \(Self.iso.string(from: p))\n" }
        if citations > 0 { out += "cited: \(citations)\n" }
        if starred { out += "starred: true\n" }
        if archaic { out += "archaic: true\n" }
        if queuePosition > 0 { out += "queue: \(queuePosition)\n" }
        out += "---\n\n"
        out += body.hasSuffix("\n") ? body : body + "\n"
        return out
    }

    /// Every line break becomes a space: \n, and also \r, U+2028 and the rest
    /// of `.newlines`, which this parser ignores but the website's YAML
    /// reader does not.
    static func escape(_ s: String) -> String {
        guard s.rangeOfCharacter(from: .newlines) != nil else { return s }
        return s.components(separatedBy: .newlines).joined(separator: " ")
    }

    /// Parses our own dialect rather than general YAML — the format is ours, so a
    /// full parser would be a dependency bought for nothing.
    init?(markdown text: String) {
        guard text.hasPrefix("---") else { return nil }
        let lines = text.components(separatedBy: "\n")
        guard let close = lines.dropFirst().firstIndex(of: "---") else { return nil }

        var front: [String: String] = [:]
        for line in lines[1..<close] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[line.startIndex..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { front[key] = value }
        }
        guard let id = front["arxiv"] ?? front["id"], !id.isEmpty else { return nil }

        self.arxivID = id
        self.title = front["title"] ?? ""
        self.authors = Self.list(front["authors"], separator: ";")
        self.year = front["year"].flatMap(Int.init)
        self.venue = front["venue"] ?? ""
        self.readOn = front["read"].flatMap { Self.iso.date(from: $0) }
        self.addedAt = front["added"].flatMap { Self.instant.date(from: $0) }
        self.verdict = Verdict(rawValue: front["verdict"] ?? "") ?? .unset
        self.appraisal = Verdict(rawValue: front["appraisal"] ?? "") ?? .unset
        self.appraisalNote = front["appraisal_note"] ?? ""
        self.appraisalScore = front["appraisal_score"].flatMap(Int.init) ?? -1
        self.appraisalRank = front["appraisal_rank"].flatMap(Int.init) ?? -1
        self.tags = Self.list(front["tags"], separator: ",")
        self.project = front["project"] ?? ""
        self.refs = Self.list(front["refs"], separator: ",")
        self.pdfPath = front["pdf"] ?? ""
        self.sourceURL = front["url"] ?? ""
        self.publishedOn = front["published"].flatMap { Self.iso.date(from: $0) }
        self.citations = front["cited"].flatMap(Int.init) ?? 0
        self.starred = (front["starred"] ?? "") == "true"
        self.archaic = (front["archaic"] ?? "") == "true"
        self.queuePosition = front["queue"].flatMap(Int.init) ?? -1
        self.body = lines[(close + 1)...].joined(separator: "\n")
            .trimmingCharacters(in: .newlines)
    }

    private static func list(_ raw: String?, separator: Character) -> [String] {
        (raw ?? "").split(separator: separator)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
