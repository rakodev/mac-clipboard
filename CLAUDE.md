# CLAUDE.md - MacClipboard

MacClipboard is a native macOS menu bar clipboard manager: it records what is copied and pastes it
back from a popover opened with a global hotkey (`Cmd+Shift+V` by default). Swift 5, SwiftUI with
AppKit, Core Data; macOS 13+; bundle id `com.macclipboard.app`. Its one third-party dependency is
Sparkle 2 (SwiftPM, pinned in the committed `Package.resolved`); add no other without the owner's
decision. The aim is the best clipboard manager for macOS: reliable, fast, private, simple to use and
to maintain. Work is tracked in `docs/` (umbrella `CLAUDE.md`). `docs/DEVELOPMENT.md` explains every
rule below and maps the files ("Project Structure"); `README.md` lists the keyboard shortcuts.

## Commands

```bash
./run.sh              # Build, re-sign with the dev certificate, install and launch the dev copy
make test             # The test suite; every store it opens is in a temporary folder
make dev              # Debug build only
./build.sh release    # Preflight, build, notarize, then publish (DISTRIBUTION.md); owner only
./scripts/clean-dev-artifacts.sh    # Report stray copies of the app; --fix is the owner's
```

Every `xcodebuild` that can resolve packages passes `-packageAuthorizationProvider netrc`: the default
keychain provider can block on a prompt for github.com credentials. A new machine needs
`./scripts/setup-dev-signing.sh` once, for the persistent dev certificate.

`xcodebuild build` and `test` change nothing that is running. `./run.sh` quits the dev copy, builds,
re-signs it, installs it as `~/Applications/MacClipboard-Dev.app` and relaunches it; the installed
release keeps running. Once checked, quit the dev copy by its PID (umbrella `CLAUDE.md`).

## Tests Never Reach the Owner's Data

- Only `PersistenceManager.shared` opens the real store, and it traps under a test host
  (`BuildInfo.isHostingTests`, which `StoreLocationTests` pins). Each test gets a directory of its
  own through `StoreBackedTestCase`; `ClipboardMonitor` takes its store, preferences and
  `NSPasteboard` as parameters, and `UserPreferencesManager` a `UserDefaults`.
- A pasteboard test writes a private named pasteboard, never `NSPasteboard.general`, which the
  running builds would capture.
- The test host is the Debug app. Under it `AppDelegate` builds no `MenuBarController`, so nothing
  polls or runs maintenance, and the instance takeover, install alerts, in-place poll, updater and
  login item all stand down.
- Manual checks per area are in `docs/RELEASE_SMOKE_TEST.md`, "Checks per Area". They need the dev
  copy's popover, so they are the owner's to run.

## Dev and Release Builds Side by Side

`BuildInfo.isDevBuild` is the single check. A dev build has its own default hotkey
(`Cmd+Shift+Opt+V`), store (`~/Library/Application Support/MacClipboard (Dev)`), filled menu bar icon,
display name and Settings badge, and skips the install checks.

- Only the Release configuration uses `com.macclipboard.app`. Debug builds `.debug` (Xcode's Run and
  the test host); `run.sh` alone hands out `.dev`, with `PlistBuddy` and a re-sign with the dev
  certificate. TCC keys a grant on bundle id *and* signing identity, so never give the release or
  `.dev` id to a build not signed with that id's stable identity; `.debug` is the one id an ad hoc
  build may carry. Keep `PRODUCT_NAME` at `MacClipboard`, which the test target's `TEST_HOST` names.
- A re-sign (`run.sh`, `build.sh`) passes `--entitlements`: `codesign --force` replaces a signature
  wholesale, and without them the app runs with none of its declared entitlements.
- Never change the release bundle id, the store path or the designated requirement `build.sh` pins:
  they are what keep every user's history and Accessibility grant across upgrades.
- A build that cannot hold a grant says so (`PermissionManager.cannotHoldGrant`) instead of sending
  the developer to System Settings.

## One Copy, in Applications

An Accessibility grant belongs to one copy. A second copy under the same id is refused while System
Settings shows it enabled, and also doubles the polling and fights over the hotkey. `AppInstallation`
detects this, and the app offers the fix at launch and under Settings > Installation.

- Never run a bare `xcodebuild -configuration Release build`, and never launch a Release-config build
  locally: an ad hoc release-id bundle in DerivedData is a duplicate install to LaunchServices.
  `build.sh` archives into `build/DerivedDataRelease` and removes it.
- Never leave a built `.app` in an indexed folder. `build.sh` removes `build/export/MacClipboard.app`
  after packaging (`--keep-export` opts out); `run.sh` removes the DerivedData product it installed.
- Diagnosing a permission report starts with `[Install]` in the unified log:
  `/usr/bin/log show --predicate 'subsystem == "com.macclipboard.app"' --last 1h | grep Install`.

## An Upgrade Replaces the Bundle Under the Running App

`brew upgrade --cask` swaps the bundle without quitting the app (Homebrew cannot see a menu bar app
started as a login item), and macOS then refuses the running process for Accessibility. Only a
relaunch fixes that, so the app does it itself:

- `AppInstallation.wasReplacedInPlace()` needs the executable's inode *and* code directory hash to
  differ from `launchFingerprint`, so an identical copy moved into place does not count and an
  unreadable signature mid-upgrade reads as "not yet". A 5 s poll calls
  `relaunchAfterInPlaceUpdate()`, which quits this copy only once the new one is up. Dev builds and
  the test host never poll.
- `PermissionManager.Diagnosis.updatedInPlace` is checked first. Never let it fall through to
  `.staleRecord`, whose Repair runs `tccutil reset` on a grant the new copy can use.
- SIGTERM becomes `NSApp.terminate`, so the cask's `signal:` shuts down in order. The cask's
  `uninstall quit:` runs before `signal:`, and its `postflight` ends the old process by path and
  waits before `open`; it comes from the *new* cask, so it also reaches older installs.

## Updates Are Silent and Mandatory

Release builds update themselves with Sparkle 2 (owner decision 2026-12-05, as MacStats does): no
prompt, badge, banner, menu item or setting, and none may be added. `SoftwareUpdater`, started from
`AppDelegate`, forces automatic checks and downloads on each launch, installs a downloaded update and
relaunches once the popover is closed with no unsaved edit, and never shows Sparkle UI; one it
cannot install unattended (no write access) is skipped and logged until the next launch. It never
joins the in-place-update poll's relaunch and stops that poll before installing; Sparkle quits the
app before replacing the bundle, so `Diagnosis.updatedInPlace` cannot fire for it. Dev builds and the
test host never start it. The `SU*` keys (feed
`https://github.com/rakodev/mac-clipboard/releases/latest/download/appcast.xml`, daily, no system
profile) live in `MacClipboard/Info.plist`. The daily appcast fetch, and the download of an update
it lists, are the app's only unprompted network traffic and carry nothing about the clipboard.

`SUPublicEDKey` is the EdDSA key MacStats signs with, in the release machine's login keychain.
Losing it strands every installed copy (DISTRIBUTION.md, "Updates (Sparkle)"). `build.sh release`
checks it in preflight, signs the ZIP, verifies the signature and publishes `appcast.xml` beside it.

## Signing

At runtime the app needs Accessibility for paste (the synthetic `Cmd+V`); the global hotkey needs none.
`build.sh` fails if the shipped entitlements (`com.apple.security.automation.apple-events`) differ from the declared ones,
if debug-only `get-task-allow` is present, or if a nested executable is not signed by the team. The
DMG is signed, then notarized, then stapled, in that order only: signing a stapled image drops its
ticket. `spctl -a -t open --context context:primary-signature` on the image is the guard.
DISTRIBUTION.md has the rest.

## Store Rules

- **Managed objects never leave their context.** `performOnContext` runs on the background context's
  queue and returns value types only: convert to `ClipboardItem` or read the bytes inside the block.
  The scheme's `-com.apple.CoreData.ConcurrencyDebug 1` traps a violation in Debug; keep it. The
  stack is built once, under a lock, and nothing under that lock may wait on the main thread (so
  never touch `viewContext` there).
- **`ClipboardMonitor`'s store writes go through its serial `persistenceQueue`**, in the order they
  were made. Maintenance and compaction run on `DispatchQueue.global(qos: .utility)`; the history
  and image loads, which the user waits on, on `.userInitiated`.
- **Every delete deletes objects**, never an `NSBatchDeleteRequest`, which leaves the external
  `imageData` file behind. Delete paths return the ids they removed, and `performMaintenance` drops
  those rows from memory too.
- **History tracking stays on**: a store that has had it opens read-only without it. Nothing reads
  the history, so maintenance purges what is older than a day (`purgeHistory`).
- **Favorites are permanent.** Bulk deletes (age, storage pressure, Clear History) go through
  `bulkDeleteNonFavorites`, which always ands in `isFavorite == NO`; only `deleteItems(withIds:)`,
  the user deleting those items, removes a favorite. A re-copy saves the replacement row *before*
  deleting the one it supersedes. `FavoriteProtectionTests` pins it.
- **Images are the storage cost.** Store them through `NSImage.clipboardStorageData`, which writes
  PNG (TIFF only if that encoding fails), never `tiffRepresentation`. They have their own retention
  window (`imagePersistenceDays`); storage pressure evicts the oldest non-favorite images rather than
  shortening a window; `getStorageSize()` stats the store directory. With "Save images to disk" off,
  a new image lives in memory only and is never written unless it replaces a stored row. Nothing
  could load it back, so it is never unloaded: past the newest `ClipboardMonitor.maxLoadedImages`
  loaded images it leaves the history instead, unless it is a favorite.
- **Switching saving off deletes nothing**, so Settings offers to delete what is saved
  (`offerToDeleteSavedHistory`, skipped when only favorites are left). The quit clear
  (`clearHistoryOnQuitIfRequested`) waits for the queued writes, then calls `clearAllData()`
  synchronously. Its only caller is `applicationWillTerminate`, before `cleanup()`; never move it
  into `cleanup()`, which `deinit` also runs.
- **Reset restores only how the app looks and is driven**: the hotkey, shortcuts, previews and
  appearance. What is recorded, kept and sent, and launch at login, stay as the user set them.
  `ResetToDefaultsTests` pins both lists.
- A change to the model (`ClipboardData.xcdatamodeld`) needs a lightweight migration that leaves old
  rows readable; `docs/DEVELOPMENT.md`, "The Core Data Model", lists the attributes.

## Capture Rules

- **Skipping and masking are different decisions.** `ClipboardCapturePolicy` decides whether a
  change is recorded at all (concealed clips, excluded apps); `ClipboardSensitivityPolicy` how a
  recorded item is shown. All four switches default to off. The skip runs in `checkClipboard` before
  the pasteboard is read and is final; the staged-write retry re-checks the concealed type, never the
  app.
- **The source app is a guess**: the frontmost app when the change was noticed.
  `captureRead(isLaunchRead:)` reads it once for the policy and the item. Only the bundle identifier
  is stored (names and icons resolve at display time), nil means nothing is shown, never "Unknown
  app", and a re-copy replaces it. Never sharpen the guess with app-activation history; the polling
  interval is the only lever.
- **`ClipboardPolling.interval` is the one place the tick is written** (0.25 s, measured; DEVELOPMENT.md
  has the numbers). `checkClipboard` reads contents only once `changeCount` moved, and
  `adoptChangeCount` is the only writer of that count.
- **The launch read records no source** and leaves a clip equal to the newest row alone. The first
  look adopts the count even when nothing changed, and the last adopted count persists across launches,
  so a clip already handled is never recorded twice.
- **Pausing** stops all reading, survives a relaunch, and is written only by `setCapturePaused`.
  Resuming adopts the current change count before the timer restarts, or the clip the user paused
  for is captured. The menu bar icon shows the slash, and the popover says it is paused.
- **The app's own writes never come back through capture**: `copyToClipboard` adopts the change
  count. It resolves what it will write before `clearContents()` and returns false if nothing could
  be written, and then nothing is pasted.
- **Rich text**: the plain text is the item's content and identity; RTF and HTML are stored beside it
  (`ClipboardRichText`) and all written back on paste, while the preview, the editor and
  `FavoritesExport` stay plain text. `contentEquals` compares plain text only; the flavours count
  just in the merger's "already at the top" check. A re-copy keeps the row's favorite, note and
  sensitivity flags (the user's decisions) and never its flavours (the copy's). Stored bytes must
  look like the flavour they claim (checked again on load), and an oversized or malformed flavour
  drops that flavour, never the clip.

## Items the User Makes

The editor (`Cmd+E`), Copy Merged (`Cmd+M`), Split (`Cmd+Shift+M`) and text read from an image
(`Cmd+R`) share one model: the source is untouched, the result is a new item through
`insertIntoHistory`, masking can only be gained (a result equal to an existing row keeps that row's
masking decision, as a re-copy does), nothing is trimmed, and nothing the user decided (favorite,
note) or the copy carried (source, formatting) is inherited. Differences:

- Only Copy Merged writes the pasteboard; it joins in the list's order and skips non-text items,
  saying how many.
- Split inserts last line first, drops blank lines, keeps each line's own whitespace, runs the
  sensitivity policy per piece (a masked source masks every piece), and asks above 100 pieces.
- Text recognition runs only when asked, on the selected image, with no preference and no queue; it
  refuses a masked image until it is revealed, rebuilds reading order from the boxes (`text(from:)`),
  and marks the item `isRecognizedText`.
- The editor is an `NSTextView` (`ClipboardTextView`) with substitutions off, because a clip is data.
  Its draft lives on `MenuBarController` (`ClipboardEditDraftStore`), since the popover's view is
  rebuilt on every open, and while it is dirty a click outside or the hotkey leaves the popover open
  (Esc and the X still close it). While editing, `handleKeyEvent` hands every key to the editor, and
  closing it bumps `focusToken` to give the list the keyboard back.

## Popover Keys

- **No key that could be a search term may be lost.** The typing check runs before the shortcut
  table, never in its `default` arm, and focus is read from `ClipboardSearchField` actually holding
  the keyboard, not from `@FocusState`. `ClipboardSearchTyping` holds it; `SearchTypingTests` pin it.
- **A multi-selection grows from an anchor**, an id rather than an index. `endSelectionRun()` ends a
  run and keeps the selection; `clearMultiSelection()` clears both, for anything that changes what
  the list means.
- **The global hotkey is stored** (`GlobalHotkeyShortcut`). The recorder releases it while listening
  (`setGlobalHotkeyRecording`), every exit switches it back on, and a combination without ⌘, ⌃ or ⌥
  (a function key alone is fine), or ⌘ plus one key, is refused from the recorder and from disk.
- **A colour swatch** is drawn only when the whole trimmed clip is a colour, near misses get none,
  it hides behind the mask, and the parse is bounded by `maxLength`.

## Conventions

- UI on the main thread and nothing else there. `@Published` on `ObservableObject` for state.
- Logging: `Logging.debug` (Debug builds, stdout only) or `Logging.info` (unified log, never content).
- Semantic colours only (`Color(NSColor.windowBackgroundColor)`, `.primary`, `.secondary`,
  `Color.accentColor`), never a hard-coded colour: the appearance override (System, Light, Dark, one
  `NSApp.appearance`) works only because no colour is written down.
- The app icon comes from `scripts/make-app-icon.swift`; never an SF Symbol in it.
