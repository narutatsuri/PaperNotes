# Changelog

All releases of PaperNotes. Versions follow semver; each is a git tag and a GitHub release.

## 1.8.0 — 2026-12-01

- The notes can live in a folder of another repository; here they are in the website's repo, which now serves the reading graph from itself. The app commits only that folder.
- PDFs stay in Application Support wherever the notes live.

## 1.7.1 — 2026-12-01

- Fixed: "Recently added" now lists papers in the order they were added. It sorted by read date, which had no time of day, was cleared when a paper was queued, and changed when a note was first written.
- Existing papers get their add time from the notes history.
- New: `--added [n]` prints the library in that order from the command line.

## 1.7.0 — 2026-09-23

- Paper Notes: autosave, projects, blog posts, website graph export

## 1.6.0 — 2026-08-11

- Archaic-aware rank/search/recommendations, non-arXiv keys, queue-vs-read repair, stderr drain
- Graph: dictionary lookup instead of a linear scan per node per frame

## 1.5.0 — 2026-08-10

- Paper Notes: archived papers, publication order, citation counts

## 1.4.0 — 2026-08-08

- Two more sources, and recency as a first-class factor

## 1.3.0 — 2026-08-07

- Search the sidebar, including what you wrote
- Fix the Dock icon sometimes not bringing the notes window back

## 1.2.0 — 2026-08-06

- A reading queue, because "read this next" is a list

## 1.1.0 — 2026-08-05

- Fix the editor being pushed off the top, and add offscreen snapshots
- Make the editor pane accept the height it is given
- Stop the layout moving when the selection changes
- Rebuild the graph in the Connected Papers idiom
- Make the graph live: physics, pan and zoom
- Contain the graph on drag, and make distance mean similarity
- Fix the pan accelerating off-screen
- Batch import a real library, and stop labels colliding
- Store PDFs in the app's own location
- Recommender, note grader, starring, sorting, delete; arXiv metadata
- Surface the judge: Grade button, recommendations window, visible star
- Claude appraises each paper on how interesting the idea is
- Rank papers against each other, because grading them alone does not work
- Follow authors, so the recommender can see past your own bibliographies
- Say where recommendations came from in the written file too
- Answer the questions in the note, not just grade around them
- A grade you can read, generated once per note
- One commit per pass, not per paper

## 1.0.0 — 2026-08-04

- Paper reading notes with a citation-graph spine
- Finder entry point, PDF-beside-notes reading, live markdown + math
- Correct the self-test section, stale after the assertion rewrite
- Single window, and a split pane that respects the safe area
- Add the citation graph window, and fix the panel/graph disagreement
