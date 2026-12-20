#!/bin/sh
# Downloads the latest Vigil release and installs it to ~/Applications.
#   curl -fsSL https://raw.githubusercontent.com/Rahat89/vigil/main/install.sh | sh
set -eu
URL="https://github.com/Rahat89/vigil/releases/latest/download/Vigil.zip"
DEST="${VIGIL_DEST:-$HOME/Applications}"

[ "$(uname -s)" = Darwin ] || { echo "Vigil only runs on macOS."; exit 1; }
major=$(sw_vers -productVersion | cut -d. -f1)
[ "$major" -ge 14 ] || { echo "Vigil needs macOS 14 or later."; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
echo "Downloading Vigil..."
curl -fsSL "$URL" -o "$tmp/Vigil.zip"
ditto -x -k "$tmp/Vigil.zip" "$tmp"
[ -d "$tmp/Vigil.app" ] || { echo "The download did not contain Vigil.app."; exit 1; }
codesign --verify --deep "$tmp/Vigil.app" || { echo "The downloaded app failed its integrity check."; exit 1; }

# Replace a running copy cleanly. This does not change the stay-awake setting.
pkill -x Vigil 2>/dev/null || true
mkdir -p "$DEST"
rm -rf "$DEST/Vigil.app"
mv "$tmp/Vigil.app" "$DEST/Vigil.app"

echo "Installed $DEST/Vigil.app"
echo
echo "To let Vigil see your Claude Code, Codex and Gemini sessions, run:"
echo "  \"$DEST/Vigil.app/Contents/Resources/install-hooks.sh\""
[ -n "${VIGIL_NO_OPEN:-}" ] || open "$DEST/Vigil.app"
