#!/usr/bin/env bash
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# 1. Ensure official 7zz is fetched and verified
if ! "$ROOT_DIR/Scripts/fetch-7zz.sh" --verify-only >/dev/null 2>&1; then
    "$ROOT_DIR/Scripts/fetch-7zz.sh"
fi

# 2. Build macOS app first so built Info.plist is also verified by tests
echo "Building MacArchiver.app..."
"$ROOT_DIR/Scripts/build.sh"

# 3. Run SwiftPM package tests (includes built Info.plist verification)
echo "Running MacArchiverCore tests..."
swift test --package-path "$ROOT_DIR/Packages/MacArchiverCore"

echo "All tests and build checks passed!"
