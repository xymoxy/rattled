#!/usr/bin/env bash
# report.sh [SECONDS] : plays every crowd size through all six stages in the window, and writes the speed and the memory to PERFORMANCE.md.
set -euo pipefail
cd "$(dirname "$0")"
LINES="$(for mode in 1 2 3 4; do ./build/rattled --report "${1:-48}" $mode | grep '^REPORT'; sleep 3; done)"
LINES="$LINES" MACHINE="$(sysctl -n machdep.cpu.brand_string), $(($(sysctl -n hw.memsize) / 1073741824)) GB" python3 - <<'P'
import os
names = {1: "10,000", 2: "100,000", 3: "1 million", 4: "10 million"}
rows = [l.split(None, 15) for l in os.environ["LINES"].splitlines()]
number = lambda x, d=0: f"{float(x):.{d}f}"
def line(label, pick): return "| " + label + " | " + " | ".join(pick(r) for r in rows) + " |\n"
text = f"# RATTLED: speed and memory\n\nMachine: {os.environ['MACHINE']}. Window: {rows[0][14]} pixels.\nThe game played each crowd through all six stages by itself. The picture is tied to a 60 Hz screen, so it never goes above 60 FPS.\n\n"
text += "| | " + " | ".join(names[k + 1] for k in range(len(rows))) + " |\n|" + "---|" * (len(rows) + 1) + "\n"
text += line("Average FPS", lambda r: number(r[2], 1))
text += line("FPS in the slowest 1% of frames", lambda r: number(r[3]))
text += line("CPU per frame", lambda r: number(r[4], 1) + " ms")
text += line("GPU per frame", lambda r: number(r[5], 1) + " ms")
text += line("RAM at the end", lambda r: number(r[6]) + " MB")
text += line("RAM at most", lambda r: number(r[7]) + " MB")
text += line("Draw list of the far swarm", lambda r: number(r[9]) + " MB")
text += line("Cores in use, of 10", lambda r: number(r[10], 1))
text += line("Drawing scale (1 = full resolution)", lambda r: number(r[11], 2))
text += line("Triangles per frame", lambda r: number(r[12], 1) + " million")
text += line("Rats drawn per frame", lambda r: f"{int(float(r[13])):,}")
text += """
- A rat takes 24 bytes of memory, so 10 million take 229 MB.
- At 10 million the CPU moves 625,500 rats in each frame, so each one has its turn every 16 frames. The GPU fills in the movement between.
- The picture is drawn at a lower resolution when the GPU has too much to do, and scaled up.
- Only rats in view are drawn. Beyond 420 m, where one is smaller than a pixel, some are left out and the rest are drawn a little larger.
- The rats near you have the full model, push each other and die one by one. Those farther away have a simple model, and the farthest are points. Waves, explosions and the black hole move them all.
"""
open("PERFORMANCE.md", "w").write(text)
P
printf '%s\n' "$LINES"
cat PERFORMANCE.md
