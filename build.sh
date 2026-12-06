#!/bin/bash

# Build script for MacClipboard: builds, signs and notarizes the app, and in release mode publishes it.
#
# Usage:
#   ./build.sh                                        # build, sign, notarize, ZIP + DMG
#   ./build.sh release --version=0.2.0 --notes="..."  # preflight, build, validate, then publish
#   ./build.sh release                                # same, picking the version with fzf
#   ./build.sh --keep-export                          # keep build/export/MacClipboard.app after packaging

set -eo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "${ROOT_DIR}"

# Configuration
PROJECT_NAME="MacClipboard"
SCHEME_NAME="MacClipboard"
CONFIGURATION="Release"
PBXPROJ="${PROJECT_NAME}.xcodeproj/project.pbxproj"
ARCHIVE_PATH="./build/MacClipboard.xcarchive"
EXPORT_PATH="./build/export"
APP_PATH="./build/export/MacClipboard.app"
ENTITLEMENTS_PATH="./MacClipboard/MacClipboard.entitlements"
ZIP_PATH="./build/MacClipboard.zip"
DMG_PATH="./build/MacClipboard-Installer.dmg"
APPCAST_PATH="./build/appcast.xml"
INFO_PLIST_PATH="./MacClipboard/Info.plist"
RELEASE_DOWNLOAD_URL="https://github.com/rakodev/mac-clipboard/releases/download"
RELEASE_BRANCH="main"
COMMIT_EMAIL="1496381+rakodev@users.noreply.github.com"

# Signing Configuration
#
# The Developer ID identity is looked up in the keychain rather than written down here, because
# the common name of that certificate is the holder's legal name and this repository is public.
# Set MACCLIPBOARD_DEVELOPER_ID to skip the lookup.
#
# TEAM_ID stays literal, and must: it is pinned into the app's designated requirement below, and
# every user's Accessibility grant is keyed on that requirement, so it cannot be derived from
# whatever certificate happens to be installed. It is an opaque account identifier rather than a
# name, and anyone can already read it out of the shipped app with `codesign -dv`.
DEVELOPER_ID="${MACCLIPBOARD_DEVELOPER_ID:-}"
TEAM_ID="K542B2Z65M"
KEYCHAIN_PROFILE="MacClipboard-Notarize"

# Homebrew Tap Configuration
HOMEBREW_TAP_PATH="../homebrew-tap"
HOMEBREW_CASK_REL="Casks/macclipboard.rb"
HOMEBREW_CASK_FILE="${HOMEBREW_TAP_PATH}/${HOMEBREW_CASK_REL}"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

fail() {
    echo -e "${RED}❌ $1${NC}" >&2
    shift
    for line in "$@"; do
        echo -e "   ${line}" >&2
    done
    exit 1
}

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# The archive's intermediate build product is another bundle with the release bundle id, and
# LaunchServices registers it wherever it sits, so it counts as a duplicate install: two copies under
# one bundle id are what breaks an Accessibility grant. The archive keeps everything worth keeping.
remove_release_derived_data() {
    local stale_app
    [ -d "${ROOT_DIR}/build/DerivedDataRelease" ] || return 0
    while IFS= read -r -d '' stale_app; do
        "${LSREGISTER}" -u "$stale_app" 2>/dev/null || true
    done < <(find "${ROOT_DIR}/build/DerivedDataRelease" -name "${PROJECT_NAME}.app" -type d -print0 2>/dev/null)
    rm -rf "${ROOT_DIR:?}/build/DerivedDataRelease"
}

# Sparkle's generate_keys and sign_update ship inside its SwiftPM artifact, in the project's shared
# DerivedData folder (the archive below builds in a folder of its own).
locate_sparkle_tools() {
    # netrc: Sparkle is public, and the default keychain provider can block on a prompt for github.com credentials.
    xcodebuild -resolvePackageDependencies -project "${PROJECT_NAME}.xcodeproj" -scheme "${SCHEME_NAME}" \
        -packageAuthorizationProvider netrc -onlyUsePackageVersionsFromResolvedFile -quiet > /dev/null || \
        fail "Could not resolve the Swift packages at the versions in Package.resolved"
    local build_dir
    build_dir=$(xcodebuild -project "${PROJECT_NAME}.xcodeproj" -scheme "${SCHEME_NAME}" -configuration "${CONFIGURATION}" \
        -showBuildSettings -packageAuthorizationProvider netrc 2>/dev/null | awk -F' = ' '!found && $1 ~ /^ *BUILD_DIR$/ { print $2; found = 1 }' || true)
    SPARKLE_BIN="${build_dir%/Build/Products}/SourcePackages/artifacts/sparkle/Sparkle/bin"
    for tool in sign_update generate_keys; do
        if [ -z "$build_dir" ] || [ ! -x "${SPARKLE_BIN}/${tool}" ]; then
            fail "Sparkle's ${tool} was not found in ${SPARKLE_BIN}"
        fi
    done
}

# ============================================================================
# ARGUMENTS
# ============================================================================

CREATE_RELEASE=false
KEEP_EXPORT=false
NEW_VERSION=""
RELEASE_NOTES=""

for arg in "$@"; do
    case "$arg" in
        release) CREATE_RELEASE=true ;;
        --keep-export) KEEP_EXPORT=true ;;
        --version=*) NEW_VERSION="${arg#*=}" ;;
        --notes=*) RELEASE_NOTES="${arg#*=}" ;;
        *) fail "Unknown argument: ${arg}" "Usage: ./build.sh [release [--version=X.Y.Z] [--notes=\"...\"]] [--keep-export]" ;;
    esac
done

if [ "$CREATE_RELEASE" = false ] && { [ -n "$NEW_VERSION" ] || [ -n "$RELEASE_NOTES" ]; }; then
    fail "--version and --notes only apply to ./build.sh release"
fi

# ============================================================================
# FAILURE HANDLING
# ============================================================================
# Until the version bump is committed, a failure restores project.pbxproj so the tree is exactly
# as preflight found it, with nothing committed or pushed. After that, it says what is left to do.

BUMP_WRITTEN=false
BUMP_COMMITTED=false
RELEASE_STEP=""

on_exit() {
    local status=$?
    [ "$status" -eq 0 ] && return 0

    # A failed run must not leave a loose release-id copy behind any more than a successful one.
    if [ "$KEEP_EXPORT" = false ] && [ -d "${ROOT_DIR}/${APP_PATH#./}" ]; then
        "${LSREGISTER}" -u "${ROOT_DIR}/${APP_PATH#./}" 2>/dev/null || true
        rm -rf "${ROOT_DIR:?}/${APP_PATH#./}"
    fi
    remove_release_derived_data

    if [ "$BUMP_WRITTEN" = true ] && [ "$BUMP_COMMITTED" = false ]; then
        git -C "${ROOT_DIR}" checkout -- "${PBXPROJ}"
        echo -e "${YELLOW}↩️  Restored ${PBXPROJ}. Nothing was committed, tagged or pushed.${NC}" >&2
    elif [ -n "$RELEASE_STEP" ]; then
        echo -e "${RED}❌ Release stopped. Done so far: ${RELEASE_STEP}.${NC}" >&2
        echo -e "${RED}   Finish the remaining steps by hand (DISTRIBUTION.md lists them in order).${NC}" >&2
    fi
}
trap on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# ============================================================================
# PREFLIGHT (release mode checks everything here before changing anything)
# ============================================================================

if ! command -v xcodebuild &> /dev/null; then
    fail "Xcode command line tools not found" "Install them with: xcode-select --install"
fi

if [ "$CREATE_RELEASE" = true ]; then
    echo -e "${BLUE}📦 Release mode: preflight${NC}"

    # A dirty tree is refused, untracked files included: the release has to be built from exactly
    # the commit it tags.
    if [ -n "$(git status --porcelain --untracked-files=normal)" ]; then
        git status --short --untracked-files=normal >&2
        fail "The working tree has uncommitted changes (listed above)" \
            "Commit or stash them, then re-run. The release commits only the version bump."
    fi

    CURRENT_BRANCH=$(git branch --show-current)
    if [ "$CURRENT_BRANCH" != "$RELEASE_BRANCH" ]; then
        fail "Releases are cut from ${RELEASE_BRANCH}; this checkout is on '${CURRENT_BRANCH}'"
    fi

    if [ "$(git config --local user.email)" != "$COMMIT_EMAIL" ]; then
        fail "This repo's local user.email is not ${COMMIT_EMAIL}" \
            "Run: git config --local user.email ${COMMIT_EMAIL}"
    fi

    git fetch --quiet origin "$RELEASE_BRANCH" || fail "git fetch origin ${RELEASE_BRANCH} failed"
    BEHIND=$(git rev-list --count "HEAD..origin/${RELEASE_BRANCH}")
    if [ "$BEHIND" -ne 0 ]; then
        fail "${RELEASE_BRANCH} is ${BEHIND} commit(s) behind origin/${RELEASE_BRANCH}" "Pull first, then re-run."
    fi
    UNPUSHED=$(git log --oneline "origin/${RELEASE_BRANCH}..HEAD")
    if [ -n "$UNPUSHED" ]; then
        echo -e "${YELLOW}📤 These local commits will be pushed with the release:${NC}"
        echo "$UNPUSHED"
    fi

    if ! command -v gh &> /dev/null; then
        fail "GitHub CLI (gh) is required for release mode" "Install it with: brew install gh, then: gh auth login"
    fi
    if ! gh auth status &> /dev/null; then
        fail "GitHub CLI is not authenticated" "Run: gh auth login"
    fi
    # Authenticated is not authorized: a read-only login would push the tag and then fail to publish.
    if [ "$(gh api 'repos/{owner}/{repo}' --jq .permissions.push 2>/dev/null)" != "true" ]; then
        fail "This GitHub login cannot write to the repository, so it cannot publish the release" "Run: gh auth login, with the repo scope"
    fi

    if ! command -v create-dmg &> /dev/null; then
        fail "create-dmg is required for release mode (the cask installs the DMG)" "Install it with: brew install create-dmg"
    fi

    if [ -z "$NEW_VERSION" ] && ! command -v fzf &> /dev/null; then
        fail "fzf is needed to pick the version interactively" "Pass --version=X.Y.Z, or install it with: brew install fzf"
    fi

    if [ ! -d "${HOMEBREW_TAP_PATH}" ] || \
        [ "$(git -C "${HOMEBREW_TAP_PATH}" rev-parse --show-toplevel 2>/dev/null)" != "$(cd "${HOMEBREW_TAP_PATH}" && pwd -P)" ]; then
        fail "No Homebrew tap repo at ${HOMEBREW_TAP_PATH}" "Clone rakodev/homebrew-tap beside this repo."
    fi
    TAP_BRANCH=$(git -C "${HOMEBREW_TAP_PATH}" ls-remote --symref origin HEAD | awk '/^ref:/ { sub("refs/heads/", "", $2); print $2 }' || true)
    if [ -z "$TAP_BRANCH" ]; then
        fail "Could not read the tap's default branch from origin"
    fi
    if [ "$(git -C "${HOMEBREW_TAP_PATH}" branch --show-current)" != "$TAP_BRANCH" ]; then
        fail "The tap is not on its default branch (${TAP_BRANCH})"
    fi
    if [ "$(git -C "${HOMEBREW_TAP_PATH}" config --local user.email)" != "$COMMIT_EMAIL" ]; then
        fail "The tap's local user.email is not ${COMMIT_EMAIL}" \
            "Run: git -C ${HOMEBREW_TAP_PATH} config --local user.email ${COMMIT_EMAIL}"
    fi
    git -C "${HOMEBREW_TAP_PATH}" fetch --quiet origin "$TAP_BRANCH" || fail "git fetch in the tap failed"
    TAP_BEHIND=$(git -C "${HOMEBREW_TAP_PATH}" rev-list --count "HEAD..origin/${TAP_BRANCH}")
    if [ "$TAP_BEHIND" -ne 0 ]; then
        fail "The tap is ${TAP_BEHIND} commit(s) behind origin/${TAP_BRANCH}" "Pull it first, then re-run."
    fi
    if [ ! -f "${HOMEBREW_CASK_FILE}" ]; then
        fail "No ${HOMEBREW_CASK_FILE}"
    fi
    # The tap step rewrites these with sed, so each must appear exactly once.
    if [ "$(grep -c 'version "' "${HOMEBREW_CASK_FILE}")" -ne 1 ] || [ "$(grep -c 'sha256 "' "${HOMEBREW_CASK_FILE}")" -ne 1 ]; then
        fail "${HOMEBREW_CASK_FILE} must hold exactly one version \"...\" and one sha256 \"...\" line"
    fi
    TAP_UNPUSHED=$(git -C "${HOMEBREW_TAP_PATH}" log --oneline "origin/${TAP_BRANCH}..HEAD")
    if [ -n "$TAP_UNPUSHED" ]; then
        echo -e "${YELLOW}📤 These local tap commits will be pushed with the cask update:${NC}"
        echo "$TAP_UNPUSHED"
    fi
    if [ -n "$(git -C "${HOMEBREW_TAP_PATH}" status --porcelain -- "${HOMEBREW_CASK_REL}")" ]; then
        echo -e "${YELLOW}📝 ${HOMEBREW_CASK_REL} has uncommitted edits; they will be published with the new version:${NC}"
        git -C "${HOMEBREW_TAP_PATH}" --no-pager diff --stat HEAD -- "${HOMEBREW_CASK_REL}"
    fi
fi

# Resolve the Developer ID certificate, restricted to this project's team.
#
# The team restriction is not tidiness: the designated requirement pinned further down names
# TEAM_ID, so signing with an identity from another team would produce an app that no existing
# install recognises as an upgrade. Better to refuse than to sign with whichever certificate
# sorted first. Read into a variable first: with pipefail, `grep -q` closing a pipe early could fail
# the check.
SIGNING_IDENTITIES=$(security find-identity -v -p codesigning || true)
if [ -z "${DEVELOPER_ID}" ]; then
    DEVELOPER_ID=$(grep "Developer ID Application" <<< "${SIGNING_IDENTITIES}" \
        | grep -F "(${TEAM_ID})" \
        | head -1 \
        | sed -E 's/^[[:space:]]*[0-9]+\)[[:space:]]+[0-9A-Fa-f]+[[:space:]]+"(.*)"[[:space:]]*$/\1/' || true)
fi

if [ -z "${DEVELOPER_ID}" ]; then
    fail "No Developer ID Application certificate for team ${TEAM_ID}" \
        "Create one in Xcode: Settings → Accounts → Manage Certificates → + → Developer ID Application" \
        "Or set MACCLIPBOARD_DEVELOPER_ID to the identity to sign with."
fi

if [[ "${DEVELOPER_ID}" != *"(${TEAM_ID})"* ]]; then
    fail "The signing identity does not belong to team ${TEAM_ID}" \
        "Signing with another team breaks the pinned designated requirement, and with it every" \
        "user's Accessibility grant. Unset MACCLIPBOARD_DEVELOPER_ID to use the keychain lookup."
fi

if [[ "${DEVELOPER_ID}" != "Developer ID Application: "* ]] || \
    ! grep -qF "\"${DEVELOPER_ID}\"" <<< "${SIGNING_IDENTITIES}"; then
    fail "MACCLIPBOARD_DEVELOPER_ID is not a valid Developer ID Application identity in the keychain"
fi

# Reported without the certificate's common name, which is a person's name: build output gets
# pasted into issues on a public repository.
echo -e "${GREEN}✅ Signing identity found for team ${TEAM_ID}${NC}"

if xcrun notarytool history --keychain-profile "${KEYCHAIN_PROFILE}" &> /dev/null; then
    SKIP_NOTARIZATION=false
    echo -e "${GREEN}✅ Notarization profile ${KEYCHAIN_PROFILE} is usable${NC}"
elif [ "$CREATE_RELEASE" = true ]; then
    fail "Notarization profile ${KEYCHAIN_PROFILE} is not usable; a release must be notarized" \
        "Run: xcrun notarytool store-credentials \"${KEYCHAIN_PROFILE}\" --apple-id \"YOUR_EMAIL\" --team-id \"${TEAM_ID}\""
else
    echo -e "${YELLOW}⚠️  Notarization credentials not found. Skipping notarization.${NC}"
    echo "To enable notarization, run:"
    echo "  xcrun notarytool store-credentials \"${KEYCHAIN_PROFILE}\" --apple-id \"YOUR_EMAIL\" --team-id \"${TEAM_ID}\""
    echo ""
    SKIP_NOTARIZATION=true
fi

if [ "$CREATE_RELEASE" = true ]; then
    # Installed copies accept only an update signed by the key whose public half they carry as
    # SUPublicEDKey, so a release signed with any other key would reach nobody.
    locate_sparkle_tools
    KEYCHAIN_ED_KEY=$("${SPARKLE_BIN}/generate_keys" -p) || \
        fail "No usable Sparkle EdDSA signing key in the login keychain" "${KEYCHAIN_ED_KEY}" \
            "If it is missing, restore it from its backup: ${SPARKLE_BIN}/generate_keys -f <backup-file> (DISTRIBUTION.md, Sparkle)." \
            "Never generate a new one: installed copies would reject every update signed with it."
    PLIST_ED_KEY=$(/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" "${INFO_PLIST_PATH}" 2>/dev/null) || \
        fail "No SUPublicEDKey in ${INFO_PLIST_PATH}"
    if [ "$KEYCHAIN_ED_KEY" != "$PLIST_ED_KEY" ]; then
        fail "The keychain's Sparkle key does not match SUPublicEDKey in ${INFO_PLIST_PATH}" \
            "Keychain: ${KEYCHAIN_ED_KEY}" "Info.plist: ${PLIST_ED_KEY}"
    fi
    # sign_update is a different binary from the generate_keys that created the key, so macOS may ask
    # once for keychain access; better now than after notarization.
    echo -e "${YELLOW}🔑 Checking that sign_update can use the key (choose Always Allow if macOS asks)...${NC}"
    SIGN_PROBE=$(mktemp)
    if ! SIGN_PROBE_OUTPUT=$("${SPARKLE_BIN}/sign_update" -p "$SIGN_PROBE"); then
        rm -f "$SIGN_PROBE"
        fail "sign_update could not sign with the keychain key" "${SIGN_PROBE_OUTPUT}"
    fi
    rm -f "$SIGN_PROBE"
    echo -e "${GREEN}✅ Sparkle signing key found and matches SUPublicEDKey${NC}"

    LATEST_TAG=$(git describe --tags --abbrev=0 2>/dev/null || echo "v0.0.0")
    LATEST_VERSION=${LATEST_TAG#v}
    echo ""
    echo -e "${CYAN}Current version: ${YELLOW}v${LATEST_VERSION}${NC}"

    if [ -z "$NEW_VERSION" ]; then
        IFS='.' read -r MAJOR MINOR PATCH <<< "$LATEST_VERSION"
        MAJOR=${MAJOR:-0}
        MINOR=${MINOR:-0}
        PATCH=${PATCH:-0}
        NEXT_PATCH="$MAJOR.$MINOR.$((PATCH + 1))"
        NEXT_MINOR="$MAJOR.$((MINOR + 1)).0"
        NEXT_MAJOR="$((MAJOR + 1)).0.0"

        echo -e "${CYAN}Select new version:${NC}"
        VERSION_CHOICE=$(echo -e "patch → v${NEXT_PATCH}\nminor → v${NEXT_MINOR}\nmajor → v${NEXT_MAJOR}\ncustom" | fzf --height=7 --reverse --prompt="Version: ")
        case "$VERSION_CHOICE" in
            "patch"*) NEW_VERSION="$NEXT_PATCH" ;;
            "minor"*) NEW_VERSION="$NEXT_MINOR" ;;
            "major"*) NEW_VERSION="$NEXT_MAJOR" ;;
            "custom")
                echo -e "${CYAN}Enter custom version (without 'v' prefix):${NC}"
                read -r NEW_VERSION
                ;;
            *) fail "No version selected" ;;
        esac
    fi

    if ! [[ "$NEW_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        fail "The version must look like X.Y.Z (got: '${NEW_VERSION}')"
    fi
    if [ "$NEW_VERSION" = "$LATEST_VERSION" ] || \
        [ "$(printf '%s\n%s\n' "$LATEST_VERSION" "$NEW_VERSION" | sort -V | tail -1)" != "$NEW_VERSION" ]; then
        fail "v${NEW_VERSION} is not newer than v${LATEST_VERSION}"
    fi
    TAG="v${NEW_VERSION}"
    if git rev-parse -q --verify "refs/tags/${TAG}" > /dev/null; then
        fail "Tag ${TAG} already exists locally"
    fi
    REMOTE_TAG=$(git ls-remote --tags origin "refs/tags/${TAG}") || fail "Could not list origin's tags"
    if [ -n "$REMOTE_TAG" ]; then
        fail "Tag ${TAG} already exists on origin"
    fi
    if GH_RELEASE=$(gh release view "$TAG" 2>&1); then
        fail "A GitHub release ${TAG} already exists"
    elif [[ "$GH_RELEASE" != *"release not found"* ]]; then
        fail "Could not check for an existing GitHub release ${TAG}" "$GH_RELEASE"
    fi
    echo -e "${GREEN}✅ New version: ${TAG}${NC}"

    if [ -z "$RELEASE_NOTES" ]; then
        echo -e "${CYAN}Enter release notes (press Enter for default, or type custom notes):${NC}"
        read -r RELEASE_NOTES
    fi
    if [ -z "$RELEASE_NOTES" ]; then
        RELEASE_NOTES="MacClipboard ${TAG} - Clipboard history manager for macOS"
    fi

    echo -e "${YELLOW}🧪 Running tests...${NC}"
    if ! xcodebuild test \
        -project "${PROJECT_NAME}.xcodeproj" \
        -scheme "${SCHEME_NAME}" \
        -destination "platform=macOS" \
        -packageAuthorizationProvider netrc \
        -quiet; then
        fail "Tests failed. Nothing was changed."
    fi
    echo -e "${GREEN}✅ Tests passed${NC}"
    echo -e "${GREEN}✅ Preflight passed${NC}"
    echo ""

    # The bump stays in the working tree until the artifacts are validated; on_exit undoes it.
    echo -e "${YELLOW}📝 Writing version ${NEW_VERSION} into the Xcode project (not committed yet)...${NC}"
    BUMP_WRITTEN=true
    sed -i '' "s/MARKETING_VERSION = [^;]*;/MARKETING_VERSION = ${NEW_VERSION};/g" "${PBXPROJ}"
    # Highest build number in the file, not the first: every target carries one, and a build number
    # that goes down breaks update ordering.
    CURRENT_BUILD=$(grep -o 'CURRENT_PROJECT_VERSION = [0-9]*;' "${PBXPROJ}" | grep -o '[0-9][0-9]*' | sort -n | tail -1)
    NEW_BUILD=$((CURRENT_BUILD + 1))
    sed -i '' "s/CURRENT_PROJECT_VERSION = [^;]*;/CURRENT_PROJECT_VERSION = ${NEW_BUILD};/g" "${PBXPROJ}"
    echo -e "${GREEN}✅ Version ${NEW_VERSION} (build ${NEW_BUILD}) written${NC}"
    echo ""
fi

# ============================================================================
# BUILD WORKFLOW
# ============================================================================

echo -e "${GREEN}🚀 Building MacClipboard for distribution...${NC}"

mkdir -p build
echo -e "${YELLOW}🧹 Cleaning previous builds...${NC}"
rm -rf build/*

# Build archive with Developer ID signing and Hardened Runtime
#
# -derivedDataPath keeps the intermediate build product inside build/, which this script wipes on
# every run. Without it the archive lands in the shared DerivedData as another bundle carrying the
# release bundle id, LaunchServices registers it, and the app then correctly reports a duplicate
# install to the user, for a copy that is only a leftover of building the release.
echo -e "${YELLOW}🔨 Building archive...${NC}"
xcodebuild archive \
    -project "${PROJECT_NAME}.xcodeproj" \
    -scheme "${SCHEME_NAME}" \
    -configuration "${CONFIGURATION}" \
    -archivePath "${ARCHIVE_PATH}" \
    -derivedDataPath "./build/DerivedDataRelease" \
    -destination "generic/platform=macOS" \
    -packageAuthorizationProvider netrc \
    -onlyUsePackageVersionsFromResolvedFile \
    CODE_SIGN_IDENTITY="${DEVELOPER_ID}" \
    DEVELOPMENT_TEAM="${TEAM_ID}" \
    CODE_SIGN_STYLE="Manual" \
    CODE_SIGNING_REQUIRED=YES \
    CODE_SIGNING_ALLOWED=YES \
    ENABLE_HARDENED_RUNTIME=YES

# Create export options plist for Developer ID distribution
cat > build/ExportOptions.plist << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>developer-id</string>
    <key>teamID</key>
    <string>${TEAM_ID}</string>
    <key>signingStyle</key>
    <string>manual</string>
    <key>signingCertificate</key>
    <string>Developer ID Application</string>
</dict>
</plist>
EOF

echo -e "${YELLOW}📦 Exporting app...${NC}"
xcodebuild -exportArchive \
    -archivePath "${ARCHIVE_PATH}" \
    -exportPath "${EXPORT_PATH}" \
    -exportOptionsPlist build/ExportOptions.plist

# Re-sign with proper designated requirements
# This ensures macOS recognizes the app as the same app across updates, preserving every user's
# Accessibility grant. Without this, cdhash changes every build.
echo -e "${YELLOW}🔏 Re-signing with stable designated requirements...${NC}"

# Only the main bundle is re-signed, never with --deep: the export has already signed nested code
# (checked below), and Sparkle's helpers each need their own flags (DISTRIBUTION.md, Sparkle).

# Sign the main app with stable designated requirement
# Using identifier + team ID (not cdhash) so macOS recognizes app across updates
#
# --entitlements is mandatory here: codesign --force replaces the signature wholesale, so omitting
# it silently ships an app with no entitlements at all, which is what 0.1.13 and every release
# before it did. The check below fails the build if that regresses.
codesign --force --sign "${DEVELOPER_ID}" \
    --options runtime \
    --entitlements "${ENTITLEMENTS_PATH}" \
    -r='designated => identifier "com.macclipboard.app" and anchor apple generic and certificate leaf[subject.OU] = "K542B2Z65M"' \
    "${APP_PATH}"

# Verify code signature (without --strict as it conflicts with custom designated requirements)
echo -e "${YELLOW}🔍 Verifying code signature...${NC}"
codesign --verify --deep --verbose=2 "${APP_PATH}"

# Show the designated requirement that was set
echo -e "${YELLOW}🔍 Checking designated requirements...${NC}"
codesign -d -r- "${APP_PATH}" 2>&1

# Confirm what actually shipped is exactly the declared set: nothing lost to the re-sign, and no
# debug-only get-task-allow, which notarization rejects. xml1 puts both in one key order.
echo -e "${YELLOW}🔍 Checking shipped entitlements...${NC}"
SHIPPED_ENTITLEMENTS=$(codesign -d --entitlements - --xml "${APP_PATH}" 2>/dev/null | plutil -convert xml1 -o - - 2>/dev/null || true)
DECLARED_ENTITLEMENTS=$(plutil -convert xml1 -o - "${ENTITLEMENTS_PATH}")

if [ "${SHIPPED_ENTITLEMENTS}" != "${DECLARED_ENTITLEMENTS}" ]; then
    fail "The signed app's entitlements are not exactly those in ${ENTITLEMENTS_PATH}" \
        "Shipped: $(tr -d '\n\t' <<< "${SHIPPED_ENTITLEMENTS:-none}")"
fi

# Sparkle ships its helpers ad hoc signed and relies on Xcode's Developer ID export to re-sign them;
# notarization rejects any it missed, so check here rather than after the upload.
echo -e "${YELLOW}🔍 Checking embedded code signatures...${NC}"
while IFS= read -r -d '' nested; do
    NESTED_NAME="${nested#"${APP_PATH}"/}"
    NESTED_SIGNATURE=$(codesign -dvv "$nested" 2>&1) || fail "Unsigned embedded code: ${NESTED_NAME}"
    if ! grep -q "^TeamIdentifier=${TEAM_ID}$" <<< "${NESTED_SIGNATURE}" || \
        ! grep -q "^Timestamp=" <<< "${NESTED_SIGNATURE}" || \
        { [[ "$(file -b "$nested")" == *executable* ]] && ! grep -q "^CodeDirectory .*flags=.*runtime" <<< "${NESTED_SIGNATURE}"; }; then
        fail "${NESTED_NAME} is not signed by team ${TEAM_ID} with a secure timestamp (and hardened runtime, for an executable)" \
            "Notarization would reject it. DISTRIBUTION.md (Sparkle) has the signing order for Sparkle's helpers."
    fi
done < <(find "${APP_PATH}/Contents/Frameworks" -type f -perm -u+x -print0)

echo -e "${GREEN}✅ Entitlements verified${NC}"
echo -e "${GREEN}✅ Code signature verified${NC}"

if [ "$CREATE_RELEASE" = true ]; then
    BUILT_VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${APP_PATH}/Contents/Info.plist")
    if [ "$BUILT_VERSION" != "$NEW_VERSION" ]; then
        fail "The built app reports version ${BUILT_VERSION}, expected ${NEW_VERSION}"
    fi
    # Read now for the appcast: the loose app is deleted after packaging.
    BUILT_BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "${APP_PATH}/Contents/Info.plist")
    if [ "$BUILT_BUILD" != "$NEW_BUILD" ]; then
        fail "The built app reports build ${BUILT_BUILD}, expected ${NEW_BUILD}"
    fi
    BUILT_MINIMUM_SYSTEM=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "${APP_PATH}/Contents/Info.plist")
fi

APP_NOTARIZED=false
if [ "$SKIP_NOTARIZATION" = false ]; then
    echo -e "${YELLOW}🗜️  Creating ZIP for notarization...${NC}"
    ditto -c -k --keepParent "${APP_PATH}" "${ZIP_PATH}"

    echo -e "${YELLOW}📤 Submitting for notarization (this may take a few minutes)...${NC}"
    xcrun notarytool submit "${ZIP_PATH}" \
        --keychain-profile "${KEYCHAIN_PROFILE}" \
        --wait

    echo -e "${YELLOW}📎 Stapling notarization ticket...${NC}"
    xcrun stapler staple "${APP_PATH}"

    # Checked here because the loose app is deleted after packaging.
    echo -e "${YELLOW}🔍 Validating the stapled app...${NC}"
    xcrun stapler validate "${APP_PATH}"
    spctl -a -vvv -t install "${APP_PATH}"
    APP_NOTARIZED=true
    echo -e "${GREEN}✅ App notarized, stapled and accepted by Gatekeeper${NC}"

    rm -f "${ZIP_PATH}"
fi

echo -e "${YELLOW}🗜️  Creating ZIP archive...${NC}"
# Not `zip -r`: it stores Sparkle.framework's symlinks as copies, which breaks the framework's signature.
ditto -c -k --sequesterRsrc --keepParent "${APP_PATH}" "${ZIP_PATH}"

DMG_NOTARIZED=false
if command -v create-dmg &> /dev/null; then
    echo -e "${YELLOW}💿 Creating DMG installer...${NC}"
    rm -f "${DMG_PATH}"

    # create-dmg can exit non-zero after writing a good image, so the file is what gets checked.
    create-dmg \
        --volname "MacClipboard" \
        --window-pos 200 120 \
        --window-size 600 400 \
        --icon-size 100 \
        --icon "MacClipboard.app" 150 185 \
        --hide-extension "MacClipboard.app" \
        --app-drop-link 450 185 \
        --no-internet-enable \
        "${DMG_PATH}" \
        "${APP_PATH}" || true

    if [ ! -f "${DMG_PATH}" ]; then
        fail "DMG creation failed"
    fi
    echo -e "${GREEN}✅ DMG created${NC}"

    # Sign, notarize, staple, in that order only: codesign rewrites the image, which silently drops a
    # ticket already stapled to it. The fixed identifier keeps the file name out of what is signed.
    echo -e "${YELLOW}🔏 Signing DMG...${NC}"
    codesign --force --sign "${DEVELOPER_ID}" --timestamp --identifier "com.macclipboard.installer" "${DMG_PATH}"
    codesign --verify --verbose=2 "${DMG_PATH}"

    if [ "$SKIP_NOTARIZATION" = false ]; then
        echo -e "${YELLOW}📤 Notarizing DMG...${NC}"
        xcrun notarytool submit "${DMG_PATH}" \
            --keychain-profile "${KEYCHAIN_PROFILE}" \
            --wait
        xcrun stapler staple "${DMG_PATH}"
        xcrun stapler validate "${DMG_PATH}"
        # What Gatekeeper does when the download is opened: the one check that needs the signature
        # and the ticket together, so it fails if either step above regresses.
        spctl -a -t open --context context:primary-signature -vv "${DMG_PATH}" || \
            fail "Gatekeeper rejected the DMG" "Expected accepted, with source=Notarized Developer ID"
        DMG_NOTARIZED=true
        echo -e "${GREEN}✅ DMG notarized and stapled${NC}"
    fi
else
    echo -e "${RED}⚠️  create-dmg not found. DMG will not be created.${NC}"
    echo -e "${RED}   Install it with: brew install create-dmg${NC}"
fi

# ============================================================================
# CLEAN UP THE LOOSE EXPORTED APP
# ============================================================================
# The exported bundle is now inside the ZIP and the DMG, so the copy in build/export is dead
# weight, and not harmless dead weight: macOS registers every .app it can see, so it turns up as a
# second "MacClipboard" in Spotlight and counts as a duplicate install. Two copies under one bundle
# id are exactly what breaks an Accessibility grant, and the app warns the user when it finds them.
# Pass --keep-export when you need the bundle on disk to inspect it.
if [ "$KEEP_EXPORT" = false ] && [ -f "${ZIP_PATH}" ] && [ -d "${APP_PATH}" ]; then
    echo -e "${YELLOW}🧹 Removing the loose exported app (kept in the ZIP and DMG)...${NC}"
    # Unregister before deleting so LaunchServices drops the entry instead of keeping a record
    # that points at a path which no longer exists.
    "${LSREGISTER}" -u "${APP_PATH}" 2>/dev/null || true
    rm -rf "${APP_PATH}"
    EXPORT_CLEANED=true
fi
remove_release_derived_data

# Say something if this machine still has copies that would break a user's Accessibility grant.
# Report only: deciding which copy to keep is the owner's call, and --fix does that.
if [ -x "./scripts/clean-dev-artifacts.sh" ]; then
    ./scripts/clean-dev-artifacts.sh || true
fi

echo ""
echo -e "${GREEN}✅ Build completed successfully!${NC}"
if [ "${EXPORT_CLEANED:-false}" = true ]; then
    echo -e "${GREEN}📁 App: packaged into the ZIP and DMG below (rerun with --keep-export to keep ${APP_PATH})${NC}"
else
    echo -e "${GREEN}📁 App location: ${APP_PATH}${NC}"
fi
echo -e "${GREEN}📁 ZIP archive: ${ZIP_PATH}${NC}"
if [ -f "${DMG_PATH}" ]; then
    echo -e "${GREEN}📁 DMG installer: ${DMG_PATH}${NC}"
fi

echo ""
if [ "$SKIP_NOTARIZATION" = false ]; then
    echo -e "${GREEN}🎉 MacClipboard is signed and notarized - ready for distribution!${NC}"
else
    echo -e "${YELLOW}⚠️  App is signed but NOT notarized.${NC}"
    echo -e "${YELLOW}   Users will need to right-click → Open to bypass Gatekeeper.${NC}"
    echo -e "${YELLOW}   See DISTRIBUTION.md for notarization setup instructions.${NC}"
fi

# ============================================================================
# PUBLISH (release mode only, and only after every artifact is validated)
# ============================================================================

if [ "$CREATE_RELEASE" = true ]; then
    RELEASE_ASSETS=("${ZIP_PATH}" "${DMG_PATH}" "${APPCAST_PATH}")

    echo ""
    echo -e "${BLUE}🔍 Validating release artifacts...${NC}"
    if [ "$APP_NOTARIZED" != true ] || [ "$DMG_NOTARIZED" != true ]; then
        fail "The app and the DMG must both be notarized and stapled before publishing"
    fi

    # Installed copies read this through SUFeedURL (releases/latest/download/appcast.xml) and install
    # the ZIP it points at, which holds the stapled app.
    echo -e "${YELLOW}✍️  Signing the ZIP for Sparkle and writing the appcast...${NC}"
    ED_SIGNATURE=$("${SPARKLE_BIN}/sign_update" -p "${ZIP_PATH}") || fail "sign_update could not sign ${ZIP_PATH}" "${ED_SIGNATURE}"
    "${SPARKLE_BIN}/sign_update" --verify "${ZIP_PATH}" "${ED_SIGNATURE}" > /dev/null || \
        fail "The Sparkle signature of ${ZIP_PATH} does not verify"
    ZIP_LENGTH=$(stat -f %z "${ZIP_PATH}")
    cat > "${APPCAST_PATH}" << EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel>
        <title>MacClipboard</title>
        <item>
            <title>MacClipboard ${NEW_VERSION}</title>
            <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
            <sparkle:version>${BUILT_BUILD}</sparkle:version>
            <sparkle:shortVersionString>${NEW_VERSION}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>${BUILT_MINIMUM_SYSTEM}</sparkle:minimumSystemVersion>
            <enclosure url="${RELEASE_DOWNLOAD_URL}/${TAG}/${ZIP_PATH##*/}" length="${ZIP_LENGTH}" type="application/octet-stream" sparkle:edSignature="${ED_SIGNATURE}"/>
        </item>
    </channel>
</rss>
EOF
    xmllint --noout "${APPCAST_PATH}" || fail "${APPCAST_PATH} is not well-formed XML"

    for asset in "${RELEASE_ASSETS[@]}"; do
        if [ ! -s "$asset" ]; then
            fail "Missing release asset: ${asset}"
        fi
    done
    DMG_SHA256=$(shasum -a 256 "${DMG_PATH}") || fail "Could not hash ${DMG_PATH}"
    DMG_SHA256="${DMG_SHA256%% *}"
    if ! [[ "$DMG_SHA256" =~ ^[0-9a-f]{64}$ ]]; then
        fail "Unexpected SHA-256 for ${DMG_PATH}: '${DMG_SHA256}'"
    fi
    echo -e "${GREEN}✅ Artifacts validated${NC}"

    echo -e "${BLUE}📦 Publishing ${TAG}...${NC}"
    git commit --quiet -m "Bump version to ${NEW_VERSION}" -- "${PBXPROJ}"
    BUMP_COMMITTED=true
    RELEASE_STEP="committed the version bump locally (nothing pushed)"

    git tag "$TAG"
    RELEASE_STEP="committed the version bump and tagged ${TAG} locally (nothing pushed)"

    # Branch and tag land together or not at all.
    git push --atomic origin "HEAD:refs/heads/${RELEASE_BRANCH}" "refs/tags/${TAG}"
    RELEASE_STEP="pushed ${RELEASE_BRANCH} and ${TAG}; no GitHub release yet"
    echo -e "${GREEN}✅ Pushed ${RELEASE_BRANCH} and ${TAG}${NC}"

    gh release create "$TAG" "${RELEASE_ASSETS[@]}" \
        --verify-tag \
        --title "MacClipboard ${TAG}" \
        --notes "$RELEASE_NOTES"
    RELEASE_STEP="published GitHub release ${TAG}; the Homebrew tap is not updated yet"
    echo -e "${GREEN}✅ GitHub release ${TAG} created${NC}"

    echo -e "${BLUE}🍺 Updating Homebrew tap...${NC}"
    sed -i '' "s/version \"[^\"]*\"/version \"${NEW_VERSION}\"/" "${HOMEBREW_CASK_FILE}"
    sed -i '' "s/sha256 \"[^\"]*\"/sha256 \"${DMG_SHA256}\"/" "${HOMEBREW_CASK_FILE}"
    # Pathspec-limited, so nothing else staged in the tap can ride along.
    git -C "${HOMEBREW_TAP_PATH}" commit --quiet -m "Update macclipboard to ${TAG}" -- "${HOMEBREW_CASK_REL}"
    RELEASE_STEP="published ${TAG} and committed the cask locally; the tap is not pushed"
    git -C "${HOMEBREW_TAP_PATH}" push origin "$TAP_BRANCH"
    RELEASE_STEP=""
    echo -e "${GREEN}✅ Homebrew tap updated to ${TAG}${NC}"

    REPO_URL=$(gh repo view --json url -q .url || echo "https://github.com/rakodev/mac-clipboard")
    echo ""
    echo -e "${GREEN}🎉 Release ${TAG} published: ${REPO_URL}/releases/tag/${TAG}${NC}"
fi

echo ""
echo -e "${GREEN}Done!${NC}"
