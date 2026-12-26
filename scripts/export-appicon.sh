#!/bin/zsh
# Akari's app icon, in two steps.
#
#   scripts/export-appicon.sh --icns <file.icns>        puts the pictures in Resources/Art/AppIcon-Akari together as an .icns
#                                                       (scripts/preview-app.sh does this; build.sh will at the rename)
#   scripts/export-appicon.sh <agent-browser session>   draws those pictures again from the prototype, at every size macOS
#                                                       wants. The session must already be bound to a tab of your own
#                                                       (~/.claude/skills/chrome-browser/SKILL.md)
cd "${0:A:h}/.." || exit 1
DIR=Resources/Art/AppIcon-Akari

if [[ "$1" == "--icns" ]]; then
  OUT=${2:?where to write the .icns}
  T=$(mktemp -d -t akari-icon); trap 'rm -rf "$T"' EXIT
  mkdir "$T/AppIcon.iconset"
  for s in 16 32 128 256 512; do
    for f in icon_${s}x${s}.png icon_${s}x${s}@2x.png; do
      [[ -f $DIR/$f ]] || { echo "missing $DIR/$f" >&2; exit 1; }
      cp $DIR/$f "$T/AppIcon.iconset/"
    done
  done
  iconutil -c icns "$T/AppIcon.iconset" -o "$OUT" || exit 1
  echo "$OUT $(stat -f %z "$OUT") bytes"
  exit 0
fi

B=${1:?agent-browser session, or --icns <file>}; mkdir -p $DIR
agent-browser --session $B open "file://$PWD/docs/redesign/appicon.html" >/dev/null || exit 1
agent-browser --session $B get url | grep -q appicon.html || { echo "that session is on another tab"; exit 1; }
for n in $(agent-browser --session $B eval 'names' | tr -d '"'); do
  agent-browser --session $B eval "icon('$n')" | tr -d '"\n' | base64 -d > $DIR/$n.png || exit 1
  sips -g pixelWidth $DIR/$n.png | tail -1 | tr -d '\n'; echo "  $n.png $(stat -f %z $DIR/$n.png) bytes"
done
