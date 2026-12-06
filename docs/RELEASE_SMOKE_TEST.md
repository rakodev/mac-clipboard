# Release Smoke-Test Checklist

Run this before publishing a release. It is the owner's: the checks need the app's popover, and
Installation Hygiene needs a secondary account.

## Build and Install

- [ ] Build the artifact with `./build.sh`, which builds, notarizes and packages and publishes
      nothing. `./build.sh release` publishes, so it comes after this checklist.
- [ ] Install the generated DMG or ZIP into `/Applications` on a clean or secondary macOS account.
- [ ] Launch from `/Applications` and confirm the menu bar icon appears.

## Permissions and Shortcuts

- [ ] With Accessibility revoked, launching shows the prompt; grant it.
- [ ] Confirm `Cmd+Shift+V` opens the popover from another app.
- [ ] Disable and re-enable the global hotkey in Settings and confirm the shortcut responds immediately.
- [ ] Confirm paste returns focus to the previous app, and the preview's **Paste ⏎** pastes like ⏎.
- [ ] With the Dvorak layout, and with "Dvorak - QWERTY ⌘", a paste pastes (not ⌘K).
- [ ] Confirm the Settings footer reads `Release` (a shipped build must never say `Dev`).
- [ ] Run `tccutil reset Accessibility com.macclipboard.app` while the app is running, wait for
      the banner to change to "Accessibility permission stopped working", press Repair, and
      confirm the system prompt appears and the grant works afterwards.

## Installation Hygiene

These paths move and trash app bundles, so exercise them by hand on a secondary account before
shipping. Build with `./build.sh --keep-export` so a loose bundle is available to copy around.

- [ ] Copy the exported app to `~/Downloads` and open it from there. Confirm the alert says
      MacClipboard is not in your Applications folder, press **Move to Applications**, and check
      that it relaunches from `/Applications`, the `~/Downloads` copy is in the Trash, and the
      Accessibility grant still holds.
- [ ] Open the DMG and launch the app from the mounted image. Confirm the alert names the disk
      image and that **Not Now** leaves the app running.
- [ ] With a good copy in `/Applications`, put a second copy in `~/Applications` and launch the
      `/Applications` one. Confirm the duplicate alert lists the other copy and names the copy to
      keep, that **Show in Finder** reveals it, and that **Move Others to Trash** removes it.
- [ ] Confirm the same information appears under Settings > Installation while a duplicate exists,
      and that the section disappears once the copy is gone.
- [ ] Confirm the popover banner reads "More than one copy of MacClipboard is installed" when a
      duplicate holds the grant, rather than the plain "enable it in System Settings" text.
- [ ] `log show --predicate 'subsystem == "com.macclipboard.app"' --last 10m | grep Install`
      prints one `[Install]` line per launch with the path, identity and any duplicates.

## Signing

- [ ] `codesign -d --entitlements - --xml /Applications/MacClipboard.app` lists
      `com.apple.security.automation.apple-events` and does not list `get-task-allow`.
- [ ] `codesign -d -r- /Applications/MacClipboard.app` still prints the pinned designated
      requirement (`identifier "com.macclipboard.app" and anchor apple generic and
      certificate leaf[subject.OU] = K542B2Z65M`). Changing it invalidates every user's
      Accessibility grant.
- [ ] `spctl -a -vvv /Applications/MacClipboard.app` reports `source=Notarized Developer ID`.
- [ ] `codesign -dvvv build/MacClipboard-Installer.dmg` names the Developer ID authority and prints
      a `Timestamp`. The disk image carries a signature of its own, not only the app inside it.
- [ ] `spctl -a -t open --context context:primary-signature -vv build/MacClipboard-Installer.dmg`
      reports `accepted` with `source=Notarized Developer ID`. This is what Gatekeeper does when
      the user opens the download. `build.sh` fails the build on a rejection, so a passing build is
      already evidence; run it by hand on the published artifact after downloading it.
- [ ] `xcrun stapler validate build/MacClipboard-Installer.dmg` still says the validate action
      worked. Signing an image drops a ticket already stapled to it, so this is what catches the
      sign and staple steps being reordered.

## Clipboard and Persistence

- [ ] Copy text, an image, and one or more files; confirm each appears with the expected preview.
- [ ] Add a favorite and a note, quit the app, relaunch, and confirm both persisted.
- [ ] Copy something, then `kill -TERM` the app: it must exit cleanly and still have that item
      after relaunching (the Homebrew cask stops the app this way on every upgrade).
- [ ] Mark an item as sensitive, close and reopen the popover, and confirm it stays hidden until revealed.
- [ ] Lower the history limit and confirm older non-favorite items are trimmed.
- [ ] A revealed hidden item hides again when the selection moves or the popover closes.
- [ ] Settings changes survive a relaunch.

## Update and Distribution

- [ ] After publishing, an installed copy of the previous Sparkle release (0.2.0 or later) updates
      itself within a day with no window, relaunches, and keeps its saved history (with "Clear
      history when MacClipboard quits" off) and its Accessibility grant.
- [ ] The published feed verifies (DISTRIBUTION.md, "The appcast").
- [ ] Confirm README privacy language still matches the app's network behavior.
- [ ] If shipping Homebrew, install or upgrade via the cask and confirm the app launches from the expected path.

## Checks per Area

After changing an area, run its list on the dev copy (`./run.sh`); a release runs the lists of the
areas it changed. Each needs the dev copy's popover, so it is the owner's to do by hand.

### Capture and Persistence

- [ ] Text, images, and files are captured correctly
- [ ] Global hotkey works from any app
- [ ] Favorites and notes persist after restart
- [ ] Re-copying a favorite, then quitting immediately, keeps it starred after relaunch
- [ ] Clear History leaves favorites in place
- [ ] Export Favorites produces a zip whose JSON and images open
- [ ] Copied images are stored as PNG (check bytes in `_EXTERNAL_DATA` start with the PNG header)
- [ ] Images age out on `imagePersistenceDays` while older text survives on `persistenceDays`
- [ ] Text copied from Word, Notes, Pages, Mail or TextEdit (RTF) pastes back with its formatting,
      and the row shows the text-format marker
- [ ] Text copied from Chrome, Slack or another web view (HTML, no RTF) does the same, and pasting
      it into a rich text editor as well as back into a browser both keep the styling
- [ ] ⇧⏎, and the Plain button in the preview, paste the same item as plain text, and the item still
      pastes formatted the next time
- [ ] Text copied from Terminal or a code editor shows no marker and pastes as it always did
- [ ] Re-copying a formatted clip as plain text (from another app) stops it pasting formatted, the
      reverse starts it again, and copying the same words from a browser after an RTF app swaps
      which flavour is kept, none of it adding a second row
- [ ] Search filters by content and notes
- [ ] Sensitive mode hides/reveals correctly
- [ ] With both privacy guards off (the default), a password copied from a password manager is
      captured exactly as before
- [ ] With "Never save clips marked confidential" on, that copy adds no row to history and no row to
      the store, and the next ordinary copy is still captured
- [ ] With an app excluded, copying while it is in front adds nothing; copying from another app still
      works, and removing the exclusion restores capture without a relaunch
- [ ] Pausing changes the menu bar icon to the slashed clipboard, and copying adds nothing
- [ ] The clip copied while paused is *not* captured on resume; the next copy after that is
- [ ] A pause survives quitting and relaunching, and the icon and popover still say so
- [ ] Switching "Save clipboard history" off offers to delete what is saved, with the right count,
      and declining keeps every item
- [ ] Accepting removes the non-favorites and leaves the favorites, in the popover and on disk
- [ ] Switching it off with nothing but favorites saved asks nothing
- [ ] With "Clear history when MacClipboard quits" on, quitting and relaunching comes back with
      favorites only, and with it off the history is still there

### The Polling Interval

Run from Xcode, so `Logging.debug` reaches a console.

- [ ] An ordinary copy is captured and prints no ⏱️ line, at launch as well as later: the launch tick
      compares against nothing and must not report the machine's whole change count as lost clips
- [ ] Two writes inside one tick (`printf 'a' | pbcopy; printf 'b' | pbcopy`) leave the second in
      history and print one ⏱️ line saying one clip could not be recovered
- [ ] Pausing, copying, then resuming captures nothing and prints no ⏱️ line, because the resume
      adopted the pasteboard's count
- [ ] Pasting from MacClipboard prints no ⏱️ line: the app's own write is adopted, not counted
- [ ] Copying and immediately switching apps still names the app the clip was copied from, more often
      than it did at the previous interval
- [ ] The Settings copy under Never save clips from these apps names the new interval, since it
      interpolates it

### The Global Hotkey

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


### Search and the Popover's Keys

- [ ] Typing a word over the list as fast as you can type gives that word, every letter of it, with
      the popover freshly opened and again with a long history loaded
- [ ] The same for a word starting with f, d, z, e, h, v, n or m, which are the ⌘-shortcut letters
- [ ] Digits reach the search: a clip found by a year or a house number is findable by typing it
- [ ] Backspace during that first burst takes back the letter it should
- [ ] Tab focuses and unfocuses the field; Escape hands the keyboard back to the list, and the arrows
      work immediately afterwards
- [ ] Clicking into the field, typing, then pressing Enter still pastes the selected item
- [ ] ⌘F, ⌘D, ⌘E, ⌘H, ⌘V, ⌘N, ⌘M, ⌘⇧M and ⌘⌫ all still act rather than typing their letter
- [ ] With shortcuts switched off in Settings, those combinations do nothing rather than typing
      their letter, and the bare letters still search

### The Appearance Override

- [ ] With the Mac set to light, picking Dark turns the popover, Settings, the right-click menu and
      an alert dark straight away, without reopening anything, and the reverse on a dark Mac
- [ ] The menu bar icon stays readable in both, and still shows the pause slash
- [ ] The choice survives a relaunch, and Reset puts it back to System
- [ ] On System, switching the Mac between light and dark still carries the app with it

### The List and the Selection

- [ ] Filter tabs work correctly
- [ ] Keyboard navigation functions
- [ ] Multi-select deletion works
- [ ] Image preview opens with Cmd+Z
- [ ] Cmd+↓ three times from the top selects four rows; Cmd+↑ hands them back one at a time
- [ ] Shift+↑ and Shift+↓ do exactly the same
- [ ] Cmd+↑ on the first row and Cmd+↓ on the last change nothing
- [ ] Cmd-click a row, then Cmd+↓ from elsewhere: the clicked row stays selected
- [ ] A plain ↑ or ↓ keeps the selection but starts the next extend from the new cursor
- [ ] Option+↑ jumps to the top, and the floating button's tooltip says so

### Copy Merged

- [ ] Cmd-click three text items, press Cmd+M: one new item at the top holds all three joined with
      newlines, in the order they were shown, and the three originals are unchanged
- [ ] Pasting straight into another app gives the same joined text
- [ ] Right-clicking any row offers the same action, with the count in its title, and with nothing
      selected the entry is greyed and says how to make a selection
- [ ] Selecting an image alongside two text items merges the two and reports 1 skipped
- [ ] Selecting one text item and one image offers nothing to merge
- [ ] A merge that includes a hidden item is hidden, and the popover switches to All to show it
- [ ] Merging text that is already the top item moves it rather than adding a second copy, and the
      pasteboard still gets it

### Split

- [ ] Select a clip of three lines, press Cmd+Shift+M: three new items at the top, reading top to
      bottom in the source's order, and the source unchanged further down
- [ ] The pasteboard is untouched: what was copied before the split still pastes elsewhere
- [ ] Blank lines and lines of only spaces or tabs produce no items; an indented line keeps its tab
- [ ] The action is unavailable on images, files and single-line text, and the context menu entry
      says what would make it available
- [ ] With two or more rows Cmd-clicked, Split is greyed and Copy Merged is the one offered
- [ ] Splitting a hidden item gives hidden items, and the popover switches to All to show them
- [ ] A clip with a repeated line produces one item for it, and the banner says how many moved
- [ ] Over 100 lines asks first, names the count, and cancelling adds nothing
- [ ] Relaunching keeps the pieces in the same order they were left in

### Text Recognition

- [ ] With a screenshot of text selected, ⌘R and the preview's text button both add one new item at
      the top holding the text, reading top to bottom, with the image left where it was
- [ ] The new row and its preview both carry the read-from-an-image marker, and it is still there
      after a relaunch
- [ ] The pasteboard is untouched: what was copied before ⌘R still pastes elsewhere. ⏎ on the new
      row pastes the text
- [ ] A screenshot of two columns keeps each row on one line rather than one column then the other
- [ ] While it runs the button becomes a spinner and a second ⌘R does nothing; closing the popover
      mid-read still leaves the new item in history when it is reopened
- [ ] A photo with no text says so and adds nothing
- [ ] The action is unavailable on text and file items, and greyed on a masked image until ⌘V reveals
      it; text read from a revealed hidden image is hidden, and the popover switches to All to show it
- [ ] Reading the same image twice does not add a second row, and the banner says the text was
      already in the history
- [ ] Running it on an old image that is no longer in memory loads the image first and still works
- [ ] With shortcuts switched off in Settings, ⌘R does nothing and the button still works

### The Recorded Source App

- [ ] Copying from Slack, then from a browser, then from Terminal gives each row that app's icon
      beside the time and its name in the preview, and the tooltip says it is the app that was in
      front rather than a certainty
- [ ] Clips captured before this shipped show no icon and no name at all, not "Unknown app", and the
      rows are otherwise unchanged
- [ ] An edit (⌘E), a merge (⌘M), a split (⌘⇧M) and text read from an image (⌘R) all produce rows
      with no source
- [ ] Copying the same sentence out of one app and then out of another leaves one row, and it names
      the second app; re-copying it from the same app again changes nothing
- [ ] The menu in the search bar lists exactly the apps that have something in the list, with their
      icons, and is absent entirely on a history where nothing has a source
- [ ] Picking one narrows the list to that app and the menu button shows its icon; All Apps widens
      it again, and the menu still lists every app while one is picked
- [ ] Switching tabs while an app is picked keeps the app picked, and the menu then lists only the
      apps with something in that tab
- [ ] Clicking the app name in the preview picks that app in the menu, and gives the same list
- [ ] Searching for a word that is also an app name finds both the clips containing that word and
      the clips from that app, while the menu finds only the clips from that app
- [ ] With an app picked, an edit, a merge, a split or ⌘R widens the list back out rather than
      writing a row into a list that cannot show it
- [ ] A clip from an app that has since been uninstalled shows the placeholder glyph and its bundle
      identifier, and is still findable by searching that identifier
- [ ] With an app excluded from capture, nothing is recorded for it at all, source included
- [ ] A masked clip still shows its source: where a clip came from is not its content

### The Colour Swatch

- [ ] Copying `#FF5733`, `#f53`, `#FF573380` and `rgb(255, 87, 51)` each gives the row a swatch of
      that colour, and the preview one beside the character count
- [ ] The preview prints `#FF5733` beside the swatch for the `rgb()` and `#f53` clips, and prints
      nothing beside the swatch for the clip that already reads `#FF5733`
- [ ] `color: #FF5733;`, `#GGHHII`, `#1234567` and a copied stylesheet all show the ordinary text
      icon, not a swatch
- [ ] `#FFFFFF` in light mode and `#000000` in dark are both visible as a bordered square rather
      than disappearing into the row
- [ ] `#FF573380` shows the checkerboard behind it; `#FF5733` does not
- [ ] Marking a colour clip sensitive replaces the swatch with the lock in the row and takes it out
      of the preview; revealing it brings both back

### The Editor

- [ ] Clicking the preview text opens it with the caret where the click landed
- [ ] Dragging over the preview text selects it and does not open the editor; Cmd+C copies it
- [ ] Cmd+E and the pencil open it; all three are unavailable on images, files, and masked items
- [ ] Enter adds a line, Cmd+S saves, Cmd+Enter saves and pastes, Escape cancels (with a confirm
      once the text has changed)
- [ ] Cmd+A, Cmd+C, Cmd+V, Cmd+X, Cmd+Z and Cmd+Backspace behave as text editing, not as the
      popover's shortcuts
- [ ] Saving adds a new item at the top, selects it, and leaves the original as it was
- [ ] The saved item shows a relative time, not "unknown" (`cacheTimeAgoForNewItems` covers every
      item that appears while the popover is open, captures included)
- [ ] Saving an edit that matches an existing item says so instead of adding a duplicate
- [ ] Type, close the popover with the X, reopen: the edit comes back
- [ ] Type, then click another app or press the hotkey: the popover stays open
- [ ] Arrows and Enter still work in the list after cancelling or saving an edit
- [ ] An edit of a hidden item is hidden too
