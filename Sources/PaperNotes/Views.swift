import SwiftUI
import UniformTypeIdentifiers

/// Two panes with a draggable divider, respecting the safe area — unlike HSplitView.
struct SplitPane<Left: View, Right: View>: View {
    @Binding var fraction: CGFloat
    @ViewBuilder let left: Left
    @ViewBuilder let right: Right

    var body: some View {
        GeometryReader { geo in
            let total = geo.size.width
            let leftWidth = max(260, min(total - 260, total * fraction))
            HStack(spacing: 0) {
                left.frame(width: leftWidth)
                Divider()
                    .overlay(Rectangle().fill(.clear).frame(width: 8).contentShape(Rectangle()))
                    .gesture(DragGesture(minimumDistance: 1)
                        .onChanged { g in
                            guard total > 0 else { return }
                            fraction = min(0.8, max(0.2, (leftWidth + g.translation.width) / total))
                        })
                    .onHover { NSCursor.resizeLeftRight.set(); if !$0 { NSCursor.arrow.set() } }
                right.frame(maxWidth: .infinity)
            }
        }
    }
}

struct ContentView: View {
    @Bindable var model: AppModel
    @State private var split: CGFloat = 0.5

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            if model.draft != nil { editor } else { placeholder }
        }
        // Give the title bar real content of its own. Without this the window title
        // sits in the same band as the note heading and reads as an overlap.
        .navigationTitle(model.draft.map { $0.title.isEmpty ? $0.arxivID : $0.title } ?? "Paper Notes")
        .navigationSubtitle(model.draft.map { d in
            [d.authors.first, d.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
        } ?? "")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { model.showingAdd = true } label: { Label("Add paper", systemImage: "plus") }
            }
            ToolbarItem {
                if model.isBusy { ProgressView().controlSize(.small) }
            }
            ToolbarItem {
                if let d = model.draft, !d.pdfPath.isEmpty {
                    Button { model.startReading(d) } label: {
                        Label("Read", systemImage: "doc.richtext")
                    }
                    .help("Open the PDF and move this window to another display")
                }
            }
        }
        .sheet(isPresented: $model.showingAdd) { AddPaperSheet(model: model) }
        .safeAreaInset(edge: .bottom) { statusBar }
        .frame(minWidth: 980, minHeight: 600)
        // Dropping a PDF straight onto the window is the same path as Finder's menu.
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in model.ingest(fileURL: url) }
                }
            }
            return true
        }
        .task { model.bootstrap() }
    }

    private var sidebar: some View {
        List(selection: Binding(get: { model.selectedID }, set: { if let v = $0 { model.select(v) } })) {
            Section("Read · \(model.papers.filter(\.isSubstantive).count) of \(model.papers.count)") {
                ForEach(model.papers) { p in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.title.isEmpty ? p.arxivID : p.title)
                            .font(.system(size: 12, weight: p.isSubstantive ? .regular : .light))
                            .foregroundStyle(p.isSubstantive ? .primary : .secondary)
                            .lineLimit(2)
                        HStack(spacing: 6) {
                            if p.verdict != .unset {
                                Text(p.verdict.label)
                                    .font(.system(size: 8, weight: .semibold))
                                    .padding(.horizontal, 4).padding(.vertical, 1)
                                    .background(Capsule().fill(.quaternary))
                            }
                            Text(p.arxivID).font(.system(size: 9).monospaced())
                            if !p.refs.isEmpty { Text("\(p.refs.count) refs").font(.system(size: 9)) }
                            if !p.pdfPath.isEmpty { Image(systemName: "doc").font(.system(size: 8)) }
                        }
                        .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                    .tag(p.arxivID)
                }
            }
        }
        .frame(minWidth: 250)
    }

    private var placeholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 30)).foregroundStyle(.tertiary)
            Text("Add a paper to begin").foregroundStyle(.secondary)
            Text("Drop a PDF here, or right-click one in Finder →\nServices → Add to Paper Notes.")
                .font(.system(size: 11)).foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var editor: some View {
        if let draft = model.draft {
            VStack(spacing: 0) {
                NoteHeader(model: model, paper: draft)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 14)
                Divider()
                // Write on the left, see it rendered on the right. Live inline
                // rendering would fight the text cursor; a split does not.
                //
                // Hand-rolled rather than HSplitView: that legacy AppKit container
                // does not honour the window's safe area, which let the editor slide
                // up under the title bar.
                SplitPane(fraction: $split) {
                    TextEditor(text: Binding(
                        get: { model.draft?.body ?? "" },
                        set: { model.draft?.body = $0 }))
                        .font(.system(size: 12.5, design: .monospaced))
                        .lineSpacing(2)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                } right: {
                    MarkdownPreview(markdown: draft.body)
                }
                Divider()
                RelatedPanel(model: model).padding(14)
            }
        }
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            Text(model.status).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if model.unpushed > 0 {
                Text("\(model.unpushed) unpushed").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            Toggle("Push to GitHub", isOn: Binding(
                get: { Prefs.pushEnabled },
                set: { Prefs.pushEnabled = $0; if $0 { model.pushIfEnabled() } }))
                .toggleStyle(.checkbox)
                .font(.system(size: 10))
            Button("Save") { model.save() }
                .keyboardShortcut("s", modifiers: .command)
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(.bar)
    }
}

private struct NoteHeader: View {
    @Bindable var model: AppModel
    let paper: Paper

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(paper.title.isEmpty ? paper.arxivID : paper.title)
                .font(.system(size: 16, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if !paper.authors.isEmpty {
                    Text(paper.authors.prefix(3).joined(separator: ", ")
                         + (paper.authors.count > 3 ? " et al." : ""))
                        .lineLimit(1)
                }
                if let y = paper.year { Text(String(y)) }
                if !paper.venue.isEmpty { Text(paper.venue).lineLimit(1) }
                Link("arXiv", destination: URL(string: "https://arxiv.org/abs/\(paper.arxivID)")!)
                Spacer()
                Picker("", selection: Binding(
                    get: { model.draft?.verdict ?? .unset },
                    set: { model.draft?.verdict = $0 })) {
                    ForEach(Verdict.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .labelsHidden()
                .frame(width: 300)
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
        }
    }
}

/// The point of the whole thing: after writing, you are shown what this connects to.
private struct RelatedPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Connected to what you've read")
                .font(.system(size: 11, weight: .medium))
            if model.related.isEmpty {
                Text("Nothing yet — the graph fills in as you add papers that cite each other.")
                    .font(.system(size: 10)).foregroundStyle(.tertiary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.related) { r in
                            Button { model.select(r.other.arxivID) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.explanation)
                                        .font(.system(size: 9, weight: .medium))
                                        .foregroundStyle(.secondary)
                                    Text(r.other.title.isEmpty ? r.other.arxivID : r.other.title)
                                        .font(.system(size: 11))
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }
                                .frame(width: 190, alignment: .leading)
                                .padding(8)
                                .background(RoundedRectangle(cornerRadius: 6).fill(.quinary))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AddPaperSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var entry = ""
    @State private var pdf: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add a paper").font(.system(size: 14, weight: .semibold))
            TextField("arXiv id or URL — e.g. 2510.23966", text: $entry)
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 8) {
                Button("Choose PDF…") { pick() }
                if let pdf {
                    Text(pdf.lastPathComponent).font(.system(size: 10)).lineLimit(1)
                        .foregroundStyle(.secondary)
                }
            }
            Text("A PDF is what gives you citation edges — the free APIs return no references for recent preprints. It also opens for reading straight away.")
                .font(.system(size: 9)).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Add") {
                    let e = entry, p = pdf
                    Task { await model.add(idOrURL: e.isEmpty ? (p?.lastPathComponent ?? "") : e, pdf: p) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(entry.isEmpty && pdf == nil)
            }
        }
        .padding(18)
        .frame(width: 440)
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType.pdf]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK { pdf = panel.url }
    }
}
