#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

readonly shots=.build/pill-shots
readonly padding=24
readonly settle=1

fail() {
  echo "pill-screens: $*" >&2
  exit 1
}

require_screen_recording() {
  swift -e 'import CoreGraphics; exit(CGPreflightScreenCaptureAccess() ? 0 : 1)' 2>/dev/null \
    || fail "Screen Recording is not allowed for this terminal. Allow it in System Settings > Privacy & Security > Screen & System Audio Recording, restart the terminal and run again."
}

padded() {
  local x y width height
  IFS=, read -r x y width height <<<"$1"
  echo "$((x - padding)),$((y - padding)),$((width + 2 * padding)),$((height + 2 * padding))"
}

capture_variant() {
  local variant=$1 demo=$2 tag state backdrop rect shot
  while read -r tag state backdrop rect; do
    [[ $tag == PILL-DEMO ]] || continue
    shot="$shots/$variant-${state#state=}-${backdrop#backdrop=}.png"
    sleep "$settle"
    screencapture -x -R"$(padded "${rect#rect=}")" "$shot" || fail "screencapture could not write $shot"
    echo "$shot"
  done < <("$demo" --pill-demo "$variant")
}

main() {
  local variants=("$@")
  ((${#variants[@]})) || variants=(current glass glass-forced-key)
  require_screen_recording
  swift build --quiet
  mkdir -p "$shots"
  for variant in "${variants[@]}"; do
    rm -f "$shots/$variant"-*.png
    capture_variant "$variant" "$(swift build --show-bin-path)/Susurro"
  done
}

main "$@"
