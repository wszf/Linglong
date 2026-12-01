#!/usr/bin/env bash
# Package a built Linglong.app into a .zip and a .dmg, then write SHA-256 checksums.
# Usage: Scripts/package-release.sh <version> [app-path] [output-dir]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:?usage: package-release.sh <version> [app-path] [output-dir]}"
APP_PATH="${2:-$ROOT_DIR/build/DerivedData/Build/Products/Release/Linglong.app}"
OUT_DIR="${3:-$ROOT_DIR/dist}"
BASENAME="Linglong-${VERSION}-macOS-arm64"

if [[ ! -d "$APP_PATH" ]]; then
    echo "ERROR: app not found at $APP_PATH" >&2
    exit 1
fi

codesign --verify --strict --deep "$APP_PATH"

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

# .zip (ditto keeps the bundle structure, symlinks and code signature intact)
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$OUT_DIR/${BASENAME}.zip"

# .dmg with an /Applications shortcut and the license files
DMG_ROOT="$STAGE/dmg"
mkdir -p "$DMG_ROOT"
ditto "$APP_PATH" "$DMG_ROOT/Linglong.app"
ln -s /Applications "$DMG_ROOT/Applications"
cp "$ROOT_DIR/LICENSE" "$DMG_ROOT/LICENSE.txt"
cp "$ROOT_DIR/THIRD_PARTY_NOTICES.md" "$DMG_ROOT/THIRD_PARTY_NOTICES.md"
hdiutil create -volname "Linglong ${VERSION}" -srcfolder "$DMG_ROOT" -fs HFS+ \
    -format UDZO -imagekey zlib-level=9 -ov "$OUT_DIR/${BASENAME}.dmg" >/dev/null

(cd "$OUT_DIR" && shasum -a 256 "${BASENAME}.zip" "${BASENAME}.dmg" > SHA256SUMS.txt)
cat "$OUT_DIR/SHA256SUMS.txt"
ls -lh "$OUT_DIR"
