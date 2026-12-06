# Development Guide

This guide covers how to build, develop, and contribute to MacClipboard.

## Prerequisites

* macOS 13.0+
* Xcode 15+
* Command line tools: `xcode-select --install`

## Quick Start

```bash
git clone https://github.com/rakodev/mac-clipboard.git
cd mac-clipboard

# One-time setup: Create dev signing certificate (preserves accessibility permissions)
./scripts/setup-dev-signing.sh

# Build and run
./run.sh
```

## Build Commands

```bash
make build     # Release build with DMG/ZIP
make dev       # Fast debug build only
make run       # Build, sign with dev cert, and run (recommended)
make release   # Build, sign, notarize, and create GitHub release
make clean     # Clean build artifacts
```

Before creating a distribution build, run the [release smoke-test checklist](RELEASE_SMOKE_TEST.md).

## Development Signing Setup

macOS requires accessibility permissions for the global hotkey and auto-paste features. During development, each rebuild normally creates a new code signature, which invalidates the permission and forces you to re-grant it.

To avoid this, we use a self-signed certificate that provides a consistent signature across builds.

### First-Time Setup (One-Time)

```bash
./scripts/setup-dev-signing.sh
```

This creates a "MacClipboard Dev" certificate in your login keychain. You may be prompted for your password.

### Running the App

```bash
./run.sh
```

This script:
1. Builds the app with `make dev`
2. Copies it to `~/Applications/MacClipboard-Dev.app` (consistent location)
3. Signs it with your dev certificate (consistent signature)
4. Launches the app

The first time you run, grant accessibility permission to "MacClipboard-Dev". This permission will persist across all future rebuilds.

### Troubleshooting Signing

**Certificate not found error:**
```bash
./scripts/setup-dev-signing.sh  # Re-run setup
```

**Permission still being requested after rebuild:**
1. Open Keychain Access
2. Find "MacClipboard Dev" certificate
3. Double-click → Trust → Code Signing: "Always Trust"
4. Delete old "MacClipboard-Dev" from Accessibility settings
5. Run `./run.sh` and re-grant permission

**Recreate certificate:**
1. Open Keychain Access
2. Delete "MacClipboard Dev" certificate and private key
3. Run `./scripts/setup-dev-signing.sh` again

## Development in Xcode

```bash
open MacClipboard.xcodeproj
# Press ⌘+R to build and run
```

## Project Structure

```
MacClipboard/
├── MacClipboardApp.swift      # App entry point & delegate
├── ClipboardMonitor.swift     # Clipboard tracking & history management
├── MenuBarController.swift    # Status item, popover, global hotkey
├── ContentView.swift          # Main SwiftUI UI components
├── SettingsView.swift         # Settings panel UI
├── UserPreferences.swift      # Settings persistence (UserDefaults)
├── PersistenceManager.swift   # Core Data clipboard storage
├── PermissionManager.swift    # Accessibility permission handling
├── Logging.swift              # Logging utilities
├── Assets.xcassets/           # Icons & image assets
└── ClipboardData.xcdatamodeld # Core Data model
```

## Technical Details

### Clipboard Monitoring

`NSPasteboard` has no change notification, so polling `changeCount` is the only mechanism there is.
`ClipboardPolling` (in `ClipboardMonitor.swift`) is the one place the cadence is written down, and
`startMonitoring` reads it from there rather than holding a literal.

```swift
let monitoringTimer = Timer(timeInterval: ClipboardPolling.interval, repeats: true) { [weak self] _ in
    self?.checkClipboard()   // reads changeCount; reads contents only once it has moved
}
```

**The interval is the width of two windows, and a user can be bitten by both.** A second copy made
inside one tick is lost: `changeCount` moves once per write and the pasteboard keeps only the last
clip, and there is no API that reads a superseded clip back. That is measured rather than assumed. On
a private named pasteboard (never `NSPasteboard.general`, which would put fixtures on the developer's
own clipboard and be captured by the running builds), one `clearContents()` plus a write moves the
count by exactly 1, two writes move it by 2, and only the later string can be read afterwards. The
second window is the source app: `captureRead` samples `frontmostApplication` when the tick notices
the change, so copy-then-⌘-tab inside one tick labels the clip with the app the user switched to.

**It is not a preference.** A slider would ask the user to trade responsiveness against battery on
numbers they cannot see, and a menu bar app pays for every pixel of UI. It does appear in user-facing
copy, because the excluded-apps sentence in Settings admits the source app is a guess and the interval
is the size of that admission, so it interpolates `ClipboardPolling.intervalDescription` rather than
the `TimeInterval`: a `Text` interpolation builds a `LocalizedStringKey`, which sends a `Double`
through `%lf` and would tell the user the clipboard is checked "every 0.250000 seconds".

**0.25 s came from measuring, not from feel.** Two numbers, because they answer different questions.

The marginal cost of a tick that finds nothing is one `changeCount` read: **0.75 µs**, measured over
200,000 reads. That is 0.9 µs of CPU per second at a 0.8 s tick and 3.0 µs at 0.25 s, i.e. 0.0003% of
one core. The expensive half of the path is reading the pasteboard's *contents*, which a Universal
Clipboard item can make slow, and `checkClipboard` still only does that once the count has moved. Keep
that shape: it is what makes a short tick affordable at all.

Process-level idle cost of the dev build, popover closed, nothing copied, 300 s window, CPU time from
`ps -o time` and wakeups from `top -stats idlew`:

| Interval | Ticks in the window | CPU used in 302 s idle | Share of one core |
|----------|--------------------|------------------------|-------------------|
| 0.8 s (before) | 377 | 0.09 s | 0.030% |
| 0.25 s (now) | 1208 | 0.18 s | 0.050% |

**So the whole change costs 0.02 of a percentage point of one core**, about 0.3 ms of CPU per second of
wall clock. The two rows agree on a model, which is why they are worth trusting at this resolution:
831 extra ticks bought 0.09 s, so a tick costs ~0.11 ms, and 0.11 ms times the tick count plus ~50 ms
of other idle work per 300 s reproduces both rows. A tick therefore costs about 140 times the 0.75 µs
read; the timer firing and the run-loop pass around it are the cost, not the pasteboard.

Both process numbers include everything else the app does while idle (the status item, the observers,
`UserDefaults` notifications), so they are a ceiling on the poll rather than the poll itself; the
microbenchmark above is what isolates it. `ps` resolves CPU time to 10 ms, which on a 90 ms reading is
±10%, so treat these as one significant figure. Idle wakeups came back unusable and are not quoted:
`top`'s IDLEW counts only wakeups out of a deep idle state, and a machine being worked on is never in
one, which is why both rows report single digits over five minutes. Measuring that properly needs
`powermetrics`, which needs sudo. The scripts were throwaway; both are five lines and are described
precisely enough above to write again.

**Why not shorter, given the cost is this small.** The same model puts a 0.1 s tick at ~0.11% of one
core, which is still small but is 3.6 times this one, and its extra 6 wakeups a second are the part of
the bill this measurement cannot see: what a repeating timer really costs on battery is holding the CPU
out of its deeper idle states, not the microseconds it spends awake. So the choice is the widest tick
that closes the window enough, and 0.25 s closes it: two deliberate ⌘C presses need a selection change
between them, which nobody does inside a quarter of a second. Below that the losses left are
programmatic writers, such as a script looping `pbcopy`, and no interval wins those. 0.25 s is also what
`pendingCaptureRetryDelay` already polls a staged write at, so the app has one answer to "soon" instead
of two.

**Why not adaptive, and no `tolerance`.** A tick that runs fast while the user is active and backs off
otherwise buys nothing here: the cost it would avoid is 0.3 ms of CPU a second, and it would make the
source-app guess depend on how recently the user typed, which is a second heuristic behind the first.
`Timer.tolerance` is left unset for the same reason. Coalescing wakeups would widen the worst-case
window past the interval it advertises, and the measurement gives nothing worth buying back.

**The drop is now observable, which was the first half of the work.** `logMissedWrites` compares the
delta against the last seen count and says so when the pasteboard was written more than once between
two reads, because otherwise a lost clip leaves nothing behind: it is invisible in use and unmeasured
in development. Two details it depends on. It is `Logging.debug`, so it is a dev-build number on
stdout and how often a user copies twice in a quarter second is never written to the unified log,
where it would outlive the process. And it is skipped until `changeCount` holds a real reading
(`hasReadChangeCount`): at launch the count starts at 0 while the pasteboard's is however many writes
the machine has seen since boot, so the first tick would otherwise report thousands of lost clips
every launch and the number would stop being worth reading. `adoptChangeCount` is the single writer of
`changeCount` for that reason, so a capture, a resume and the app's own write all leave a usable
baseline behind.

`ClipboardPolling.missedWriteCount` is an upper bound on clips lost rather than a count of them, and
the log says "cannot be recovered" only about the writes it can prove happened. A staged writer that
clears the pasteboard twice for one user copy would inflate it; the ordinary staged write does not,
since `clearContents()` is what increments the count.

### Content Support

* **Text**: `NSPasteboard.string(forType: .string)`
* **Formatted text**: `NSPasteboard.data(forType: .rtf)` and `.html`, stored beside the plain text
* **Images**: `NSImage` pasteboard objects
* **Files**: `NSURL` pasteboard objects

### Rich Text

`ClipboardRichText` (in `ClipboardMonitor.swift`) is the whole policy, deliberately as value-level
code: `NSPasteboard` is shared machine state, so a test that wrote to it would put its fixtures on
the developer's own clipboard and race the running dev build's polling. The pasteboard-facing half
is a checklist item in `CLAUDE.md` instead.

Decisions worth keeping, and why:

* **Two flavours, RTF and HTML, because apps split down the middle.** Word, Notes, Pages, Mail and
  TextEdit write RTF; Chrome, Slack, VS Code and everything else on a web view write HTML and no
  RTF at all. Measured on a real Chrome copy: `public.html` 12,993 bytes, `public.utf8-plain-text`
  674 bytes, no `public.rtf`. Shipping RTF alone left browser copies pasting plain, which is where
  most people copy formatted text from.
* **The receiving app picks, not us.** Every stored flavour is written on paste.
  `NSPasteboard.availableType(from:)` returns the first type in the *receiver's* preference order,
  so a rich text editor takes the RTF and a web view takes the HTML from the same pasteboard.
  Choosing one at write time would be answering a question that is not ours.
* **The cap is per flavour.** 1 MB each, matching the plain-text cap because a clip is held in
  memory for the session. A page with enormous HTML still keeps the RTF that came with it, and the
  clip is captured either way.
* **A shape check, not a parse.** `{\rtf` at the front for RTF. HTML has no signature, since what a
  browser writes is a fragment that may begin `<meta`, `<!DOCTYPE`, `<html>` or a bare `<span>`, so
  `looksLikeHTML` scans the first 4 KB for a `<` that starts a tag name, tolerating the zero bytes
  of UTF-16 and rejecting prose like `a < b`. Both are byte scans: parsing would cost an
  `NSAttributedString` round trip on every copy, and the bytes are handed back raw on paste anyway.
* **Inline Binary, not external binary storage.** Both are capped, and external files are what leave
  the orphans described in `docs/BACKLOG.md`. The consequence to weigh if the cap is ever raised:
  they live in the SQLite file, so they count towards `getStorageSize()` but are not reachable by
  `evictImagesUntilWithin`, which only drops images.
* **RTFD is not a third flavour.** It is the only other pasteboard type that carries formatting in
  practice, and it is not a cheap addition like HTML was: it is a flat attachment bundle, so it
  usually carries the images inline and blows past the cap, and a copy that has images in it is
  captured as an image item anyway. The two flavours above cover formatting without attachments,
  which is what "keep the formatting" means for text.
* **⇧⏎ for the plain-text paste.** It sits next to ⏎ because it is the same action with one thing
  taken away, and it is a property of that paste rather than of the item, so the RTF stays stored
  and the next paste can keep it. ⌘⇧V, the usual "paste and match style", is the app's own default
  global hotkey and could not be taken for this.
* **The marker is shown on masked items too.** Whether a clip carries formatting says nothing about
  what it contains, so hiding the marker would cost information for no privacy.

Testing it by hand needs a source app for each half: Word, Notes, Pages, Mail or TextEdit for RTF,
and Chrome, Slack or VS Code for HTML. To drive it without one, write the flavours from a script:

```swift
let attributed = NSAttributedString(string: "styled", attributes: [.font: NSFont.boldSystemFont(ofSize: 18)])
let rtf = attributed.rtf(from: NSRange(location: 0, length: attributed.length), documentAttributes: [:])!
let pasteboard = NSPasteboard.general
pasteboard.clearContents()
pasteboard.setData(rtf, forType: .rtf)                                    // an RTF app
pasteboard.setData(Data("<p><b>styled</b></p>".utf8), forType: .html)     // or a browser: HTML alone
pasteboard.setString(attributed.string, forType: .string)
```

Then read `NSPasteboard.general.types` after a paste from the popover: the flavours the clip carries
are present after ⏎ and absent after ⇧⏎. Do both halves separately, since writing HTML *without*
RTF is exactly the case that RTF-only support got wrong.

### Typing Over the List Is a Search

There is no "enter search mode": a letter or a digit pressed anywhere in the popover starts a
search, and `Tab` is only there for people who want to click into the field. That is what makes
finding a clip cheap, so the rule protecting it is that **no key that could be a search term may be
lost**. `ClipboardSearchTyping` is the whole decision, `SearchTypingTests` pins it, and both exist
because it was broken twice in ways that looked like the app dropping keystrokes at random.

**Where the keys used to go.** `KeyEventView.performKeyEquivalent` receives every key in the window,
whoever holds first responder. That is why `handleKeyEvent` can implement Enter, Escape and the
arrows once and have them work whether the search field has the keyboard or not. It is also the trap:
a handler that sees a key and declines it has *consumed the chance to handle it*, because the first
responder it then falls through to is frequently nobody at all.

- **A shortcut case that matches and then declines swallows the key.** `case 3` is the `F` key, and
  it acts only with ⌘. A bare `f` matched the case, failed the inner test, fell out of the switch
  and reached nobody: over the list, `f`, `d`, `z`, `e`, `h`, `v` and `n` started no search at all,
  so "favorite" searched for "avorite". The typing check therefore runs *before* the switch, not in
  its `default` arm. Every shortcut carries ⌘ or ⌃, so nothing is taken from the table by this.
- **Focus is a fact, not an intention.** `@FocusState` flips the moment it is assigned; AppKit moves
  first responder a runloop pass or two later. Keys pressed in that gap were tested against the flag,
  found it already true, and were dropped as "the field's problem" while the field was not yet
  listening. Typed at speed, "pickup" arrived as "pckup", losing exactly the character after the
  first. So `ClipboardSearchField` reports when it *actually* holds the keyboard, and until it does,
  `handleKeyEvent` keeps claiming keys and appending them to the search itself.

**Why the search field is an `NSTextField` of the app's own.** Two things SwiftUI's `TextField` will
not do. It cannot say when it has really taken the keyboard, which is the fact above. And an
`NSTextField` selects its whole contents on becoming first responder, so text put there before
focusing would be replaced by the next keystroke: that is what forced the old code to write the
first character 20 ms *after* focusing, and that delayed write then overwrote whatever the field had
managed to receive in the meantime. `ClipboardSearchField` takes focus with the caret at the end
instead, so everything can be written synchronously and there is no deferred write left to clobber
anything.

Three smaller rules that fall out of it:

- **`unfocusSearch()` moves both flags at once.** Handing the keyboard back to the list has the same
  gap in the other direction, and a key typed during it belongs to a new search rather than to a
  field on its way out.
- **The field reports what is true when the report runs**, not when it was scheduled, and
  `syncFirstResponder` reads its wish off the view (`desiredFocus`) rather than off a captured
  struct. One responder change can overtake another, and a stale block would take the keyboard away
  from a search that has already started again.
- **The list identity is keyed on the debounced search text.** `.id("listview-…")` throws away the
  entire scroll view and rebuilds it; doing that per keystroke made typing feel heavy on a long
  history, which widened every window above.

**`0`-`9` no longer jump the selection.** They were a position shortcut, and their cost was that
every digit typed at the search was silently ignored while the ten newest rows showed a number in
place of the icon or thumbnail the rest of the list shows. Arrows and search cover the same ground
without a mode to be in.

### Extending a Selection From the Keyboard

⌘ or ⇧ held on ↑/↓ grows the multi-selection instead of moving the cursor alone.
`ClipboardSelectionExtension.extending(from:by:in:selectedIds:anchor:)` is the whole of it, and it is
pure, so the model is tested without a popover.

**Why an anchor rather than adding to the set.** The obvious implementation adds the row you step
onto and removes the row you step off, which needs no new state and is wrong the moment you reverse
past where you started: stepping back over the first row would remove it instead of extending the
other way. Every list on the Mac anchors, and so does this. The anchor is set on the first press of
a run, and the selection is recomputed as the range between it and the cursor on every press after.

**Why the anchor is an id.** Indices move. A capture arriving while the popover is open goes in at
position 0 and shifts everything below it, and `selectedIndex` is already re-synced by id in the
`onChange(of: computedFilteredItems)` handler for that reason. An index-based anchor would have
silently pointed one row off after any copy made while the popover was open.

**Why a run ends without clearing the selection.** `endSelectionRun()` drops only the anchor;
`clearMultiSelection()` drops the selection too. A plain arrow and a ⌘-click use the first, so the
next extend grows from where the cursor now is while keeping what is already picked. That is what
makes "select a block, skip a row, select another block" work from the keyboard alone. Filter
changes, a plain click, a delete and a merge all use the second: they change what the list means, so
a selection carried across them would be a selection of something the user never saw.

**Why both ⌘ and ⇧.** ⇧+arrow is the platform standard. ⌘+arrow is not, but ⌘-click is this app's
own multi-select gesture, so ⌘ is the modifier already under the hand of anyone who has learned it
here. Neither is gated on `shortcutsEnabled`, for the same reason the bare arrows are not.

**What it cost.** ⌘↑ meant "scroll to top" and moved to ⌥↑, because ⌘↑ and ⌘↓ have to mean the same
thing as each other or neither is learnable. Three sites: the key handler, the floating button's
tooltip, and the ⌘/ reference.

### Copy Merged

`Cmd+M`, or the context menu on any row, joins the multi-selection into one new text item and puts
it on the pasteboard. `ClipboardMergedCopy` holds the whole decision as a pure value
(`plan(forSelectionIn:selectedIds:)` → `Plan` → `mergedItem(from:sensitivity:)`), so the join, the
counts and the action's own title are all testable without a pasteboard or a store. Notes on the
calls that are not obvious from the code:

**Why the plan takes the list and not just the selection.** `selectedItemIds` is a `Set<UUID>` and
has no order, so joining from it would give whatever order hashing happened to produce, differing
between runs of the same selection. Passing `filteredItems` makes the order the one on screen, which
is the only order the user can predict. It also drops ids that are no longer in the list, which is
what happens when the filter changes or a selected row is deleted while the selection survives.

**Why non-text items are skipped rather than disabling the action.** The alternative considered was
refusing the whole merge if the selection holds an image. It loses: a user ⌘-clicking down a list is
selecting the things they want joined, and an image caught along the way is a slip, not a change of
intent. Refusing would also have to explain itself somewhere, and a greyed menu entry has no room.
So the skip is silent in the mechanism and loud in the copy: the count appears in the menu title
before the merge and in the status banner after it.

**Why the separator is not configurable.** A separator preference is invisible until after a merge,
which is the worst moment to discover it is wrong, and the two obvious wants (a blank line between
pieces, a comma) are each one edit away in the editor afterwards. `ClipboardMergedCopy.separator` is
a newline and stays one.

**Why the merged clip carries no formatting.** RTF and HTML are whole documents with headers,
font tables and a body. Concatenating several would produce bytes that pass `isRTF` or `looksLikeHTML`
while being something this app assembled, and the row's formatting marker promises "the formatting
this was copied with". Plain text is the honest answer; see the rich text section above.

**Why it writes the pasteboard when `saveEditedText` does not.** Saving an edit is a change to
history and must not silently replace what the user has copied. Copy Merged is a copy, named as one
in the menu and reached with ⌘M: the point is to paste it next. It goes through `copyToClipboard`,
which pauses capture and adopts the change count, so the poll does not add the clip a second time.

**What happens when the join already exists.** `insertIntoHistory` returns nil when the same text is
already the top item, and `copyMerged` still calls `copyToClipboard` on that row. Skipping it would
leave the user with an action that appeared to do nothing, having asked for a copy.

Manual checks are in the CLAUDE.md testing checklist; `MacClipboardTests/MergedCopyTests.swift`
covers the order, the skips, the whitespace, the masking and the titles.

### Split

`Cmd+Shift+M`, or the context menu on any row, turns the selected multi-line text item into one new
item per line. `ClipboardTextSplit` holds the whole decision as a pure value (`plan(for:)` → `Plan` →
`items(from:sensitivity:timestamp:)`), so the pieces, the counts, the masking and the titles are all
testable without a store. It reuses Copy Merged's model wholesale: sources untouched, pieces land as
ordinary new items through `insertIntoHistory`, masking can only be gained, nothing is trimmed.
Notes on the calls that are not obvious from the code:

**Why the pieces are inserted in reverse.** Every insert goes in at position 0, so inserting last
line first is what leaves the list reading in the source's own order, which is the order they will
be pasted in. The timestamps descend by a millisecond a piece for the same reason: the array order
decides what the popover shows now, the timestamps decide what comes back after a relaunch, and the
two have to agree that the first line is the newest item.

**Why a whitespace-only line is dropped.** The backlog entry said empty lines; a line of tabs
between two blocks is one in every way that matters, and a clip of three spaces arrives as a row
showing nothing that cannot be told from an empty one. Lines that survive are never trimmed, which
is the rule that actually protects a leading tab: dropping and trimming are separate decisions and
only the first one is made here.

**Why the plan is computed from the cursor's item, not the clicked row.** A right click does not
move the selection, so the row under the pointer and the row the action takes are not always the
same one, and the title says which. The alternative, a per-row plan, means scanning the text of
every visible clip on every list rebuild, and a clip can be megabytes. Both context menu entries now
describe what is selected rather than what was clicked, which is at least one consistent rule.

**Why ⌘⇧M, sharing a key with ⌘M.** They are the same idea in opposite directions and the two can
never both apply: `splitPlan` stands down when two or more rows are ⌘-clicked, which is exactly when
`mergePlan` exists. Matching the modifiers in the `case 46` pattern keeps a bare m reaching the
search field.

**Why it does not write the pasteboard, when Copy Merged does.** A split has no single result to
copy, and the point of it is to paste the pieces one at a time afterwards. Replacing what the user
has copied in order to do that would be taking something away; the action is called Split, not Copy.

**Why the cap is a confirmation and not a refusal.** This is the one action in the popover that
multiplies rows, and a stray copy of a log file is one keystroke from thousands of them. Above 100
pieces the alert names the count, and names the history limit as well when the split would reach it,
because that is the part the user cannot see coming. Nothing is capped after they confirm:
`trimHistoryToLimitPreservingFavorites` is the existing answer to a history with too much in it, and
it keeps the newest, which after a reverse insert is the first lines of the source.

**Why the menu shows ⌘M and ⌘⇧M without owning them.** Both entries carry a `.keyboardShortcut`,
which SwiftUI maps to the NSMenuItem key equivalent, so macOS draws the glyphs right-aligned the way
it does in any menu. A key equivalent on a *contextual* menu is only live while that menu is open,
which is why `handleKeyEvent`'s `case 46` is still what makes the keys work over the list. The two
cannot fight: the menu is closed whenever the list has the keyboard. If a SwiftUI release ever did
register these window-wide, both actions are already safe against firing twice, because each clears
what it consumed (`clearMultiSelection`, and a split leaves a one-line item selected), so the second
call finds no plan.

**What happens to a repeated line.** The merger dedupes by content, so a list with the same name
twice produces one row for it, not two. `ClipboardTextSplitOutcome` counts those separately and the
status banner says how many moved, because otherwise 12 lines becoming 11 rows reads as dropped
text.

Manual checks are in the CLAUDE.md testing checklist; `MacClipboardTests/TextSplitTests.swift`
covers the line rules, the ordering, the masking, the cap and the titles.

### Reading the Text in an Image

`Cmd+R`, or the button in the preview toolbar, reads the text in the selected image and saves it as a
new text item. `ClipboardImageTextRecognition` holds the value-level half (`plan(for:isRevealed:)` →
`Plan`, `text(from:)`, `recognizedItem(from:text:sensitivity:)`), `ImageTextRecognizing` is the seam
in front of Vision, and `ClipboardMonitor.recognizeText` is the one place that touches history. It
reuses the editor's model wholesale: the source is untouched, the result lands through
`insertIntoHistory`, masking can only be gained, nothing is trimmed.

**Why on request and never on capture.** `VNRecognizeTextRequest` is cheap to reach for and not cheap
to run: an accurate pass over a full-screen screenshot is hundreds of milliseconds of CPU. A history
holds 176 images per the storage note, most of them pasted once and forgotten, so recognising on
capture would spend that on almost nothing. There is no preference for it either; a switch that turns
on background OCR of everything you screenshot is not a switch this app should have.

**Why the text is a new item and not `associatedText` on the image.** As an item of its own it is
searchable, editable, favouritable, persistable and deletable like anything else. Hung off the image
it would be none of those, and the image row would stop meaning "what was on the pasteboard", which
is the one thing every row here means.

**Why reading order is rebuilt rather than trusted.** Vision returns observations in an order that is
not documented as reading order, and the order *is* the output of this feature. `text(from:)` sorts by
box: top to bottom, and left to right within a line. This is not theoretical tidiness. Rendering
"Left" and "Right" side by side and running the real request returns two observations at midY 0.262
and 0.253, so the vertical-overlap rule is what turns them into `Left Right` instead of two lines.
Same-line boxes are joined with a space, which is right for a sentence Vision split in two and the
least wrong thing for a row of table cells.

**Why the grouping compares against the row's first box.** Comparing each box against the previously
grouped one lets a column of slightly descending lines chain into a single very tall "line". The
threshold is half the shorter box, as a fraction rather than a distance, because Vision's boxes are
normalised to the image and a fixed number would mean something different for every screenshot. There
is a test for a five-line column that overlaps its neighbour by more than the threshold each time.

**Why the comparator is not "same line?".** Asking that question inside a `sorted(by:)` predicate is
not a transitive ordering, and a comparator that is not an ordering is a sort with no defined result.
So the lines get a total order by `(midY, minX)` first and the grouping walks the sorted array.

**Why a masked image is refused.** The editor makes the same test (`canEditSelectedItem`): reading a
hidden clip would write a new row holding text the user never got to see. Revealing it first is one
keystroke, and the disabled button says so rather than disappearing. Text read from a revealed hidden
image is hidden, so masking is still only ever gained.

**Why the marker is an attribute and not a note.** The backlog entry allowed either. A note would have
cost nothing to write, but the note field belongs to the user, every other derived-item path in this
app deliberately does not touch it, and `ClipboardFilter` scores an item with a note above one without
so an auto-note would quietly outrank ordinary matches in every search. So `isRecognizedText` is a
Boolean on `PersistedClipboardItem` with an inferred lightweight migration, false for every row
written before it, marked with `text.viewfinder` in the row and in the preview's metadata line. It is
not a display-time derivation, unlike the colour swatch, because provenance is not content: there is
nothing in the text to derive it from.

**Why the work lives on `ClipboardMonitor` and not in the popover.** The popover's content view is
rebuilt on every open and destroyed on every close, and a recognition outstanding when the user clicks
away would be lost with it. The monitor survives, so the row arrives either way; the view holds only
the spinner's state (`recognizingImageIds`) and refuses a second pass on an image already in flight.

**Why the pasteboard is not written.** Same as Split: the user asked to read an image, not to replace
what they have copied. The new row is selected instead, so `⏎` pastes it.

`MacClipboardTests/ImageTextRecognitionTests.swift` covers what the action applies to, the ordering
and grouping rules, the whitespace-only drops, what the item inherits, and the monitor's four
outcomes over a store of its own with a stub recogniser. Vision itself is not under test there, which
is the point of the seam; the manual checks are in the CLAUDE.md checklist.

### Where a Clip Came From

`ClipboardSource.swift` holds the rule; `sourceBundleIdentifier` on `PersistedClipboardItem` holds
the answer. A list of everything you have copied is scanned by source before it is read, and an app
icon says "that is the thing I copied out of Slack" faster than the first line of text does.

**The pasteboard has no author, so this is a guess and the code says so everywhere.** `NSPasteboard`
carries no metadata about which process wrote a clip. The only signal available is
`NSWorkspace.shared.frontmostApplication` at the moment the change count moves, so a user who copies
and switches apps inside the same tick gets the wrong app on the row. That limit was already stated in
the excluded-apps copy in Settings, because the exclusion list runs on the same guess; the icon's
tooltip now states it too, since the row is where a user meets it. A wrong app on a row is the new
failure this feature introduces, and the only honest way to narrow the window is a shorter tick, which
is `ClipboardPolling.interval` and why it went to 0.25 s (see the polling notes above), not
activation-notification history, which would be a heuristic layered on a heuristic and would make the
failures harder to reason about rather than rarer.

**One read, two answers.** `ClipboardMonitor.captureRead(for:)` returns a `CaptureRead`, the decision
and the identifier together, off a single `NSWorkspace` call. Asking twice would let the two disagree:
the clip kept because Slack was not excluded, then labelled Mail. The retry path
(`attemptPendingCapture`, which exists because some apps write a clip in stages) carries the first
read's value in `pendingSourceBundleIdentifier` for the same reason the excluded-app check is not
repeated there. By the time a deferred capture succeeds, the frontmost app answers a different
question.

**The identifier is stored; the name and the icon are not.** `ClipboardSourceAppCatalog` resolves
both when a row is drawn, the way `ExcludedAppRow` already does. A name recorded at capture time
would be frozen at the moment of the copy, and icons on rows would put pictures of apps in a store
whose whole storage problem is pictures (see the image notes above). The trade is a LaunchServices
lookup per distinct app, which is why the catalog caches: the search predicate resolves a name for
every item in the history on every keystroke, so an uncached miss over a history full of clips from
an uninstalled app would be the expensive case. Misses are cached along with hits, and
`NSWorkspace.didLaunchApplicationNotification` clears the whole cache, so an app installed while
MacClipboard is running stops reading as its own bundle identifier without a relaunch. The cache is
behind an `NSLock` because the filter runs on a detached task while rows draw on the main thread.

**Nothing is shown when nothing was recorded.** nil for a clip captured before the attribute existed,
for a process with no bundle identifier, for a frontmost app AppKit will not name, and for an item
the user made themselves: an edit, a merge, a split and text read from an image were all copied out
of nothing. `ClipboardTextEdit`, `ClipboardMergedCopy`, `ClipboardTextSplit` and
`ClipboardImageTextRecognition` take no source, so this falls out of their builders rather than being
a rule anyone has to remember. An "Unknown app" placeholder was rejected: it is a claim about a clip
that nothing was ever recorded for, and it would sit on the majority of rows on the first launch
after upgrading.

**A re-copy replaces the source, exactly as it replaces the formatting.** The source is a property of
the copy, not a decision the user made about the clip, so it joins `rtfData` and `htmlData` in the
list of things `ClipboardHistoryMerger` does *not* inherit, and in the comparison its "already at
position 0, nothing to write" short-circuit makes. Without that comparison, copying a sentence out of
Mail and then out of Slack would leave a row that keeps saying Mail. This cannot make an item claim
it came from MacClipboard: `copyToClipboard` adopts the pasteboard's change count, so the app's own
writes (Copy Merged's included) never come back through capture.

**Searching by source matches the name the row shows.** Not the bundle identifier of an installed
app: "com.google.Chrome" would make a search for "google", or for "com", return every clip copied out
of Chrome. An app that is gone matches on its identifier, because that is then the only name it has
and matching what is displayed is the rule that stays explainable. `ClipboardFilter.filteredItems`
takes the resolver as a parameter so it stays a pure function under test.

**The filter and the search are different tools, and both are worth having.** `sourceBundleIdentifier`
on the same function is the exact one: only the clips from that app, matched on the identifier rather
than the name because two apps can print the same name and the identifier is what was recorded.
Typing "Mail" finds the clips that say the word as well as the ones from Mail, which is the right
behaviour for a find; the menu finds only the ones from Mail, which is the right behaviour for a
filter. Reached from two places, both going through `setSourceFilter`: the menu in the search bar,
and the app's name in the preview, which is the same filter reached from the item that prompted the
thought.

**The menu offers only the apps that have something in the list.** It is read off the current tab and
deliberately *before* the source filter and the search are applied, or picking an app would empty the
menu that picked it. It is a `Menu` rather than a row of app tabs because the set is different on
every Mac and grows with the history, so tabs would wrap or truncate; it collapses to one icon-width
button in the search bar and is not drawn at all until something in the list has a source, so a
history from before this shipped costs nothing. A sidebar and a search mini-language were both cut
for the reason in `BACKLOG.md`: a menu bar app pays for every pixel of UI.

**The filter dies with the popover.** `sourceFilter` is `@State`, and `showPopover` rebuilds this view
on every open. Persisting it would be a way to lose clips behind a setting nobody remembers turning
on, which is the opposite of what a clipboard history is for. Two consequences: nothing has to clear
it on quit, and `revealWrittenItem` clears it alongside the tab and the search. That last one is not
theoretical, it is the common case: an edit, a merge, a split and text read from an image all have no
source, so a list narrowed to an app can never contain what any of them just wrote.

`MacClipboardTests/ClipboardSourceTests.swift` covers what is worth recording, the no-frontmost-app
case in both the guard and the item, every kind of clip carrying a source, the four user-made items
carrying none, the re-copy rules, name resolution for an installed and an uninstalled app, the four
search rules, and the five filter rules including the one that pins the filter being exact where the
search is not. `ClipboardSourceStoreTests` covers the round trip and what a row written before the
attribute existed loads as.

### A Clip That Is a Colour

`ClipboardColorSwatch` (in `ContentView.swift`, with the other display-time value types) parses a
text clip that is *exactly* a colour and gives the row and the preview a swatch of it. `#3A7BD5`
says nothing until you paste it somewhere that renders it; the swatch is the whole feature.

Nothing is stored. There is no attribute, no migration, and a history with no colours in it pays
nothing, which is why this is a display-time derivation rather than something computed on capture.

**Why only the whole trimmed clip counts.** Matching a colour found anywhere in the text would put a
swatch on most CSS, most stylesheets and a good deal of ordinary code, and a marker that is on
everything means nothing. So `color: #FF5733;` gets no swatch and `#FF5733` does. The same rule is
what makes the parse cheap: it can refuse on length before it allocates anything.

**Which notations, and why those.** `#RGB`, `#RGBA`, `#RRGGBB`, `#RRGGBBAA`, plus `rgb()` and
`rgba()` in both the legacy comma spelling and the CSS Color 4 space-and-slash one. `rgb` and `rgba`
are aliases in that spec, so neither is held to its own component count. Channels are whole numbers
only: `rgb(100%, 0%, 0%)` gets no swatch, which costs a notation almost nobody copies and keeps the
parse to one rule per component. Alpha still takes a percentage, since that is where CSS puts them.

**Which near misses have to be refused, and why they are the point.** A swatch showing a colour the
clip does not name is worse than no swatch. Hex is 3, 4, 6 or 8 digits and nothing between them, so
`#1234567` is refused on length; the digits must all be ASCII hex, so `#GGHHII` and a ticket
reference like `#123abz` are refused on content, and `#ＡＢＣ` is refused because
`Character.isHexDigit` accepts the fullwidth forms and nobody copied those meaning a colour.
Out-of-range components are the one case that is *not* refused: `rgb(300, 0, 0)` is clamped, which
is what a browser does with it, because that is a colour somebody wrote badly rather than a clip
that means something else.

**Why the cost is bounded rather than small.** `maxLength` (40) is checked with `prefix`, so a
megabyte of CSS costs 41 characters of counting, not a trim and a lowercase of the whole clip. The
list is a `LazyVStack`, so only the rows on screen run it at all. The trade is that a colour padded
past the cap gets no swatch, which is a clip nobody has.

**Why the swatch has a border and sometimes a checkerboard.** `#FFFFFF` in light mode and `#1E1E1E`
in dark are the background with nothing to say where the swatch starts, and they are two of the
colours people copy most, so the border is not decoration. It is `Color.secondary`, like every other
colour in the app, so it holds up in both appearances. Below full alpha the swatch is drawn over a
four-square checkerboard, because a translucent colour over the row background is otherwise
indistinguishable from a lighter opaque one, and alpha is the part of `#RRGGBBAA` that is least
readable as text.

**Why the preview prints the hex sometimes and not always.** `addsHexLabel` is false when the clip
already reads as that hex in any case, so the common item does not get a label repeating the line
above it, and true for `rgb(255, 87, 51)` and `#F53`, where the hex is the conversion the user would
otherwise do by hand.

**Why a hidden item shows no swatch.** The colour is content. The row checks the mask first, so a
masked clip shows the lock until it is revealed, and the preview's metadata row does the same.

`MacClipboardTests/ColorSwatchTests.swift` covers the notations, every near miss above, the
trimming, the length cap, the clamping, the labels and the item types.

### Sensitive Content Detection

The app can auto-detect sensitive content using two methods:

**1. Pasteboard Type Detection** - Instant detection via special pasteboard types set by password managers:
* `org.nspasteboard.ConcealedType`
* `org.nspasteboard.TransientType`

**2. Pattern Matching** - Regex patterns for known secret formats:
* API keys (OpenAI, Stripe, AWS, Google, GitHub, Slack, Heroku)
* JWT tokens
* Private keys (PEM format)
* Database connection strings with credentials
* Generic secrets with `password=`, `api_key=`, etc.

**3. Password-like String Detection** - Heuristic detection for strings that look like passwords:
* 8-64 characters, no spaces/newlines
* Contains all 4 character types (uppercase, lowercase, digit, special)

The password detection excludes common false positives:

| Pattern | Examples |
|---------|----------|
| URLs | `https://example.com/path` |
| Emails | `user@example.com` |
| File paths | `/Users/username/file.txt`, `C:\Users\` |
| UUIDs | `550e8400-e29b-41d4-a716-446655440000` |
| IP addresses | `192.168.1.1:8080`, `fe80::1` |
| MAC addresses | `00:1A:2B:3C:4D:5E` |
| ISO dates | `2024-01-15T10:30:00` |
| Versions | `v1.2.3-beta` |
| Domains | `sub.example.com` |
| Phone numbers | `+1-555-123-4567` |

See `SensitiveContentDetector` in `ClipboardMonitor.swift` for implementation details.

### Global Hotkey

Implemented using Carbon framework's `RegisterEventHotKey` for system-wide support.

The combination is a stored preference, `globalHotkey`, held as the pair Carbon takes: a virtual key
code and a modifier mask (`GlobalHotkeyShortcut` in `GlobalHotkey.swift`). `Cmd+Shift+V` is the
default, and a dev build defaults to `Cmd+Shift+Opt+V`: `RegisterEventHotKey` is
first-come-first-served system wide, so a dev build and an installed release build otherwise fight
over one combination and whichever launched second loses it without any visible sign. The two builds
have different bundle identifiers and so different preference domains, which is what keeps a
recorded shortcut on one from reaching the other. When registration fails, the popover and Settings
both say so rather than leaving a dead key.

```swift
// Carbon event handler for global hotkey
var hotKeyRef: EventHotKeyRef?
let hotKeyID = EventHotKeyID(signature: OSType("MCLP"), id: 1)
RegisterEventHotKey(shortcut.keyCode, shortcut.carbonModifiers, hotKeyID, ...)
```

`MenuBarController` unregisters and re-registers whenever the preference changes, and
`setGlobalHotkeyRecording(_:)` lets go of the hotkey entirely while the Settings recorder is
listening. Without that, the one combination the recorder could never capture would be the one
already registered: Carbon takes it before the key event reaches the app, so pressing it would open
the popover instead of being written down.

#### Recording One

`GlobalHotkeyRecorder` (`SettingsView.swift`) is a local `NSEvent` monitor rather than a first
responder view. The combinations worth recording are exactly the ones that are already key
equivalents somewhere (⌘⇧V is Paste and Match Style, ⌥⌘C is Copy Style), and a local monitor runs
before `performKeyEquivalent`, so pressing one records it instead of performing it. Returning nil
from the monitor is what stops the settings window's own Done button from firing on a recorded
Return. Every exit from recording has to call `setGlobalHotkeyRecording(false)`, including Escape,
Cancel, the window losing key, and the hotkey toggle being switched off underneath the recorder: a
stranded monitor swallows the next key press anywhere in the app.

Two combinations are refused, and both refusals are about other apps rather than about MacClipboard:

* **No ⌘, ⌃ or ⌥** would fire the hotkey while the user types. Function keys are the exception, since
  F13 on its own is a legitimate hotkey.
* **⌘ plus one key** is how apps spell their menu items, so taking one globally removes Paste, Save
  or Quit from everything the user runs.

The same check runs on the value read back from disk, so a combination this build would refuse to
record cannot arrive from an older one either. `GlobalHotkeyShortcut.init` also masks off the
modifier bits Carbon does not take (caps lock, keypad, fn), which `NSEvent.modifierFlags` reports
and which would otherwise make two identical shortcuts compare unequal.

Key labels come from the current keyboard layout through `UCKeyTranslate`, not from a table of key
codes to letters: key code 6 is Z on a US keyboard and W on a French one, and a recorder that named
the wrong key would be describing a keyboard the user is not looking at. Keys the layout cannot
label (Return, Escape, the arrows, F1 to F20) are named in `GlobalHotkeyKey`, and
`GlobalHotkeyKey.label(for:)` never returns an empty string, since a shortcut nobody can see is
worse than an ugly label.

**Known limit: a collision is usually silent.** `isGlobalHotkeyUnavailable`, the popover banner and
the Settings warning are all driven by the `OSStatus` from `RegisterEventHotKey`, and on macOS 26.5
that call returns `noErr` for a combination another *process* already holds. Measured with a
throwaway helper holding ⌃⌥N: a second process asking for the same combination got status 0. So the
banner catches a refused registration when macOS reports one, and the everyday case, another app
having got there first, still presents as a key that does nothing. Recording a different shortcut is
the remedy either way, which is why the copy points at the recorder.

#### Manual Checks

- [ ] Recording a new combination takes effect without a relaunch, and the old one stops working
- [ ] The combination currently registered can itself be recorded: pressing it while recording
      writes it down instead of opening the popover
- [ ] Escape leaves the shortcut as it was; Cancel and clicking another app both end recording, and
      the hotkey works again afterwards
- [ ] A key with no ⌘/⌃/⌥, and ⌘ plus one key, are both refused with a reason, and recording
      continues rather than closing on the refusal
- [ ] A function key on its own is accepted
- [ ] The recorded shortcut survives a relaunch, and Reset restores the default for this build
- [ ] The popover banner, the shortcut reference (⌘/) and Settings all name the current combination

### Launch at Login

Uses `SMAppService` from the ServiceManagement framework (macOS 13+) to register as a login item.

```swift
// Register/unregister login item
try SMAppService.mainApp.register()   // Enable launch at login
try SMAppService.mainApp.unregister() // Disable launch at login
```

### Data Storage

Clipboard history persisted to `~/Library/Application Support/MacClipboard` using Core Data.

* Regular items: Subject to retention settings (default 60 days)
* Favorites: Kept indefinitely
* Images: stored too, unless "Save images to disk" is off; then a new image lives in memory only,
  the newest 15, until the app quits, and is never unloaded, since nothing could load it back

### Privacy and Network Boundaries

Clipboard content is local-only. The app does not upload clipboard history, notes, images, or file paths. Persistent clipboard data lives in the app support directory and follows the user's retention settings.

The only network path is the update check, and it is a GET of the latest release tag from the GitHub Releases API. No clipboard data, no identifier and no version telemetry is included: the request carries an `Accept` header and nothing else, and the running version is compared locally against the tag that comes back.

From 0.1.25 that check also runs on its own, once a day, which makes it the one thing the app does over the network without being asked. Three things keep that honest, and none of them is optional:

* `automaticUpdateChecksEnabled` (Settings > General, default on) switches it off, and the Settings copy states exactly what the request contains. An app whose pitch is that your clipboard never leaves the machine does not get to make an unprompted request with no way to stop it.
* Nothing is ever downloaded or installed automatically. A check only sets `UpdateChecker.availableUpdate`, which three passive surfaces read; the user chooses whether to act.
* Dev builds never check automatically. They are routinely ahead of the latest release, so a nag would be wrong as often as it was right.

Switching the preference off leaves the manual check working, in Settings and in the menu, so no build ever loses the ability to answer "am I current".

Text recognition (`Cmd+R`, see above) does not widen this. Vision runs the request locally, needs no entitlement and opens no connection, so an image and the text read out of it never leave the Mac. If a future change here ever needed a server, the answer is that the feature does not ship rather than that the boundary moves.

### Telling the User About a Release Without Getting in the Way

`UpdateService` performs a check; `UpdateChecker` decides when to run one and remembers the answer. That split is what lets the notification be passive: the checker publishes `availableUpdate`, and every surface is a reader of it, so the badge, the banner and the Settings row cannot disagree about whether there is an update.

The three surfaces are deliberately unequal in how much they say, because they are seen in different places:

| Surface | Where | Says |
|---------|-------|------|
| Menu bar icon badge | Visible from any app | Only "there is something", as a template dot that takes the menu bar tint |
| Popover banner | Where the user already is | The version, the running version, and the action, with Skip |
| Settings footer row | Somewhere you go on purpose | The version, or when the app last looked |

A modal `NSAlert` appears in exactly one case: the user pressed "Check for Updates" themselves and is owed an answer, including "you are up to date". A check that ran on its own never opens one. That is the whole design constraint, and it is the reason `UpdateChecker.check(userInitiated:completion:)` takes the flag but does not itself show anything.

Details worth keeping:

* **The badge is restored from disk before the network is touched.** `start()` calls `refreshFromStoredState()` first, so the dot is correct at launch rather than ten seconds into it. `lastSeenLatestVersion` exists for that and nothing else.
* **Only a completed check writes `lastUpdateCheckDate`.** A failure leaving it alone is what makes the next hourly poll retry, which is what anyone offline or behind a rate limit wants.
* **The poll is hourly and asks `UpdateCheckSchedule.isDue`, rather than being a single 24 hour timer.** A Mac sleeps; a day-long timer measures uptime, not elapsed time. A stored date in the future (a clock moved backwards) counts as due, so a bad clock cannot wedge checks until the date comes round again.
* **Skip means "not this one".** `UpdateAvailabilityPolicy` hides a skipped version and anything older, and surfaces anything newer. "Stop telling me" is the preference, and it is a different question.
* **`ReleaseVersion` parses prereleases.** The naive `split(".").compactMap { Int($0) }` read `0.1.25-beta.1` as `[0, 1]`, i.e. *older* than `0.1.24`, so a beta would have suppressed the update instead of offering it. Nothing has shipped through that hole, because `/releases/latest` excludes prereleases; the parse is what stops it opening the first time someone tags one.
* **A Homebrew install is offered the command, not the download.** `UpdateChecker.isHomebrewManaged` looks for a Caskroom receipt under both `/opt/homebrew` and `/usr/local`. Downloading a DMG over a cask-managed copy leaves `brew` believing the old version is installed, and the next `brew upgrade` walks the app backwards. The command goes on the pasteboard, where `ClipboardMonitor` captures it like any other copy, which is correct: the user did copy it.

### Light and Dark, and the One Override

`AppearancePreference` (`Appearance.swift`) is System, Light or Dark, and `AppDelegate` applies it as
a single `NSApp.appearance`. Settings shows it as a segmented control in General.

**Why this is small, and has to stay small.** Both appearances already worked, because every colour
in the app is a semantic one. The gap was only the user who wants the popover to stay dark on a Mac
that is light, which is one property. Nothing here names a colour, and a theme system, custom accents
or per-surface tints would all mean breaking the semantic-colour rule that makes this three lines
instead of a rewrite.

**Why `NSApp.appearance` rather than a list of surfaces.** It reaches the popover, the settings
window, the onboarding window, the status item's menu and the alerts in one assignment, including the
ones built after it runs, so a window added later cannot forget to follow the preference. The
alternative was setting `appearance` on each surface, which is the same behaviour plus a list to keep
in step.

**What made the app-wide override safe was measuring what it cannot reach.** The worry with forcing
dark is the menu bar: the icon is a template image, tinted for the appearance it is drawn in, so a
white glyph on a light menu bar would be the one part of the app a user cannot choose to stop looking
at. AppKit pins the status bar's own window to the *menu bar's* appearance rather than the app's. On a
Mac set to light, with `NSApp.appearance` forced to `NSDarkAqua`, the status item button still reports
`NSVibrantLight`, before and after the override, while a plain window of the same app reports
`NSDarkAqua`. So the icon follows the bar it sits in, whatever this preference says, and it is not
ours to theme.

**Why `.system` assigns `nil` instead of skipping the assignment.** `nil` is not "leave the
appearance alone" to `NSApplication`, it is "follow the system". Treating System as a no-op would
leave the last override in place, so picking Dark and then System would stay dark with nothing on
screen to explain it. `AppearancePreferenceTests` pins that direction specifically.

**Why the raw string is stored.** `appearance` holds `"system"`, `"light"` or `"dark"`, not an index,
so adding or reordering a case cannot turn somebody's Dark into Light. Anything unrecognised, from an
absent key to a value written by a later version, reads as System, the same fallback an unusable
stored hotkey takes.

**Why `AppDelegate` owns the applying and not `UserPreferencesManager`.** A preference object is also
built by tests, with a `UserDefaults` of its own, and a side effect in its `didSet` would push the
developer's own appearance onto whatever app is hosting them. `MenuBarController` was the other
candidate and is worse: it is built a quarter of a second into launch and not at all under a test
host, while the onboarding window and the installation alerts can both be on screen before then. The
preference change is applied on the next main-runloop pass, which keeps the assignment out of the
SwiftUI update the picker is in the middle of.

`Reset` in Settings puts this back to System, unlike the three preferences it deliberately leaves
alone: nothing is lost, and the change is visible the moment it happens.

### UI Framework

Native SwiftUI with `NSHostingController` embedded in `NSPopover` for modern, responsive interface.

```swift
let contentView = ContentView()
let hostingController = NSHostingController(rootView: contentView)
popover.contentViewController = hostingController
```

## Architecture

```
┌─────────────────────────────────────────────────────────┐
│                    MenuBarController                     │
│  - NSStatusItem (menu bar icon)                         │
│  - NSPopover (clipboard UI)                             │
│  - Global hotkey registration                           │
└─────────────────────┬───────────────────────────────────┘
                      │
┌─────────────────────▼───────────────────────────────────┐
│                    ClipboardMonitor                      │
│  - NSPasteboard polling                                 │
│  - Content type detection                               │
│  - History management                                   │
└─────────────────────┬───────────────────────────────────┘
                      │
┌─────────────────────▼───────────────────────────────────┐
│                  PersistenceManager                      │
│  - Core Data stack                                      │
│  - Save/load clipboard items                            │
│  - Image file storage                                   │
│  - Retention policy enforcement                         │
└─────────────────────────────────────────────────────────┘
```

## Building for Distribution

See [DISTRIBUTION.md](../DISTRIBUTION.md) for:

* Code signing with Developer ID
* Notarization with Apple
* Creating DMG installers
* GitHub releases
* Homebrew Cask submission

## Contributing

PRs welcome for:

* Bug fixes and stability improvements
* Performance optimizations
* UI/UX enhancements (keeping simplicity in mind)
* Additional content type support

### Guidelines

1. **Keep it simple**: MacClipboard is intentionally minimal
2. **Test thoroughly**: Especially clipboard monitoring and hotkey functionality
3. **Follow conventions**: Match existing code style
4. **Update docs**: If adding features, update relevant documentation

### What We're NOT Looking For

* Cloud sync features
* Cross-platform support
* Heavy dependencies
* Overly complex UI changes

## Testing

### Manual Testing Checklist

- [ ] Clipboard monitoring captures text, images, files
- [ ] Global hotkey `Cmd+Shift+V` works from any app, and a recorded replacement works immediately
- [ ] Favorites persist after app restart
- [ ] Notes persist after app restart
- [ ] Notes are searchable
- [ ] Settings are saved correctly
- [ ] Multi-select deletion works
- [ ] Search filters items correctly (content and notes)
- [ ] Image preview opens with `Cmd+Z`
- [ ] `Cmd+N` focuses note field
- [ ] `Cmd+Backspace` shows delete confirmation
- [ ] `Cmd+H` toggles sensitive mode on items
- [ ] `Cmd+V` temporarily reveals sensitive content
- [ ] Sensitive reveal auto-hides when switching items or closing popover

### Permissions Testing

1. Revoke accessibility permissions
2. Launch app
3. Verify permission prompt appears
4. Grant permission
5. Verify hotkey works

## Debugging

### Logs

`Logging.info` goes to the unified log at `notice` level, so an installed release build can be
inspected after the fact. `Logging.debug` stays on stdout in Debug builds only, because verbose
messages can reference clipboard content and must not persist anywhere. Nothing collects that stdout
for the copy `run.sh` installs, so reading a debug line means running from Xcode, which builds the
`.debug` bundle id and keeps its own store and preferences.

```bash
# Installed release build
log show --predicate 'subsystem == "com.macclipboard.app"' --last 1h

# Dev build
log show --predicate 'subsystem == "com.macclipboard.app.dev"' --last 1h

# Live
log stream --predicate 'subsystem BEGINSWITH "com.macclipboard"'
```

If `log` prints "too many arguments", a shell alias is shadowing it. Use `/usr/bin/log`.

### Common Issues

**Hotkey not registering:**
* Check accessibility permissions
* Verify no other app is using the combination (by default `Cmd+Shift+V` for release builds,
  `Cmd+Shift+Opt+V` for dev builds). The popover and Settings both say so when registration is
  refused; recording a different shortcut is the fix.

**Accessibility shows as enabled but the app says permission is missing:**

macOS records an Accessibility grant against the bundle id *and* the code signing requirement
captured when the grant was made. If a differently signed build ever used the same bundle id,
for example a locally built copy signed with the dev certificate, the record survives and keeps
showing as switched on while tccd refuses the running binary. Toggling the switch does not
rewrite the recorded requirement, so the only fix is to delete the record:

```bash
tccutil reset Accessibility com.macclipboard.app      # or .dev for a dev build
defaults delete com.macclipboard.app hasRequestedAccessibilityPromptV1
open -a /Applications/MacClipboard.app                # then approve the prompt
```

The app detects this state itself (it knows it was trusted before) and offers a Repair button in
the popover banner that runs the same reset. `run.sh --reset-permissions` does it for dev builds.

This is why `run.sh` renames the dev bundle to `com.macclipboard.app.dev`: without that, every
`./run.sh` overwrites the shared record and breaks the installed release copy.

**The dev build loses permission after a build from Xcode:**

Fixed in 0.1.17, and worth knowing if you see it on an older checkout. The Debug configuration used
to build with the `.dev` bundle id, so hitting Run or Cmd+U put an ad hoc signed binary behind the
id the signed dev copy holds its grant under. tccd logs the mismatch:

```bash
/usr/bin/log show --predicate 'process == "tccd"' --last 1h | grep macclipboard
# Failed to match existing code requirement for subject com.macclipboard.app.dev
```

The Debug configuration now builds `com.macclipboard.app.debug`, and only `run.sh` promotes a copy
to `.dev`. An ad hoc copy also stops asking for Accessibility it can never keep, and says so in the
popover banner instead.

**Clipboard not updating:**
* Check `NSPasteboard.general.changeCount` is incrementing
* Verify clipboard content type is supported

**Persistence not working:**
* Check Core Data store location
* Verify storage limit not exceeded

## Release Process

1. Update version in Xcode project
2. Run `./build.sh release`
3. Follow prompts for version bump
4. Script handles: build, sign, notarize, tag, GitHub release

See [DISTRIBUTION.md](../DISTRIBUTION.md) for full details.
