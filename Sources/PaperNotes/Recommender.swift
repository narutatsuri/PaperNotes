import Foundation

/// What to read next, derived from the graph.
///
/// The obvious direction — "papers that cite yours" — does not work for this library:
/// only 7 of 66 papers have any citations at all, because they are mostly 2025–2026
/// preprints. Measured, not assumed.
///
/// The useful direction is the reverse. Your papers' bibliographies contain 923
/// distinct works you have *not* read, and how many of your papers cite a given one
/// is a strong signal: something 25 of them cite is foundational to what you work on.
/// It also needs no API call to generate candidates — the references are already
/// extracted.
enum Recommender {
    struct Candidate {
        let arxivID: String
        /// How many library papers cite it, weighted — starred papers count treble.
        var weight: Double
        var citedByYours: [String] = []
        var title: String = ""
        var authors: [String] = []
        var year: Int?
        var citations: Int = 0
        /// Filled in by the judge, when one is run.
        var verdict: String = ""
        var reason: String = ""
    }

    /// Starred papers count for more, which is the whole point of the thumbs-up.
    static let starWeight = 3.0

    static func candidates(from library: [Paper], minimumCiting: Int = 3) -> [Candidate] {
        let known = Set(library.map { PDFRefs.normalise($0.arxivID) })
        var weight: [String: Double] = [:]
        var sources: [String: [String]] = [:]

        for paper in library {
            let w = paper.starred ? starWeight : 1.0
            for raw in paper.refs {
                let ref = PDFRefs.normalise(raw)
                guard !known.contains(ref) else { continue }   // already read
                weight[ref, default: 0] += w
                sources[ref, default: []].append(paper.arxivID)
            }
        }

        return weight
            .filter { ($0.value >= Double(minimumCiting)) }
            .map { Candidate(arxivID: $0.key, weight: $0.value,
                             citedByYours: sources[$0.key] ?? []) }
            .sorted { $0.weight == $1.weight ? $0.arxivID < $1.arxivID : $0.weight > $1.weight }
    }

    /// The prompt deliberately asks whether the paper is worth *this reader's* time
    /// given what they already have, not whether it is a good paper in the abstract —
    /// a canonical paper already covered by the library is not a useful suggestion.
    static func judgePrompt(_ c: Candidate, library: [Paper]) -> String {
        let starred = library.filter(\.starred).prefix(12).map { "- \($0.title)" }
        let recent = library.filter { !$0.starred }.prefix(18).map { "- \($0.title)" }
        // Second person throughout: the reply is shown to the reader verbatim, and
        // a verdict written about them in the third person reads like a report card
        // someone else filed.
        return """
        You are advising an ML PhD student — the reader — on whether to read a
        specific paper. Address them as "you".

        Your library already contains these papers:
        \(recent.joined(separator: "\n"))

        \(starred.isEmpty ? "" : "You have explicitly starred these as especially relevant:\n" + starred.joined(separator: "\n"))

        Candidate paper: arXiv:\(c.arxivID)
        Title: \(c.title.isEmpty ? "(unknown)" : c.title)
        Authors: \(c.authors.prefix(4).joined(separator: ", "))
        Year: \(c.year.map(String.init) ?? "unknown")
        Cited by \(c.citedByYours.count) papers already in your library.

        Answer in exactly two lines, no preamble:
        VERDICT: one of ESSENTIAL, USEFUL, MARGINAL, SKIP
        WHY: one sentence, max 25 words, concrete about what it adds beyond what
        you already have. If it is redundant with your library, say so. Do not
        qualify the verdict label itself; put any caveat in this line.
        """
    }

    static func parseVerdict(_ reply: String) -> (verdict: String, reason: String) {
        var verdict = "", reason = ""
        for line in reply.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.uppercased().hasPrefix("VERDICT:") {
                verdict = t.dropFirst(8).trimmingCharacters(in: .whitespaces).uppercased()
            } else if t.uppercased().hasPrefix("WHY:") {
                reason = String(t.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            }
        }
        // Judges sometimes qualify the label — "ESSENTIAL (PROVISIONAL)" came back
        // from a run where the judge could not verify the paper itself. Snap it back
        // onto the scale so ranking and colour still work, and keep the qualifier
        // where it belongs, in the reason.
        if !verdict.isEmpty, ranking[verdict] == nil,
           let known = ranking.keys.first(where: { verdict.hasPrefix($0) }) {
            reason = reason.isEmpty ? verdict : "\(verdict) — \(reason)"
            verdict = known
        }
        // A judge that ignores the format shouldn't silently produce a blank row.
        if verdict.isEmpty { verdict = "UNRATED" }
        if reason.isEmpty { reason = reply.components(separatedBy: "\n").first ?? "" }
        return (verdict, reason)
    }

    static let ranking = ["ESSENTIAL": 0, "USEFUL": 1, "MARGINAL": 2, "UNRATED": 3, "SKIP": 4]
}
