#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
source "$HERE/../../scripts/deployment-common.sh"

require_root
[[ $# == 0 ]] || die "Usage: stage-smu.sh"
SRC="$HERE/build/ThinkBookSMU.kext"
verify_smu "$SRC" 1.1.0
lock_deployment
prepare_backup_dir

if [[ -e "$SMU_DST" || -L "$SMU_DST" ]]; then
    if [[ ! -e "$SMU_BACKUP" && ! -L "$SMU_BACKUP" ]]; then
        if [[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$SMU_DST/Contents/Info.plist") == 1.1.0 ]]; then
            verify_smu "$SMU_DST" 1.1.0
            echo "ThinkBookSMU v1.1.0 is already staged. No v1.0.0 backup is available."
        else
            verify_smu "$SMU_DST" 1.0.0
            backup_staging=$(mktemp -d "$BACKUPS/.smu.XXXXXX")
            staging_dirs+=("$backup_staging")
            ditto "$SMU_DST" "$backup_staging/ThinkBookSMU.kext"
            verify_smu "$backup_staging/ThinkBookSMU.kext" 1.0.0
            mv "$backup_staging/ThinkBookSMU.kext" "$SMU_BACKUP"
            echo "Backed up ThinkBookSMU v1.0.0 to $SMU_BACKUP"
        fi
    else
        verify_smu "$SMU_BACKUP" 1.0.0
    fi
fi

staging=$(mktemp -d /Library/Extensions/.thinkbook-smu.XXXXXX)
staging_dirs+=("$staging")
ditto "$SRC" "$staging/ThinkBookSMU.kext"
chown -R root:wheel "$staging/ThinkBookSMU.kext"
chmod -R go-w "$staging/ThinkBookSMU.kext"
verify_smu "$staging/ThinkBookSMU.kext" 1.1.0
place_bundle "$staging/ThinkBookSMU.kext" "$SMU_DST"
echo "Staged ThinkBookSMU v1.1.0 at $SMU_DST"
try_load_smu
echo "If macOS requests approval, approve the extension in System Settings > Privacy & Security."
echo "Reboot if prompted or if v1.0.0 is still loaded. RAPL becomes available once v1.1.0 is active."
