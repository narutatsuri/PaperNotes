import Foundation

/// Headless ingest: `--import <pdf|directory>…`
///
/// Same pipeline as the Finder route, minus opening the PDF for reading — so a pile
/// can be catalogued without seven Preview windows appearing. Imported papers carry
/// no note, so they show as "catalogued only" until you actually read them.
enum Importer {
    /// `--refresh` — re-fetch metadata for papers already in the library, without
    /// touching their notes. Needed whenever a new metadata field is added, since
    /// import deliberately skips anything already present.
    static func refresh() -> Never {
        MainActor.assumeIsolated { Library.shared.bootstrap() }
        let papers = MainActor.assumeIsolated { Library.shared.papers }
        var updated = 0
        for var paper in papers {
            let done = DispatchSemaphore(value: 0)
            var fetched: Metadata.Result?
            let id = paper.arxivID
            Task.detached {
                fetched = await Metadata.fetch(arxivID: id)
                done.signal()
            }
            _ = done.wait(timeout: .now() + 25)
            guard let m = fetched else {
                print("  ? \(paper.arxivID) — lookup failed")
                continue
            }
            paper.title = m.title
            paper.authors = m.authors
            paper.year = m.year
            paper.venue = m.venue
            paper.citations = m.citations
            MainActor.assumeIsolated { Library.shared.save(paper) }
            updated += 1
            print(String(format: "  ✓ %-12s %5d citations  %@",
                         (paper.arxivID as NSString).utf8String!, m.citations,
                         String(m.title.prefix(46))))
            Thread.sleep(forTimeInterval: 0.35)
        }
        print("\nrefreshed \(updated) of \(papers.count)")
        exit(0)
    }

    static func run(_ arguments: [String]) -> Never {
        var pdfs: [URL] = []
        for path in arguments {
            let url = URL(fileURLWithPath: path)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
                print("  skip (not found): \(path)")
                continue
            }
            if isDir.boolValue {
                let items = (try? FileManager.default.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: nil)) ?? []
                pdfs += items.filter { $0.pathExtension.lowercased() == "pdf" }
            } else if url.pathExtension.lowercased() == "pdf" {
                pdfs.append(url)
            }
        }
        guard !pdfs.isEmpty else { print("No PDFs found."); exit(1) }

        // Safe: this runs on the main thread before NSApplication.run.
        MainActor.assumeIsolated { Library.shared.bootstrap() }

        var added = 0, skipped = 0, totalRefs = 0
        for url in pdfs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let id = PDFRefs.idFromFilename(url.lastPathComponent) else {
                print("  skip (no arXiv id in filename): \(url.lastPathComponent)")
                skipped += 1
                continue
            }
            if MainActor.assumeIsolated({ Library.shared.paper(withID: id) }) != nil {
                print("  already present: \(id)")
                skipped += 1
                continue
            }

            var paper = Paper(arxivID: id)
            paper.refs = PDFRefs.references(in: url, excluding: id)
            paper.title = PDFRefs.guessTitle(in: url) ?? ""
            paper.pdfPath = url.path
            paper.readOn = Date()

            // Detached so the semaphore isn't waiting on the thread doing the work.
            let done = DispatchSemaphore(value: 0)
            var fetched: Metadata.Result?
            Task.detached {
                fetched = await Metadata.fetch(arxivID: id)
                done.signal()
            }
            _ = done.wait(timeout: .now() + 25)
            if let m = fetched {
                paper.title = m.title
                paper.authors = m.authors
                paper.year = m.year
                paper.venue = m.venue
                paper.citations = m.citations
            }

            MainActor.assumeIsolated { Library.shared.save(paper) }
            added += 1
            totalRefs += paper.refs.count
            print(String(format: "  + %-12s %3d refs  %@", (id as NSString).utf8String!,
                         paper.refs.count, String(paper.title.prefix(52))))
            // Courtesy to OpenAlex, which asks for a modest request rate.
            Thread.sleep(forTimeInterval: 0.35)
        }

        let library = MainActor.assumeIsolated { Library.shared.papers }
        let edges = Relations.edges(in: library)
        print("""

        imported \(added), skipped \(skipped), \(totalRefs) references extracted
        library now \(library.count) papers, \(edges.count) connections
        """)
        exit(0)
    }
}
