#!/bin/zsh
# Renders the demo video clips offscreen (see Sources/PeelGoodApp/DemoClips.swift): no window shown, no screen capture,
# no sound, nothing sent to a printer. The sample labels are made up; settings come from a throwaway home folder.
#
#   scripts/render-demo.sh <output dir> [clip ...]
#
# Clips: drop-on-menu-bar review-popover rule-auto-print (all when none given).
# Runs at nice 15, one clip at a time, and stops if the Mac is running on battery (checked before each clip).
# Environment: DEMO_CLOSEUP=1 adds a close-up of each clip, DEMO_FPS (60), DEMO_PREVIEW=<seconds> writes PNG stills instead of video.
set -euo pipefail

out=${1:?usage: render-demo.sh <output dir> [clip ...]}
shift
clips=("$@")
(( ${#clips} )) || clips=(drop-on-menu-bar review-popover rule-auto-print)

on_ac() { pmset -g batt | head -1 | grep -q "AC Power"; }
on_ac || { echo "On battery power: not rendering." >&2; exit 2; }

cd "${0:A:h}/.."
mkdir -p "$out"
out="${out:A}"
# Plain build, no make-app.sh: that also registers the app and Share extension with LaunchServices.
nice -n 15 swift build -c release --product PeelGoodApp
home=$(mktemp -d /tmp/peelgood-demo-home.XXXXXX)
trap 'rm -rf "$home"' EXIT
for clip in "${clips[@]}"; do
  on_ac || { echo "On battery power: stopped before $clip." >&2; exit 2; }
  CFFIXED_USER_HOME="$home" DEMO_ONLY=$clip nice -n 15 .build/release/PeelGoodApp --demo-clips "$out"
done

echo "Done: $out (contact sheet: $out/contact-sheet.png)"
