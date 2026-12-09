#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$HERE/.." && pwd)"
source "$HERE/deployment-common.sh"

require_root
[[ $# == 0 ]] || die "Usage: install-daemon.sh"
BIN_DIR="$ROOT_DIR/.build/release"
APP="ThinkBook Control.app"
APP_SRC="$ROOT_DIR/build/$APP"
for binary in thinkbook-controld thinkbook-cli; do
    [[ -x "$BIN_DIR/$binary" ]] || die "Build the release artifacts by running ./scripts/build-app.sh as your regular user."
done
[[ -d "$APP_SRC" && ! -L "$APP_SRC" ]] || die "Build the app by running ./scripts/build-app.sh as your regular user."
codesign --verify --strict "$APP_SRC"

lock_deployment
prepare_backup_dir
require_trusted_dir "$DAEMONS"
control_stage=$(mktemp -d "$CONTROL_DIR/.control.XXXXXX")
staging_dirs+=("$control_stage")
plist_stage=$(mktemp -d "$DAEMONS/.control.XXXXXX")
staging_dirs+=("$plist_stage")
app_stage=$(mktemp -d "$CONTROL_DIR/.app.XXXXXX")
staging_dirs+=("$app_stage")

for binary in thinkbook-controld thinkbook-cli; do
    install -o root -g wheel -m 0755 "$BIN_DIR/$binary" "$control_stage/$binary"
    codesign -f -s - "$control_stage/$binary"
    codesign --verify --strict "$control_stage/$binary"
    [[ ! -d "$CONTROL_DIR/$binary" ]] || die "Unexpected directory at $CONTROL_DIR/$binary"
done

ditto "$APP_SRC" "$app_stage/$APP"
codesign --verify --strict "$app_stage/$APP"
[[ ! -L "/Applications/$APP" ]] || die "Unexpected symlink at /Applications/$APP"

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

# Keep the original snapshot across retries, including an interrupted cutover
# that removed the old plists before the replacement plist was installed.
if [[ ! -f "$BACKUPS/control-migration-active" && ! -f "$DAEMONS/$CONTROL_LABEL.plist" ]]; then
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
else
    latest_backup
fi
: > "$BACKUPS/control-migration-active"

echo "Legacy backup at $backup. If deployment fails after this point, run scripts/rollback.sh."
stop_job "$CONTROL_LABEL"
for label in "${LEGACY_LABELS[@]}"; do
    stop_job "$label"
    rm -f "$DAEMONS/$label.plist"
done
for binary in thinkbook-controld thinkbook-cli; do
    mv -fh "$control_stage/$binary" "$CONTROL_DIR/$binary"
done
place_bundle "$app_stage/$APP" "/Applications/$APP"
mv -fh "$plist" "$DAEMONS/$CONTROL_LABEL.plist"
launchctl enable "system/$CONTROL_LABEL"
launchctl bootstrap system "$DAEMONS/$CONTROL_LABEL.plist"
for ((attempt=0; attempt<10; attempt++)); do
    if "$CONTROL_DIR/thinkbook-cli" status --live; then break; fi
    sleep 1
done
(( attempt < 10 )) || die "Live status smoke check failed. See $log and run scripts/rollback.sh to restore the legacy daemons."
echo "Installed ThinkBook Control. Use \"$CONTROL_DIR/thinkbook-cli\" for the new commands."
echo "Existing thinkbook-mode paths were left in place for the legacy installation."
