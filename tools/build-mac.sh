#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != "Darwin" ]]; then
  echo 'This target requires macOS and the Apple SDK (Xcode).' >&2
  exit 1
fi
if ! command -v xcodegen >/dev/null 2>&1; then
  echo 'Install XcodeGen first: brew install xcodegen' >&2
  exit 1
fi
if ! xcode-select -p >/dev/null 2>&1 || ! command -v xcodebuild >/dev/null 2>&1; then
  echo 'Install and select the full Xcode app first.' >&2
  exit 1
fi
CONFIGURATION="${CONFIGURATION:-Debug}"
# Agent control (coding agents driving iPhone Mirroring through MCP) isn't finished, so it's left
# out unless asked for, and only ever in a Debug build. See FeatureFlags.swift.
EXTRA_SETTINGS=()
if [[ "${FRAMECAST_AGENT_CONTROL:-}" == 1 ]]; then
  if [[ "$CONFIGURATION" != Debug ]]; then
    echo 'FRAMECAST_AGENT_CONTROL=1 works only with the Debug configuration.' >&2
    exit 1
  fi
  EXTRA_SETTINGS+=("SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG AGENT_CONTROL")
  echo 'Building with agent control. It is unfinished: see the open issues before relying on it.'
fi
# Build output stays out of the project. Folders iCloud syncs, such as Desktop and Documents, add
# Finder info that codesign rejects, and an unsigned app left there is easy to open by mistake.
DERIVED_DATA="${DERIVED_DATA:-$HOME/Library/Caches/FrameCast/DerivedData}"
INSTALL_DIR="${INSTALL_DIR:-$HOME/Applications}"
APP_PATH="$INSTALL_DIR/FrameCast.app"
xcodegen generate
xcodebuild \
  -project FrameCast.xcodeproj \
  -scheme FrameCast \
  -configuration "$CONFIGURATION" \
  -destination 'platform=macOS' \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO \
  ${EXTRA_SETTINGS[@]+"${EXTRA_SETTINGS[@]}"} \
  build
# macOS ties Screen Recording and Accessibility to the signature. An ad-hoc signature is a hash of
# the binary, so every code change would look like a new app and lose them. A certificate keeps
# the same identity across builds. This is NOT a Developer ID release signature or notarization.
SIGN_IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
  | sed -nE 's/.*"((Apple Development|Developer ID Application): .*)"/\1/p' | head -1)}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo 'No signing certificate found, so this build is ad-hoc signed and macOS will ask for permissions again after each rebuild.'
fi
# Signed before anything is replaced, so a failure here leaves the working app alone.
STAGED="$(mktemp -d)/FrameCast.app"
ditto --norsrc --noextattr --noacl "$DERIVED_DATA/Build/Products/$CONFIGURATION/FrameCast.app" "$STAGED"
# Hardened runtime everywhere, as releases have, so camera and microphone problems show up in
# development. Nested code first, then the app again with its entitlements (camera, audio input).
# An ad-hoc build has no team, so hardened runtime's library check would refuse its own
# Sparkle.framework. Those builds skip it.
ENTITLEMENTS="$PWD/Resources/FrameCast.entitlements"
RUNTIME=(--options runtime)
[[ "$SIGN_IDENTITY" == "-" ]] && RUNTIME=()
codesign --force --deep --timestamp=none ${RUNTIME[@]+"${RUNTIME[@]}"} --sign "$SIGN_IDENTITY" "$STAGED"
codesign --force --timestamp=none ${RUNTIME[@]+"${RUNTIME[@]}"} --entitlements "$ENTITLEMENTS" --sign "$SIGN_IDENTITY" "$STAGED"
codesign --verify --deep --strict "$STAGED"

WAS_RUNNING=false
if pgrep -x FrameCast >/dev/null; then
  WAS_RUNNING=true
  osascript -e 'tell application id "dev.framecast.app" to quit' >/dev/null 2>&1 || true
  for _ in {1..50}; do
    pgrep -x FrameCast >/dev/null || break
    sleep 0.2
  done
  if pgrep -x FrameCast >/dev/null; then
    echo 'FrameCast did not quit, so the installed app was left as it is. Close it and build again.' >&2
    exit 1
  fi
fi
mkdir -p "$INSTALL_DIR"
rm -rf "$APP_PATH"
mv "$STAGED" "$APP_PATH"
printf '\nInstalled at:\n%s\n' "$APP_PATH"

# Other copies share this bundle ID, and macOS can confuse them when granting permissions. They
# aren't this script's to delete, so it only points them out.
OTHERS="$( { mdfind 'kMDItemCFBundleIdentifier == "dev.framecast.app"' 2>/dev/null || true
             ls -d "$PWD"/.build-macos/Build/Products/*/FrameCast.app 2>/dev/null || true
           } | grep -vxF "$APP_PATH" | grep -vF "$DERIVED_DATA/" | sort -u || true)"
if [[ -n "$OTHERS" ]]; then
  printf '\nOther copies of FrameCast on this Mac. Delete them so only the installed one gets opened:\n%s\n' "$OTHERS"
fi
if [[ "$WAS_RUNNING" == true ]]; then open "$APP_PATH"; fi
