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

    /// First page or so of a PDF — enough for a judge to see the abstract and claims
    /// without pushing a 50-page paper through the CLI.
    static func excerpt(of path: String, pages: Int = 6, limit: Int = 24_000) -> String {
        guard !path.isEmpty else { return "" }
        let text = PDFRefs.text(of: URL(fileURLWithPath: path), pages: pages)
        return String(text.prefix(limit))
    }
}
