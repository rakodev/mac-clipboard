# MacClipboard Distribution Guide

This guide covers how to build and distribute MacClipboard as a signed and notarized macOS app.

## Prerequisites

- Apple Developer Program membership ($99/year)
- Developer ID Application certificate installed in Keychain

## Setup (One-Time)

### 1. Create Developer ID Application Certificate

If you haven't already:

1. Open **Xcode → Settings → Accounts**
2. Select your Apple ID → click your team
3. Click **Manage Certificates**
4. Click **+** → **Developer ID Application**

Verify it's installed:
```bash
security find-identity -v -p codesigning | grep "Developer ID Application"
```

You should see a line naming your certificate, in this shape:
```
"Developer ID Application: YOUR NAME (K542B2Z65M)"
```

`build.sh` looks that identity up in the keychain at build time and checks it belongs to team
`K542B2Z65M`, so the name is never written into this repository, which is public. Set
`MACCLIPBOARD_DEVELOPER_ID` to override the lookup.

### 2. Create App-Specific Password for Notarization

1. Go to [appleid.apple.com](https://appleid.apple.com) → Sign In
2. Go to **Sign-In and Security** → **App-Specific Passwords**
3. Click **+** to generate a new password
4. Name it "notarytool" or similar
5. Copy the password (you'll only see it once)

### 3. Store Notarization Credentials in Keychain

> **Status: COMPLETE** - Credentials stored as `MacClipboard-Notarize`

If you ever need to re-create the credentials (new machine, revoked password, etc.):

```bash
xcrun notarytool store-credentials "MacClipboard-Notarize" \
  --apple-id "YOUR_APPLE_ID" \
  --team-id "K542B2Z65M"
```

When prompted, enter an app-specific password from appleid.apple.com.

**Current configuration:**

| Setting | Value |
|---------|-------|
| Keychain Profile | `MacClipboard-Notarize` |
| Apple ID | the Apple ID that owns the Developer ID certificate |
| Team ID | `K542B2Z65M` |

This is stored securely in your macOS Keychain, not in any file.

## Building for Distribution

### Build (After Setup)

```bash
./build.sh        # or: make build
```

This builds the app in Release configuration, signs it with your Developer ID (re-signing to pin the
designated requirement, with the entitlements), notarizes and staples it, checks it with
`xcrun stapler validate` and Gatekeeper (`spctl`), and packages a ZIP and a signed, notarized DMG. It
asks no questions. Without notarization credentials it still builds, signs and packages, and says the
result is not notarized; a release refuses to run in that state.

### Release

```bash
./build.sh release --version=0.2.0 --notes="What changed"    # or: make release (picks the version with fzf)
```

A release never publishes anything it has not built and validated. It runs in three phases.

**1. Preflight.** Nothing is changed until all of these pass:

- The working tree is clean, untracked files included. A dirty tree is refused with the list of
  changes; the release commits only the version bump.
- The checkout is on `main`, after a `git fetch`, and is not behind `origin/main`. Local commits that
  are not pushed yet are listed: they are pushed with the release.
- This repo's local `user.email` is the noreply address the project commits under.
- `gh` is installed, authenticated and allowed to push to the repository, `create-dmg` is installed,
  and `fzf` is installed when `--version=` is not given.
- The tap repo exists at `../homebrew-tap`, is on its default branch, is not behind its origin, holds
  `Casks/macclipboard.rb` with exactly one `version "..."` and one `sha256 "..."` line, and has the
  same local `user.email`.
- A Developer ID Application identity for team `K542B2Z65M` is in the keychain, and the
  `MacClipboard-Notarize` notarization profile is usable.
- Sparkle's `generate_keys` and `sign_update` are found (packages resolved at the versions in
  `Package.resolved`), the EdDSA key is in the login keychain, its public key equals `SUPublicEDKey`
  in `MacClipboard/Info.plist`, and `sign_update` can sign with it. macOS may ask for keychain access
  here: choose Always Allow (see [Updates (Sparkle)](#updates-sparkle)).
- The version is `X.Y.Z`, newer than the latest tag, and neither its tag nor a GitHub release for it
  exists yet.
- The tests pass (`make test`).

**2. Build and validate.** The version bump (`MARKETING_VERSION`, and `CURRENT_PROJECT_VERSION` one
above the highest in the project) is written to `project.pbxproj` in the working tree only. Then the
app is built, signed, notarized, stapled and validated; its entitlements must be exactly those in
`MacClipboard.entitlements`; every executable inside the embedded frameworks must be signed by team
`K542B2Z65M` with hardened runtime and a secure timestamp; the built app must report the new version
and build; the DMG is created, signed, notarized, stapled and accepted by Gatekeeper, in that order,
since `codesign` drops a ticket already stapled to an image. Notarization and the DMG are mandatory
here: if either is missing, the release stops. Last, the ZIP is signed for Sparkle, the signature is
verified (`sign_update --verify`), and `build/appcast.xml` is written and checked with `xmllint`.

If anything fails up to this point, `project.pbxproj` is restored, so the tree is as clean as
preflight found it and nothing was committed, tagged or pushed. Fix the cause and run it again.

**3. Publish**, in this order:

1. Commit the version bump (`Bump version to X.Y.Z`, only `project.pbxproj`).
2. Tag `vX.Y.Z`.
3. Push `main` and the tag together, atomically (`git push --atomic`), including any earlier unpushed commits.
4. Create the GitHub release with the ZIP, the DMG and `appcast.xml` (`gh release create --verify-tag`).
   From this moment installed copies (0.2.0 and later) start picking it up.
5. Rewrite `version` and `sha256` in `../homebrew-tap/Casks/macclipboard.rb`, commit only that file
   (`git commit -- Casks/macclipboard.rb`, so nothing else staged in the tap rides along), and push the tap.

If a publish step fails, the script says which steps are done; finish the rest by hand in the order
above. To abandon a release that stopped before the push, delete the local tag
(`git tag -d vX.Y.Z`) and drop the bump commit (`git reset --hard HEAD~1`).

### Output Files

After a successful build, you'll find:
- `./build/MacClipboard.zip` - ZIP archive of the stapled app, the file Sparkle installs
- `./build/MacClipboard-Installer.dmg` - signed and notarized DMG installer, the file the Homebrew cask installs
- `./build/appcast.xml` - the Sparkle feed for this version (release mode only)

The signed bundle is packaged into both of those and then removed from `./build/export/`, because
macOS registers every `.app` it can see: a copy left there shows up as another "MacClipboard" in
Spotlight and counts as a duplicate install, which is what breaks Accessibility grants. Pass
`--keep-export` when you need the bundle on disk:

```bash
./build.sh --keep-export
```

### create-dmg

Required for releases, optional for a plain build:

```bash
brew install create-dmg
```

## Updates (Sparkle)

Release builds update themselves with [Sparkle 2](https://sparkle-project.org), silently: once a day
they read `SUFeedURL` (`https://github.com/rakodev/mac-clipboard/releases/latest/download/appcast.xml`),
download the ZIP it points at, check its EdDSA signature against `SUPublicEDKey` and its code
signature against the installed app's, then install and relaunch with no UI, once the popover is
closed with no edit unsaved (a quit installs it regardless). Updates are mandatory,
so there is no setting. The request is a plain GET of the appcast; no system profile is sent, and
nothing about the clipboard. Dev builds and the test host never start the updater. 0.2.0 is the
first version with Sparkle; older installs move only through `brew upgrade` or a manual download.

The tools live in Sparkle's SwiftPM artifact, inside the DerivedData folder Xcode builds into:

```bash
SPARKLE_BIN="$(xcodebuild -project MacClipboard.xcodeproj -scheme MacClipboard -showBuildSettings -packageAuthorizationProvider netrc 2>/dev/null \
  | awk -F' = ' '$1 ~ /^ *BUILD_DIR$/ { print $2; exit }' | sed 's#/Build/Products$##')/SourcePackages/artifacts/sparkle/Sparkle/bin"
"$SPARKLE_BIN/generate_keys" -p    # prints the public key, which must equal SUPublicEDKey
```

### The signing key

- It is the key MacStats signs with: one key, one backup. It lives in the login keychain of the
  release machine, as the generic password "Private key for signing Sparkle updates" (service
  `https://sparkle-project.org`, account `ed25519`). Only its public half is in the repo, as
  `SUPublicEDKey` in `MacClipboard/Info.plist`.
- **Back it up** once, to somewhere offline (an encrypted drive or a password manager), never into
  this repository or a synced folder: `"$SPARKLE_BIN/generate_keys" -x <file>` writes the private key
  in plain text. On a new machine, `"$SPARKLE_BIN/generate_keys" -f <file>` imports it; delete the
  file afterwards.
- **Losing it is permanent**: every installed copy accepts only updates signed with this key, so
  without it existing installs can never be updated again and each user would have to reinstall by
  hand. Never run `generate_keys` without `-p` on a machine that should already hold the key: finding
  none, it makes a new one. A release refuses to start when the keychain key does not match
  `SUPublicEDKey`.
- Sparkle's tools are ad hoc signed, so the keychain item trusts only the exact binaries it was
  granted to. `sign_update` from a newer Sparkle asks once for access to it: choose Always Allow. A
  release triggers that question in preflight, before anything is built. Both apps pin the same
  Sparkle version, so one grant covers both.

### The appcast

`./build.sh release` writes `build/appcast.xml` with a single item: the version and build of the app
it just built, its minimum macOS, and an enclosure pointing at
`https://github.com/rakodev/mac-clipboard/releases/download/vX.Y.Z/MacClipboard.zip` with the ZIP's
`sparkle:edSignature` and `length`. It is uploaded as a release asset, so the feed URL always serves
the newest release's appcast. The ZIP is made with `ditto`, not `zip -r`, which would store the
framework's symlinks as copies and break its signature.

To check a published feed (this reads the key, so run it on the release machine):

```bash
cd "$(mktemp -d)"
curl -fsSL -o appcast.xml https://github.com/rakodev/mac-clipboard/releases/latest/download/appcast.xml
xmllint --noout appcast.xml && cat appcast.xml
curl -fsSL -o MacClipboard.zip "$(xmllint --xpath 'string(//enclosure/@url)' appcast.xml)"
"$SPARKLE_BIN/sign_update" --verify MacClipboard.zip \
  "$(xmllint --xpath 'string(//enclosure/@*[local-name()="edSignature"])' appcast.xml)" && echo "signature OK"
```

For a minute or two after a release, the feed URL can still redirect to the previous release's
appcast (GitHub serves a cached redirect), so check which version it names before anything else.

### Signing Sparkle's helpers

Sparkle ships `Autoupdate`, `Updater.app`, `Installer.xpc` and `Downloader.xpc` ad hoc signed, and
Xcode's Developer ID export re-signs them. `build.sh` then re-signs only the main bundle, never with
`--deep`, and stops if any executable under `Contents/Frameworks` is not signed by the team with
hardened runtime and a secure timestamp. If that check ever fails, sign them by hand in this order,
then the app (Sparkle's documentation, sandboxing page):

```bash
F=build/export/MacClipboard.app/Contents/Frameworks/Sparkle.framework
codesign -f -s "$IDENTITY" -o runtime --timestamp "$F/Versions/B/XPCServices/Installer.xpc"
codesign -f -s "$IDENTITY" -o runtime --timestamp --preserve-metadata=entitlements "$F/Versions/B/XPCServices/Downloader.xpc"
codesign -f -s "$IDENTITY" -o runtime --timestamp "$F/Versions/B/Autoupdate"
codesign -f -s "$IDENTITY" -o runtime --timestamp "$F/Versions/B/Updater.app"
codesign -f -s "$IDENTITY" -o runtime --timestamp "$F"
```

## Distribution

### Distribution Methods

| Method | Audience | Install Command |
|--------|----------|-----------------|
| GitHub Releases | Everyone | Download the DMG from the releases page |
| Homebrew Cask | Developers | `brew install --cask rakodev/tap/macclipboard` |

## Homebrew Cask

The cask is maintained in the [homebrew-tap](https://github.com/rakodev/homebrew-tap) repository at
`Casks/macclipboard.rb`. Users install with:

```bash
brew tap rakodev/tap
brew install --cask macclipboard
```

`./build.sh release` updates the cask's `version` and `sha256` and pushes the tap. Edits to the cask's
other stanzas are made by hand in the tap; the release commits whatever `Casks/macclipboard.rb` holds
at that point along with the new version. The cask does not declare `auto_updates` yet, so a plain
`brew upgrade` still moves 0.1.x installs, which have no updater, to the Sparkle releases.

## What Users Experience

With proper signing and notarization:

- Users can open the app normally (double-click)
- No Gatekeeper warnings or "unidentified developer" messages
- macOS will show "Apple checked it for malicious software and none was detected"

### First Launch Permissions

Users will still need to grant:

- **Accessibility permissions** (System Settings → Privacy & Security → Accessibility)
  - Required for auto-paste, the `Cmd+V` the app presses in the app the user came from; the global
    keyboard shortcut needs no permission

## Troubleshooting

### Certificate Not Found

```bash
security find-identity -v -p codesigning
```

If your Developer ID certificate doesn't appear, try:
1. Open Keychain Access
2. Check both "login" and "System" keychains
3. Re-download the certificate from developer.apple.com

### Notarization Fails

Check the notarization log:
```bash
xcrun notarytool log <submission-id> --keychain-profile "MacClipboard-Notarize"
```

Common issues:
- Hardened Runtime not enabled
- Missing entitlements
- Unsigned embedded frameworks

### Verify Notarization Status

`build.sh` already verifies the signature and notarization before packaging. To check by hand,
build with `--keep-export` so the bundle stays on disk, or unzip the archive first:

```bash
./build.sh --keep-export
spctl -a -vvv -t install ./build/export/MacClipboard.app

# or, from the shipped archive
unzip -q build/MacClipboard.zip -d /tmp/macclipboard-check
spctl -a -vvv -t install /tmp/macclipboard-check/MacClipboard.app
```

Should show: `source=Notarized Developer ID`

The disk image is signed, notarized and stapled in its own right, which is a separate assessment
from the app inside it:

```bash
spctl -a -t open --context context:primary-signature -vv build/MacClipboard-Installer.dmg
xcrun stapler validate build/MacClipboard-Installer.dmg
```

Should show `accepted` with `source=Notarized Developer ID`, and a ticket that validates. `build.sh`
fails the build if the first one is rejected. Signing an image rewrites it and drops a ticket
already stapled to it, so the order in the script is sign, notarize, staple, and it cannot be
rearranged.
