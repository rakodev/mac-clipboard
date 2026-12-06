# MacClipboard Backlog

Goal: make MacClipboard the best clipboard manager app for macOS. Every task here should improve reliability, speed, privacy, usability, or maintainability.

Move completed items to `BACKLOG_ARCHIVE.md` with the completion date and a short note about what changed.

Priorities: P0 is correctness, data loss, security or privacy, crashes and broken core workflows;
P1 is important usability, reliability, maintainability, performance and missing tests; P2 is
polish, cleanup and docs. Within a level the entries are in the order to do them. An entry with a
"Decision needed" bullet waits for the owner on that point. File and line references are as of
`beb994f` (0.1.30).

Verify with `xcodebuild test -project MacClipboard.xcodeproj -scheme MacClipboard -destination 'platform=macOS'`,
whose stores all live in temporary folders, and by hand on the dev copy that `./run.sh` installs.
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

### P1 - Slim CLAUDE.md to 3,000 words and tidy the dev tooling

- Area: `CLAUDE.md`, `docs/`, `Makefile`, the dev scripts, `.github/copilot-instructions.md`, two
  stray files.
- Evidence:
  - CLAUDE.md has 10,593 words against a 3,000-word budget (2026-12-06): a ~200-line manual
    checklist, release narratives (the bundle id history, the 0.1.13 and 0.1.22 signing stories), a
    shortcut table repeated in README and in the app. Wrong: the file tree misses two files.
  - There is no `make test`; `dev-build.sh` duplicates `make dev`; `build-dev.sh` says an ad hoc
    build keeps Accessibility (4, 44) and leaves a loose `.app`; `run.sh` takes the first matching
    DerivedData folder (76-91), the wrong one beside a worktree; `make clean` targets a folder
    nothing writes (Makefile:20-24).
  - `.github/copilot-instructions.md` is stale (0.5 s polling, 50 items, "no disk writes");
    `MacClipboard/ClipboardManager.entitlements` is unreferenced and malformed;
    `ClipboardData.xcdatamodeld/Contents` is a stale copy of the first model.
- Acceptance criteria:
  - `wc -w CLAUDE.md` is at most 3,000, each rule stated once; checklists move to
    `docs/RELEASE_SMOKE_TEST.md` and narratives to `docs/DEVELOPMENT.md`.
  - `make test` runs `xcodebuild test -project MacClipboard.xcodeproj -scheme MacClipboard -destination 'platform=macOS'`
    and is the documented default; the two duplicate scripts, copilot-instructions and the two
    strays are deleted; `run.sh` uses its own `-derivedDataPath`.
- Verification: `wc -w CLAUDE.md`; `make test`; `./run.sh` still installs and starts the dev copy.

### P1 - Release script: never publish an un-notarized build or a broken cask

- Status: In progress (claude-64, 2026-12-06)
- Area: `build.sh` in release mode, and the Homebrew tap commit it pushes.
- Evidence:
  - Missing notarization credentials only warn, even in release mode, and the run goes on to tag,
    publish and update the cask (build.sh:311-319, 598-662).
  - `pipefail` is not set, so a missing DMG (a missing or failing create-dmg only warns, :525-531)
    gives an empty `DMG_SHA256`, which is written into the cask and pushed (:644-654), breaking
    every `brew upgrade`.
  - The bump is committed and pushed before the build (:245-261): a failed build leaves it untagged
    and the rerun bumps again, as in `ca8c9f3`/`0540989` (0.1.22) and `27945a2`/`8e76a8a` (0.1.26).
  - Uncommitted changes are committed with `git add -A` after one prompt (:142-161).
  - `find … -type f -name "*.framework"` can never match a framework bundle (:380-381).
- Acceptance criteria:
  - Release mode stops before any commit, tag or push when credentials, create-dmg, gh or fzf are
    missing, or when the tree has uncommitted changes.
  - `set -o pipefail`, and the cask is edited only with the sha of a DMG that exists.
  - The bump is written before the build but committed, tagged and pushed only after a notarized
    build, so a failed run leaves no commit behind.
- Verification: `bash -n build.sh` and a read-through of every failure path; the owner's next
  release is the end-to-end check. No release is cut to test this.

### P1 - Update silently and mandatorily with Sparkle, as MacStats does

- Status: In progress (claude-64, 2026-12-06)
- Area: `UpdateService.swift` (`UpdateService`, `UpdateChecker`, `ReleaseVersion`), the badge, menu
  item and alert in `MenuBarController.swift`, `updateAvailableBanner` in `ContentView.swift`,
  `updateStatusControl` and the automatic-check toggle in `SettingsView.swift`, the update keys in
  `UserPreferences.swift`, `build.sh`, the cask, and the "An Update Is Announced, Never Imposed"
  section of `CLAUDE.md`.
- Decision (owner, 2026-12-05): MacClipboard updates the way MacStats does from 0.2.0: Sparkle 2,
  mandatory and silent, with no prompt, badge, banner, menu item or setting, and no off switch. This
  reverses the four rules in that `CLAUDE.md` section, including "the automatic check is switchable
  off" and "nothing is downloaded or installed automatically".
- Evidence: today a release only reaches users who notice the badge or banner and then run
  `brew upgrade` or download a DMG, so fixes such as the P0s above wait on each user. MacStats
  shipped the pattern on 2026-12-05 (its `BACKLOG_ARCHIVE.md`, "Silent, mandatory updates through
  Sparkle 2"); port it rather than designing again: `MacStats/SoftwareUpdater.swift`, the partial
  `MacStats/Info.plist` with the `SU*` keys, and the Sparkle steps in mac-stats' `build.sh` (tool
  lookup and key check in preflight, nested-signature check, `sign_update` and `--verify`,
  `appcast.xml` as a release asset, `-packageAuthorizationProvider netrc`).
- Traps specific to MacClipboard:
  - The release ZIP is made with `zip -r` (build.sh:450, :456), which turns Sparkle.framework's
    symlinks into copies and fails `codesign --verify --strict`. Make it with
    `ditto -c -k --sequesterRsrc --keepParent` from the stapled app, as mac-stats now does.
  - The DMG's own sign, notarize, staple order (`CLAUDE.md`, Entitlements) stays as it is; Sparkle
    signs the ZIP only.
  - The Accessibility grant: Sparkle replaces the bundle while the app is quit and relaunches it, so
    the pinned designated requirement keeps the grant valid. Check that
    `PermissionManager.Diagnosis.updatedInPlace` cannot misfire, and that `SoftwareUpdater`'s
    about-to-install callback stops the 5 s in-place-update poll so the two relaunch paths cannot
    overlap.
  - Privacy copy: the update check stops being switchable, so the README and `CLAUDE.md` must stop
    calling it optional and say exactly what the request carries (Sparkle's appcast fetch; no
    system profile).
  - The EdDSA key: reuse the one in the login keychain that MacStats signs with (one key to back up;
    `sign_update` already has keychain access), or a separate one with `generate_keys --account`.
    Recommend reuse.
  - The cask keeps no `auto_updates` in the first Sparkle release, so a plain `brew upgrade` still
    reaches older installs; it gets `auto_updates true` in the release after that.
- Acceptance criteria:
  - A release build checks daily, downloads, installs and relaunches with no UI; dev builds, the
    `.debug` build and the test host never start the updater.
  - `UpdateChecker`'s badge, banner, Settings row and toggle, the "Check for Updates" alert, and
    their preference keys are removed, along with their tests and checklist entries.
  - `build.sh release` signs the ZIP and publishes `appcast.xml`, and refuses to start without
    Sparkle's tools or with a key that does not match `SUPublicEDKey`.
- Verification: tests that the test host carries the feed URL and key and does not start the
  updater; the Debug product embeds Sparkle.framework; the release's published feed verifies with
  `sign_update --verify`; the first release after this one reaches an installed copy by itself.

### P1 - Pasting: "Copy ⏎" does not paste, ⌘K on Dvorak, a blind paste after the timeout

- Area: the preview's buttons in `ContentView`; `MenuBarController.schedulePasteAfterActivation`
  and `simulatePasteKeypress`.
- Evidence:
  - "Copy ⏎" in the preview copies and goes back to the previous app without pasting
    (ContentView.swift:645-648, 2401), while ⏎ (:1926-1938) and the "Plain ⇧⏎" button beside it
    (:649-651, 2478) paste.
  - The paste posts virtual key 0x09 with ⌘ (MenuBarController.swift:720-723). A key code is a
    position, so on plain Dvorak the app receives ⌘K. `GlobalHotkeyKey.layoutCharacter`
    (GlobalHotkey.swift:190-227) already reads characters from the current layout.
  - With no previous app, or one still not active after 2 s, ⌘V goes to whatever is in front
    (MenuBarController.swift:680-699), which can put a hidden item into the wrong window.
- Decision needed: should "Copy ⏎" (a) paste and read "Paste ⏎", like the two keys beside it, or
  (b) stay copy-only without the ⏎? Recommendation: (a).
- Acceptance criteria:
  - The decision is in.
  - ⌘V uses the key that types "v" with ⌘ held in the current layout, so "Dvorak - QWERTY ⌘" still
    works, falling back to 0x09; the lookup has a unit test.
  - With no previous app, or on the timeout, nothing is pasted and the item stays on the clipboard.
- Verification: `xcodebuild test -project MacClipboard.xcodeproj -scheme MacClipboard -destination 'platform=macOS'`;
  on the dev copy, paste into TextEdit with the US, Dvorak and "Dvorak - QWERTY ⌘" layouts.

### P1 - Small popover and Settings bugs

- Area: `ClipboardItemRow` and `ClipboardCompactPreviewView` in `ContentView.swift`; `SettingsView`.
- Evidence, one fix each:
  - The row star is hidden with `.opacity(0)` (ContentView.swift:3191-3197) but still takes clicks,
    so a click near a row's right edge stars it instead of selecting it.
  - The image zoom badge is a white glyph on `Color.primary.opacity(0.7)` (:2648-2652), near white
    in dark mode, so the badge vanishes there.
  - The storage slider runs 10 to 10,000 MB in steps of 100 (SettingsView.swift:182-189); its stops
    are 10, 110 … 9,910, so once moved it cannot return to the 1,000 MB default or reach 10 GB.
  - The image size line prints `NSImage.size`, which is in points, as "px"
    (ContentView.swift:2559-2566), halving a Retina screenshot.
- Acceptance criteria: each fixed; the slider's stops include its default and both ends; the size
  comes from the bitmap's pixel dimensions.
- Verification: `xcodebuild test -project MacClipboard.xcodeproj -scheme MacClipboard -destination 'platform=macOS'`;
  on the dev copy, in light and dark, click a row's right edge, check an image's badge and size, and
  move the storage slider to both ends and back to 1 GB.

### P1 - Core Data stack: purge persistent history

- Area: `PersistenceManager` setup and maintenance.
- Evidence: persistent history tracking and remote-change notifications are on (`configure`, under
  a comment calling them "external binary storage"); nothing reads either and history is never
  purged, so its tables grow with every save, delete and paste. `getStorageSize()` counts them, so
  storage-pressure eviction deletes images to pay for them. Switching tracking off would open
  existing stores read-only, so purge it instead. (The stack being built twice from two queues,
  the other half of this item, was fixed with the P0s on 2026-12-06.)
- Acceptance criteria:
  - Maintenance purges history older than a day
    (`NSPersistentHistoryChangeRequest.deleteHistory(before:)`), and the comment is corrected.
  - A test asserts old history is purged; the existing store tests still pass.
- Verification: `xcodebuild test -project MacClipboard.xcodeproj -scheme MacClipboard -destination 'platform=macOS'`.

### P1 - Capture and list performance: image comparison, thumbnails, regexes, previews

- Area: `ClipboardItem.contentEquals` and `previewText`, `ClipboardHistoryMerger`,
  `SensitiveContentDetector`, `ClipboardItemRow`.
- Evidence:
  - Images are compared by rendering both to uncompressed TIFF, on the main thread, against each of
    up to 10 recent images of the same point size, re-rendering the new one every time
    (ClipboardMonitor.swift:414-421, 2013-2027). Full-screen screenshots share a size, so one copy
    can cost twenty renders of about 60 MB.
  - Every sensitivity check compiles 13 + 11 regexes (:51-63, 108-116), about 2,400 for a 100-line
    split; `try?` hides a pattern that fails to compile, and the JWT and Google key patterns are
    untested.
  - `previewText` splits a whole clip into lines to show the first one (:1969), on every row render
    and search pass.
  - 20 pt row thumbnails draw full-size images (ContentView.swift:3102-3107), with up to 15 + 20
    full images kept in memory (ClipboardMonitor.swift:1389, ContentView.swift:1803-1808).
- Acceptance criteria:
  - Images compare by a digest computed once per item.
  - Patterns compile once, a bad pattern fails a test, and each has a positive and a negative test.
  - The first line is found without splitting the whole clip.
  - Rows draw a small thumbnail made once.
- Verification: `xcodebuild test -project MacClipboard.xcodeproj -scheme MacClipboard -destination 'platform=macOS'`;
  on the dev copy, copy several full-screen screenshots in a row and confirm the popover stays
  responsive.

### P1 - A safe way to see the UI: injectable state and PNG snapshots

- Area: `ContentView`, `SettingsView`, both `#Preview` blocks, a new snapshot test in
  `MacClipboardTests`.
- Evidence: nothing shows the UI without touching real state. The `ContentView` preview
  (ContentView.swift:3993-3998) builds two live `ClipboardMonitor()`s over
  `PersistenceManager.shared`, which is the dev store, polling the real pasteboard, plus a live
  `MenuBarController` with a status item and the dev build's ⌘⇧⌥V hotkey;
  `ContentView` cannot be built without that controller (:430, 493-498). `./run.sh` replaces the
  owner's dev copy, and the ad hoc `.debug` builds share its `MacClipboard (Dev)` store and hotkey
  (BuildInfo.swift:31, PersistenceManager.swift:85-91). The design items below depend on this one.
- Acceptance criteria:
  - `ContentView` gets what it reads from the controller through a small protocol or plain values,
    so a test can build it over `PersistenceManager(storeLocation: .directory(tmp))`,
    `UserPreferencesManager(defaults:)` on a suite of its own, and paused capture.
  - A snapshot test renders the popover (list and preview, an empty state, a hidden item, a
    banner), a few rows and Settings to PNG in light and dark (`NSHostingView` with `appearance`
    set, `cacheDisplay(in:to:)`) into a temporary folder whose path it prints.
  - The `#Preview`s use the same fixtures.
- Verification: `xcodebuild test -project MacClipboard.xcodeproj -scheme MacClipboard -destination 'platform=macOS'`
  (add `-only-testing:` for the snapshot class), then open the PNGs.

### P1 - Split ContentView.swift and ClipboardMonitor.swift, and remove dead code

- Area: `ContentView.swift` (3,997 lines, about 30 types), `ClipboardMonitor.swift` (2,055 lines,
  about 20 types), and unused members elsewhere.
- Evidence: each file bundles independent features (search typing, swatches, selection, editor,
  text views, image viewer, rows, preview; capture policy, rich text, merger, edit, merge, split),
  so every change and review works inside a file of 2,000 to 4,000 lines. Unused:
  `showImagePreviews` (UserPreferences.swift:97-101, 351, 399), `saveContext` and `setSensitive`
  (PersistenceManager.swift:225-236, 586-605), a second hand-written raw-value mapping for
  `ClipboardContentType` (:938-954), `requestPermission` (PermissionManager.swift:174-185),
  `refreshMenuBarButton` (MenuBarController.swift:328-341), `_ = AXIsProcessTrusted()` (:604).
- Acceptance criteria:
  - One feature per file, code moved without changes, the project file updated.
  - The dead code above is gone.
  - CLAUDE.md's file tree and "Important Files for Common Tasks" table point at the new files.
- Verification: `xcodebuild test -project MacClipboard.xcodeproj -scheme MacClipboard -destination 'platform=macOS'`;
  the snapshots from the item above match before and after.

### P1 - Make it cute: popover rows, header, filters and empty state

- Area: `ClipboardItemRow` (ContentView.swift:3051-3287), `headerView` (:1102-1170),
  `filterPickerView` (:1277-1288), `clipboardListView` (:1290-1391), `ClipboardEmptyStateView`
  (:3819-3913), the empty `AccentColor.colorset`.
- Evidence: the owner asked for a cuter design. Rows are flat (radius 3, no hover) with 12 pt
  blue, green or orange glyphs (:3266-3286); multi-select is a warning-orange wash whose checkmark
  covers the star (:3204-3229); header buttons are bare glyphs; nothing animates in.
- Proposals:
  - Rows as soft cards: radius 8, padding 6 by 8, a light accent fill and 1 pt accent stroke when
    selected, multi-select in accent, a hover wash.
  - Type chips: 22 pt tinted rounded squares (`text.alignleft`, `photo.fill`, `folder.fill`,
    `link`) and 28 pt rounded thumbnails.
  - Motion: rows slide in on a spring, banners slide, the star pops (scale spring; `symbolEffect`
    needs macOS 14).
  - Rounded type for title, row titles and times; 24 pt circular header targets.
  - Filter pills with counts ("All 128", "Favorites 12") and a sliding highlight.
  - Empty state: an accent-tinted circle, a slow float, the hotkey as a keycap.
- Decisions for the owner: accent colour (recommended: the icon's blue, #5C99FF to #214FD9, with a
  dark variant); pills or the segmented control (recommended: pills); rounded type (recommended:
  yes). Semantic colours stay everywhere else, as CLAUDE.md requires.
- Acceptance criteria: the agreed proposals are in; keyboard behaviour, VoiceOver labels and the
  520 pt width are unchanged.
- Verification: light and dark PNG snapshots of synthetic history from the snapshot item, before
  and after. This item waits for that one: the dev copy's popover shows the owner's real clipboard,
  so it is never screenshotted.

### P1 - Make it cute: preview pane, image viewer, Settings and menu bar icon

- Area: `ClipboardCompactPreviewView` (ContentView.swift:2285-2744), `ImageModalView`
  (:3655-3783), `SettingsView` (SettingsView.swift:67-414) and its window
  (MenuBarController.swift:531-578), `makeStatusBarImage` (:108-131).
- Evidence: the preview is a "Preview" caption, 12 pt icons and 10 pt metadata over bare text; an
  image opens a 700 by 500 sheet with its own zoom buttons on top of the 520 pt popover; Settings
  is one long scroll of headline-and-divider sections, fixed at 500 by 480 inside a resizable
  window that floats above every app (:568); the menu bar symbol is forced into a 17 pt square
  (:116-118).
- Proposals:
  - Preview text on a rounded card, the type chip and source app in its title row, a pill-shaped
    note field.
  - Quick Look (`QLPreviewPanel`) for images instead of `ImageModalView`, about 130 lines fewer.
  - Settings as a grouped `Form` with SF Symbol section headers, sized to its content, at the
    normal window level.
  - The menu bar symbol sized with `NSImage.SymbolConfiguration(pointSize:weight:)`, still a
    template image.
- Decisions for the owner: Quick Look in place of the zoom view (recommended: yes); a grouped Form
  or tabs for Settings (recommended: a grouped Form).
- Acceptance criteria: the agreed proposals are in, sharing the accent and type chosen for the
  popover, in both appearances.
- Verification: as for the popover item: PNG snapshots of synthetic history. Settings and the
  menu-bar icon hold no clipboard content, so the dev copy may be screenshotted for those two.

### P2 - Make the user-facing docs match the app

- Area: `README.md`, `DISTRIBUTION.md`, `docs/DEVELOPMENT.md`, the README screenshot, two code
  comments.
- Evidence:
  - README: appearance "automatically matches your system" (33), though it can be overridden;
    "Explicit update checks only" (302), though a daily check is on by default; a click pastes
    (29, 148), though it selects and a double click pastes; "Enable
    Persistence" and "disabled if storage limit is exceeded" (376-378), though the toggle is "Save
    clipboard history" and the limit evicts images; a manual uninstall (291-296) leaves the history
    on disk; `docs/assets/mac-clipboard.png` still shows the removed 0 to 9 row numbers.
  - README.md:72, DISTRIBUTION.md:274 and DEVELOPMENT.md:38 say the hotkey needs Accessibility;
    `RegisterEventHotKey` should not, only the synthetic ⌘V does. Check on the dev copy first.
  - DEVELOPMENT.md:798 says the update request carries "an Accept header and nothing else";
    URLSession also sends its default User-Agent, with the build number and Darwin version.
  - DISTRIBUTION.md:118-257 describes the manual release and homebrew-cask PR flow that
    `build.sh release` replaced, a nonexistent `homebrew/macclipboard.rb` (197) and wrong zap ids
    (218-222).
  - FavoritesExport.swift:8 says images are stored as TIFF; Logging.swift:4-5 asks for a flag to
    be flipped by hand that the build sets itself.
- Acceptance criteria: every statement above is true or gone; the screenshot is rendered from the
  snapshot item's synthetic history once the design items are done.
- Verification: a read-through against the dev copy; the screenshot never shows real clipboard
  history, the dev copy's or the installed one's.

### P2 - Test runs leave empty preference files behind

- Area: the `UserDefaults(suiteName:)` suites in `MacClipboardTests` (`ImageTextRecognitionTests.swift:232`, `AppearancePreferenceTests.swift:114`, the store and hotkey tests).
- Evidence: each test names a fresh suite after a UUID and removes its domain afterwards, but the preferences daemon still leaves a 42-byte empty plist per suite: `~/Library/Preferences` held 717 `MacClipboardTests-*` and `com.macclipboard.tests.*` files on 2026-10-30, about 17 more per run. mac-menubar's tests have the same leak; fix both the same way.
- Filed because no clean fix is known yet: a fixed suite name per test caps the count at one file per test, while deleting the file after `removePersistentDomain` may race the daemon.
- Acceptance criteria: a test run adds no files to `~/Library/Preferences` (or reuses a small fixed set), and the existing empty files are removed once.
- Verification: count the matching files before and after two `xcodebuild test` runs.
