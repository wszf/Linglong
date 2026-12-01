import Foundation

/// Generates the static, argv-driven bash script that replaces the running `.app` bundle
/// after the parent process exits, with same-directory pre-copy, safe rollback, and logging.
public enum UpdateInstallScriptBuilder {
    public struct Arguments: Sendable, Equatable {
        public let parentPID: Int32
        public let targetAppPath: String
        public let newAppPath: String
        public let stagingDirectoryPath: String
        public let logFilePath: String
        public let relaunchAfterInstall: Bool
        public let waitTimeoutSeconds: Int

        public init(
            parentPID: Int32,
            targetAppPath: String,
            newAppPath: String,
            stagingDirectoryPath: String,
            logFilePath: String,
            relaunchAfterInstall: Bool = true,
            waitTimeoutSeconds: Int = 60
        ) {
            self.parentPID = parentPID
            self.targetAppPath = targetAppPath
            self.newAppPath = newAppPath
            self.stagingDirectoryPath = stagingDirectoryPath
            self.logFilePath = logFilePath
            self.relaunchAfterInstall = relaunchAfterInstall
            self.waitTimeoutSeconds = max(1, waitTimeoutSeconds)
        }

        public var processArguments: [String] {
            [
                String(parentPID),
                targetAppPath,
                newAppPath,
                stagingDirectoryPath,
                logFilePath,
                relaunchAfterInstall ? "open" : "no-open",
                String(waitTimeoutSeconds),
            ]
        }
    }

    /// Fixed static bash script; all paths are passed strictly via argv (`$1`..`$7`)
    /// so filenames containing spaces, quotes, `$`, or `-` can never trigger shell injection.
    public static let scriptContents: String = #"""
#!/usr/bin/env bash
set -euo pipefail
trap '' HUP

PARENT_PID="$1"
TARGET_APP="$2"
NEW_APP="$3"
STAGING_DIR="$4"
LOG_FILE="$5"
RELAUNCH_MODE="${6:-open}"
WAIT_TIMEOUT="${7:-60}"

mkdir -p -- "$(dirname -- "$LOG_FILE")"
exec >>"$LOG_FILE" 2>&1

log() {
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

log "Starting update install: pid=$PARENT_PID target=$TARGET_APP"

if [[ "$TARGET_APP" != /* || "$NEW_APP" != /* ]]; then
    log "ERROR: App paths must be absolute."
    exit 1
fi

# 1. Wait for parent process to exit (up to WAIT_TIMEOUT seconds)
elapsed=0
max_ticks=$((WAIT_TIMEOUT * 5))
while kill -0 "$PARENT_PID" 2>/dev/null; do
    if (( elapsed >= max_ticks )); then
        log "ERROR: Parent process $PARENT_PID still alive after ${WAIT_TIMEOUT}s; aborting without replacing app."
        exit 1
    fi
    sleep 0.2
    elapsed=$((elapsed + 1))
done
log "Parent process $PARENT_PID exited."

TARGET_DIR="$(dirname -- "$TARGET_APP")"
TARGET_NAME="$(basename -- "$TARGET_APP")"
TS="$(date '+%Y%m%d%H%M%S')-$$"
STAGED_NEW="${TARGET_DIR}/.${TARGET_NAME}.new-${TS}"
BACKUP_APP="${TARGET_DIR}/.${TARGET_NAME}.old-${TS}"

cleanup_staged_new() {
    if [[ -e "$STAGED_NEW" || -L "$STAGED_NEW" ]]; then
        /bin/rm -rf -- "$STAGED_NEW" || true
    fi
}

# 2. Pre-copy new app into the same parent directory (existing app stays intact during copy)
log "Pre-copying new app to $STAGED_NEW"
if ! /usr/bin/ditto -- "$NEW_APP" "$STAGED_NEW"; then
    log "ERROR: Pre-copy failed; cleaning up staged copy."
    cleanup_staged_new
    exit 1
fi

# 3. Clear quarantine attribute on staged new app (ignore if absent)
/usr/bin/xattr -dr com.apple.quarantine "$STAGED_NEW" 2>/dev/null || true

# 4. Near-atomic swap within the same filesystem
log "Swapping $TARGET_APP -> $BACKUP_APP"
if ! /bin/mv -- "$TARGET_APP" "$BACKUP_APP"; then
    log "ERROR: Failed to move existing app to backup."
    cleanup_staged_new
    exit 1
fi

if ! /bin/mv -- "$STAGED_NEW" "$TARGET_APP"; then
    log "ERROR: Failed to move new app into place; rolling back."
    if [[ -e "$TARGET_APP" || -L "$TARGET_APP" ]]; then
        /bin/rm -rf -- "$TARGET_APP" || true
    fi
    if /bin/mv -- "$BACKUP_APP" "$TARGET_APP"; then
        log "Rollback succeeded."
    else
        log "CRITICAL: Rollback failed! Backup remains at $BACKUP_APP"
    fi
    cleanup_staged_new
    if [[ "$RELAUNCH_MODE" == "open" ]]; then
        /usr/bin/open "$TARGET_APP" || true
    fi
    exit 1
fi

# 5. Cleanup backup & staging directory
/bin/rm -rf -- "$BACKUP_APP" || true
if [[ -n "$STAGING_DIR" && -d "$STAGING_DIR" ]]; then
    /bin/rm -rf -- "$STAGING_DIR" || true
fi

# 6. Refresh LaunchServices registration if lsregister exists
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$LSREGISTER" ]]; then
    "$LSREGISTER" -f "$TARGET_APP" >/dev/null 2>&1 || true
fi

# 7. Relaunch updated app
log "Update installed successfully."
if [[ "$RELAUNCH_MODE" == "open" ]]; then
    /usr/bin/open "$TARGET_APP"
fi
"""#

    /// Writes the static script to `scriptURL` with mode `0o700`.
    public static func writeScript(to scriptURL: URL) throws {
        guard let data = scriptContents.data(using: .utf8) else {
            throw UpdateError.invalidBundle("无法编码安装脚本")
        }
        try data.write(to: scriptURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
    }
}
