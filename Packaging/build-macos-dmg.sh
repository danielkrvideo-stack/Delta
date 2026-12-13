#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
if [[ "${DELTA_APP_ALREADY_BUILT:-false}" != "true" ]]; then
  bash ./build-app.sh
fi
VERSION="${DELTA_VERSION:-0.1.0}"
DMG="Delta-macos-intel-${VERSION}.dmg"
WORK="$(mktemp -d)"
MOUNT=""
RW_DMG="$WORK/Delta-rw.dmg"
mkdir -p "$WORK/staging/.background"
cleanup() {
  if [[ -n "$MOUNT" ]] && mount | grep -Fq " on $MOUNT "; then
    hdiutil detach "$MOUNT" >/dev/null 2>&1 || true
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

cp -R Delta.app "$WORK/staging/Delta.app"
ln -s /Applications "$WORK/staging/Applications"
swift Packaging/create-macos-dmg-background.swift "$WORK/staging/.background/delta-install.png"
hdiutil create -volname "Delta" -srcfolder "$WORK/staging" -ov -format UDRW "$RW_DMG"
ATTACH_OUTPUT="$(hdiutil attach "$RW_DMG" -readwrite)"
printf '%s\n' "$ATTACH_OUTPUT"
MOUNT="$(printf '%s\n' "$ATTACH_OUTPUT" | awk 'match($0, /\/Volumes\/.*/) { print substr($0, RSTART); exit }')"
if [[ -z "$MOUNT" ]]; then
  echo "Could not determine the mounted Delta disk image path." >&2
  exit 1
fi
VOLUME_NAME="$(basename "$MOUNT")"

if ! osascript - "$MOUNT" "$VOLUME_NAME" <<'APPLESCRIPT'
on run arguments
    set mountPath to item 1 of arguments
    set volumeName to item 2 of arguments
    tell application "Finder"
        tell disk volumeName
            open
            set installerWindow to container window
            set current view of installerWindow to icon view
            set toolbar visible of installerWindow to false
            set statusbar visible of installerWindow to false
            set bounds of installerWindow to {100, 100, 1060, 700}
            set viewOptions to icon view options of installerWindow
            set icon size of viewOptions to 96
            set arrangement of viewOptions to not arranged
            set background picture of viewOptions to POSIX file (mountPath & "/.background/delta-install.png")
            set position of item "Delta.app" of installerWindow to {275, 355}
            set position of item "Applications" of installerWindow to {775, 355}
            delay 1
            close installerWindow
            delay 2
        end tell
    end tell
end run
APPLESCRIPT
then
  echo "DMG: Finder layout customization is unavailable; creating the standard drag-to-Applications image." >&2
fi

hdiutil detach "$MOUNT" >/dev/null
MOUNT=""
hdiutil convert "$RW_DMG" -ov -format UDZO -imagekey zlib-level=9 -o "$DMG"
printf 'Created %s\n' "$DMG"
