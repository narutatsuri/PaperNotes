import Foundation
import PDFKit

/// The notes repository: plain markdown in a git working tree you own. The app is a
/// lens over these files, never their owner — which is the point, given the two
/// previous tools that went dormant took their contents with them.
@MainActor
final class Library {
    static let shared = Library()

    // nonisolated: `Git` is a plain enum with no actor, and these are immutable.
    // Without this they are an error under the Swift 6 language mode.
    /// `~/Library/Application Support/Paper Notes/`, where macOS keeps an app's
    /// data — not the home folder, which is yours. Still a git repo of plain
    /// markdown, so nothing about how you read, grep or push it changes; only
    /// where it sits. Never inside the `.app` bundle: `build.sh` replaces that
    /// on every rebuild, which would take the library with it.
    /// `PN_LIBROOT` points the whole library somewhere else — set by the
    /// selftest (via setenv, before this is first touched) so probes that
    /// drive the real select/save path can never write into, or commit to,
    /// the actual notes repo. `getenv` rather than ProcessInfo: the selftest
    /// sets it at runtime, and ProcessInfo's snapshot cannot be trusted to see
    /// that.
    ///
    /// The `libraryRoot` default moves the notes into a folder of another
    /// repository — here, `paper-notes/` inside the website's repo, which
    /// serves the reading graph from it:
    ///   defaults write local.papernotes libraryRoot ~/Website/<site>/paper-notes
    /// The app then commits only inside that folder and never sweeps up the
    /// rest of the repo's changes (see `Git.commit`). PDFs stay in
    /// Application Support either way: see `pdfStore`.
    nonisolated static let root: URL = {
        if let raw = getenv("PN_LIBROOT"), raw.pointee != 0 {
            return URL(fileURLWithPath: String(cString: raw))
        }
        if let custom = UserDefaults.standard.string(forKey: "libraryRoot"), !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
        }
        return appSupport
    }()

    nonisolated static let appSupport: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Paper Notes")

    /// Where the library used to live.
    nonisolated private static let legacyRoot = FileManager.default
        .homeDirectoryForCurrentUser.appendingPathComponent("paper-notes")

    /// Moves the library out of the home folder, once.
    ///
    /// A move, not a copy: this is a git repo, and two clones of it with
    /// different commits would be a genuinely bad afternoon. Only ever done
    /// when the new location does not already exist.
    nonisolated static func migrateFromHome() {
        let manager = FileManager.default
        guard manager.fileExists(atPath: legacyRoot.path),
              !manager.fileExists(atPath: root.path) else { return }
        try? manager.createDirectory(at: root.deletingLastPathComponent(),
                                     withIntermediateDirectories: true)
        try? manager.moveItem(at: legacyRoot, to: root)
    }
    nonisolated static var papersDir: URL { root.appendingPathComponent("papers") }
    /// PDFs live beside the notes but are **git-ignored**. Two reasons: 269 MB of
    /// binaries would wreck a notes repo, and pushing published papers to a repo —
    /// this one is public — is a copyright problem the notes themselves are not.
    /// Always in Application Support, even when the notes live in another
    /// repository: 269 MB of PDFs do not belong in a website's working tree,
    /// and the notes refer to them by absolute path. (Under PN_LIBROOT, beside
    /// the scratch library, so a selftest never touches the real store.)
    nonisolated static var pdfStore: URL {
        (getenv("PN_LIBROOT").map { $0.pointee != 0 } ?? false ? root : appSupport)
            .appendingPathComponent("pdfs")
    }

    /// Self-contained offline HTML copies of web entries. Same rules as `pdfStore`:
    /// lives in Application Support (never in a public git notes repo), or under
    /// `PN_LIBROOT` during `--selftest`.
    nonisolated static var webStore: URL {
        (getenv("PN_LIBROOT").map { $0.pointee != 0 } ?? false ? root : appSupport)
            .appendingPathComponent("web")
    }

    /// Copies a PDF into the app's own store and returns its new path, so the note
    /// no longer depends on wherever the file happened to be downloaded to.
    /// Verifies the copy opens before reporting success — a truncated copy that
    /// still lets you delete the original would be the worst possible outcome.
    nonisolated static func adopt(_ source: URL, for id: String) -> String? {
        let fm = FileManager.default
        try? fm.createDirectory(at: pdfStore, withIntermediateDirectories: true)
        let destination = pdfStore.appendingPathComponent("\(PDFRefs.normalise(id)).pdf")

        if source.standardizedFileURL == destination.standardizedFileURL {
            return destination.path                       // already adopted
        }
        guard fm.fileExists(atPath: source.path) else { return nil }
        if fm.fileExists(atPath: destination.path) { try? fm.removeItem(at: destination) }
        do { try fm.copyItem(at: source, to: destination) } catch { return nil }

        guard let copied = PDFDocument(url: destination), copied.pageCount > 0 else {
            try? fm.removeItem(at: destination)
            return nil
        }
        return destination.path
    }

    private(set) var papers: [Paper] = []

    private init() {}

    func bootstrap() {
        Self.migrateFromHome()
        defer { TrustedAuthors.bootstrap(); ArxivFeed.bootstrap() }
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.papersDir, withIntermediateDirectories: true)

        let readme = Self.root.appendingPathComponent("README.md")
        if !fm.fileExists(atPath: readme.path) {
            try? """
            # paper-notes

            Reading notes, one markdown file per paper, written by hand.

            Each note records the claim in my own words, what actually convinced me,
            what would have to be true for it to be wrong, and — most usefully —
            what I did not understand. Frontmatter carries the arXiv id and the
            references extracted from the PDF, which is what the relation graph is
            built from.

            Managed by the PaperNotes app (`~/Developer/PaperNotes`), but the files
            are the source of truth and outlive it.
            """.write(to: readme, atomically: true, encoding: .utf8)
        }
        let ignore = Self.root.appendingPathComponent(".gitignore")
        if !fm.fileExists(atPath: ignore.path) {
            try? "pdfs/\nweb/\n.DS_Store\n".write(to: ignore, atomically: true, encoding: .utf8)
        }
        Git.ensureRepo(at: Self.root)
        reload()
    }

    func reload() {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: Self.papersDir,
                                                includingPropertiesForKeys: nil)) ?? []
        papers = urls
            .filter { $0.pathExtension == "md" }
            .compactMap { url -> Paper? in
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
                return Paper(markdown: text)
            }
            .sorted { ($0.readOn ?? .distantPast) > ($1.readOn ?? .distantPast) }
    }

    func paper(withID id: String) -> Paper? {
        let target = PDFRefs.normalise(id)
        return papers.first { PDFRefs.normalise($0.arxivID) == target }
    }

    /// Set while a batch pass is running. Writes still land on disk immediately;
    /// only the commit is deferred, so one `--rank` over 62 papers produces one
    /// commit instead of 62. Without this the reading history — which is the
    /// point of keeping notes in git — disappears under machine bookkeeping:
    /// 346 of this repo's first 355 commits were single-line field writes.
    private var batchDepth = 0
    private var batchTouched = 0

    /// Runs `body` with commits deferred, then makes one commit describing the
    /// whole pass. Nested calls collapse into the outermost one.
    func batch(_ message: (Int) -> String, _ body: () -> Void) {
        batchDepth += 1
        if batchDepth == 1 { batchTouched = 0 }
        body()
        batchDepth -= 1
        guard batchDepth == 0 else { return }
        let n = batchTouched
        batchTouched = 0
        guard n > 0 else { return }
        Git.commit(at: Self.root, message: message(n))
    }

    /// Writes the note, replacing any earlier file for the same paper whose title —
    /// and therefore filename — has since changed.
    ///
    /// `commit: false` writes the file and skips the commit — the autosave path,
    /// which fires as you type. Committing there would flood the history with
    /// keystroke bursts; the changes are committed when you leave the note, and
    /// `git add -A` sweeps anything still pending into the next commit anyway.
    ///
    /// `replacing:` names the key the paper had before, when it is being
    /// re-keyed: that key's file is removed too.
    @discardableResult
    func save(_ paper: Paper, commit: Bool = true, replacing previousID: String? = nil) -> URL {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.papersDir, withIntermediateDirectories: true)

        let target = Self.papersDir.appendingPathComponent(paper.filename)
        let ids = [paper.arxivID] + [previousID].compactMap { $0 }
        for existing in (try? fm.contentsOfDirectory(at: Self.papersDir, includingPropertiesForKeys: nil)) ?? []
        where existing != target && ids.contains(where: { Self.isFile(existing.lastPathComponent, of: $0) }) {
            try? fm.removeItem(at: existing)
        }
        try? paper.markdown.write(to: target, atomically: true, encoding: .utf8)
        reload()
        if batchDepth > 0 {
            batchTouched += 1
        } else if commit {
            Git.commit(at: Self.root, message: commitMessage(for: paper))
        }
        return target
    }

    /// Removes the note and its stored PDF. The PDF goes too — leaving a 4 MB
    /// orphan behind for every deleted paper is how a store silently fills up.
    func delete(_ paper: Paper) {
        let fm = FileManager.default
        if let match = (try? fm.contentsOfDirectory(at: Self.papersDir, includingPropertiesForKeys: nil))?
            .first(where: { Self.isFile($0.lastPathComponent, of: paper.arxivID) }) {
            try? fm.removeItem(at: match)
        }
        let stored = Self.pdfStore.appendingPathComponent("\(PDFRefs.normalise(paper.arxivID)).pdf")
        if fm.fileExists(atPath: stored.path) { try? fm.removeItem(at: stored) }
        WebArchive.remove(for: paper.arxivID)
        reload()
        if batchDepth > 0 {
            batchTouched += 1
        } else {
            Git.commit(at: Self.root, message: "remove: \(paper.title.isEmpty ? paper.arxivID : String(paper.title.prefix(60)))")
        }
    }

    /// Whether `name` is the note file for the paper keyed `id`: `<id>.md`, or
    /// `<id>--<title slug>.md` (see `Paper.slug`). Not a bare prefix test —
    /// `lesswrong-astra-and-fable` is a prefix of another post's key, and ACL's
    /// `2021.emnlp-main.7` of `…main.70`, so `hasPrefix` deleted the other
    /// paper's note whenever this one was saved or removed.
    nonisolated static func isFile(_ name: String, of id: String) -> Bool {
        name == "\(id).md" || (name.hasPrefix("\(id)--") && name.hasSuffix(".md"))
    }

    private func commitMessage(for paper: Paper) -> String {
        let name = paper.title.isEmpty ? paper.arxivID : paper.title
        return "notes: \(name.prefix(60))"
    }

    var readCount: Int { papers.filter(\.isSubstantive).count }
}

/// Thin wrapper over the git CLI. No library dependency — the CLI is already
/// installed, already authenticated through the osxkeychain helper, and behaves
/// identically to what happens when you use the repo by hand.
enum Git {
    @discardableResult
    static func run(_ args: [String], at url: URL) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        p.currentDirectoryURL = url
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    /// The top of the repository `url` is in, or nil when it is in none.
    static func toplevel(of url: URL) -> URL? {
        let r = run(["rev-parse", "--show-toplevel"], at: url)
        guard r.status == 0 else { return nil }
        return URL(fileURLWithPath: r.output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Makes the library a git repo if it is not inside one. No remote is
    /// added: pushing goes wherever the user points `origin`.
    static func ensureRepo(at url: URL) {
        // A folder inside another repository (a website's, say) belongs to that
        // repository: no nested repo of its own, and its remote is not ours.
        if let top = toplevel(of: url) {
            guard top.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path else { return }
        } else {
            run(["init", "-b", "main"], at: url)
        }
    }

    /// Commits what changed under `url`, and nothing else. Every path is
    /// limited to `.`: when the library is a folder of a larger repository,
    /// `add -A` alone stages the whole repository, and a bare `commit` takes
    /// anything already staged there — someone's half-edited web page.
    ///
    /// Returns nil when it committed or there was nothing to commit, else
    /// why not — which is also reported (see `report`). Failures used to be
    /// ignored: a held index.lock, a merge in progress or a detached HEAD
    /// left notes uncommitted with nothing said. Refuses outright while the
    /// repository is mid-merge or mid-rebase, because `add -A` there would
    /// mark a conflicted note resolved, conflict markers and all.
    @discardableResult
    static func commit(at url: URL, message: String) -> String? {
        if let why = blocker(at: url) { return report("Not committed: \(why).") }
        let add = run(["add", "-A", "--", "."], at: url)
        guard add.status == 0 else { return report("Not committed: git add failed — \(lastLine(add.output))") }
        // Nothing staged is the normal case when a note is saved unchanged.
        let status = run(["diff", "--cached", "--quiet", "--", "."], at: url)
        if status.status == 0 { return nil }
        guard status.status == 1 else {
            return report("Not committed: git diff failed — \(lastLine(status.output))")
        }
        let done = run(["commit", "-q", "-m", message, "--", "."], at: url)
        guard done.status == 0 else {
            return report("Not committed: git commit failed — \(lastLine(done.output))")
        }
        return nil
    }

    /// Why committing under `url` must not happen now, or nil.
    static func blocker(at url: URL) -> String? {
        let dir = run(["rev-parse", "--absolute-git-dir"], at: url)
        guard dir.status == 0 else { return "\(url.path) is not in a git repository" }
        let gitDir = URL(fileURLWithPath: dir.output.trimmingCharacters(in: .whitespacesAndNewlines))
        let inProgress = [("MERGE_HEAD", "a merge"), ("rebase-merge", "a rebase"),
                          ("rebase-apply", "a rebase"), ("CHERRY_PICK_HEAD", "a cherry-pick"),
                          ("REVERT_HEAD", "a revert")]
        for (name, what) in inProgress
        where FileManager.default.fileExists(atPath: gitDir.appendingPathComponent(name).path) {
            return "\(what) is in progress in the repository — finish it, then save again"
        }
        guard run(["symbolic-ref", "-q", "HEAD"], at: url).status == 0 else {
            return "HEAD is not on a branch (detached) — check out a branch, then save again"
        }
        return nil
    }

    /// Posted (on the main queue) with the failure as `object`, for the status line.
    static let commitFailed = Notification.Name("PaperNotesGitCommitFailed")

    /// Where commit failures are logged: Application Support, never the
    /// notes folder (which may be a website's working tree). Under
    /// PN_LIBROOT, beside the scratch library.
    static var failureLog: URL {
        (getenv("PN_LIBROOT").map { $0.pointee != 0 } ?? false ? Library.root : Library.appSupport)
            .appendingPathComponent("git-failures.log")
    }

    /// Logs a failure, tells the app, prints it for the CLI; returns it.
    private static func report(_ message: String) -> String {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        let log = failureLog
        try? FileManager.default.createDirectory(at: log.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: log) {
            handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close()
        } else {
            try? line.write(to: log, atomically: true, encoding: .utf8)
        }
        // The selftest's scratch library is deliberately not a repository;
        // its every save would otherwise print here.
        if getenv("PN_LIBROOT") == nil {
            FileHandle.standardError.write(Data("PaperNotes: \(message)\n".utf8))
        }
        let post = { NotificationCenter.default.post(name: commitFailed, object: message) }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
        return message
    }

    /// git's own reason: its fatal:/error: line when there is one (the
    /// index.lock message ends in advice, not the cause), else the last line.
    private static func lastLine(_ output: String) -> String {
        let lines = output.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.first { $0.hasPrefix("fatal:") || $0.hasPrefix("error:") }
            ?? lines.last ?? "no output"
    }

    static var unpushedCount: Int {
        let r = run(["rev-list", "--count", "@{u}..HEAD"], at: Library.root)
        if r.status == 0, let n = Int(r.output.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return n
        }
        // No upstream yet: everything local is unpushed.
        let all = run(["rev-list", "--count", "HEAD"], at: Library.root)
        return Int(all.output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// Returns nil on success, or a message to show.
    static func push() -> String? {
        let r = run(["push", "-u", "origin", "HEAD"], at: Library.root)
        guard r.status != 0 else { return nil }
        return r.output
            .components(separatedBy: "\n")
            .last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            ?? "push failed"
    }
}
