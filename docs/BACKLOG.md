# MacClipboard Backlog

Goal: make MacClipboard the best clipboard manager app for macOS. Every task here should improve reliability, speed, privacy, usability, or maintainability.

Move completed items to `BACKLOG_ARCHIVE.md` with the completion date and a short note about what changed.

Priorities: P0 is correctness, data loss, security or privacy, crashes and broken core workflows;
P1 is important usability, reliability, maintainability, performance and missing tests; P2 is
polish, cleanup and docs. Within a level the entries are in the order to do them. An entry with a
"Decision needed" bullet waits for the owner on that point. File and line references are as of
`beb994f` (0.1.30).

Verify with `make test`, whose stores all live in temporary folders, and by hand on the dev copy
that `./run.sh` installs.
Never against the installed release copy or its history. A check that needs the dev copy's popover
or preview is the owner's to do by hand, and a job lists it in its report: a job never screenshots
or reads the clipboard history (the umbrella's `CLAUDE.md`).

Two principles from the 2026-08-09 triage still decide most calls:

- **Privacy is the product.** MacClipboard's claim is that a history of everything you copy stays
  on your own Mac. Anything that weakens that (sync, broad exports) has to earn its place; anything
  that strengthens it (exclusions, honouring concealed clips, not writing to disk) goes near the
  front even when it is small.
- **A menu bar app pays for every pixel of UI.** Features that need a new mode, a new pane, or a
  new mental model were either cut down to a single action on an item the user already has selected
  or moved to `FOLLOWUPS.md`.

Tasks numbered before this format are still cited by number in `FOLLOWUPS.md`,
`BACKLOG_ARCHIVE.md` and a code comment: 1 the store test seam, 2 the unsigned DMG, 4 pausing
capture, 5 capture exclusions, 6 deleting what saving off leaves behind, 7 a configurable hotkey and
8 keeping formatting (done 2026-08-09); 9 merging a selection, 10 splitting a clip, 11 colour
swatches, 12 reading the text in an image, 13 the light and dark override, 14 the source app and
15 the polling interval (done 2026-08-10); 3 orphaned image files (done 2026-12-06). What that
triage declined (iCloud sync, a paste stack, tags, full history import and export) is in
`FOLLOWUPS.md` with the reasons.

## Priority Tasks

### P2 - A captured image's digest is still made on the main thread

- Area: `ClipboardMonitor.record` and `addToHistory`, `ClipboardHistoryMerger`, `ClipboardImageMemo`.
- Evidence: since 2026-12-06 an image item digests its image once per instance (`ClipboardImageMemo`),
  where a capture used to render up to twenty. The digest is still made on the main thread the first
  time the merger compares it: once for a new capture that has an image of the same size among the
  ten newest, and once for each image loaded at launch or reloaded from the store, as
  `tiffRepresentation` plus SHA-256 over the uncompressed bitmap (about 60 MB for a full-screen
  Retina screenshot). Precomputing it on the load threads is unsafe, since an `NSImage` must not be
  used from two threads at once (see `ImageTextRecognition`). It would also hold the history back at
  launch. The new capture's image is created on the main thread from the pasteboard. Filed rather
  than fixed: not small, because it needs an asynchronous capture path for images.
- Acceptance criteria: no image is encoded or hashed on the main thread during a capture; captures
  stay in order; the dedup outcome is unchanged.
- Verification: `make test`; on the dev copy, copy several full-screen screenshots in a row and check
  the main thread in Instruments' Time Profiler.
