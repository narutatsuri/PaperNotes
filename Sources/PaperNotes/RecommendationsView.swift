import SwiftUI

struct RecommendCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("What to Read Next") { openWindow(id: WindowID.recommend) }
            .keyboardShortcut("j", modifiers: .command)
    }
}

/// What to read next. Its own window, like the graph — with three displays it can
/// sit beside the notes rather than replacing them.
struct RecommendationsView: View {
    @Bindable var model: AppModel
    /// ImageRenderer draws a ScrollView's content as blank space, so the only way to
    /// see these rows without a screen is to render them unwrapped. Snapshots pass
    /// false; the app never does.
    var scrolls = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if model.isRecommending && model.recommendations.isEmpty {
                progress
            } else if model.recommendations.isEmpty {
                empty
            } else {
                if model.isRecommending { banner }
                list
            }
        }
        .frame(minWidth: 520, minHeight: 420)
        .task { if model.recommendations.isEmpty && !model.isRecommending { model.loadRecommendations() } }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Recommended reading").font(.system(size: 15, weight: .semibold))
                Text("New work by the people you follow, and papers your library keeps citing."
                     + (model.papers.contains(where: \.starred)
                        ? " Starred papers count treble."
                        : " Star papers to weight them treble."))
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Authors…") { model.editTrustedAuthors() }
                .controlSize(.small)
                .help("Edit the list of people whose new work you want to hear about")
            Button {
                model.loadRecommendations()
            } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                .controlSize(.small)
                .disabled(model.isRecommending)
            Button("Ask the judge") { model.judgeRecommendations() }
                .controlSize(.small)
                .disabled(model.isRecommending || model.recommendations.isEmpty)
                .help("Weighs each candidate against what you have already read. Takes a few minutes.")
        }
        .padding(14)
    }

    /// Judging runs down the list one at a time; the results that have landed stay
    /// readable while the rest come in.
    private var banner: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).scaleEffect(0.7)
            Text(model.recommendProgress).font(.system(size: 10)).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 14).padding(.vertical, 5)
        .background(.quaternary.opacity(0.4))
    }

    private var progress: some View {
        VStack(spacing: 8) {
            ProgressView()
            Text(model.recommendProgress).font(.system(size: 11)).foregroundStyle(.secondary)
            Text("The judge reads each candidate against your library; this takes a minute.")
                .font(.system(size: 10)).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Text("Nothing to recommend yet").foregroundStyle(.secondary)
            Text("Import more papers — suggestions come from what their bibliographies\nkeep pointing at.")
                .font(.system(size: 11)).foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var list: some View {
        if scrolls {
            ScrollView { rows }
        } else {
            rows
            Spacer(minLength: 0)
        }
    }

    // VStack, not LazyVStack: the list is capped at a dozen rows, so laziness buys
    // nothing here and costs the ability to render it offscreen.
    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(model.recommendations, id: \.arxivID) { c in
                row(c)
                Divider()
            }
        }
    }

    private func row(_ c: Recommender.Candidate) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    if !c.verdict.isEmpty {
                        Text(c.verdict)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(colour(c.verdict)))
                    }
                    Text(c.title.isEmpty ? "arXiv:\(c.arxivID)" : c.title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(2)
                }
                HStack(spacing: 8) {
                    if !c.authors.isEmpty {
                        Text(c.authors.prefix(3).joined(separator: ", ")
                             + (c.authors.count > 3 ? " et al." : "")).lineLimit(1)
                    }
                    if let y = c.year { Text(String(y)) }
                    if case .author(let name) = c.source {
                        Label(name, systemImage: "person.fill.checkmark")
                            .fontWeight(.medium)
                            .foregroundStyle(Color(hex: 0x2A78D6))
                    } else {
                        Text("cited by \(c.citedByYours.count) of yours").fontWeight(.medium)
                    }
                    if c.citations > 0 { Text("· \(c.citations) citations") }
                }
                .font(.system(size: 10)).foregroundStyle(.secondary)
                if !c.reason.isEmpty {
                    Text(c.reason).font(.system(size: 10)).foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            VStack(spacing: 5) {
                Button("Add") { model.addRecommendation(c) }
                    .controlSize(.small)
                Link("arXiv", destination: URL(string: "https://arxiv.org/abs/\(c.arxivID)")!)
                    .font(.system(size: 10))
                Button("Not for me") { model.dismissRecommendation(c) }
                    .buttonStyle(.link)
                    .font(.system(size: 9))
                    .help("Recorded in not-interested.txt so it stops coming back")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    /// The verdict scale is a judgement of state, so it uses the reserved status
    /// colours rather than borrowing from the graph's year ramp.
    private func colour(_ verdict: String) -> Color {
        switch verdict {
        case "ESSENTIAL": return Color(hex: 0x0CA30C)
        case "USEFUL": return Color(hex: 0x2A78D6)
        case "MARGINAL": return Color(hex: 0xEC835A)
        case "SKIP": return Color(hex: 0x898781)
        default: return Color(hex: 0x898781)
        }
    }
}

/// The grading result. A sheet rather than a pane: you read it once, act on it, and
/// go back to the note.
struct GradeSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("How your note holds up")
                .font(.system(size: 14, weight: .semibold))
            Text("Graded against the paper itself — what you missed, and what you may have overstated.")
                .font(.system(size: 10)).foregroundStyle(.secondary)
            Divider()
            ScrollView {
                Text(model.gradeResult ?? "")
                    .font(.system(size: 12))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: 240)
            HStack {
                Spacer()
                Button("Done") { model.gradeResult = nil; dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 560)
    }
}
