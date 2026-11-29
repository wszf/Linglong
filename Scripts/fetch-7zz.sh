#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HELPERS_DIR="$ROOT_DIR/Helpers"
BIN_PATH="$HELPERS_DIR/7zz"
LICENSE_PATH="$HELPERS_DIR/License.txt"

SEVENZIP_VERSION="26.05"
ARCHIVE_NAME="7z2605-mac.tar.xz"
# Official 7-Zip release hosted by Igor Pavlov (linked from https://7-zip.org/download.html)
DOWNLOAD_URL="https://github.com/ip7z/7zip/releases/download/${SEVENZIP_VERSION}/${ARCHIVE_NAME}"
EXPECTED_SHA256="12ef6830317743cfd3f0ab1724bde43fcc270d8b6d8564f8c12c2a2b7f993570"

verify_binary() {
    local bin="$1"
    if [[ ! -x "$bin" ]]; then
        echo "ERROR: $bin is missing or not executable" >&2
        return 1
    fi

    # Ensure quarantine xattr is absent
    xattr -d com.apple.quarantine "$bin" 2>/dev/null || true
    if xattr -p com.apple.quarantine "$bin" >/dev/null 2>&1; then
        echo "ERROR: com.apple.quarantine still present on $bin" >&2
        return 1
    fi

    # Verify architecture includes arm64
    local archs
    archs="$(lipo -archs "$bin")"
    if [[ " $archs " != *" arm64 "* ]]; then
        echo "ERROR: $bin does not contain arm64 architecture (found: $archs)" >&2
        return 1
    fi

    # Verify Codecs: section (NOT Formats:) contains Rar5 and Rar1/Rar2/Rar3
    local codecs_section
    codecs_section="$("$bin" i | awk '
        /^Codecs:/ { in_codecs=1; next }
        in_codecs && /^[A-Za-z][A-Za-z0-9 _-]*:/ { exit }
        in_codecs { print }
    ')"

    for codec in Rar1 Rar2 Rar3 Rar5; do
        if ! printf '%s\n' "$codecs_section" | grep -Eq "[[:space:]]${codec}$"; then
            echo "ERROR: Official 7zz Codecs: section is missing required decoder: $codec" >&2
            echo "HINT: Do NOT use Homebrew 7zz (built with DISABLE_RAR_COMPRESS=1)." >&2
            return 1
        fi
    done

    return 0
}

if [[ "${1:-}" == "--verify-only" ]]; then
    if [[ ! -f "$LICENSE_PATH" ]]; then
        echo "ERROR: $LICENSE_PATH is missing" >&2
        exit 1
    fi
    verify_binary "$BIN_PATH"
    echo "Verified official 7zz ($SEVENZIP_VERSION) at $BIN_PATH"
    exit 0
fi

# If already present and valid, skip re-download unless --force is passed
if [[ "${1:-}" != "--force" && -x "$BIN_PATH" && -f "$LICENSE_PATH" ]]; then
    if verify_binary "$BIN_PATH" >/dev/null 2>&1; then
        echo "Official 7zz ($SEVENZIP_VERSION) already present and verified at $BIN_PATH"
        exit 0
    fi
fi

mkdir -p "$HELPERS_DIR"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

ARCHIVE_PATH="$TMP_DIR/$ARCHIVE_NAME"
echo "Downloading official 7-Zip $SEVENZIP_VERSION from $DOWNLOAD_URL ..."
curl -fsSL --retry 3 --retry-delay 2 -o "$ARCHIVE_PATH" "$DOWNLOAD_URL"

ACTUAL_SHA256="$(shasum -a 256 "$ARCHIVE_PATH" | awk '{print $1}')"
if [[ "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]]; then
    echo "ERROR: SHA256 mismatch for $ARCHIVE_NAME" >&2
    echo "  Expected: $EXPECTED_SHA256" >&2
    echo "  Actual:   $ACTUAL_SHA256" >&2
    exit 1
fi
echo "SHA256 verified: $ACTUAL_SHA256"

EXTRACT_DIR="$TMP_DIR/extracted"
mkdir -p "$EXTRACT_DIR"
tar -xf "$ARCHIVE_PATH" -C "$EXTRACT_DIR"

EXTRACTED_BIN="$EXTRACT_DIR/7zz"
EXTRACTED_LICENSE="$EXTRACT_DIR/License.txt"

if [[ ! -f "$EXTRACTED_BIN" ]]; then
    echo "ERROR: 7zz binary not found in archive" >&2
    exit 1
fi
if [[ ! -f "$EXTRACTED_LICENSE" ]]; then
    echo "ERROR: License.txt not found in archive" >&2
    exit 1
fi

chmod +x "$EXTRACTED_BIN"
xattr -d com.apple.quarantine "$EXTRACTED_BIN" 2>/dev/null || true

ARCHS="$(lipo -archs "$EXTRACTED_BIN")"
echo "Downloaded 7zz architectures: $ARCHS"
if [[ " $ARCHS " != *" arm64 "* ]]; then
    echo "ERROR: Downloaded 7zz does not contain arm64" >&2
    exit 1
fi

# Thin universal binary to arm64 for arm64-only app bundle
if [[ "$ARCHS" != "arm64" ]]; then
    lipo -thin arm64 "$EXTRACTED_BIN" -output "$BIN_PATH"
else
    cp "$EXTRACTED_BIN" "$BIN_PATH"
fi

chmod 755 "$BIN_PATH"
xattr -d com.apple.quarantine "$BIN_PATH" 2>/dev/null || true

cp "$EXTRACTED_LICENSE" "$LICENSE_PATH"
xattr -d com.apple.quarantine "$LICENSE_PATH" 2>/dev/null || true

verify_binary "$BIN_PATH"
echo "Successfully fetched and verified official 7zz ($SEVENZIP_VERSION, arm64, Rar1/2/3/5 codecs present)"
