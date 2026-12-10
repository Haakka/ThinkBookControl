#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [[ $# -gt 1 ]]; then
    echo "Usage: $0 [RyzenAdj v0.19.0 checkout]" >&2
    exit 2
fi
OUT="$ROOT/build/ryzenadj"
VERSION=ea71739b4a3e1a0a624dfd1c9c268a31cb2a4182
if [[ $# == 1 ]]; then
    SOURCE="$(cd "$1" && pwd)"
else
    SOURCE="$ROOT/.build/ryzenadj-v0.19.0"
    mkdir -p "$ROOT/.build"
    if [[ ! -d "$SOURCE" ]]; then
        git clone --depth 1 --branch v0.19.0 https://github.com/FlyGoat/RyzenAdj.git "$SOURCE"
    fi
fi
if [[ "$(git -C "$SOURCE" rev-parse HEAD)" != "$VERSION" ]]; then
    echo "Expected RyzenAdj v0.19.0 ($VERSION) for the helper's private API." >&2
    exit 2
fi

mkdir -p "$ROOT/build"
stage="$(mktemp -d "$ROOT/build/ryzenadj-stage.XXXXXX")"
trap 'rm -f "$stage/main.o" "$stage/ryzenadj"; rmdir "$stage"' EXIT
flags=(-arch x86_64 -mmacosx-version-min=15.0 -O2 -std=gnu2x -D_LIBRYZENADJ_INTERNAL -DNDEBUG
       -Wno-deprecated-declarations -I"$SOURCE/lib" -I"$ROOT/Sources/CThinkBookABI/include")
xcrun clang "${flags[@]}" -Dmain=ryzenadj_main -c "$SOURCE/main.c" -o "$stage/main.o"
xcrun clang "${flags[@]}" "$stage/main.o" "$ROOT/helpers/ryzenadj/diagnostics.c" "$ROOT/helpers/ryzenadj/osdep_macos.c" \
    "$SOURCE/lib/nb_smu_ops.c" "$SOURCE/lib/api.c" "$SOURCE/lib/cpuid.c" "$SOURCE/argparse.c" \
    -framework IOKit -framework CoreFoundation -o "$stage/ryzenadj"
strip -x "$stage/ryzenadj"
codesign -f -s - "$stage/ryzenadj"
codesign --verify --strict "$stage/ryzenadj"
mv -f "$stage/ryzenadj" "$OUT"
echo "Built $OUT"
