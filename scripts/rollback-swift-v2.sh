#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
source "$HERE/deployment-common.sh"

require_root

restore_ui=true
restore_backend=true
from_dir=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --ui-only)
            restore_backend=false
            shift
            ;;
        --backend-only)
            restore_ui=false
            shift
            ;;
        --from)
            [[ $# -ge 2 ]] || die "Usage: rollback-swift-v2.sh [--ui-only | --backend-only] [--from <backup-dir>]"
            from_dir="$2"
            shift 2
            ;;
        *)
            die "Usage: rollback-swift-v2.sh [--ui-only | --backend-only] [--from <backup-dir>]"
            ;;
    esac
done

if ! "$restore_ui" && ! "$restore_backend"; then
    die "Nothing to restore: --ui-only and --backend-only cannot both disable targets."
fi

lock_deployment
prepare_backup_dir
require_trusted_dir "$DAEMONS"

rollback_source() {
    local marker="$BACKUPS/latest-swift-v2-$1" marker_name
    if [[ -n "$from_dir" ]]; then
        [[ -d "$from_dir" && ! -L "$from_dir" ]] || die "Rollback source directory not found: $from_dir"
        printf '%s\n' "$from_dir"
        return
    fi
    [[ -L "$marker" ]] || marker="$BACKUPS/latest-swift-v2"
    marker_name=$(readlink "$marker") || die "No rollback marker at $marker; pass --from <backup-dir>."
    [[ $marker_name =~ ^swift-v2-[0-9]{8}-[0-9]{6}(\.[[:alnum:]]+)?$ ]] || die "Invalid rollback marker: $marker_name"
    require_trusted_dir "$BACKUPS/$marker_name"
    printf '%s\n' "$BACKUPS/$marker_name"
}

APP="ThinkBook Control.app"
control_stage=$(mktemp -d "$CONTROL_DIR/.v2rollback.XXXXXX")
staging_dirs+=("$control_stage")
plist_stage=$(mktemp -d "$DAEMONS/.v2rollback.XXXXXX")
staging_dirs+=("$plist_stage")
app_stage=$(mktemp -d "$CONTROL_DIR/.v2app-rollback.XXXXXX")
staging_dirs+=("$app_stage")

if "$restore_ui"; then
    ui_source=$(rollback_source ui)
    src_app="$ui_source/$APP"
    [[ -d "$src_app" && ! -L "$src_app" ]] || die "Missing $APP in rollback source: $ui_source"
    codesign --verify --strict "$src_app"
    ditto "$src_app" "$app_stage/$APP"
    codesign --verify --strict "$app_stage/$APP"
    [[ ! -L "/Applications/$APP" ]] || die "Unexpected symlink at /Applications/$APP"
fi

has_plist=false
has_ryzenadj=false
if "$restore_backend"; then
    backend_source=$(rollback_source backend)
    for bin_name in thinkbook-controld thinkbook-cli; do
        src_bin="$backend_source/$bin_name"
        [[ -f "$src_bin" && ! -L "$src_bin" ]] || die "Missing $bin_name in rollback source: $backend_source"
        codesign --verify --strict "$src_bin"
        install -o root -g wheel -m 0755 "$src_bin" "$control_stage/$bin_name"
        codesign --verify --strict "$control_stage/$bin_name"
    done

    if [[ -f "$backend_source/ryzenadj" && ! -L "$backend_source/ryzenadj" ]]; then
        codesign --verify --strict "$backend_source/ryzenadj"
        install -o root -g wheel -m 0755 "$backend_source/ryzenadj" "$control_stage/ryzenadj"
        codesign --verify --strict "$control_stage/ryzenadj"
        has_ryzenadj=true
    fi

    if [[ -f "$backend_source/$CONTROL_LABEL.plist" && ! -L "$backend_source/$CONTROL_LABEL.plist" ]]; then
        plutil -lint "$backend_source/$CONTROL_LABEL.plist"
        install -o root -g wheel -m 0644 "$backend_source/$CONTROL_LABEL.plist" "$plist_stage/$CONTROL_LABEL.plist"
        has_plist=true
    fi
fi

if "$restore_backend"; then
    stop_job "$CONTROL_LABEL"
    mv -fh "$control_stage/thinkbook-controld" "$CONTROL_DIR/thinkbook-controld"
    mv -fh "$control_stage/thinkbook-cli" "$CONTROL_DIR/thinkbook-cli"
    if "$has_ryzenadj"; then
        mv -fh "$control_stage/ryzenadj" "$CONTROL_DIR/ryzenadj"
    fi
fi

if "$restore_ui"; then
    place_bundle "$app_stage/$APP" "/Applications/$APP"
    echo "Restored Swift v2 UI from $ui_source -> /Applications/$APP"
fi

if "$restore_backend"; then
    if "$has_plist"; then
        mv -fh "$plist_stage/$CONTROL_LABEL.plist" "$DAEMONS/$CONTROL_LABEL.plist"
    fi
    [[ -f "$DAEMONS/$CONTROL_LABEL.plist" ]] || die "Missing $DAEMONS/$CONTROL_LABEL.plist; cannot restart $CONTROL_LABEL"
    launchctl enable "system/$CONTROL_LABEL"
    launchctl bootstrap system "$DAEMONS/$CONTROL_LABEL.plist"
    for ((attempt=0; attempt<10; attempt++)); do
        if "$CONTROL_DIR/thinkbook-cli" status --live; then break; fi
        sleep 1
    done
    (( attempt < 10 )) || die "Swift v2 rollback smoke check failed."
    echo "Restored backend from $backend_source -> $CONTROL_DIR/{thinkbook-controld,thinkbook-cli}"
fi
