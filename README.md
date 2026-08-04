# Paper Notes

Reading notes for papers, with a citation graph as the spine. Notes are markdown in
a git repo you own (`~/paper-notes` → `github.com/narutatsuri/paper-notes`); the app
is a lens over those files, never their owner.

Built 2026-08-04.

## Why this shape

The problem was not capture. Capture had already been built three times:

- **Zotero** — 306 papers, 49 notes, then abandoned. Items added per month:
  `2025-12: 179 → 2026-01: 51 → 02: 38 → 03: 12 → 04: 26 → nothing after 13 April.`
- **Obsidian** — a vault registered in December, dormant.
- An **AI summary pipeline** — a careful rubric (GOLD/SOLID/MIXED/THIN/GARBAGE,
  "if a value is not in the paper write *not reported*") that produced 80 summaries
  for 88 papers, and works.

306 captured papers, and still "I forget I even read it." **What was missing was
anything that brings a paper back.** So the design centres on the relation graph: a
reason to return, which grows as you read. Capture tools decay because nothing there
ever gets denser.

The summaries stay useful for triage — deciding what to read. They are deliberately
not the note.

## The citation graph, and why it comes from PDFs

A connectedpapers-style graph needs reference lists. The free APIs do not have them
for the papers actually being read:

| Paper | OpenAlex `referenced_works` |
|---|---|
| GPT-3 (2020) | 127 |
| Geometry of Truth (2023) | **0** |
| `2412.04984` (Dec 2024) | **0** |
| `2510.23966` (Oct 2025) | **0** |

Reference lists exist only for older published work; every recent arXiv preprint
returns nothing. Semantic Scholar *does* index preprint references but rate-limits
unauthenticated callers (`429`).

So references are extracted from the PDFs, via PDFKit, with no dependency and no API.
Measured over 82 AI-safety PDFs: **median 19 references per paper, zero papers
yielding none, 1,911 edges total.**

One trap worth recording: matching only the literal `arXiv:` form finds a small
fraction of citations, because many papers cite by URL. The pattern must also accept
`arxiv.org/abs/…` and `arxiv.org/pdf/…`. That single fix took median references from
1 to 19.

OpenAlex is still used, but **for metadata only** — title, authors, year, venue —
which it returns reliably even when references are empty.

## Edges

| Kind | Meaning | Weight |
|---|---|---|
| `cites` / `citedBy` | one paper's bibliography contains the other | 1.0 |
| `coupling` | shared references — the connectedpapers signal | 0.7 × saturating |
| `topical` | title term overlap, minus field-wide stopwords | 0.3 × saturating |

Coupling saturates at 12 shared references rather than scaling linearly: 40 shared
refs is not four times more meaningful than 10, it mostly means both bibliographies
are long. Each pair of papers yields one relation — the strongest reason wins — so
the panel reads as a list of papers, not a list of reasons.

## The note

Five prompts, chosen because a summary structurally cannot answer them for you:
the claim **in your own words**, what evidence actually convinced you, what would
have to be true for it to be wrong, **what you did not understand**, and free
connections. The fourth is the one worth having — confusion is where the next paper
comes from — and it is the field no summarizer will ever write.

Verdicts reuse the GOLD/SOLID/MIXED/THIN/GARBAGE scale from the existing summary
rubric, so the two systems share a vocabulary instead of inventing a second scale.

## Files

| File | Role |
|---|---|
| `Paper.swift` | the model and its markdown round-trip |
| `PDFRefs.swift` | citation extraction via PDFKit; id normalisation |
| `Relations.swift` | edge kinds, scoring, whole-library graph |
| `Library.swift` | the git working tree, plus a thin git CLI wrapper |
| `Metadata.swift` | OpenAlex lookup — metadata only, deliberately not references |
| `SelfTest.swift` | `--selftest` |

## Git

Commit per note (instant, never fails); push on a 120-second timer (needs the
network, should not sit between you and the next thought). Auth is the `osxkeychain`
helper over HTTPS, the same path the existing website repo uses — the SSH key on this
machine is rejected by GitHub and is not involved.

**Pushing is off by default.** The notes record what you did not understand and
candid verdicts on other people's work. Publishing that is a decision to make
deliberately, so the toggle sits in the status bar and starts off.

## Self-test

```sh
"/Applications/Paper Notes.app/Contents/MacOS/PaperNotes" --selftest
```

Covers the markdown round-trip (a lossy one would silently eat notes) and builds a
real graph from the PDFs in `~/Downloads/ai_safety_papers`, asserting that references
are extracted, that the graph is non-empty, that it is **not a star** (which would
mean the scoring collapsed onto one hub), and that direct citations exist. It writes
nothing. Last run: 30/30 papers with references, 52 edges, 26/30 connected, 88 direct
citations.

## Not built yet

- **The visual graph.** Relations surface as a ranked list beside the note. A
  force-directed view over the whole library is the obvious next step.
- **Resurfacing.** The graph is the substrate for "you read this before, and it
  connects" — currently shown only at save time, not brought back later.
- **Backlog import.** 88 + 37 PDFs and 306 Zotero items are untouched by design;
  the loop should prove itself on new reading first.
