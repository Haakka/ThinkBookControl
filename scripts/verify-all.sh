#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

if ! command -v cargo >/dev/null 2>&1; then
    export PATH="$HOME/.cargo/bin:$PATH"
fi

echo "==> [1/8] Checking shell script syntax..."
for script in scripts/*.sh; do
    bash -n "$script"
done

echo "==> [2/8] Running Swift test suite..."
./scripts/test.sh

echo "==> [3/8] Running Rust workspace tests (locked)..."
MACOSX_DEPLOYMENT_TARGET=15.0 cargo test --locked \
    --manifest-path "$ROOT_DIR/rust/Cargo.toml" --workspace

echo "==> [4/8] Running Rust Clippy (-D warnings)..."
MACOSX_DEPLOYMENT_TARGET=15.0 cargo clippy --locked \
    --manifest-path "$ROOT_DIR/rust/Cargo.toml" --workspace --all-targets -- -D warnings

echo "==> [5/8] Building unified AppKit + Rust release bundle..."
./scripts/build-app.sh

echo "==> [6/8] Auditing pure AppKit source & Mach-O linkage..."
if grep -rnE 'import SwiftUI|import Charts|NSHostingView|NSHostingController|CAMetalLayer|MTKView|import Metal' Sources/ThinkBookControlApp; then
    echo "FAIL: Found prohibited SwiftUI/Charts/Metal reference in Sources/ThinkBookControlApp" >&2
    exit 1
fi

APP_BIN="build/ThinkBook Control.app/Contents/MacOS/ThinkBook Control"
OTOOL_APP="$(otool -L "$APP_BIN")"
echo "$OTOOL_APP"
if grep -E 'SwiftUI\.framework|Charts\.framework|Metal\.framework|MetalKit\.framework|SwiftUICore|RenderBox' <<< "$OTOOL_APP"; then
    echo "FAIL: Prohibited framework linked in $APP_BIN" >&2
    exit 1
fi

for rust_bin in build/release-bundle/thinkbook-controld build/release-bundle/thinkbook-cli; do
    codesign --verify --strict "$rust_bin"
    file "$rust_bin" | grep -q 'x86_64' || { echo "FAIL: $rust_bin is not x86_64" >&2; exit 1; }
    otool -l "$rust_bin" | grep -q 'minos 15\.0' || { echo "FAIL: $rust_bin missing minos 15.0" >&2; exit 1; }
    otool -L "$rust_bin"
done

echo "==> [7/8] Verifying release-manifest.json and Swift v2 rollback baseline..."
/usr/bin/python3 - "$ROOT_DIR" << 'PY'
import hashlib
import json
import os
import sys

root = sys.argv[1]

def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()

manifest_path = os.path.join(root, "build", "release-manifest.json")
with open(manifest_path, "r", encoding="utf-8") as f:
    m = json.load(f)

assert m["schema_version"] == 1
assert m["frontend"] == "appkit"
assert m["backend"] == "rust"
for key in ("app_binary", "daemon", "cli"):
    entry = m["artifacts"][key]
    p = os.path.join(root, entry["path"])
    assert os.path.isfile(p), f"Missing {p}"
    assert sha256_file(p) == entry["sha256"], f"SHA-256 mismatch for {key}"

app_bundle_entry = m["artifacts"]["app_bundle"]
assert sha256_file(os.path.join(root, app_bundle_entry["executable_path"])) == app_bundle_entry["sha256"]
assert sha256_file(os.path.join(root, app_bundle_entry["path"], "Contents", "Info.plist")) == app_bundle_entry["info_plist_sha256"]

print(f"Manifest OK: {m['build_id']}")
PY
if [[ -n ${SWIFT_V2_BASELINE_DIR:-} ]]; then
    /usr/bin/python3 -m json.tool "$SWIFT_V2_BASELINE_DIR/manifest.json" >/dev/null
    codesign --verify --strict "$SWIFT_V2_BASELINE_DIR/ThinkBook Control.app"
fi

echo "==> [8/8] Running read-only live daemon CLI interop check..."
if [[ -S /var/run/thinkbook-control.sock ]]; then
    build/release-bundle/thinkbook-cli status --live
    build/release-bundle/thinkbook-cli json | /usr/bin/python3 -c 'import json,sys; d=json.load(sys.stdin); assert "profileID" in d and "health" in d; print("Live JSON keys OK:", len(d))'
else
    echo "Skipped: /var/run/thinkbook-control.sock not present."
fi

echo "==> ALL VERIFICATION CHECKS PASSED"
