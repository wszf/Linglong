#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_PATH="${1:-$ROOT_DIR/build/DerivedData/Build/Products/Debug/Linglong.app}"

if [[ ! -d "$APP_PATH" ]]; then
    echo "ERROR: Built app not found at $APP_PATH. Run Scripts/build.sh first." >&2
    exit 1
fi

TEST_DIR="$(mktemp -d /tmp/macarchiver_openwith_verify.XXXXXX)"
quit_app() {
    osascript -e 'tell application id "com.wszf.Linglong" to quit' >/dev/null 2>&1 || true
    for _ in {1..15}; do
        if ! pgrep -x Linglong >/dev/null 2>&1; then
            return 0
        fi
        sleep 0.1
    done
    pkill -x Linglong 2>/dev/null || true
    sleep 0.3
}

cleanup() {
    quit_app
    rm -rf "$TEST_DIR"
}
trap cleanup EXIT

# Generate two temporary .tar.gz archives with nested files
mkdir -p "$TEST_DIR/src1/nested" "$TEST_DIR/src2/docs"
echo "alpha content" > "$TEST_DIR/src1/alpha.txt"
echo "inner nested" > "$TEST_DIR/src1/nested/inner.txt"
echo "beta content" > "$TEST_DIR/src2/docs/beta.txt"

ARCHIVE1="$TEST_DIR/verify-one.tar.gz"
ARCHIVE2="$TEST_DIR/verify-two.tar.gz"
COPYFILE_DISABLE=1 tar -czf "$ARCHIVE1" -C "$TEST_DIR/src1" alpha.txt nested
COPYFILE_DISABLE=1 tar -czf "$ARCHIVE2" -C "$TEST_DIR/src2" docs

inspect_windows() {
    local expected_count="$1"
    local label="$2"
    swift - "$expected_count" "$label" <<'SWIFT'
import CoreGraphics
import Foundation

let args = CommandLine.arguments
let expectedCount = Int(args[1])!
let label = args[2]

let opts: CGWindowListOption = [.optionAll]
guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else {
    fputs("ERROR [\(label)]: Failed to read CGWindowListCopyWindowInfo\n", stderr)
    exit(1)
}

var visibleWindows: [(width: Double, height: Double)] = []
for w in list {
    let owner = w[kCGWindowOwnerName as String] as? String ?? ""
    guard owner == "玲珑" || owner == "Linglong" else { continue }
    let layer = w[kCGWindowLayer as String] as? Int ?? -1
    let onScreen = w[kCGWindowIsOnscreen as String] as? Bool ?? false
    guard layer == 0 && onScreen else { continue }
    let bounds = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
    let width = bounds["Width"] as? Double ?? 0
    let height = bounds["Height"] as? Double ?? 0
    // Ignore tiny helper/toolbar surfaces
    if width >= 200 && height >= 200 {
        visibleWindows.append((width, height))
    }
}

print("[\(label)] visible Linglong windows (\(visibleWindows.count)): \(visibleWindows.map { "\(Int($0.width))x\(Int($0.height))" }.joined(separator: ", "))")

for win in visibleWindows {
    // About window is fixed 560x420 content (~560x452 window); archive browser has minWidth=760, minHeight=480.
    if win.width < 700 || win.height < 460 {
        fputs("FAIL [\(label)]: Unexpected small/About window detected (\(Int(win.width))x\(Int(win.height)))\n", stderr)
        exit(1)
    }
}

if visibleWindows.count != expectedCount {
    fputs("FAIL [\(label)]: Expected \(expectedCount) archive window(s), found \(visibleWindows.count)\n", stderr)
    exit(1)
}
SWIFT
}

wait_for_log() {
    local pattern="$1"
    local since="$2"
    local label="$3"
    local attempts=20
    for ((i = 1; i <= attempts; i++)); do
        local out
        out="$(/usr/bin/log show --info --start "$since" --predicate 'subsystem == "com.wszf.Linglong"' --style compact 2>/dev/null || true)"
        if grep -q "$pattern" <<<"$out"; then
            echo "[$label] log matched: $(grep "$pattern" <<<"$out" | tail -n 1)"
            return 0
        fi
        sleep 0.25
    done
    echo "FAIL [$label]: Did not observe expected log pattern '$pattern'" >&2
    /usr/bin/log show --info --start "$since" --predicate 'subsystem == "com.wszf.Linglong"' --style compact 2>/dev/null >&2 || true
    exit 1
}

assert_no_about_log() {
    local since="$1"
    local out
    out="$(/usr/bin/log show --info --start "$since" --predicate 'subsystem == "com.wszf.Linglong"' --style compact 2>/dev/null || true)"
    if grep -q "Showing About window" <<<"$out"; then
        echo "FAIL: About window was opened unexpectedly!" >&2
        exit 1
    fi
}

START_TS="$(date '+%Y-%m-%d %H:%M:%S')"

echo "=== 1. Cold start: open -a Linglong.app -- verify-one.tar.gz ==="
quit_app
open -a "$APP_PATH" -- "$ARCHIVE1"
sleep 2
inspect_windows 1 "cold-start-single"
wait_for_log "Listed verify-one.tar.gz \[TAR.GZ\]" "$START_TS" "cold-start-list-1"
wait_for_log "alpha.txt" "$START_TS" "cold-start-inner-tar-entry"

echo "=== 2. Warm start (same file): must NOT open duplicate window ==="
open -a "$APP_PATH" -- "$ARCHIVE1"
sleep 1.5
inspect_windows 1 "warm-start-duplicate"

echo "=== 3. Warm start (second different file): must open 2nd archive window ==="
open -a "$APP_PATH" -- "$ARCHIVE2"
sleep 2
inspect_windows 2 "warm-start-second"
wait_for_log "Listed verify-two.tar.gz \[TAR.GZ\]" "$START_TS" "warm-start-list-2"
wait_for_log "beta.txt" "$START_TS" "warm-start-inner-tar-entry"

echo "=== 4. Cold start with 2 distinct files at once ==="
quit_app
MULTI_TS="$(date '+%Y-%m-%d %H:%M:%S')"
open -a "$APP_PATH" -- "$ARCHIVE1" "$ARCHIVE2"
sleep 2.5
inspect_windows 2 "cold-start-multi"
wait_for_log "Listed verify-one.tar.gz \[TAR.GZ\]" "$MULTI_TS" "multi-list-1"
wait_for_log "Listed verify-two.tar.gz \[TAR.GZ\]" "$MULTI_TS" "multi-list-2"

echo "=== 5. Normal launch (empty window) then warm start reuses empty window ==="
quit_app
REUSE_TS="$(date '+%Y-%m-%d %H:%M:%S')"
open -a "$APP_PATH"
sleep 1.8
inspect_windows 1 "normal-launch-empty"
open -a "$APP_PATH" -- "$ARCHIVE1"
sleep 2
inspect_windows 1 "warm-start-reuses-empty"
wait_for_log "reuseEmptySession" "$REUSE_TS" "warm-start-reused-empty"
wait_for_log "Listed verify-one.tar.gz \[TAR.GZ\]" "$REUSE_TS" "warm-start-reused-list"

assert_no_about_log "$START_TS"
echo "ALL OPEN-WITH VERIFICATION CHECKS PASSED!"
