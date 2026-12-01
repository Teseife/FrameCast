#!/usr/bin/env bash
# Builds a FrameCast release: a Release build signed with Developer ID, notarized and stapled, in a
# signed, notarized and stapled DMG, plus appcast.xml with a Sparkle-signed entry for it.
# Publishing (the GitHub Release and the appcast push) is a separate step: --publish.
# See RELEASING.md, "Making a release".
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  cat <<'EOF'
Usage: tools/release.sh [options]

  (no options)     Check everything, then build, sign, notarize and staple the app and the DMG,
                   and write appcast.xml. Publishes nothing.
  --preflight      Only run the checks, then stop.
  --skip-notarize  Build and sign, but don't notarize or staple. For testing the signing before
                   the notary profile exists. The result can't be published.
  --allow-dirty    Build even with uncommitted changes, or from a branch other than an
                   up-to-date main.
  --notes FILE     Release notes (Markdown or HTML) shown in the update window.
  --publish        Upload the DMG this script already built for the current version to a GitHub
                   Release on Teseife/FrameCast-releases, then commit and push appcast.xml there.
                   Builds nothing. Asks first.
  -h, --help       Show this.

Settings come from the environment: SIGN_IDENTITY, NOTARY_PROFILE, RELEASE_DIR, SENTRY_ORG,
SENTRY_PROJECT.
EOF
}

PREFLIGHT_ONLY=false
SKIP_NOTARIZE=false
ALLOW_DIRTY=false
PUBLISH=false
NOTES=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --preflight) PREFLIGHT_ONLY=true ;;
    --skip-notarize) SKIP_NOTARIZE=true ;;
    --allow-dirty) ALLOW_DIRTY=true ;;
    --publish) PUBLISH=true ;;
    --notes) NOTES="${2:?--notes needs a file}"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

# The official release's identity. Anyone releasing their own build sets all of these (and their
# own SUFeedURL and SUPublicEDKey in Resources/FrameCast-Info.plist).
TEAM_ID="${TEAM_ID:-G3Z9744R2J}"
SIGN_IDENTITY="${SIGN_IDENTITY:-Developer ID Application: thomas seife ($TEAM_ID)}"
NOTARY_PROFILE="${NOTARY_PROFILE:-framecast-notary}"
RELEASES_REPO="${RELEASES_REPO:-Teseife/FrameCast-releases}"
# Where crash reports go, and so where each build's debug symbols are uploaded.
SENTRY_ORG="${SENTRY_ORG:-sidwell-labs}"
SENTRY_PROJECT="${SENTRY_PROJECT:-framecast}"
CACHE="$HOME/Library/Caches/FrameCast"
# Kept out of the project: iCloud syncs the Desktop and adds Finder info that codesign rejects.
DERIVED_DATA="$CACHE/ReleaseDerivedData"
RELEASES_CLONE="$CACHE/FrameCast-releases"
ENTITLEMENTS="$PWD/Resources/FrameCast.entitlements"

step() { printf '\n==> %s\n' "$*"; }
fail() { printf '\nerror: %s\n' "$*" >&2; exit 1; }

setting() { sed -nE "s/^[[:space:]]*$1:[[:space:]]*\"?([^\"]*)\"?[[:space:]]*$/\1/p" project.yml | head -1; }
VERSION="$(setting MARKETING_VERSION)"
BUILD="$(setting CURRENT_PROJECT_VERSION)"
[[ -n "$VERSION" && -n "$BUILD" ]] || fail "Couldn't read MARKETING_VERSION and CURRENT_PROJECT_VERSION from project.yml."
TAG="v$VERSION"
DMG_NAME="FrameCast-$VERSION.dmg"
DOWNLOAD_PREFIX="https://github.com/$RELEASES_REPO/releases/download/$TAG/"
RELEASE_DIR="${RELEASE_DIR:-$CACHE/Release/$VERSION}"
APP="$RELEASE_DIR/FrameCast.app"
DMG="$RELEASE_DIR/$DMG_NAME"
FEED="$RELEASE_DIR/feed"   # generate_appcast's folder: the DMG, its notes and appcast.xml

# The releases repo holds appcast.xml. A clone in the cache, brought up to date each run.
update_releases_clone() {
  if [[ -d "$RELEASES_CLONE/.git" ]]; then
    [[ -z "$(git -C "$RELEASES_CLONE" status --porcelain)" ]] \
      || fail "$RELEASES_CLONE has uncommitted changes. Sort them out first."
    git -C "$RELEASES_CLONE" pull --quiet --ff-only \
      || fail "Couldn't update $RELEASES_CLONE from GitHub."
  else
    mkdir -p "$CACHE"
    gh repo clone "$RELEASES_REPO" "$RELEASES_CLONE" -- --quiet \
      || fail "Couldn't clone $RELEASES_REPO."
  fi
}

# Prints the CFBundleVersion and CFBundleShortVersionString of every item in an appcast, one per
# line as "build version".
appcast_versions() {
  python3 - "$1" <<'PY'
import sys, xml.etree.ElementTree as ET
ns = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'
for item in ET.parse(sys.argv[1]).getroot().iter('item'):
    enc = item.find('enclosure')
    attrs = enc.attrib if enc is not None else {}
    build = item.findtext(ns + 'version') or attrs.get(ns + 'version', '')
    short = item.findtext(ns + 'shortVersionString') or attrs.get(ns + 'shortVersionString', '')
    print(build.strip(), short.strip())
PY
}

# ---------------------------------------------------------------------------------------------
# --publish: upload what an earlier run built. Nothing is rebuilt, so what was checked is what
# goes out.
# ---------------------------------------------------------------------------------------------
if [[ "$PUBLISH" == true ]]; then
  command -v gh >/dev/null || fail "Install the GitHub CLI first: brew install gh"
  [[ -f "$DMG" && -f "$FEED/appcast.xml" ]] \
    || fail "Nothing built for $VERSION in $RELEASE_DIR. Run tools/release.sh first."
  [[ -f "$RELEASE_DIR/notarized" ]] \
    || fail "$DMG_NAME wasn't notarized (built with --skip-notarize). Build it again without that."
  xcrun stapler validate -q "$DMG" || fail "$DMG_NAME has no notarization ticket stapled."
  appcast_versions "$FEED/appcast.xml" | grep -qx "$BUILD $VERSION" \
    || fail "The built appcast.xml has no entry for $VERSION ($BUILD)."
  if gh release view "$TAG" --repo "$RELEASES_REPO" >/dev/null 2>&1; then
    fail "$RELEASES_REPO already has a release $TAG."
  fi
  update_releases_clone

  printf 'About to publish FrameCast %s (build %s):\n' "$VERSION" "$BUILD"
  printf '  - create the GitHub Release %s on %s with %s\n' "$TAG" "$RELEASES_REPO" "$DMG_NAME"
  printf '  - commit and push appcast.xml, which tells installed copies to update\n'
  read -r -p 'Publish? Type yes to go ahead: ' answer
  [[ "$answer" == yes ]] || { echo 'Nothing published.'; exit 1; }

  NOTES_ARGS=(--notes "FrameCast $VERSION")
  for ext in md html txt; do
    if [[ -f "$FEED/FrameCast-$VERSION.$ext" ]]; then NOTES_ARGS=(--notes-file "$FEED/FrameCast-$VERSION.$ext"); fi
  done
  step "Creating the GitHub Release $TAG"
  gh release create "$TAG" "$DMG" --repo "$RELEASES_REPO" --title "FrameCast $VERSION" "${NOTES_ARGS[@]}"
  # The download has to be live before the appcast points installed copies at it.
  step "Pushing appcast.xml"
  cp "$FEED/appcast.xml" "$RELEASES_CLONE/appcast.xml"
  git -C "$RELEASES_CLONE" add appcast.xml
  git -C "$RELEASES_CLONE" commit --quiet -m "FrameCast $VERSION (build $BUILD)"
  git -C "$RELEASES_CLONE" push --quiet
  printf '\nPublished. The download is at %s%s\n' "$DOWNLOAD_PREFIX" "$DMG_NAME"
  printf 'GitHub Pages serves the new appcast within a few minutes:\nhttps://teseife.github.io/FrameCast-releases/appcast.xml\n'
  exit 0
fi

# ---------------------------------------------------------------------------------------------
# Preflight
# ---------------------------------------------------------------------------------------------
step "Checking FrameCast $VERSION (build $BUILD)"
[[ "$(uname -s)" == Darwin ]] || fail "Releases are built on macOS."
command -v xcodegen >/dev/null || fail "Install XcodeGen first: brew install xcodegen"
command -v xcodebuild >/dev/null || fail "Install and select the full Xcode app first."
command -v gh >/dev/null || fail "Install the GitHub CLI first: brew install gh"
[[ -z "$NOTES" || -f "$NOTES" ]] || fail "No release notes file at $NOTES."

if [[ "$ALLOW_DIRTY" != true ]]; then
  [[ -z "$(git status --porcelain)" ]] \
    || fail "There are uncommitted changes. Commit them, or pass --allow-dirty for a test build."
  [[ "$(git rev-parse --abbrev-ref HEAD)" == main ]] \
    || fail "Releases are built from main. Pass --allow-dirty for a test build from this branch."
  git fetch --quiet origin main
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] \
    || fail "main isn't the same as origin/main. Pull or push first."
fi

security find-identity -v -p codesigning | grep -qF "\"$SIGN_IDENTITY\"" \
  || fail "The signing identity \"$SIGN_IDENTITY\" isn't in the keychain."

if [[ "$SKIP_NOTARIZE" != true ]]; then
  if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
    printf '\nerror: The notary profile "%s" isn'"'"'t in the keychain. Create it once:\n' "$NOTARY_PROFILE" >&2
    printf '  1. At https://account.apple.com, under Sign-In and Security, make an app-specific password.\n' >&2
    printf '  2. Run: xcrun notarytool store-credentials %s --apple-id <your Apple ID> --team-id %s\n' "$NOTARY_PROFILE" "$TEAM_ID" >&2
    printf '     and paste the app-specific password when it asks.\n' >&2
    printf 'Or pass --skip-notarize to test the build and signing without it.\n' >&2
    exit 1
  fi
fi

# The DMG's window: Finder lays it out, SetFile hides the app's extension.
command -v SetFile >/dev/null || fail "SetFile is missing. Install Xcode's command line tools: xcode-select --install"
[[ -f Resources/DMG/background.tiff ]] \
  || fail "Resources/DMG/background.tiff is missing. Run: swift Resources/DMG/make-background.swift"
[[ ! -e /Volumes/FrameCast ]] || fail "A volume named FrameCast is mounted. Eject it first, so the DMG's window can be laid out."

[[ -x Vendor/ffmpeg/ffmpeg ]] || fail "Vendor/ffmpeg/ffmpeg is missing. Run tools/build-ffmpeg.sh first."

# Crash reports are only readable with this build's debug symbols in Sentry.
command -v sentry >/dev/null \
  || fail "Install the Sentry CLI first: curl https://cli.sentry.dev/install -fsS | bash, then sentry auth login"
sentry auth status >/dev/null 2>&1 || fail "The Sentry CLI isn't signed in. Run: sentry auth login"

update_releases_clone
PUBLISHED="$(appcast_versions "$RELEASES_CLONE/appcast.xml")"
while read -r build version; do
  [[ -n "$build" ]] || continue
  [[ "$build" != "$BUILD" ]] || fail "Build $BUILD is already in the appcast. Raise CURRENT_PROJECT_VERSION in project.yml."
  [[ "$version" != "$VERSION" ]] || fail "Version $VERSION is already in the appcast. Raise MARKETING_VERSION in project.yml."
  (( BUILD > build )) || fail "Build $BUILD isn't higher than build $build in the appcast, so nobody would get it."
done <<<"$PUBLISHED"
if gh release view "$TAG" --repo "$RELEASES_REPO" >/dev/null 2>&1; then
  fail "$RELEASES_REPO already has a release $TAG. Raise MARKETING_VERSION in project.yml."
fi
echo "All checks passed."
if [[ "$PREFLIGHT_ONLY" == true ]]; then exit 0; fi

# ---------------------------------------------------------------------------------------------
# Build
# ---------------------------------------------------------------------------------------------
step "Building the Release configuration"
rm -rf "$RELEASE_DIR"
mkdir -p "$RELEASE_DIR"
xcodegen generate --quiet
FRAMECAST_REQUIRE_FFMPEG=1 xcodebuild \
  -project FrameCast.xcodeproj \
  -scheme FrameCast \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO \
  -quiet \
  clean build
ditto --norsrc --noextattr --noacl "$DERIVED_DATA/Build/Products/Release/FrameCast.app" "$APP"

PLIST="$APP/Contents/Info.plist"
[[ "$(plutil -extract CFBundleShortVersionString raw "$PLIST")" == "$VERSION" \
  && "$(plutil -extract CFBundleVersion raw "$PLIST")" == "$BUILD" ]] \
  || fail "The built app's version doesn't match project.yml."
[[ -x "$APP/Contents/Helpers/ffmpeg" ]] || fail "The built app has no bundled ffmpeg."

# ---------------------------------------------------------------------------------------------
# Debug symbols. Without them a crash report from this build shows addresses instead of function
# names. Signing doesn't change the binaries' UUIDs, so the build's dSYMs match what ships. A copy
# stays in the release folder too.
# ---------------------------------------------------------------------------------------------
step "Uploading debug symbols to Sentry"
PRODUCTS="$DERIVED_DATA/Build/Products/Release"
[[ -d "$PRODUCTS/FrameCast.app.dSYM" ]] || fail "The build made no FrameCast.app.dSYM."
mkdir -p "$RELEASE_DIR/dSYMs"
for dsym in "$PRODUCTS"/*.dSYM; do ditto "$dsym" "$RELEASE_DIR/dSYMs/$(basename "$dsym")"; done
UUID_FLAGS=()
while read -r uuid; do UUID_FLAGS+=(--id "$uuid"); done \
  < <(dwarfdump --uuid "$APP/Contents/MacOS/FrameCast" | awk '{print $2}')
(( ${#UUID_FLAGS[@]} )) || fail "Couldn't read the app's UUIDs."
# Everything (the app, framecast-mcp, Sparkle), and then a check that the app's own symbols for
# every architecture went up.
SENTRY_ORG="$SENTRY_ORG" SENTRY_PROJECT="$SENTRY_PROJECT" \
  sentry debug-files upload --type dsym --wait "$RELEASE_DIR/dSYMs" >/dev/null \
  || fail "Uploading the debug symbols to Sentry failed."
SENTRY_ORG="$SENTRY_ORG" SENTRY_PROJECT="$SENTRY_PROJECT" \
  sentry debug-files upload --type dsym --require-all "${UUID_FLAGS[@]}" "$RELEASE_DIR/dSYMs/FrameCast.app.dSYM" >/dev/null \
  || fail "Sentry doesn't have FrameCast's debug symbols for every architecture."
echo "Uploaded to $SENTRY_ORG/$SENTRY_PROJECT."

# ---------------------------------------------------------------------------------------------
# Sign, inside out. Each piece gets hardened runtime and a secure timestamp, which notarization
# requires. No --deep: it would sign nested code with the app's entitlements and in no fixed order.
# ---------------------------------------------------------------------------------------------
step "Signing with $SIGN_IDENTITY"
sign() { codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$@"; }
is_macho() { file -b "$1" | grep -q 'Mach-O'; }

# Loose executables: the bundled ffmpeg, framecast-mcp next to the app's own executable, and any
# dylib.
MAIN_EXEC="$(plutil -extract CFBundleExecutable raw "$PLIST")"
while IFS= read -r f; do
  [[ "$f" == "$APP/Contents/MacOS/$MAIN_EXEC" ]] && continue
  if is_macho "$f"; then sign "$f"; fi
done < <(find "$APP/Contents/Helpers" "$APP/Contents/MacOS" "$APP/Contents/Frameworks" \
              -type f \( -perm -u+x -o -name '*.dylib' \) -not -path '*.framework/*' 2>/dev/null)

# Sparkle's helpers, then the framework. The downloader keeps its own (sandbox) entitlements.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
[[ -d "$SPARKLE" ]] || fail "Sparkle.framework is missing from the app."
SPARKLE_B="$SPARKLE/Versions/B"
sign "$SPARKLE_B/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$SPARKLE_B/XPCServices/Downloader.xpc"
sign "$SPARKLE_B/Autoupdate"
sign "$SPARKLE_B/Updater.app"
sign "$SPARKLE"

# Any other framework or plug-in a later change adds.
while IFS= read -r bundle; do
  sign "$bundle"
done < <(find "$APP/Contents/Frameworks" "$APP/Contents/PlugIns" -maxdepth 1 \
              \( -name '*.framework' -o -name '*.bundle' -o -name '*.appex' -o -name '*.xpc' \) \
              -not -name Sparkle.framework 2>/dev/null)

# The app last, with its entitlements (camera, audio input).
sign --entitlements "$ENTITLEMENTS" "$APP"

step "Checking the signatures"
codesign --verify --deep --strict --verbose=2 "$APP"
# Every piece of code must carry this team's signature, hardened runtime and a real timestamp,
# or notarization refuses it.
while IFS= read -r f; do
  is_macho "$f" || continue
  info="$(codesign -dvv "$f" 2>&1)" || fail "Not signed: ${f#"$APP/"}"
  grep -q "^TeamIdentifier=$TEAM_ID$" <<<"$info" || fail "Not signed by team $TEAM_ID: ${f#"$APP/"}"
  grep -q '^Timestamp=' <<<"$info" || fail "No secure timestamp: ${f#"$APP/"}"
  grep -q 'flags=.*runtime' <<<"$info" || fail "No hardened runtime: ${f#"$APP/"}"
done < <(find "$APP" -type f -perm -u+x)
ENTS="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null)"
grep -q com.apple.security.device.camera <<<"$ENTS" || fail "The app lost its camera entitlement."
grep -q com.apple.security.device.audio-input <<<"$ENTS" || fail "The app lost its audio-input entitlement."
echo "Every executable is signed by $TEAM_ID with hardened runtime and a timestamp."

# Notarizes a file and waits. On failure, prints Apple's log, which names each problem.
notarize() {
  local file="$1" out id status
  out="$(xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)" || true
  id="$(plutil -extract id raw -o - - <<<"$out" 2>/dev/null || true)"
  status="$(plutil -extract status raw -o - - <<<"$out" 2>/dev/null || true)"
  echo "Submission ${id:-?}: ${status:-no answer}"
  if [[ "$status" != Accepted ]]; then
    echo "$out" >&2
    [[ -n "$id" ]] && xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" >&2
    fail "Apple didn't notarize $(basename "$file")."
  fi
}

if [[ "$SKIP_NOTARIZE" != true ]]; then
  step "Notarizing the app (this usually takes a few minutes)"
  ditto -c -k --keepParent "$APP" "$RELEASE_DIR/FrameCast.zip"
  notarize "$RELEASE_DIR/FrameCast.zip"
  rm "$RELEASE_DIR/FrameCast.zip"
  # Stapled to the app too, so a copy dragged out of the DMG opens offline.
  xcrun stapler staple -q "$APP"
  xcrun stapler validate -q "$APP"
fi

step "Asking Gatekeeper about the app"
if [[ "$SKIP_NOTARIZE" == true ]]; then
  spctl -a -vvv -t exec "$APP" 2>&1 || echo "(Expected without notarization: Gatekeeper only accepts notarized apps.)"
else
  spctl -a -vvv -t exec "$APP"
fi

# ---------------------------------------------------------------------------------------------
# DMG: a styled window with the app on the left, a shortcut to Applications on the right and an
# arrow between them (tools/make-dmg.sh, background from Resources/DMG). Finder lays it out.
# ---------------------------------------------------------------------------------------------
step "Making $DMG_NAME"
tools/make-dmg.sh "$APP" "$DMG"
codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
codesign --verify --strict --verbose=2 "$DMG"

if [[ "$SKIP_NOTARIZE" != true ]]; then
  step "Notarizing the DMG"
  notarize "$DMG"
  xcrun stapler staple -q "$DMG"
  xcrun stapler validate -q "$DMG"
  step "Asking Gatekeeper about the DMG"
  spctl -a -t open --context context:primary-signature -vv "$DMG"
  touch "$RELEASE_DIR/notarized"
else
  step "Asking Gatekeeper about the DMG"
  spctl -a -t open --context context:primary-signature -vv "$DMG" 2>&1 \
    || echo "(Expected without notarization.)"
fi

# ---------------------------------------------------------------------------------------------
# Appcast. generate_appcast signs the DMG with the update key from the login keychain (macOS may
# ask to allow it) and adds an item pointing at the GitHub Release download.
# ---------------------------------------------------------------------------------------------
step "Updating appcast.xml"
GENERATE_APPCAST="$DERIVED_DATA/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast"
if [[ ! -x "$GENERATE_APPCAST" ]]; then
  GENERATE_APPCAST="$(find "$DERIVED_DATA" "$HOME/Library/Developer/Xcode/DerivedData" \
    -path '*sparkle*' -name generate_appcast -type f 2>/dev/null | head -1)"
fi
[[ -x "$GENERATE_APPCAST" ]] || fail "Couldn't find Sparkle's generate_appcast."
mkdir -p "$FEED"
cp "$RELEASES_CLONE/appcast.xml" "$FEED/appcast.xml"
cp "$DMG" "$FEED/$DMG_NAME"
NOTES_FLAG=()
if [[ -n "$NOTES" ]]; then
  cp "$NOTES" "$FEED/FrameCast-$VERSION.${NOTES##*.}"
  NOTES_FLAG=(--embed-release-notes)
fi
# --versions adds only this build. --maximum-versions 0 keeps every earlier item, whose DMGs
# aren't in this folder.
"$GENERATE_APPCAST" \
  --download-url-prefix "$DOWNLOAD_PREFIX" \
  --versions "$BUILD" \
  --maximum-versions 0 \
  ${NOTES_FLAG[@]+"${NOTES_FLAG[@]}"} \
  "$FEED"
rm "$FEED/$DMG_NAME"

NEW_VERSIONS="$(appcast_versions "$FEED/appcast.xml")"
grep -qx "$BUILD $VERSION" <<<"$NEW_VERSIONS" || fail "generate_appcast added no entry for $VERSION ($BUILD)."
while read -r line; do
  [[ -z "$line" ]] || grep -qxF "$line" <<<"$NEW_VERSIONS" || fail "generate_appcast dropped the entry \"$line\"."
done <<<"$PUBLISHED"
grep -q 'sparkle:edSignature=' "$FEED/appcast.xml" || fail "The appcast entry has no EdDSA signature."
grep -qF "url=\"$DOWNLOAD_PREFIX$DMG_NAME\"" "$FEED/appcast.xml" || fail "The appcast entry doesn't point at $DOWNLOAD_PREFIX$DMG_NAME."

{
  echo "FrameCast $VERSION (build $BUILD)"
  echo "Commit: $(git rev-parse HEAD)$([[ -n "$(git status --porcelain)" ]] && echo ' (with uncommitted changes)')"
  echo "SHA-256: $(shasum -a 256 "$DMG" | cut -d' ' -f1)"
  if [[ "$SKIP_NOTARIZE" == true ]]; then echo "NOT NOTARIZED (--skip-notarize)"; fi
} >"$RELEASE_DIR/release-info.txt"

# ---------------------------------------------------------------------------------------------
step "Done"
cat "$RELEASE_DIR/release-info.txt"
printf '\nDMG:      %s\nAppcast:  %s\n' "$DMG" "$FEED/appcast.xml"
if [[ "$SKIP_NOTARIZE" == true ]]; then
  printf '\nThis build is not notarized, so it is for testing only and --publish will refuse it.\n'
else
  cat <<EOF

Nothing is published yet. Try the DMG on this Mac first (open it, drag FrameCast to Applications,
start it). Then publish with:

  tools/release.sh --publish

That creates the GitHub Release $TAG on $RELEASES_REPO with $DMG_NAME, then commits and pushes
appcast.xml there. Installed copies see the update once GitHub Pages serves the new appcast.
EOF
fi
