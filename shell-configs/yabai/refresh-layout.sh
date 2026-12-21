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
    sleep 0.35
    # Avoid starting jq on idle ticks. Include tree endpoints so a short
    # lived window can leave evidence even if it closed between polls.
    tree=$(yabai -m query --spaces id,type,is-visible,windows,first-window,last-window --space) || continue
    # Calendar can disappear without losing its ID or its AX reference.
    tiles=$(yabai -m query --windows id,space,is-visible,split-type --space) || continue
    raw="$tree$tiles"
    [ "$raw" != "${last_raw:-}" ] || continue
    # Ignore focus ordering but detect visibility changes within the same tree.
    snapshot=$(printf '%s\n' "$tree" "$tiles" | jq -cs '
      .[1] as $tiles | .[0] | select(.type == "bsp" and ."is-visible")
      | [.id, (.windows | sort), ."first-window", ."last-window",
         ($tiles | map(select(."split-type" != "none")) | sort_by(.id))]
    ') || continue
    if [ -n "$snapshot" ] && [ "$snapshot" != "${previous:-}" ]; then
      # Retry on the next tick if a concurrent signal holds the lock.
      "$0" --fallback || continue
    fi
    last_raw=$raw
    previous=$snapshot
  done
  exit 0
fi

if ! shlock -f "$lock" -p "$$"; then
  [ "${1:-}" != --fallback ] || exit 1
  exit 0
fi
trap 'rm -f "$lock"' EXIT
trap 'exit 1' HUP INT TERM
sleep 0.08

space=$(yabai -m query --spaces --space)
index=$(printf '%s\n' "$space" | jq -er '
  select(.type == "bsp" and ."is-visible" and ."first-window" != 0) | .index') || exit 0

# A zero gap delta makes yabai update and flush the view without changing
# ratios, ordering, or the configured gap. Hold the lock through its events.
yabai -m space "$index" --gap rel:0
sleep 0.08

# Only a window referenced by the BSP tree is evidence of a stale tile.
# Background helpers can have no AX role and appear on every space.
stale_tiles() {
  printf '%s\n' "$windows" | jq -r --argjson tree "$1" '
    . as $windows
    # An invisible window can still own a split on the active desktop.
    | (select(any(.[]; ."is-visible" and ."is-floating" == false
                      and ."stack-index" == 0 and ."split-type" != "none"))
       | .[] | select(."is-visible" == false and .space == $tree.index
                      and (."split-type" == "vertical" or ."split-type" == "horizontal")
                      and ."stack-index" == 0 and ."is-sticky" == false
                      and ."is-floating" == false and ."is-minimized" == false
                      and ."is-hidden" == false and .role == "AXWindow")
       | .id),
    # Two leaves must share a split. Different axes mean there is
    # still an interior tile, even if both endpoints are alive.
      (map(select(."is-visible" and ."is-floating" == false and ."is-sticky" == false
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
    sleep 0.08
  fi
  exit 0
fi
sleep 0.15
current=$(yabai -m query --spaces --space)
printf '%s\n' "$current" | jq -e --argjson before "$space" '
  .id == $before.id and .index == $before.index and .type == "bsp" and ."is-visible"
' >/dev/null || exit 0
windows=$(yabai -m query --windows --space "$index")
[ "$stale" = "$(stale_tiles "$current")" ] || exit 0
# Rebuild only this desktop if the same dead tile survived the refresh.
# A rebuild can put the focused window first. Keep the previous reading
# order if the same pair still occupies the desktop after the rebuild.
pair=$(printf '%s\n' "$windows" | jq -r '
  map(select(."is-visible" and ."is-floating" == false and ."is-sticky" == false
             and ."stack-index" == 0)) | sort_by(.frame.x, .frame.y)
  | select(length == 2 and (.[0].frame.x < .[1].frame.x or .[0].frame.y < .[1].frame.y))
  | "\(.[0].id) \(.[1].id)"')
yabai -m space "$index" --layout bsp
if [ -n "$pair" ]; then
  after=$(yabai -m query --spaces --space)
  if printf '%s\n' "$after" | jq -e --argjson before "$current" \
    --argjson left "${pair% *}" --argjson right "${pair#* }" '
      .id == $before.id and ."first-window" == $right and ."last-window" == $left
      and (.windows | sort) == ($before.windows | sort)' >/dev/null; then
    yabai -m window "${pair% *}" --swap "${pair#* }"
  fi
fi
sleep 0.08
