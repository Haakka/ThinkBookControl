#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$HERE/.." && pwd)"
source "$HERE/deployment-common.sh"

require_root

install_ui=true
install_backend=true
install_ryzenadj=false
manifest_path="$ROOT_DIR/build/release-manifest.json"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --ui-only)
            install_backend=false
            shift
            ;;
        --backend-only)
            install_ui=false
            shift
            ;;
        --with-ryzenadj)
            install_ryzenadj=true
            shift
            ;;
        --manifest)
            [[ $# -ge 2 ]] || die "Usage: install-daemon.sh [--ui-only | --backend-only] [--with-ryzenadj] [--manifest <path>]"
            manifest_path="$2"
            shift 2
            ;;
        *)
            die "Usage: install-daemon.sh [--ui-only | --backend-only] [--with-ryzenadj] [--manifest <path>]"
            ;;
    esac
done

if ! "$install_ui" && ! "$install_backend"; then
    die "Nothing to install: --ui-only and --backend-only cannot both disable targets."
fi

if "$install_ryzenadj" && ! "$install_backend"; then
    die "--with-ryzenadj requires a backend install."
fi

[[ -f "$manifest_path" && ! -L "$manifest_path" ]] ||
    die "Missing release manifest at $manifest_path. Run ./scripts/build-app.sh as your regular user first."

manifest_lines=$(/usr/bin/python3 - "$ROOT_DIR" "$manifest_path" "$install_ui" "$install_backend" "$install_ryzenadj" << 'PY'
import hashlib
import json
import os
import sys

root_dir, manifest_path, need_ui, need_backend, need_ryzenadj = sys.argv[1:6]
with open(manifest_path, "r", encoding="utf-8") as f:
    data = json.load(f)

if data.get("schema_version") != 1:
    raise SystemExit(f"Unsupported manifest schema_version: {data.get('schema_version')}")

artifacts = data.get("artifacts") or {}

def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()

def verify_file(key: str) -> str:
    entry = artifacts.get(key)
    if not entry:
        raise SystemExit(f"Manifest missing required artifact '{key}'")
    rel = entry.get("path")
    expected_sha = entry.get("sha256")
    if not rel or not expected_sha:
        raise SystemExit(f"Malformed manifest entry '{key}'")
    abs_path = os.path.normpath(os.path.join(root_dir, rel))
    if os.path.islink(abs_path) or not os.path.isfile(abs_path):
        raise SystemExit(f"Missing artifact file for '{key}': {abs_path}")
    actual = sha256_file(abs_path)
    if actual != expected_sha:
        raise SystemExit(f"SHA-256 mismatch for '{key}' ({abs_path}): expected {expected_sha}, got {actual}")
    return abs_path

app_src = ""
if need_ui == "true":
    app_entry = artifacts.get("app_bundle") or {}
    rel = app_entry.get("path")
    exec_rel = app_entry.get("executable_path")
    expected_exec_sha = app_entry.get("sha256")
    expected_plist_sha = app_entry.get("info_plist_sha256")
    if not rel or not exec_rel or not expected_exec_sha or not expected_plist_sha:
        raise SystemExit("Manifest missing complete 'app_bundle' metadata")
    app_src = os.path.normpath(os.path.join(root_dir, rel))
    exec_abs = os.path.normpath(os.path.join(root_dir, exec_rel))
    plist_abs = os.path.join(app_src, "Contents", "Info.plist")
    if os.path.islink(app_src) or not os.path.isdir(app_src):
        raise SystemExit(f"Missing app bundle: {app_src}")
    if sha256_file(exec_abs) != expected_exec_sha:
        raise SystemExit(f"SHA-256 mismatch for app executable: {exec_abs}")
    if sha256_file(plist_abs) != expected_plist_sha:
        raise SystemExit(f"SHA-256 mismatch for app Info.plist: {plist_abs}")

daemon_src = ""
cli_src = ""
if need_backend == "true":
    daemon_src = verify_file("daemon")
    cli_src = verify_file("cli")

ryzenadj_src = ""
if need_ryzenadj == "true":
    if "ryzenadj" in artifacts:
        ryzenadj_src = verify_file("ryzenadj")
    else:
        fallback = os.path.join(root_dir, "build", "ryzenadj")
        if not os.path.isfile(fallback) or os.path.islink(fallback):
            raise SystemExit("Missing build/ryzenadj; run scripts/build-ryzenadj.sh first.")
        ryzenadj_src = fallback

print(data.get("build_id", "unknown"))
print(app_src)
print(daemon_src)
print(cli_src)
print(ryzenadj_src)
PY
)

BUILD_ID=$(sed -n '1p' <<< "$manifest_lines")
APP_SRC=$(sed -n '2p' <<< "$manifest_lines")
DAEMON_SRC=$(sed -n '3p' <<< "$manifest_lines")
CLI_SRC=$(sed -n '4p' <<< "$manifest_lines")
HELPER_SRC=$(sed -n '5p' <<< "$manifest_lines")

APP="ThinkBook Control.app"

if "$install_ui"; then
    [[ -d "$APP_SRC" && ! -L "$APP_SRC" ]] || die "Invalid app bundle at $APP_SRC"
    codesign --verify --strict "$APP_SRC"
    [[ ! -L "/Applications/$APP" ]] || die "Unexpected symlink at /Applications/$APP"
fi

if "$install_backend"; then
    for bin_path in "$DAEMON_SRC" "$CLI_SRC"; do
        [[ -f "$bin_path" && ! -L "$bin_path" ]] || die "Invalid binary at $bin_path"
        codesign --verify --strict "$bin_path"
    done
    if "$install_ryzenadj"; then
        [[ -f "$HELPER_SRC" && ! -L "$HELPER_SRC" ]] || die "Invalid ryzenadj helper at $HELPER_SRC"
        codesign --verify --strict "$HELPER_SRC"
    fi
fi

lock_deployment
prepare_backup_dir
require_trusted_dir "$DAEMONS"

control_stage=$(mktemp -d "$CONTROL_DIR/.control.XXXXXX")
staging_dirs+=("$control_stage")
plist_stage=$(mktemp -d "$DAEMONS/.control.XXXXXX")
staging_dirs+=("$plist_stage")
app_stage=$(mktemp -d "$CONTROL_DIR/.app.XXXXXX")
staging_dirs+=("$app_stage")

if "$install_backend"; then
    install -o root -g wheel -m 0755 "$DAEMON_SRC" "$control_stage/thinkbook-controld"
    codesign --verify --strict "$control_stage/thinkbook-controld"
    [[ ! -d "$CONTROL_DIR/thinkbook-controld" ]] || die "Unexpected directory at $CONTROL_DIR/thinkbook-controld"

    install -o root -g wheel -m 0755 "$CLI_SRC" "$control_stage/thinkbook-cli"
    codesign --verify --strict "$control_stage/thinkbook-cli"
    [[ ! -d "$CONTROL_DIR/thinkbook-cli" ]] || die "Unexpected directory at $CONTROL_DIR/thinkbook-cli"

    if "$install_ryzenadj"; then
        install -o root -g wheel -m 0755 "$HELPER_SRC" "$control_stage/ryzenadj"
        codesign --verify --strict "$control_stage/ryzenadj"
        helper_dst="$CONTROL_DIR/ryzenadj"
        if [[ -e "$helper_dst" || -L "$helper_dst" ]]; then
            [[ -f "$helper_dst" && ! -L "$helper_dst" && $(stat -f '%u' "$helper_dst") == 0 ]] ||
                die "Expected a root-owned regular file at $helper_dst"
        fi
    fi

    log=/var/log/thinkbook-controld.log
    if [[ ! -e "$log" && ! -L "$log" ]]; then
        (set -o noclobber; : > "$log")
    fi
    [[ -f "$log" && ! -L "$log" && $(stat -f '%u:%l' "$log") == 0:1 ]] ||
        die "Expected a root-owned regular log file at $log"
    chmod 0640 "$log"

    plist="$plist_stage/$CONTROL_LABEL.plist"
    cat > "$plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>local.thinkbook.controld</string>
    <key>ProgramArguments</key>
    <array><string>/Library/Application Support/ThinkBookThermal/thinkbook-controld</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
    <key>ThrottleInterval</key><integer>10</integer>
    <key>StandardOutPath</key><string>/var/log/thinkbook-controld.log</string>
    <key>StandardErrorPath</key><string>/var/log/thinkbook-controld.log</string>
</dict>
</plist>
PLIST
    chown root:wheel "$plist"
    chmod 0644 "$plist"
    plutil -lint "$plist"
fi

if "$install_ui"; then
    ditto "$APP_SRC" "$app_stage/$APP"
    codesign --verify --strict "$app_stage/$APP"
fi

# Preserve original pre-control legacy snapshot logic if migrating from thermald/cpu-tune.
if "$install_backend" && [[ ! -f "$BACKUPS/control-migration-active" && ! -f "$DAEMONS/$CONTROL_LABEL.plist" ]]; then
    stamp=$(date +%Y%m%d-%H%M%S)
    backup="$BACKUPS/pre-control-$stamp"
    if [[ -e "$backup" || -L "$backup" ]]; then backup=$(mktemp -d "$backup.XXXXXX")
    else mkdir "$backup"
    fi
    for label in "${LEGACY_LABELS[@]}"; do
        path="$DAEMONS/$label.plist"
        if [[ -e "$path" || -L "$path" ]]; then
            [[ -f "$path" && ! -L "$path" ]] || die "Expected a regular plist at $path"
            ditto "$path" "$backup/$label.plist"
        fi
    done
    for file in "${LEGACY_FILES[@]}"; do
        path="$CONTROL_DIR/$file"
        if [[ -e "$path" || -L "$path" ]]; then
            [[ -f "$path" && ! -L "$path" ]] || die "Expected a regular file at $path"
            ditto "$path" "$backup/$file"
        fi
    done
    marker_stage=$(mktemp -d "$BACKUPS/.marker.XXXXXX")
    staging_dirs+=("$marker_stage")
    ln -s "${backup##*/}" "$marker_stage/latest"
    mv -fh "$marker_stage/latest" "$BACKUPS/latest"
    : > "$BACKUPS/control-migration-active"
    echo "Legacy backup at $backup. If deployment fails, run scripts/rollback.sh."
fi

# Snapshot currently installed v2 / previous Control artifacts before swapping live targets.
v2_stamp=$(date +%Y%m%d-%H%M%S)
v2_backup="$BACKUPS/swift-v2-$v2_stamp"
if [[ -e "$v2_backup" || -L "$v2_backup" ]]; then
    v2_backup=$(mktemp -d "$v2_backup.XXXXXX")
else
    mkdir "$v2_backup"
fi
has_prior_v2=false
if [[ -d "/Applications/$APP" && ! -L "/Applications/$APP" ]]; then
    ditto "/Applications/$APP" "$v2_backup/$APP"
    has_prior_v2=true
fi
for bin_name in thinkbook-controld thinkbook-cli ryzenadj; do
    if [[ -f "$CONTROL_DIR/$bin_name" && ! -L "$CONTROL_DIR/$bin_name" ]]; then
        ditto "$CONTROL_DIR/$bin_name" "$v2_backup/$bin_name"
        has_prior_v2=true
    fi
done
if [[ -f "$DAEMONS/$CONTROL_LABEL.plist" && ! -L "$DAEMONS/$CONTROL_LABEL.plist" ]]; then
    ditto "$DAEMONS/$CONTROL_LABEL.plist" "$v2_backup/$CONTROL_LABEL.plist"
fi
if "$has_prior_v2"; then
    v2_marker_stage=$(mktemp -d "$BACKUPS/.v2marker.XXXXXX")
    staging_dirs+=("$v2_marker_stage")
    mark_snapshot() {
        ln -s "${v2_backup##*/}" "$v2_marker_stage/$1"
        mv -fh "$v2_marker_stage/$1" "$BACKUPS/$1"
    }
    # A backend-only update must preserve the UI rollback point from the preceding UI-only update.
    if "$install_ui" && [[ -d "$v2_backup/$APP" ]]; then mark_snapshot latest-swift-v2-ui; fi
    if "$install_backend" && [[ -f "$v2_backup/thinkbook-controld" && -f "$v2_backup/thinkbook-cli" ]]; then
        mark_snapshot latest-swift-v2-backend
    fi
    if { "$install_ui" && "$install_backend"; } || [[ ! -L "$BACKUPS/latest-swift-v2" ]]; then
        mark_snapshot latest-swift-v2
    fi
    echo "Previous Control snapshot saved at $v2_backup (rollback with scripts/rollback-swift-v2.sh)."
else
    rmdir "$v2_backup" || true
fi

if "$install_backend"; then
    stop_job "$CONTROL_LABEL"
    for label in "${LEGACY_LABELS[@]}"; do
        stop_job "$label"
        rm -f "$DAEMONS/$label.plist"
    done
    mv -fh "$control_stage/thinkbook-controld" "$CONTROL_DIR/thinkbook-controld"
    mv -fh "$control_stage/thinkbook-cli" "$CONTROL_DIR/thinkbook-cli"
    if "$install_ryzenadj" && ! cmp -s "$control_stage/ryzenadj" "$helper_dst"; then
        if [[ -f "$helper_dst" ]]; then
            helper_backup=$(mktemp "$BACKUPS/ryzenadj.pre-cpu-tuning.XXXXXX")
            cp -p "$helper_dst" "$helper_backup"
            echo "Previous RyzenAdj saved at $helper_backup"
        fi
        mv -fh "$control_stage/ryzenadj" "$helper_dst"
    fi
fi

if "$install_ui"; then
    place_bundle "$app_stage/$APP" "/Applications/$APP"
    echo "Installed AppKit UI ($BUILD_ID) -> /Applications/$APP"
fi

if "$install_backend"; then
    mv -fh "$plist" "$DAEMONS/$CONTROL_LABEL.plist"
    launchctl enable "system/$CONTROL_LABEL"
    launchctl bootstrap system "$DAEMONS/$CONTROL_LABEL.plist"
    for ((attempt=0; attempt<10; attempt++)); do
        if "$CONTROL_DIR/thinkbook-cli" status --live; then break; fi
        sleep 1
    done
    (( attempt < 10 )) || die "Live status smoke check failed. See $log and run scripts/rollback-swift-v2.sh."
    echo "Installed Rust backend ($BUILD_ID) -> $CONTROL_DIR/{thinkbook-controld,thinkbook-cli}"
fi
