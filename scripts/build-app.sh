#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

if ! command -v cargo >/dev/null 2>&1; then
    export PATH="$HOME/.cargo/bin:$PATH"
fi

APP_NAME="ThinkBook Control"
APP_BUNDLE="$ROOT_DIR/build/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
RELEASE_BUNDLE_DIR="$ROOT_DIR/build/release-bundle"
MANIFEST_PATH="$ROOT_DIR/build/release-manifest.json"

echo "==> Building pure AppKit release executable..."
swift build -c release --product ThinkBookControlApp
BIN_DIR="$(swift build -c release --show-bin-path)"
EXECUTABLE_SRC="$BIN_DIR/ThinkBookControlApp"

if [[ ! -x "$EXECUTABLE_SRC" ]]; then
    echo "Error: Release executable not found at $EXECUTABLE_SRC" >&2
    exit 1
fi

echo "==> Building Rust release daemon and CLI (x86_64, macOS >= 15.0)..."
MACOSX_DEPLOYMENT_TARGET=15.0 cargo build --locked --release \
    --manifest-path "$ROOT_DIR/rust/Cargo.toml" \
    --bin thinkbook-controld --bin thinkbook-cli
RUST_BIN_DIR="${CARGO_TARGET_DIR:-$ROOT_DIR/rust/target}/release"
for rust_bin in thinkbook-controld thinkbook-cli; do
    if [[ ! -x "$RUST_BIN_DIR/$rust_bin" ]]; then
        echo "Error: Rust release binary not found at $RUST_BIN_DIR/$rust_bin" >&2
        exit 1
    fi
done

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "==> Generating macOS AppIcon.icns..."
cat > "$TMP_DIR/generate_icon.swift" << 'EOF'
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func drawIcon(pixelSize: Int) -> CGImage? {
    let size = CGFloat(pixelSize)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return nil
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS squircle padding (canvas ~82% of icon bounds for crisp Dock balance)
    let inset = size * 0.085
    let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cornerRadius = rect.width * 0.2237
    let squircle = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Drop shadow behind squircle
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.02), blur: size * 0.04, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.45))
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(red: 0.08, green: 0.10, blue: 0.14, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Background slate metallic gradient
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let bgColors = [
        CGColor(red: 0.15, green: 0.19, blue: 0.26, alpha: 1.0),
        CGColor(red: 0.07, green: 0.09, blue: 0.13, alpha: 1.0)
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: rect.midX, y: rect.maxY),
            end: CGPoint(x: rect.midX, y: rect.minY),
            options: []
        )
    }

    // Subtle radial ambient glow
    let glowColors = [
        CGColor(red: 0.08, green: 0.72, blue: 0.65, alpha: 0.18),
        CGColor(red: 0.08, green: 0.72, blue: 0.65, alpha: 0.0)
    ] as CFArray
    let center = CGPoint(x: size * 0.5, y: size * 0.5)
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: rect.width * 0.48,
            options: []
        )
    }
    ctx.restoreGState()

    // Crisp rim highlight
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.18))
    ctx.setLineWidth(max(1.0, size * 0.012))
    ctx.strokePath()
    ctx.restoreGState()

    // Thermal telemetry gauge arc (240 deg open at bottom)
    let arcRadius = rect.width * 0.355
    let arcLineWidth = max(1.5, rect.width * 0.055)
    let startAngle = CGFloat(210.0 * .pi / 180.0) // lower-left
    let endAngle = CGFloat(-30.0 * .pi / 180.0)   // lower-right (clockwise)

    // Subtle track behind thermal arc
    ctx.saveGState()
    ctx.addArc(center: center, radius: arcRadius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
    ctx.setLineCap(.round)
    ctx.setLineWidth(arcLineWidth)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.08))
    ctx.strokePath()
    ctx.restoreGState()

    // Colored thermal arc segments (Teal -> Green -> Orange)
    let segments: [(CGFloat, CGFloat, CGColor)] = [
        (210, 130, CGColor(red: 0.08, green: 0.72, blue: 0.65, alpha: 0.95)),
        (132, 50,  CGColor(red: 0.16, green: 0.80, blue: 0.45, alpha: 0.95)),
        (52, -30,  CGColor(red: 0.96, green: 0.60, blue: 0.12, alpha: 0.95))
    ]
    for (a1, a2, color) in segments {
        ctx.saveGState()
        ctx.addArc(
            center: center,
            radius: arcRadius,
            startAngle: a1 * .pi / 180.0,
            endAngle: a2 * .pi / 180.0,
            clockwise: true
        )
        ctx.setLineCap(.round)
        ctx.setLineWidth(arcLineWidth)
        ctx.setStrokeColor(color)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // Turbine fan blades (7 aerodynamic swept blades)
    let bladeCount = 7
    let outerR = rect.width * 0.275
    let innerR = rect.width * 0.092

    for i in 0..<bladeCount {
        let baseAngle = CGFloat(i) * (2.0 * .pi / CGFloat(bladeCount)) + 0.15
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: baseAngle)

        let blade = CGMutablePath()
        blade.move(to: CGPoint(x: innerR * 0.9, y: -innerR * 0.25))
        blade.addCurve(
            to: CGPoint(x: outerR, y: outerR * 0.24),
            control1: CGPoint(x: outerR * 0.48, y: -outerR * 0.18),
            control2: CGPoint(x: outerR * 0.86, y: -outerR * 0.02)
        )
        blade.addCurve(
            to: CGPoint(x: innerR * 0.75, y: innerR * 0.55),
            control1: CGPoint(x: outerR * 0.85, y: outerR * 0.42),
            control2: CGPoint(x: outerR * 0.42, y: outerR * 0.36)
        )
        blade.closeSubpath()

        ctx.addPath(blade)
        ctx.clip()

        let bladeColors = [
            CGColor(red: 0.92, green: 0.95, blue: 0.99, alpha: 0.95),
            CGColor(red: 0.56, green: 0.65, blue: 0.76, alpha: 0.90)
        ] as CFArray
        if let bladeGrad = CGGradient(colorsSpace: colorSpace, colors: bladeColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                bladeGrad,
                start: CGPoint(x: innerR, y: outerR * 0.3),
                end: CGPoint(x: outerR, y: -outerR * 0.2),
                options: []
            )
        }
        ctx.restoreGState()
    }

    // Center hub
    let hubRect = CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2)
    ctx.saveGState()
    ctx.addEllipse(in: hubRect)
    ctx.clip()
    let hubColors = [
        CGColor(red: 0.96, green: 0.97, blue: 0.99, alpha: 1.0),
        CGColor(red: 0.52, green: 0.59, blue: 0.69, alpha: 1.0)
    ] as CFArray
    if let hubGrad = CGGradient(colorsSpace: colorSpace, colors: hubColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            hubGrad,
            start: CGPoint(x: hubRect.midX, y: hubRect.maxY),
            end: CGPoint(x: hubRect.midX, y: hubRect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    // Hub inner accent dot
    let dotR = innerR * 0.36
    let dotRect = CGRect(x: center.x - dotR, y: center.y - dotR, width: dotR * 2, height: dotR * 2)
    ctx.setFillColor(CGColor(red: 0.08, green: 0.72, blue: 0.65, alpha: 1.0))
    ctx.fillEllipse(in: dotRect)

    return ctx.makeImage()
}

func pngData(_ image: CGImage) throws -> Data {
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "IconGen", code: 1)
    }
    CGImageDestinationAddImage(dest, image, nil)
    if !CGImageDestinationFinalize(dest) {
        throw NSError(domain: "IconGen", code: 2)
    }
    return data as Data
}

func icnsChunk(_ type: String, _ payload: Data) -> Data {
    var chunk = Data(type.utf8)
    var length = UInt32(payload.count + 8).bigEndian
    withUnsafeBytes(of: &length) { chunk.append(contentsOf: $0) }
    chunk.append(payload)
    return chunk
}

// Each ICNS representation contains the generated PNG at its original size.
let specs: [(String, Int)] = [
    ("icp4", 16), ("ic11", 32), ("icp5", 32), ("ic12", 64), ("ic07", 128),
    ("ic13", 256), ("ic08", 256), ("ic14", 512), ("ic09", 512), ("ic10", 1024),
]

var representations = Data()
for (type, size) in specs {
    guard let img = drawIcon(pixelSize: size) else {
        fatalError("Failed to render the \(size)-pixel icon")
    }
    representations.append(try icnsChunk(type, pngData(img)))
}
try icnsChunk("icns", representations).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
EOF

swift "$TMP_DIR/generate_icon.swift" "$TMP_DIR/AppIcon.icns"

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$EXECUTABLE_SRC" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"
cp "$TMP_DIR/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"

cat > "$CONTENTS_DIR/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>ThinkBook Control</string>
    <key>CFBundleExecutable</key>
    <string>ThinkBook Control</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>local.thinkbook.Control</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ThinkBook Control</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>UIDesignRequiresCompatibility</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>LSEnvironment</key>
    <dict>
        <key>NVMTL_PROCESS_ENV</key>
        <string>1</string>
        <key>NVRM_610_BOOST</key>
        <string>apps</string>
        <key>NVMTL_SURFIN_UPLOAD</key>
        <string>cpu</string>
        <key>NVMTL_IMAGE_POOL</key>
        <string>1</string>
        <key>NVMTL_PRIVATE_POOL</key>
        <string>1</string>
        <key>NVMTL_NO_FPS</key>
        <string>1</string>
        <key>NVMTL_LOG_PATH</key>
        <string>/dev/null</string>
    </dict>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

echo "==> Code signing bundle (ad-hoc)..."
codesign --force --sign - --deep "$APP_BUNDLE"

echo "==> Verifying signature..."
codesign --verify --strict "$APP_BUNDLE"

echo "==> Staging and signing Rust release binaries..."
rm -rf "$RELEASE_BUNDLE_DIR"
mkdir -p "$RELEASE_BUNDLE_DIR"
for rust_bin in thinkbook-controld thinkbook-cli; do
    cp "$RUST_BIN_DIR/$rust_bin" "$RELEASE_BUNDLE_DIR/$rust_bin"
    chmod 0755 "$RELEASE_BUNDLE_DIR/$rust_bin"
    codesign --force --sign - "$RELEASE_BUNDLE_DIR/$rust_bin"
    codesign --verify --strict "$RELEASE_BUNDLE_DIR/$rust_bin"
done

echo "==> Generating release manifest ($MANIFEST_PATH)..."
/usr/bin/python3 - "$ROOT_DIR" "$MANIFEST_PATH" << 'PY'
import datetime
import hashlib
import json
import os
import re
import subprocess
import sys

root_dir = sys.argv[1]
manifest_path = sys.argv[2]

def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()

def macho_uuid(path: str) -> str:
    out = subprocess.check_output(["dwarfdump", "--uuid", path], text=True)
    m = re.search(r"UUID:\s*([0-9A-Fa-f-]+)\s+\(x86_64\)", out)
    if not m:
        m = re.search(r"UUID:\s*([0-9A-Fa-f-]+)", out)
    if not m:
        raise RuntimeError(f"Failed to read Mach-O UUID for {path}: {out}")
    return m.group(1).upper()

try:
    git_head = subprocess.check_output(["git", "-C", root_dir, "rev-parse", "HEAD"], text=True).strip()
except Exception:
    git_head = "unknown"

built_at = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
build_id = f"appkit-rust-{datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%SZ')}-{git_head[:8]}"

app_rel = "build/ThinkBook Control.app"
app_bin_rel = "build/ThinkBook Control.app/Contents/MacOS/ThinkBook Control"
info_plist_rel = "build/ThinkBook Control.app/Contents/Info.plist"
daemon_rel = "build/release-bundle/thinkbook-controld"
cli_rel = "build/release-bundle/thinkbook-cli"
ryzenadj_rel = "build/ryzenadj"

app_bin_abs = os.path.join(root_dir, app_bin_rel)
info_plist_abs = os.path.join(root_dir, info_plist_rel)
daemon_abs = os.path.join(root_dir, daemon_rel)
cli_abs = os.path.join(root_dir, cli_rel)
ryzenadj_abs = os.path.join(root_dir, ryzenadj_rel)

manifest = {
    "schema_version": 1,
    "build_id": build_id,
    "built_at": built_at,
    "git_head": git_head,
    "frontend": "appkit",
    "backend": "rust",
    "deployment_target": "15.0",
    "arch": "x86_64",
    "artifacts": {
        "app_bundle": {
            "path": app_rel,
            "executable_path": app_bin_rel,
            "sha256": sha256_file(app_bin_abs),
            "info_plist_sha256": sha256_file(info_plist_abs),
            "macho_uuid": macho_uuid(app_bin_abs),
            "size_bytes": os.path.getsize(app_bin_abs),
        },
        "app_binary": {
            "path": app_bin_rel,
            "sha256": sha256_file(app_bin_abs),
            "macho_uuid": macho_uuid(app_bin_abs),
            "size_bytes": os.path.getsize(app_bin_abs),
        },
        "daemon": {
            "path": daemon_rel,
            "sha256": sha256_file(daemon_abs),
            "macho_uuid": macho_uuid(daemon_abs),
            "size_bytes": os.path.getsize(daemon_abs),
        },
        "cli": {
            "path": cli_rel,
            "sha256": sha256_file(cli_abs),
            "macho_uuid": macho_uuid(cli_abs),
            "size_bytes": os.path.getsize(cli_abs),
        },
    },
}

if os.path.isfile(ryzenadj_abs):
    manifest["artifacts"]["ryzenadj"] = {
        "path": ryzenadj_rel,
        "sha256": sha256_file(ryzenadj_abs),
        "macho_uuid": macho_uuid(ryzenadj_abs),
        "size_bytes": os.path.getsize(ryzenadj_abs),
    }

with open(manifest_path, "w", encoding="utf-8") as f:
    json.dump(manifest, f, indent=2)
    f.write("\n")
PY

echo "==> Done: $APP_BUNDLE + $RELEASE_BUNDLE_DIR (manifest: $MANIFEST_PATH)"
