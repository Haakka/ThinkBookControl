# Shared by the root-only install, rollback and kext staging entry points.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077

CONTROL_DIR="/Library/Application Support/ThinkBookThermal"
BACKUPS="$CONTROL_DIR/backups"
DAEMONS=/Library/LaunchDaemons
CONTROL_LABEL=local.thinkbook.controld
LEGACY_LABELS=(local.thinkbook.thermald local.thinkbook.cpu-tune)
LEGACY_FILES=(config.json cpu-tune-daemon.sh)
SMU_DST=/Library/Extensions/ThinkBookSMU.kext
SMU_BACKUP="$BACKUPS/ThinkBookSMU-v1.0.0.kext"
DEPLOY_LOCK=/var/run/thinkbook-control-deploy.lock
staging_dirs=()

die() {
    echo "$*" >&2
    exit 1
}

require_root() {
    [[ $(id -u) == 0 ]] || die "Run this script as root."
}

require_trusted_dir() {
    [[ -d "$1" && ! -L "$1" ]] &&
        [[ $(stat -f '%u' "$1") == 0 ]] &&
        (( (8#$(stat -f '%Lp' "$1") & 022) == 0 )) ||
        die "Expected a root-owned directory writable only by root at $1"
}

prepare_backup_dir() {
    require_trusted_dir "/Library/Application Support"
    if [[ ! -e "$CONTROL_DIR" && ! -L "$CONTROL_DIR" ]]; then
        install -d -o root -g wheel -m 0755 "$CONTROL_DIR"
    fi
    require_trusted_dir "$CONTROL_DIR"
    if [[ ! -e "$BACKUPS" && ! -L "$BACKUPS" ]]; then
        install -d -o root -g wheel -m 0700 "$BACKUPS"
    fi
    require_trusted_dir "$BACKUPS"
}

cleanup_deployment() {
    local dir
    for dir in ${staging_dirs[@]+"${staging_dirs[@]}"}; do rm -rf -- "$dir"; done
    rmdir "$DEPLOY_LOCK"
}

lock_deployment() {
    mkdir "$DEPLOY_LOCK" ||
        die "Deployment is locked at $DEPLOY_LOCK. Check for another deployment before clearing a stale lock."
    trap cleanup_deployment EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
}

# os.rename handles first installs. RENAME_SWAP atomically exchanges nonempty
# bundles on the same filesystem and leaves the old bundle in staging.
place_bundle() {
    /usr/bin/python3 - "$1" "$2" <<'PY'
import ctypes
import os
import sys

source, destination = sys.argv[1:]
if os.path.lexists(destination):
    if os.path.islink(destination) or not os.path.isdir(destination):
        raise RuntimeError(f"Expected a bundle directory at {destination}")
    rename = ctypes.CDLL(None, use_errno=True).renamex_np
    rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    rename.restype = ctypes.c_int
    if rename(os.fsencode(source), os.fsencode(destination), 0x00000002):  # RENAME_SWAP
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), destination)
else:
    os.rename(source, destination)
PY
}

verify_smu() {
    local bundle=$1 version=$2 plist="$1/Contents/Info.plist"
    [[ -d "$bundle" && ! -L "$bundle" ]] || die "Missing kext bundle at $bundle"
    [[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist") == local.thinkbook.SMUBridge ]] ||
        die "Unexpected kext bundle identifier at $bundle"
    [[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist") == "$version" ]] ||
        die "Expected ThinkBookSMU version $version at $bundle"
    codesign --verify --strict "$bundle"
}

try_load_smu() {
    local result
    set +e
    kmutil load --bundle-path "$SMU_DST"
    result=$?
    set -e
    echo "kmutil load exit status $result"
}

latest_backup() {
    local name
    name=$(readlink "$BACKUPS/latest") || die "No legacy backup marker at $BACKUPS/latest"
    [[ $name =~ ^pre-control-[0-9]{8}-[0-9]{6}(\.[[:alnum:]]+)?$ ]] || die "Invalid legacy backup marker"
    backup="$BACKUPS/$name"
    require_trusted_dir "$backup"
}

stop_job() {
    local service="system/$1" status pid= attempt
    if status=$(launchctl print "$service" 2>/dev/null); then
        pid=$(awk '$1 == "pid" && $2 == "=" && $3 ~ /^[0-9]+$/ {print $3; exit}' <<< "$status")
        launchctl bootout "$service" || {
            if launchctl print "$service" >/dev/null 2>&1; then die "Unable to stop $service"; fi
        }
    fi
    for ((attempt=0; attempt<50; attempt++)); do
        if ! launchctl print "$service" >/dev/null 2>&1 &&
            { [[ -z "$pid" ]] || ! kill -0 "$pid" 2>/dev/null; }; then return; fi
        sleep 0.2
    done
    die "Timed out waiting for $service to stop"
}
