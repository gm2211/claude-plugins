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
        id=7
        if [ -f "$TMPDIR/queried" ]; then id=${NEXT_ID:-7}; fi
        echo "{\"id\":$id,\"index\":2,\"type\":\"bsp\",\"is-visible\":true,\"first-window\":81,\"last-window\":82}"
        ;;
      --windows)
        touch "$TMPDIR/queried"
        echo "[{\"id\":$WINDOW,\"role\":\"\",\"has-ax-reference\":false,\"is-sticky\":$STICKY,\"is-floating\":false,\"is-hidden\":false,\"is-minimized\":false}]"
        ;;
    esac ;;
  *) echo "$*" >> "$TMPDIR/actions" ;;
esac
FAKE
chmod +x "$TMPDIR/yabai"
check() {
  export WINDOW="$1" STICKY="$2" NEXT_ID="$3"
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
