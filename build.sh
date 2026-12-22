#!/usr/bin/env bash
# build.sh [--baseline] [ROOT] [OUTPUT] : compiles the game with the compiler in toolchain/.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
FLAGS=(-O3 --whole-program --no-fallback)
if [ "${1:-}" = --baseline ]; then FLAGS=(--baseline); shift; fi
ROOT="${1:-$HERE/src/main.rt}"; OUT="${2:-$HERE/build/rattled}"
[ -x "$HERE/toolchain/rattle" ] || { echo "Run ./setup.sh first: it downloads the compiler." >&2; exit 1; }
mkdir -p "$(dirname "$OUT")"
L="$HERE/toolchain/library"; F=/System/Library/Frameworks
"$HERE/toolchain/rattle" build --unproved --target arm64-macos "${FLAGS[@]}" \
  --crate-name rattled --output "$OUT" --threads 10 \
  --image /usr/lib/libSystem.B.dylib --image /usr/lib/libobjc.A.dylib \
  --image $F/Foundation.framework/Foundation --image $F/AppKit.framework/AppKit \
  --image $F/Metal.framework/Metal --image $F/QuartzCore.framework/QuartzCore \
  --image $F/CoreGraphics.framework/CoreGraphics --image $F/CoreText.framework/CoreText \
  --image $F/OpenAL.framework/OpenAL \
  --library-crates core,os,access,heap,global,alloc,std \
  core="$L/core/src/lib.rt" os="$L/os/src/lib.rt,core" global="$L/global/src/lib.rt,core" \
  access="$L/access/src/lib.rt,core,os" alloc="$L/alloc/src/lib.rt,core,global" \
  heap="$L/heap/src/lib.rt,core,os,access,alloc" \
  std="$L/std/src/lib.rt,core,os,access,heap,global,alloc" \
  "rattled=$ROOT,core,os,std" 2>&1 | grep -v '^note: this build checks no proof' || true
test "$OUT" -nt "$ROOT"
