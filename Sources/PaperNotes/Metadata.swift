import Foundation

/// Title, authors, year and venue from OpenAlex.
///
/// Metadata only — deliberately not references. OpenAlex returns empty
/// `referenced_works` for recent arXiv preprints (verified: 0 refs for papers from
/// 2023, 2024 and 2025; 127 for GPT-3 from 2020), so the citation graph comes from
/// the PDFs instead. Semantic Scholar does index preprint references but rate-limits
/// unauthenticated callers; if you ever get an API key it would be the better source.
enum Metadata {
    struct Result {
        var title: String
        var authors: [String]
        var year: Int?
        var venue: String
        /// Times cited. Present even for recent preprints where the reference
        /// list comes back empty, so it is safe to rely on for node size.
        var citations: Int
    }

    static func fetch(arxivID: String) async -> Result? {
        let id = PDFRefs.normalise(arxivID)
        let url = URL(string: "https://api.openalex.org/works/https://doi.org/10.48550/arXiv.\(id)")!
        var req = URLRequest(url: url)
        // OpenAlex asks for contact details to route you to the faster pool.
        req.setValue("PaperNotes (local research tool)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        let authors: [String] = (json["authorships"] as? [[String: Any]] ?? []).compactMap {
            ($0["author"] as? [String: Any])?["display_name"] as? String
        }
        let venue = ((json["primary_location"] as? [String: Any])?["source"] as? [String: Any])?["display_name"] as? String

        guard let title = json["title"] as? String else { return nil }
        return Result(title: title,
                      authors: Array(authors.prefix(12)),
                      year: json["publication_year"] as? Int,
                      venue: venue ?? "arXiv",
                      citations: json["cited_by_count"] as? Int ?? 0)
    }
}
