#!/usr/bin/env bash
# Makes FrameCast's DMG: a window with the app on the left, an Applications shortcut on the right
# and Resources/DMG/background.tiff behind them. Finder lays the window out (an AppleScript), so this
# runs in a logged-in session, and macOS may ask once to let the terminal control Finder.
# The DMG isn't signed here; tools/release.sh signs and notarizes it.
#
#   tools/make-dmg.sh <FrameCast.app> <out.dmg>
#
# The icon positions match the art drawn by Resources/DMG/make-background.swift.
set -euo pipefail

APP="${1:?usage: tools/make-dmg.sh <FrameCast.app> <out.dmg>}"
OUT="${2:?usage: tools/make-dmg.sh <FrameCast.app> <out.dmg>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BACKGROUND="$ROOT/Resources/DMG/background.tiff"
VOLNAME="FrameCast"
APP_NAME="$(basename "$APP")"

fail() { printf '\nerror: %s\n' "$*" >&2; exit 1; }
[[ -d "$APP" ]] || fail "No app at $APP."
[[ -f "$BACKGROUND" ]] || fail "No background at $BACKGROUND. Run: swift Resources/DMG/make-background.swift"
# Finder finds the window by the volume's name, so another FrameCast volume would get in the way.
[[ ! -e "/Volumes/$VOLNAME" ]] || fail "A volume named $VOLNAME is mounted. Eject it first."

WORK="$(mktemp -d "${TMPDIR:-/tmp}/framecast-dmg.XXXXXX")"
DEVICE=""
cleanup() {
  [[ -n "$DEVICE" ]] && hdiutil detach -quiet -force "$DEVICE" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

STAGE="$WORK/stage"
mkdir -p "$STAGE/.background"
ditto "$APP" "$STAGE/$APP_NAME"
# Shows "FrameCast" rather than "FrameCast.app", unless the Mac shows every extension.
SetFile -a E "$STAGE/$APP_NAME"
ln -s /Applications "$STAGE/Applications"
cp "$BACKGROUND" "$STAGE/.background/background.tiff"

# A writable image with room for Finder's .DS_Store, laid out, then compressed.
SIZE_MB=$(( $(du -sm "$STAGE" | cut -f1) + 20 ))
hdiutil create -quiet -volname "$VOLNAME" -srcfolder "$STAGE" -fs HFS+ -format UDRW \
  -size "${SIZE_MB}m" -ov "$WORK/rw.dmg"
DEVICE="$(hdiutil attach -readwrite -noverify -noautoopen "$WORK/rw.dmg" \
  | awk -v vol="/Volumes/$VOLNAME" '$NF == vol {print $1}')"
[[ -n "$DEVICE" ]] || fail "Couldn't mount the image at /Volumes/$VOLNAME."
# Finder can take a moment to notice a new volume.
for _ in $(seq 20); do
  [[ "$(osascript -e "tell application \"Finder\" to exists disk \"$VOLNAME\"")" == true ]] && break
  sleep 0.5
done

# Bounds are the whole window: 640 x 400 of content plus the title bar (32 points on macOS 26,
# 28 before). Hidden items go outside the window. Most Macs never show them. On a Mac set to show
# hidden files, the window gets scroll bars instead, the usual trade-off: no spot inside the window
# fits them without covering the art or making Finder shift the icons off the arrow.
osascript - "$VOLNAME" "${APP_NAME%.app}" <<'APPLESCRIPT' || fail "Finder couldn't lay out the window."
on run {volName, appName}
  tell application "Finder"
    tell disk volName
      open
      set theWindow to container window
      set current view of theWindow to icon view
      set toolbar visible of theWindow to false
      set statusbar visible of theWindow to false
      set pathbar visible of theWindow to false
      set bounds of theWindow to {200, 120, 840, 552}
      set opts to icon view options of theWindow
      set arrangement of opts to not arranged
      set icon size of opts to 128
      set text size of opts to 13
      set shows item info of opts to false
      set shows icon preview of opts to false
      set label position of opts to bottom
      set background picture of opts to file ".background:background.tiff"
      set position of item (appName & ".app") to {170, 190}
      set position of item "Applications" to {470, 190}
      repeat with hiddenName in {".background", ".fseventsd", ".Trashes"}
        if exists item hiddenName then set position of item hiddenName to {900, 700}
      end repeat
      -- Finder writes .DS_Store when the window closes.
      close
      open
      update without registering applications
      delay 1
      close
    end tell
  end tell
end run
APPLESCRIPT

# Give Finder time to write .DS_Store, and check it did.
for _ in 1 2 3 4 5 6 7 8 9 10; do
  [[ -f "/Volumes/$VOLNAME/.DS_Store" ]] && break
  sleep 1
done
[[ -f "/Volumes/$VOLNAME/.DS_Store" ]] || fail "Finder didn't save the window layout."
rm -rf "/Volumes/$VOLNAME/.fseventsd"
sync
hdiutil detach -quiet "$DEVICE" || { sleep 3; hdiutil detach -quiet -force "$DEVICE"; }
DEVICE=""

hdiutil convert -quiet "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -ov -o "$OUT"
echo "Made $OUT"
