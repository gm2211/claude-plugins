#!/usr/bin/env sh
# A service restart can reorder every desktop and interrupt keyboard input.
# Keep recovery local to the visible BSP tree instead.
set -eu
PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"

# macOS shlock also recovers locks left behind by a dead process.
lock="${TMPDIR:-/tmp}/yabai-refresh-$(id -u).lock"
shlock -f "$lock" -p "$$" || exit 0
trap 'rm -f "$lock"' EXIT
trap 'exit 1' HUP INT TERM
sleep 0.4

space=$(yabai -m query --spaces --space)
index=$(printf '%s\n' "$space" | jq -er '
  select(.type == "bsp" and ."is-visible" and ."first-window" != 0) | .index') || exit 0

# A zero gap delta makes yabai update and flush the view without changing
# ratios, ordering, or the configured gap. Hold the lock through its events.
yabai -m space "$index" --gap rel:0
sleep 0.3

# Only a window referenced by the BSP tree is evidence of a stale tile.
# Background helpers can have no AX role and appear on every space.
stale_edge() {
  yabai -m query --windows --space "$index" | jq -r --argjson tree "$1" '
    .[] | select(.id == $tree."first-window" or .id == $tree."last-window")
    | select(.role == "" and ."has-ax-reference" == false
             and ."is-sticky" == false and ."is-floating" == false
             and ."is-hidden" == false and ."is-minimized" == false)
    | .id'
}

stale=$(stale_edge "$space")
[ -n "$stale" ] || exit 0
sleep 5
current=$(yabai -m query --spaces --space)
printf '%s\n' "$current" | jq -e --argjson before "$space" '
  .id == $before.id and .index == $before.index and .type == "bsp" and ."is-visible"
' >/dev/null || exit 0
[ "$stale" = "$(stale_edge "$current")" ] || exit 0
# Rebuild only this desktop if the same dead tile survived the refresh.
yabai -m space "$index" --layout bsp
sleep 0.3
