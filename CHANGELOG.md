# Changelog

All releases of PaperNotes. Versions follow semver; each is a git tag and a GitHub release.

## 1.9.1 — 2026-12-17

- Fixed offline web archives missing videos, animations, and interactive illustrations:
  - Inlines `<video>` / `<audio>` / `<source>` and video `poster` images as `data:` URIs (up to 30 MB per asset).
  - Preserves self-contained interactive/animated scripts (such as 3D `<canvas>` animations, SVG draw-on charts, and Distill interactive tabs) by inlining non-tracking `<script src>` as `data:text/javascript;base64,…` while keeping `defer` and `onload` intact.
  - Scrolls through the full page in the offscreen capture view before serializing SPAs and static blogs so `IntersectionObserver`, lazy images, and reveal animations render completely.
  - Fixes entity-quoted CSS `url(&quot;…&quot;)` icons (extracting individual `#fragment` icons from SVG stacks) and embeds external SVG `<use>` sprites locally.

## 1.9.0 — 2026-12-17

- Web pages are now archived as self-contained offline HTML files (inlining styles, fonts, images, canvases and Shadow DOM) and can be opened locally in your default browser via Read, ⌘⇧R, the header link, or the sidebar menu — including `--archive-web` to backfill older web entries.
- Removed the automatic window move to another display when opening a PDF.
- Paper titles in the note header (and grade sheet) can now be highlighted and copied.
- Fixed: scrolling in the notes window no longer zooms the Citation Graph window in the background.
- Fixed: clicking an external link in the markdown preview now opens it in your browser instead of navigating the preview pane away, and the preview recovers automatically if WebKit's content process terminates.
- Fixed: sidebar selection stays in sync when switching papers from Related Papers, the Citation Graph, adding, or deleting.
- Fixed: dragging in a human-named PDF now extracts its arXiv id from the filename or page-1 banner instead of creating a non-arXiv key.
- Fixed: query-addressed blog URLs (such as `/?p=…`) no longer collide on the same key, and numeric/hex HTML entities decode cleanly in titles.
- Fixed: starring a paper no longer overwrites concurrent queue or project edits, deleting a queued paper keeps queue positions dense, closing and reopening the main window no longer duplicates the push timer, and the Add Paper sheet supports Return to submit with inline progress and error messages.

## 1.8.3 — 2026-12-06

- A new library no longer gets a git remote added for it; pushing goes wherever you point `origin`.
- README and changelog no longer carry personal details.

## 1.8.2 — 2026-12-01

- ⌘S no longer reverts a rank, queue position or project tag that changed after the note was opened.
- `--appraise` no longer overwrites notes, queue positions or tags edited while it was running.

## 1.8.1 — 2026-12-01

- Fixed: saving or deleting a paper could delete another paper's note when one key was a prefix of the other (e.g. ACL `2021.emnlp-main.7` and `…main.70`).
- Fixed: "Rank Library by Interest" and `--rank` no longer undo note edits, queue changes or project tags made while the ranking was running; only the band and rank change.
- Fixed: two notes with the same id no longer crash the reading queue, the graph or the website export.
- Fixed: grading and `--appraise` find the stored PDF when a note's PDF path is out of date, and "No PDF text available" is no longer saved as a grade.
- Fixed: a line break inside an author, tag or other field can no longer add or break fields in a note's frontmatter.
- Fixed: a commit that fails (a held `index.lock`, a merge or rebase in progress, a detached HEAD) is now shown in the status line and logged instead of silently skipped, and the app no longer commits into a repository mid-merge.
- Fixed: Push Now, the push toggle and the timer no longer start overlapping pushes.
- README: says plainly that pushing publishes the notes in full on the public website.

## 1.8.0 — 2026-12-01

- The notes can live in a folder of another repository (for example a website's repo, which can then serve the reading graph itself). The app commits only that folder.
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
