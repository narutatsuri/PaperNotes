import SwiftUI
import Observation

enum Prefs {
    private static let d = UserDefaults.standard
    /// Off until the repo's visibility is settled. Notes record what you did not
    /// understand and candid verdicts on other people's work; that is a deliberate
    /// decision to publish, not a default.
    static var pushEnabled: Bool {
        get { d.bool(forKey: "pushEnabled") }
        set { d.set(newValue, forKey: "pushEnabled") }
    }
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    var papers: [Paper] = []
    var selectedID: String?
    var draft: Paper?
    var related: [Relation] = []
    var status = ""
    var isBusy = false
    var showingAdd = false
    var unpushed = 0
    var sort: SortOrder = .published
    var confirmDelete: Paper?

    private var pushTimer: Timer?

    private init() {}

    func bootstrap() {
        Library.shared.bootstrap()
        refresh()
        // Push on a timer rather than per note: a commit is instant and never fails,
        // a push needs the network and shouldn't sit between you and the next thought.
        let t = Timer(timeInterval: 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pushIfEnabled() }
        }
        RunLoop.main.add(t, forMode: .common)
        pushTimer = t
    }

    func delete(_ paper: Paper) {
        Library.shared.delete(paper)
        if selectedID == paper.arxivID { selectedID = nil; draft = nil; related = [] }
        refresh()
        status = "Removed \(paper.title.isEmpty ? paper.arxivID : String(paper.title.prefix(40)))"
    }

    func toggleStar(_ paper: Paper) {
        var p = paper
        p.starred.toggle()
        Library.shared.save(p)
        if draft?.arxivID == p.arxivID { draft?.starred = p.starred }
        refresh()
    }

    func refresh() {
        Library.shared.reload()
        papers = SortOrder.apply(sort, to: Library.shared.papers)
        unpushed = Git.unpushedCount
        if let id = selectedID { select(id) }
    }

    func select(_ id: String) {
        selectedID = id
        guard let p = Library.shared.paper(withID: id) else { draft = nil; related = []; return }
        draft = p
        related = Relations.related(to: p, in: papers)
    }

    func save() {
        guard var p = draft else { return }
        if p.readOn == nil { p.readOn = Date() }
        Library.shared.save(p)
        draft = p
        status = "Saved · \(p.arxivID)"
        refresh()
        select(p.arxivID)
    }

    func pushIfEnabled() {
        guard Prefs.pushEnabled else { return }
        unpushed = Git.unpushedCount
        guard unpushed > 0 else { return }
        let n = unpushed
        Task.detached {
            let failure = Git.push()
            await MainActor.run {
                self.status = failure ?? "Pushed \(n) commit\(n == 1 ? "" : "s")"
                self.unpushed = Git.unpushedCount
            }
        }
    }

    // MARK: - Adding

    /// Accepts an arXiv id, an arXiv URL, or a local PDF. References come from the
    /// PDF when one is supplied — that is the only source that works for preprints.
    func add(idOrURL raw: String, pdf: URL?) async {
        isBusy = true
        defer { isBusy = false }

        var id = PDFRefs.normalise(raw.trimmingCharacters(in: .whitespaces))
        if id.isEmpty || id.contains("/") {
            id = PDFRefs.idFromFilename(raw) ?? ""
        }
        if id.isEmpty, let pdf { id = PDFRefs.idFromFilename(pdf.lastPathComponent) ?? "" }
        guard !id.isEmpty else { status = "No arXiv id found."; return }

        if Library.shared.paper(withID: id) != nil {
            status = "Already in the library."
            select(id)
            showingAdd = false
            return
        }

        var paper = Paper(arxivID: id)
        if let pdf {
            paper.refs = PDFRefs.references(in: pdf, excluding: id)
            paper.title = PDFRefs.guessTitle(in: pdf) ?? ""
            paper.pdfPath = Library.adopt(pdf, for: id) ?? pdf.path
        }
        status = "Looking up \(id)…"
        if let meta = await Metadata.fetch(arxivID: id) {
            paper.title = meta.title
            paper.authors = meta.authors
            paper.year = meta.year
            paper.venue = meta.venue
            paper.citations = meta.citations
        }
        paper.readOn = Date()

        Library.shared.save(paper)
        refresh()
        select(paper.arxivID)
        showingAdd = false
        status = paper.refs.isEmpty
            ? "Added \(id) — no PDF, so no citation edges yet."
            : "Added \(id) · \(paper.refs.count) references extracted"

        if pdf != nil { startReading(paper) }
    }

    /// Opens the PDF for reading and gets the two windows onto different screens.
    func startReading(_ paper: Paper) {
        guard !paper.pdfPath.isEmpty else { return }
        Reading.openPDF(paper.pdfPath)
        // Preview needs a moment to put a window on screen before we can tell
        // which display to avoid.
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            Reading.placeNotesAwayFrom()
            NSApp.activate(ignoringOtherApps: false)
        }
    }

    /// Entry point for Finder — "Open With" and the Services menu both land here.
    func ingest(fileURL: URL) {
        guard fileURL.pathExtension.lowercased() == "pdf" else { return }
        Task { await add(idOrURL: fileURL.lastPathComponent, pdf: fileURL) }
    }
}
