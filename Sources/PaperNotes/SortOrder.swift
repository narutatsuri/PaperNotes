import Foundation

/// How the sidebar is ordered. Publication date by default — the question when
/// looking at a reading list is usually "what is recent", not "what did I open last".
enum SortOrder: String, CaseIterable, Identifiable {
    case published, added, citations, title, unread

    var id: String { rawValue }

    var label: String {
        switch self {
        case .published: return "Publication date"
        case .added: return "Recently added"
        case .citations: return "Most cited"
        case .title: return "Title"
        case .unread: return "Unread first"
        }
    }

    static func apply(_ order: SortOrder, to papers: [Paper]) -> [Paper] {
        switch order {
        case .published:
            // Undated papers sink rather than floating to the top on a nil year.
            return papers.sorted { ($0.year ?? 0, $0.arxivID) > ($1.year ?? 0, $1.arxivID) }
        case .added:
            return papers.sorted { ($0.readOn ?? .distantPast) > ($1.readOn ?? .distantPast) }
        case .citations:
            return papers.sorted { $0.citations == $1.citations
                ? $0.arxivID > $1.arxivID : $0.citations > $1.citations }
        case .title:
            return papers.sorted {
                $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        case .unread:
            // Starred first within each group: those are the ones worth reading next.
            return papers.sorted { a, b in
                if a.isSubstantive != b.isSubstantive { return !a.isSubstantive }
                if a.starred != b.starred { return a.starred }
                return (a.year ?? 0) > (b.year ?? 0)
            }
        }
    }
}
