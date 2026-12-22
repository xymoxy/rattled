#!/usr/bin/env bash
# film.sh [WIDTH HEIGHT] : makes the trailer RATTLED-trailer.mp4 out of the shots in src/film.rt, recorded play, and music made by the game.
#
# Needs ffmpeg and swiftc, and the permission to record the screen. `KEEP=1 ./film.sh` uses again what is already in build/film.
set -euo pipefail
cd "$(dirname "$0")"
W="${1:-1920}"; H="${2:-1080}"; D=build/film; mkdir -p "$D"

# The shots. Raw pixels go straight to ffmpeg, because they would fill the disk.
for shot in hook thousand tens hundreds million millions hero meteor wave hole islands climb ball titan end last; do
  if [ -n "${KEEP:-}" ] && [ -s "$D/$shot.mov" ]; then continue; fi
  rm -f "$D/$shot.raw"; mkfifo "$D/$shot.raw"
  ffmpeg -v error -y -f rawvideo -pix_fmt bgra -s "${W}x$H" -r 60 -i "$D/$shot.raw" -vf "scale=out_color_matrix=bt709:out_range=tv,format=p010le" \
    -c:v hevc_videotoolbox -profile:v main10 -b:v 140M -tag:v hvc1 -color_primaries bt709 -color_trc bt709 -colorspace bt709 "$D/$shot.mov" &
  ./build/rattled --film "$shot" "$D/$shot.raw" "$W" "$H" 1
  wait $!
  mv "$D/$shot.raw.wav" "$D/$shot.wav"; rm -f "$D/$shot.raw"
done

# The real play: the game plays by itself in its window, and the window is recorded.
[ -x "$D/record" ] || swiftc -O tools/record.swift -o "$D/record" 2>/dev/null
if [ -z "${KEEP:-}" ] || [ ! -s "$D/play4.mov" ]; then
  ./build/rattled --report 36 4 "$D/play4.wav" > "$D/play4.txt" & game=$!
  sleep 1.2
  "$D/record" "$game" 33 "$D/play4.mov" > "$D/record4.txt"
  wait "$game"
fi

./build/rattled --score "$D/score.wav"
python3 tools/cut.py "$D" "$W" "$H" RATTLED-trailer.mp4
# A smaller copy to send to a phone.
ffmpeg -v error -y -i RATTLED-trailer.mp4 -vf scale=1280:-2:flags=lanczos -c:v libx264 -preset slow -crf 24 -maxrate 3000k -bufsize 6M \
  -c:a aac -b:a 128k -movflags +faststart RATTLED-trailer-small.mp4
