#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

readonly recordings=.build/pill-frames
readonly screen_recording_denied=77
readonly patience=60

demo=

fail() {
  echo "pill-frames: $*" >&2
  exit 1
}

stop_demo() {
  [[ -z $demo ]] || kill "$demo" 2>/dev/null || true
}

require_ffmpeg() {
  command -v ffmpeg >/dev/null || fail "ffmpeg is missing. Install it with: brew install ffmpeg"
}

record() {
  local susurro=$1 variant=$2 backdrop=$3 folder=$4 waited=0 status=0
  "$susurro" --pill-demo "$variant" --frames "$folder" --backdrop "$backdrop" &
  demo=$!
  while kill -0 "$demo" 2>/dev/null; do
    ((waited++ < patience)) || fail "the demo kept recording $variant over $backdrop for more than ${patience}s"
    sleep 1
  done
  wait "$demo" || status=$?
  demo=
  ((status != screen_recording_denied)) \
    || fail "Screen Recording is not allowed for this terminal. Allow it in System Settings > Privacy & Security > Screen & System Audio Recording, restart the terminal and run again."
  ((status == 0)) || fail "the demo failed recording $variant over $backdrop (exit $status)"
}

report() {
  local susurro=$1 folder=$2
  "$susurro" --pill-frames-report "$folder" \
    || fail "$folder has too few frames or no frame of the bare backdrop; see $folder/report.txt"
}

film() {
  local folder=$1
  ffmpeg -hide_banner -loglevel error -y -f concat -i "$folder/run.ffconcat" \
    -vf "fps=60,format=yuv420p" -c:v libx264 -crf 12 "$folder/run.mp4" \
    || fail "ffmpeg could not film $folder/run.mp4"
}

main() {
  local variant=${1:-glass} backdrops=("${@:2}") susurro backdrop folder
  ((${#backdrops[@]})) || backdrops=(light dark colorful)
  require_ffmpeg
  swift build --quiet
  susurro="$(swift build --show-bin-path)/Susurro"
  trap stop_demo EXIT
  for backdrop in "${backdrops[@]}"; do
    folder="$recordings/$variant-$backdrop"
    rm -rf "$folder"
    record "$susurro" "$variant" "$backdrop" "$folder"
    report "$susurro" "$folder"
    film "$folder"
    echo "$folder"
  done
}

main "$@"
