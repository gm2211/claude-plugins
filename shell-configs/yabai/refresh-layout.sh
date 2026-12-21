#!/usr/bin/env sh
# A service restart can reorder every desktop and interrupt keyboard input.
# Keep recovery local to the visible BSP tree instead.
set -eu
PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"

# macOS shlock also recovers locks left behind by a dead process.
lock="${TMPDIR:-/tmp}/yabai-refresh-$(id -u).lock"
if [ "${1:-}" = --watch ]; then
  pid=$(pgrep -u "$(id -u)" -x yabai | head -1)
  [ -n "$pid" ] || exit 1
  watch="$lock.$pid"
  shlock -f "$watch" -p "$$" || exit 0
  trap 'rm -f "$watch"' EXIT
  trap 'exit 1' HUP INT TERM
  while kill -0 "$pid" 2>/dev/null; do
    sleep 3
    # Window order changes on focus. Compare membership only.
    snapshot=$(yabai -m query --spaces --space | jq -c '
      select(.type == "bsp" and ."is-visible") | [.id, (.windows | sort)]
    ') || continue
    if [ -n "$snapshot" ] && [ "$snapshot" != "${previous:-}" ]; then
      "$0" || continue
    fi
    previous=$snapshot
  done
  exit 0
fi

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
stale_tiles() {
  printf '%s\n' "$windows" | jq -r --argjson tree "$1" '
    . as $windows
    # Two leaves must share a split. Different axes mean there is
    # still an interior tile, even if both endpoints are alive.
    | (map(select(."is-visible" and ."is-floating" == false and ."is-sticky" == false
                  and ."stack-index" == 0 and ."split-type" != "none"))
       | select(length == 2 and (map(.id) | sort) ==
                ([$tree."first-window", $tree."last-window"] | sort))
       | select(.[0]."split-type" != .[1]."split-type")
       | map(.id) | sort | join(",")),
      ([$tree."first-window", $tree."last-window"] | unique[] as $id
    | select($id > 0)
    | if ($tree.windows | index($id)) == null then $id
      else $windows[] | select(.id == $id)
    | select(.role == "" and ."has-ax-reference" == false
             and ."is-sticky" == false and ."is-floating" == false
             and ."is-hidden" == false and ."is-minimized" == false)
    | .id end)'
}

space=$(yabai -m query --spaces --space)
printf '%s\n' "$space" | jq -e --argjson index "$index" '
  .index == $index and .type == "bsp" and ."is-visible"
' >/dev/null || exit 0
windows=$(yabai -m query --windows --space "$index")
stale=$(stale_tiles "$space")
if [ -z "$stale" ]; then
  # ChatGPT clamps a half-height tile to 600 points. Move the shared
  # boundary only when it actually covers the next tile in the column.
  repair=$(printf '%s\n' "$windows" | jq -r '
    map(select(."is-visible" and ."is-floating" == false and ."stack-index" == 0
               and ."has-parent-zoom" == false and ."has-fullscreen-zoom" == false))
    | .[] as $top | select($top.app == "ChatGPT" and $top.frame.h == 600)
    | .[] | select(.frame.x == $top.frame.x and .frame.w == $top.frame.w
                   and .frame.y > $top.frame.y)
    | ($top.frame.y + $top.frame.h - .frame.y) as $overlap
    | select($overlap > 1 and .frame.h - $overlap >= 300)
    | "\($top.id) \($overlap | ceil)"' | head -1)
  if [ -n "$repair" ]; then
    yabai -m window "${repair% *}" --resize "bottom:0:${repair#* }"
    sleep 0.3
  fi
  exit 0
fi
sleep 1
current=$(yabai -m query --spaces --space)
printf '%s\n' "$current" | jq -e --argjson before "$space" '
  .id == $before.id and .index == $before.index and .type == "bsp" and ."is-visible"
' >/dev/null || exit 0
windows=$(yabai -m query --windows --space "$index")
[ "$stale" = "$(stale_tiles "$current")" ] || exit 0
# Rebuild only this desktop if the same dead tile survived the refresh.
yabai -m space "$index" --layout bsp
sleep 0.3
