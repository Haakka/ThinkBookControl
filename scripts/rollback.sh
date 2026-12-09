#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
source "$HERE/deployment-common.sh"

require_root
restore_smu=false
case "${1-}" in
    "") [[ $# == 0 ]] || die "Usage: rollback.sh [--restore-smu]" ;;
    --restore-smu) [[ $# == 1 ]] || die "Usage: rollback.sh [--restore-smu]"; restore_smu=true ;;
    *) die "Usage: rollback.sh [--restore-smu]" ;;
esac

lock_deployment
prepare_backup_dir
require_trusted_dir "$DAEMONS"

if "$restore_smu"; then
    verify_smu "$SMU_BACKUP" 1.0.0
    smu_stage=$(mktemp -d /Library/Extensions/.thinkbook-smu.XXXXXX)
    staging_dirs+=("$smu_stage")
    ditto "$SMU_BACKUP" "$smu_stage/ThinkBookSMU.kext"
    chown -R root:wheel "$smu_stage/ThinkBookSMU.kext"
    chmod -R go-w "$smu_stage/ThinkBookSMU.kext"
    verify_smu "$smu_stage/ThinkBookSMU.kext" 1.0.0
fi

restore_smu_bundle() {
    place_bundle "$smu_stage/ThinkBookSMU.kext" "$SMU_DST"
    echo "Restored ThinkBookSMU v1.0.0 at $SMU_DST"
    try_load_smu
    echo "Reboot as needed to activate v1.0.0 and approve the extension if prompted."
}

if "$restore_smu" && [[ ! -e "$BACKUPS/latest" && ! -L "$BACKUPS/latest" &&
    ! -e "$DAEMONS/$CONTROL_LABEL.plist" && ! -e "$BACKUPS/control-migration-active" ]]; then
    restore_smu_bundle
    exit 0
fi

latest_backup
control_stage=$(mktemp -d "$CONTROL_DIR/.rollback.XXXXXX")
staging_dirs+=("$control_stage")
plist_stage=$(mktemp -d "$DAEMONS/.rollback.XXXXXX")
staging_dirs+=("$plist_stage")

for label in "${LEGACY_LABELS[@]}"; do
    file="$backup/$label.plist"
    if [[ -e "$file" || -L "$file" ]]; then
        [[ -f "$file" && ! -L "$file" ]] || die "Invalid backup file at $file"
        plutil -lint "$file"
        [[ $(/usr/libexec/PlistBuddy -c 'Print :Label' "$file") == "$label" ]] || die "Wrong label in $file"
        install -o root -g wheel -m 0644 "$file" "$plist_stage/$label.plist"
    fi
done
for file in "${LEGACY_FILES[@]}"; do
    if [[ -e "$backup/$file" || -L "$backup/$file" ]]; then
        [[ -f "$backup/$file" && ! -L "$backup/$file" ]] || die "Invalid backup file at $backup/$file"
        ditto "$backup/$file" "$control_stage/$file"
    fi
done

stop_job "$CONTROL_LABEL"
rm -f "$DAEMONS/$CONTROL_LABEL.plist"
socket=/var/run/thinkbook-control.sock
if [[ -S "$socket" && ! -L "$socket" && $(stat -f '%u' "$socket") == 0 ]]; then rm -f "$socket"; fi
for label in "${LEGACY_LABELS[@]}"; do stop_job "$label"; done
for file in "${LEGACY_FILES[@]}"; do
    if [[ -f "$control_stage/$file" ]]; then mv -fh "$control_stage/$file" "$CONTROL_DIR/$file"; fi
done
for label in "${LEGACY_LABELS[@]}"; do
    if [[ -f "$plist_stage/$label.plist" ]]; then
        mv -fh "$plist_stage/$label.plist" "$DAEMONS/$label.plist"
        launchctl enable "system/$label"
        launchctl bootstrap system "$DAEMONS/$label.plist"
    else
        echo "No legacy plist to restart for $label"
    fi
done
echo "Restored the legacy installation from $backup"
if "$restore_smu"; then restore_smu_bundle; fi
rm -f "$BACKUPS/control-migration-active"
