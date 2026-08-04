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

/// One paper, one markdown file. The file is the source of truth; this struct is
/// just a view of it, so notes stay readable and greppable without the app.
struct Paper: Identifiable, Equatable {
    var arxivID: String              // "2510.23966" — also the identity for graph edges
    var title: String = ""
    var authors: [String] = []
    var year: Int?
    var venue: String = ""
    var readOn: Date?
    var verdict: Verdict = .unset
    var tags: [String] = []
    /// arXiv ids extracted from this paper's bibliography. The graph is built from
    /// these, because the free APIs have no reference lists for recent preprints.
    var refs: [String] = []

    // The prompts. Deliberately ones a summary cannot answer on your behalf.
    var claim: String = ""           // the argument, in your own words
    var evidence: String = ""        // what actually convinced you, or didn't
    var wrongIf: String = ""         // what would have to be true for this to fail
    var confusions: String = ""      // what you did not understand
    var connections: String = ""     // free prose

    var id: String { arxivID }

    var slug: String {
        let base = title.isEmpty ? arxivID : title
        let cleaned = base.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9 ]"#, with: "", options: .regularExpression)
            .split(separator: " ").prefix(6).joined(separator: "-")
        return cleaned.isEmpty ? arxivID : "\(arxivID)--\(cleaned)"
    }

    var filename: String { "\(slug).md" }

    /// A note counts as written only if you said something in your own words.
    var isSubstantive: Bool {
        !claim.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: - Markdown round-trip

extension Paper {
    private static let iso: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = .current
        return f
    }()

    var markdown: String {
        var out = "---\n"
        out += "arxiv: \(arxivID)\n"
        out += "title: \(Self.escape(title))\n"
        if !authors.isEmpty { out += "authors: \(authors.joined(separator: "; "))\n" }
        if let year { out += "year: \(year)\n" }
        if !venue.isEmpty { out += "venue: \(Self.escape(venue))\n" }
        if let readOn { out += "read: \(Self.iso.string(from: readOn))\n" }
        if verdict != .unset { out += "verdict: \(verdict.rawValue)\n" }
        if !tags.isEmpty { out += "tags: \(tags.joined(separator: ", "))\n" }
        if !refs.isEmpty { out += "refs: \(refs.joined(separator: ", "))\n" }
        out += "---\n\n"
        out += "# \(title.isEmpty ? arxivID : title)\n\n"
        out += section("Claim, in my words", claim)
        out += section("Evidence — what convinced me, or didn't", evidence)
        out += section("This would be wrong if", wrongIf)
        out += section("What I didn't understand", confusions)
        out += section("Connections", connections)
        return out
    }

    private func section(_ heading: String, _ body: String) -> String {
        "## \(heading)\n\n\(body.trimmingCharacters(in: .whitespacesAndNewlines))\n\n"
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ")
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
        guard let id = front["arxiv"], !id.isEmpty else { return nil }

        self.arxivID = id
        self.title = front["title"] ?? ""
        self.authors = Self.list(front["authors"], separator: ";")
        self.year = front["year"].flatMap(Int.init)
        self.venue = front["venue"] ?? ""
        self.readOn = front["read"].flatMap { Self.iso.date(from: $0) }
        self.verdict = Verdict(rawValue: front["verdict"] ?? "") ?? .unset
        self.tags = Self.list(front["tags"], separator: ",")
        self.refs = Self.list(front["refs"], separator: ",")

        let body = lines[(close + 1)...].joined(separator: "\n")
        self.claim = Self.body(body, "Claim, in my words")
        self.evidence = Self.body(body, "Evidence")
        self.wrongIf = Self.body(body, "This would be wrong if")
        self.confusions = Self.body(body, "What I didn't understand")
        self.connections = Self.body(body, "Connections")
    }

    private static func list(_ raw: String?, separator: Character) -> [String] {
        (raw ?? "").split(separator: separator)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Matches on heading prefix so headings can be reworded without orphaning text.
    private static func body(_ text: String, _ headingPrefix: String) -> String {
        let lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: {
            $0.hasPrefix("## ") && $0.dropFirst(3).hasPrefix(headingPrefix)
        }) else { return "" }
        var collected: [String] = []
        for line in lines[(start + 1)...] {
            if line.hasPrefix("## ") { break }
            collected.append(line)
        }
        return collected.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
