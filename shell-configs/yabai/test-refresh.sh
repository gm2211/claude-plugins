#!/usr/bin/env sh
# Exercise signal bursts and stale-window detection without touching the desktop.
set -eu
cd "$(dirname "$0")"
TMPDIR=$(mktemp -d)
export TMPDIR
trap 'rm -rf "$TMPDIR"' EXIT
# Use the real macOS lock, a fake window server.
export PATH="$TMPDIR:$PATH"
cat > "$TMPDIR/yabai" <<'FAKE'
#!/usr/bin/env sh
case "$2" in
  query)
    case "$3" in
      --spaces)
        if [ -f "$TMPDIR/actions" ] && grep -q -- '--layout bsp' "$TMPDIR/actions"; then
          echo '{"id":7,"windows":[81,82],"first-window":82,"last-window":81}'
          exit 0
        fi
        id=7
        if [ -f "$TMPDIR/queried" ]; then id=${NEXT_ID:-7}; fi
        echo "{\"windows\":[$IDS],\"id\":$id,\"index\":2,\"type\":\"bsp\",\"is-visible\":true,\"first-window\":81,\"last-window\":82}"
        ;;
      --windows)
        touch "$TMPDIR/queried"
        if [ -n "${FIXTURE:-}" ]; then echo "$FIXTURE"; exit 0; fi
        echo "[{\"id\":$WINDOW,\"role\":\"\",\"has-ax-reference\":false,\"is-sticky\":$STICKY,\"is-floating\":false,\"is-hidden\":false,\"is-minimized\":false}]"
        ;;
    esac ;;
  *) echo "$*" >> "$TMPDIR/actions" ;;
esac
FAKE
chmod +x "$TMPDIR/yabai"
check() {
  export WINDOW="$1" STICKY="$2" NEXT_ID="$3" IDS="${5:-81,82}"
  rm -f "$TMPDIR/queried"
  : > "$TMPDIR/actions"
  ./refresh-layout.sh &
  worker=$!
  ./refresh-layout.sh
  wait "$worker"
  [ "$(cat "$TMPDIR/actions")" = "$4" ] || { cat "$TMPDIR/actions"; exit 1; }
}
flush="-m space 2 --gap rel:0"
check 2197 true 7 "$flush"
check 2399 false 7 "$flush"
check 81 false 8 "$flush"
check 82 false 7 "$flush
-m space 2 --layout bsp"
# Finder was gone from the space, but its ID still owned the last tile.
check 2197 true 7 "$flush
-m space 2 --layout bsp" 81
# A missing interior window leaves two visible tiles on different axes.
export FIXTURE='[{"id":81,"split-type":"horizontal"},{"id":82,"split-type":"vertical"}]'
FIXTURE=$(echo "$FIXTURE" | jq 'map(. + {"is-visible":true,"is-floating":false,"is-sticky":false,"stack-index":0})')
check 81 false 7 "$flush
-m space 2 --layout bsp"
# Rebuilding can reverse the order of the two surviving windows.
FIXTURE=$(echo "$FIXTURE" | jq '.[0].frame.x=0 | .[1].frame.x=864')
check 81 false 7 "$flush
-m space 2 --layout bsp
-m window 81 --swap 82"
FIXTURE=$(echo "$FIXTURE" | jq '.[0]."split-type" = "vertical"')
check 81 false 7 "$flush"
FIXTURE=$(echo "$FIXTURE" | jq 'map(. + {"has-parent-zoom":false,"has-fullscreen-zoom":false})
  | .[0].app="ChatGPT" | .[0].frame={x:0,y:34,w:864,h:600} | .[1].frame={x:0,y:532,w:864,h:497}')
check 81 false 7 "$flush
-m window 81 --resize bottom:0:102"
# The watcher must retry a missed close when a signal is already running.
shlock -f "$TMPDIR/yabai-refresh-$(id -u).lock" -p "$$"
if ./refresh-layout.sh --fallback; then
  echo "Busy fallback incorrectly acknowledged the change" >&2
  exit 1
fi
