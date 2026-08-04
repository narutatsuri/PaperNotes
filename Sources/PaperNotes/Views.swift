import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var model: AppModel

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            if model.draft != nil { editor } else { placeholder }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { model.showingAdd = true } label: { Label("Add paper", systemImage: "plus") }
            }
            ToolbarItem {
                if model.isBusy { ProgressView().controlSize(.small) }
            }
        }
        .sheet(isPresented: $model.showingAdd) { AddPaperSheet(model: model) }
        .safeAreaInset(edge: .bottom) { statusBar }
        .frame(minWidth: 900, minHeight: 560)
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
                            if !p.refs.isEmpty {
                                Text("\(p.refs.count) refs").font(.system(size: 9))
                            }
                        }
                        .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                    .tag(p.arxivID)
                }
            }
        }
        .frame(minWidth: 260)
    }

    private var placeholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 30)).foregroundStyle(.tertiary)
            Text("Add a paper to begin").foregroundStyle(.secondary)
            Text("Drop a PDF or paste an arXiv id.")
                .font(.system(size: 11)).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var editor: some View {
        if let draft = model.draft {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    NoteHeader(model: model, paper: draft)
                    Prompt(title: "Claim, in my words",
                           hint: "The argument as you'd tell a colleague — not the abstract.",
                           text: Binding(get: { model.draft?.claim ?? "" },
                                         set: { model.draft?.claim = $0 }), minHeight: 90)
                    Prompt(title: "Evidence — what convinced me, or didn't",
                           hint: "Which result carries the claim? Sample size, baselines, seeds.",
                           text: Binding(get: { model.draft?.evidence ?? "" },
                                         set: { model.draft?.evidence = $0 }), minHeight: 80)
                    Prompt(title: "This would be wrong if",
                           hint: "The assumption the whole thing rests on.",
                           text: Binding(get: { model.draft?.wrongIf ?? "" },
                                         set: { model.draft?.wrongIf = $0 }), minHeight: 60)
                    Prompt(title: "What I didn't understand",
                           hint: "The most useful field here. Confusion is where the next paper comes from.",
                           text: Binding(get: { model.draft?.confusions ?? "" },
                                         set: { model.draft?.confusions = $0 }), minHeight: 70)
                    RelatedPanel(model: model)
                }
                .padding(20)
            }
        }
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            Text(model.status).font(.system(size: 10)).foregroundStyle(.secondary)
            Spacer()
            if model.unpushed > 0 {
                Text("\(model.unpushed) unpushed")
                    .font(.system(size: 10)).foregroundStyle(.tertiary)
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
        VStack(alignment: .leading, spacing: 5) {
            Text(paper.title.isEmpty ? paper.arxivID : paper.title)
                .font(.system(size: 17, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if !paper.authors.isEmpty {
                    Text(paper.authors.prefix(3).joined(separator: ", ")
                         + (paper.authors.count > 3 ? " et al." : ""))
                }
                if let y = paper.year { Text(String(y)) }
                if !paper.venue.isEmpty { Text(paper.venue) }
                Link("arXiv", destination: URL(string: "https://arxiv.org/abs/\(paper.arxivID)")!)
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)

            Picker("Verdict", selection: Binding(
                get: { model.draft?.verdict ?? .unset },
                set: { model.draft?.verdict = $0 })) {
                ForEach(Verdict.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .labelsHidden()
        }
    }
}

private struct Prompt: View {
    let title: String
    let hint: String
    @Binding var text: String
    var minHeight: CGFloat = 70

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 12, weight: .medium))
            Text(hint).font(.system(size: 9)).foregroundStyle(.tertiary)
            TextEditor(text: $text)
                .font(.system(size: 12))
                .frame(minHeight: minHeight)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(.quinary))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary, lineWidth: 0.5))
        }
    }
}

/// The point of the whole thing: after writing, you are shown what this connects to.
private struct RelatedPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Connected to what you've read")
                .font(.system(size: 12, weight: .medium))
            if model.related.isEmpty {
                Text("Nothing yet — the graph fills in as you add papers that cite each other.")
                    .font(.system(size: 10)).foregroundStyle(.tertiary)
            } else {
                ForEach(model.related) { r in
                    Button { model.select(r.other.arxivID) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(r.explanation)
                                .font(.system(size: 9, weight: .medium))
                                .padding(.horizontal, 5).padding(.vertical, 1.5)
                                .background(Capsule().fill(.quaternary))
                            Text(r.other.title.isEmpty ? r.other.arxivID : r.other.title)
                                .font(.system(size: 11))
                                .lineLimit(1)
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quinary))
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
            Text("A PDF is what gives you citation edges — the free APIs return no references for recent preprints.")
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
        .frame(width: 430)
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType.pdf]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK { pdf = panel.url }
    }
}
