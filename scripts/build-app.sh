#!/bin/bash
# Build DeckMini.app (and optionally a DMG) from the Swift package.
#
#   scripts/build-app.sh            # release build → dist/DeckMini.app
#   scripts/build-app.sh --dmg      # also dist/DeckMini-<version>.dmg
#
# Signing: ad-hoc ("-") with the hardened runtime by default. Set SIGN_IDENTITY to a
# "Developer ID Application: …" identity for distribution (notarization is a separate step).
# This is a developer build tool; the app itself never runs shell commands.
set -euo pipefail

cd "$(dirname "$0")/.."
VERSION="$(cat VERSION)"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
# arm64e is the same code with pointer authentication. macOS 26 and later run it on Apple silicon; older
# versions run the arm64 copy.
ARCH_FLAGS=()
if [[ "${UNIVERSAL:-0}" == "1" ]]; then ARCH_FLAGS=(--arch arm64 --arch arm64e --arch x86_64)
elif [[ "$(uname -m)" == "arm64" ]]; then ARCH_FLAGS=(--arch arm64 --arch arm64e); fi

swift build -c release --product DeckMini "${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}"
BIN_DIR="$(swift build -c release --product DeckMini --show-bin-path "${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}")"

APP="dist/DeckMini.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/DeckMini" "$APP/Contents/MacOS/DeckMini"
# Remove local object paths from the debug symbols before signing.
strip -S "$APP/Contents/MacOS/DeckMini"
if LC_ALL=C grep -aFq '/Users/' "$APP/Contents/MacOS/DeckMini"; then
  echo "Unexpected user path in release binary" >&2
  exit 1
fi
sed -e "s/@VERSION@/$VERSION/g" -e "s/@BUILD@/$BUILD_NUMBER/g" Resources/Info.plist > "$APP/Contents/Info.plist"
cp LICENSE "$APP/Contents/Resources/LICENSE"
cp ThirdParty/NOTICES.md "$APP/Contents/Resources/NOTICES.md"
cp Resources/DeckMini.icns "$APP/Contents/Resources/DeckMini.icns"
cp -R Resources/ChromeHelper "$APP/Contents/Resources/ChromeHelper"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Notarization needs a secure timestamp; ad-hoc signatures cannot have one.
TIMESTAMP="--timestamp"
[[ "$SIGN_IDENTITY" == "-" ]] && TIMESTAMP="--timestamp=none"
codesign --force --options runtime "$TIMESTAMP" \
  --entitlements Resources/DeckMini.entitlements \
  --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"
scripts/check-policy.sh "$APP/Contents/MacOS/DeckMini"
echo "Built $APP ($VERSION)"

if [[ "${1:-}" == "--dmg" ]]; then
  DMG="dist/DeckMini-$VERSION.dmg"
  # Finder's layout file records where the image was made. The default temporary folder has a code that
  # identifies this Mac's user account, so use a neutral one.
  STAGE="$(mktemp -d /private/tmp/DeckMini.XXXXXX)"
  MOUNT=""
  trap '[[ -n "$MOUNT" ]] && hdiutil detach "$MOUNT" -force >/dev/null 2>&1; rm -rf "$STAGE"' EXIT
  mkdir "$STAGE/files"
  cp -R "$APP" "$STAGE/files/"
  cp -R Resources/ChromeHelper "$STAGE/files/DeckMini Chrome Extension"
  ln -s /Applications "$STAGE/files/Applications"
  # A writable image first, so the window layout can be made against the real volume.
  hdiutil create -volname "DeckMini $VERSION" -srcfolder "$STAGE/files" -fs HFS+ -format UDRW -size 40m "$STAGE/rw.dmg" >/dev/null
  MOUNT="$(hdiutil attach -nobrowse -noautoopen "$STAGE/rw.dmg" | sed -n 's#.*\(/Volumes/.*\)#\1#p' | tail -1)"
  [[ -n "$MOUNT" && "$(basename "$MOUNT")" == "DeckMini $VERSION" ]] || { echo "Eject the other DeckMini $VERSION disk image first" >&2; exit 1; }
  swift scripts/dmg-layout.swift "$MOUNT"
  rm -rf "$MOUNT/.fseventsd" "$MOUNT/.Trashes"
  sync
  hdiutil detach "$MOUNT" >/dev/null
  MOUNT=""
  # Without the zero bytes, UTF-16 text is found too.
  if [[ "$(LC_ALL=C tr -d '\0' < "$STAGE/rw.dmg" | LC_ALL=C /usr/bin/grep -aciE '/Users/|var.folders')" != 0 ]]; then
    echo "The disk image contains a path from this Mac" >&2
    exit 1
  fi
  rm -f "$DMG"
  hdiutil convert "$STAGE/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
  echo "Built $DMG"
  shasum -a 256 "$DMG" | tee "$DMG.sha256"
fi
