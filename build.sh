#!/bin/zsh
# Builds "Vigil.app" into ./build.
#   --install  also copy it to ~/Applications
#   --zip      also write build/Vigil.zip for a release
set -euo pipefail
cd "${0:A:h}"

APP="build/Vigil.app"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Universal binary: Apple silicon and Intel.
swiftc -O -target arm64-apple-macos14.0 main.swift -o "$TMP/Vigil-arm64"
swiftc -O -target x86_64-apple-macos14.0 main.swift -o "$TMP/Vigil-x86_64"
lipo -create "$TMP/Vigil-arm64" "$TMP/Vigil-x86_64" -output "$APP/Contents/MacOS/Vigil"
cp Info.plist "$APP/Contents/Info.plist"
# The hook scripts ride along so a downloaded app can connect to the agent tools.
cp session-hook.sh install-hooks.sh "$APP/Contents/Resources/"

swift make-icon.swift "$TMP/icon.png"
mkdir "$TMP/AppIcon.iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$TMP/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

codesign --force --sign - "$APP"
echo "Built $APP"

for arg in "$@"; do
  case "$arg" in
    --install)
      DEST="$HOME/Applications/Vigil.app"
      mkdir -p "$HOME/Applications"
      rm -rf "$DEST"
      cp -R "$APP" "$DEST"
      echo "Installed to $DEST" ;;
    --zip)
      rm -f build/Vigil.zip
      ditto -c -k --keepParent "$APP" build/Vigil.zip
      echo "Wrote build/Vigil.zip" ;;
  esac
done
