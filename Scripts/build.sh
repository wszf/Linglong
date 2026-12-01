#!/usr/bin/env bash
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

CONFIG="${CONFIGURATION:-Debug}"
DERIVED_DATA="${DERIVED_DATA_PATH:-$ROOT_DIR/build/DerivedData}"
SIGN_ID="${CODE_SIGN_IDENTITY:--}"

# 1. Ensure official 7zz is present and verified (never use Homebrew 7zz)
if ! "$ROOT_DIR/Scripts/fetch-7zz.sh" --verify-only >/dev/null 2>&1; then
    "$ROOT_DIR/Scripts/fetch-7zz.sh"
fi

# 2. Always regenerate Xcode project from project.yml
if ! command -v xcodegen >/dev/null 2>&1; then
    echo "ERROR: xcodegen not found in PATH" >&2
    exit 1
fi
xcodegen generate --spec "$ROOT_DIR/project.yml"

# 3. Build macOS arm64 app (extra xcodebuild settings may be passed as arguments,
#    e.g. Scripts/build.sh MARKETING_VERSION=1.2.3)
xcodebuild \
    -project "$ROOT_DIR/MacArchiver.xcodeproj" \
    -scheme MacArchiver \
    -configuration "$CONFIG" \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$DERIVED_DATA" \
    CODE_SIGN_IDENTITY="$SIGN_ID" \
    "$@" \
    build

APP_PATH="$DERIVED_DATA/Build/Products/$CONFIG/Linglong.app"
HELPER_PATH="$APP_PATH/Contents/Helpers/7zz"
LICENSE_PATH="$APP_PATH/Contents/Resources/7zip-License.txt"

if [[ ! -d "$APP_PATH" ]]; then
    echo "ERROR: Built app not found at $APP_PATH" >&2
    exit 1
fi
if [[ ! -x "$HELPER_PATH" ]]; then
    echo "ERROR: Bundled 7zz helper missing at $HELPER_PATH" >&2
    exit 1
fi
if [[ ! -f "$LICENSE_PATH" ]]; then
    echo "ERROR: Bundled 7zip-License.txt missing at $LICENSE_PATH" >&2
    exit 1
fi

# 4. Inside-out code signing verification (re-sign inside-out if Xcode signed before postBuildScript)
if ! codesign --verify --strict "$APP_PATH" >/dev/null 2>&1; then
    echo "Re-signing app bundle inside-out with identity '$SIGN_ID'..."
    codesign --force --options runtime --sign "$SIGN_ID" "$HELPER_PATH"
    codesign --force --options runtime --entitlements "$ROOT_DIR/App/MacArchiver.entitlements" --sign "$SIGN_ID" "$APP_PATH"
fi

codesign --verify --strict "$HELPER_PATH"
codesign --verify --strict "$APP_PATH"
plutil -lint "$APP_PATH/Contents/Info.plist"

echo "Build succeeded: $APP_PATH"
