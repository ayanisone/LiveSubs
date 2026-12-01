#!/bin/bash
# Builds LiveSubs.app from this folder, installs it to ~/Applications and opens it.
# Run it from Terminal:   bash build.sh
# If anything fails, the error lines are copied to your clipboard to paste back to Claude.

set -uo pipefail
cd "$(dirname "$0")" || exit 1
SRC="$(pwd)"
FROM_APP=0
[ "${1:-}" = "--from-app" ] && FROM_APP=1
LOG="$SRC/build.log"
: > "$LOG"

say() { echo "$@" | tee -a "$LOG"; }
fail() {
  say ""
  say "✗ $1"
  if [ "$FROM_APP" = 0 ]; then
    { echo "LiveSubs build failed: $1"; grep -E "error:|Error|error " "$LOG" | head -60; } | pbcopy
    echo ""
    echo "The error details are on your clipboard. Paste them to Claude."
  fi
  exit 1
}

version_lt() {  # version_lt 14.1 14.2  → true if $1 < $2
  local a_major="${1%%.*}" b_major="${2%%.*}" a_rest b_rest a_minor b_minor
  if [[ "$1" == *.* ]]; then a_rest="${1#*.}"; a_minor="${a_rest%%.*}"; else a_minor=0; fi
  if [[ "$2" == *.* ]]; then b_rest="${2#*.}"; b_minor="${b_rest%%.*}"; else b_minor=0; fi
  [ "$a_major" -lt "$b_major" ] && return 0
  [ "$a_major" -gt "$b_major" ] && return 1
  [ "$a_minor" -lt "$b_minor" ]
}

OS_VER="$(sw_vers -productVersion)"
say "macOS $OS_VER ($(uname -m))"
version_lt "$OS_VER" "14.2" && fail "LiveSubs needs macOS 14.2 or later for system-audio capture (this Mac has $OS_VER)."

if ! xcrun --find swift >/dev/null 2>&1; then
  xcode-select --install >/dev/null 2>&1 || true
  fail "Apple's Command Line Tools aren't installed. An install prompt should have opened; finish it, then run this again."
fi
SDK="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || echo 0)"
say "$(swift --version 2>&1 | head -1)"
say "macOS SDK $SDK"
version_lt "$SDK" "14.2" && fail "Your Command Line Tools are too old (SDK $SDK; need 14.2+). Update them in System Settings → General → Software Update, then run this again."

say ""
say "Building… (the first build takes a minute or two)"
swift build -c release 2>&1 | tee -a "$LOG"
[ "${PIPESTATUS[0]}" -eq 0 ] || fail "Compile failed."

BIN_DIR="$(swift build -c release --show-bin-path 2>/dev/null)"
APP="$SRC/build/LiveSubs.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/LiveSubs" "$APP/Contents/MacOS/LiveSubs" || fail "Built binary not found in $BIN_DIR."
cp "$SRC/Resources/Info.plist" "$APP/Contents/Info.plist" || fail "Resources/Info.plist is missing."
plutil -replace LiveSubsSourceDir -string "$SRC" "$APP/Contents/Info.plist" || fail "Couldn't write Info.plist."
# App icon: Resources/AppIcon.png (1024 px) → AppIcon.icns
ICON_SRC="$SRC/Resources/AppIcon.png"
if [ -f "$ICON_SRC" ]; then
  ICONSET="$SRC/build/AppIcon.iconset"
  rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$ICON_SRC" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null 2>&1
    sips -z $((s*2)) $((s*2)) "$ICON_SRC" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null 2>&1
  done
  if iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns" >>"$LOG" 2>&1; then
    plutil -replace CFBundleIconFile -string AppIcon "$APP/Contents/Info.plist"
    say "Icon: AppIcon.icns"
  else
    say "Icon step failed (see build.log); building without an icon."
  fi
fi
xattr -cr "$APP" 2>/dev/null

# Sign with your Apple Development certificate if you have one (keeps the audio
# permission across rebuilds); otherwise sign ad-hoc.
IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development[^"]*\)".*/\1/p' | head -1)"
if [ -n "$IDENTITY" ]; then
  codesign --force --sign "$IDENTITY" "$APP" >>"$LOG" 2>&1 || fail "Code signing failed."
  say "Signed with: $IDENTITY"
else
  codesign --force --sign - "$APP" >>"$LOG" 2>&1 || fail "Code signing failed."
  say "Signed ad-hoc. macOS may ask for System Audio Recording permission again after each rebuild."
fi

DEST="$HOME/Applications/LiveSubs.app"
mkdir -p "$HOME/Applications"
if [ "$FROM_APP" = 0 ]; then
  pkill -x LiveSubs 2>/dev/null && sleep 1
fi
rm -rf "$DEST"
cp -R "$APP" "$DEST" || fail "Couldn't copy the app to $DEST."
touch "$DEST"   # nudge Finder to pick up the new icon
say ""
say "✓ Installed $DEST"

if [ "$FROM_APP" = 1 ]; then
  nohup /bin/sh -c "sleep 1.5; open \"$DEST\"" >/dev/null 2>&1 &
else
  open "$DEST"
  say "LiveSubs is running. Look for the speech-bubble icon in your menu bar."
fi
exit 0
