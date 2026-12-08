#!/usr/bin/env bash
set -Eeuo pipefail

DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
FIFO=${CHAT_FIFO:-/tmp/gvusb2-chat.rgba}
CHAT_LOG=${CHAT_LOG:-/tmp/gvusb2-chat.log}
WIDTH=${CHAT_WIDTH:-720}
HEIGHT=${CHAT_HEIGHT:-480}
FPS=${CHAT_FPS:-15}
SCALE=${CHAT_SCALE:-2}
MAX_MSGS=${CHAT_MAX_MSGS:-40}
SPEED=${CHAT_SPEED:-3}
CHAT_MESSAGE_DURATION=${CHAT_MESSAGE_DURATION:-5}
RANDOM_Y=${CHAT_RANDOM_Y:-1}
COLOR=${CHAT_COLOR:-0xFFFFFFFF}
SOURCE=${CHAT_SOURCE:-mock}   # mock | youtube | file | none
MOCK_INTERVAL=${CHAT_MOCK_INTERVAL:-1.5}
CHAT_FILE=${CHAT_FILE:-}
RETRY_DELAY=${CHAT_RETRY_DELAY:-5}

log() { printf '[%s] [chat] %s\n' "$(date '+%F %T')" "$*" >&2; }

stop=0
src_pid=""
sink_pid=""
FEED_FIFO="$FIFO.feed"

cleanup() {
  local rc=$?
  trap - EXIT INT TERM HUP
  stop=1
  [[ -n "$src_pid" ]] && kill "$src_pid" 2>/dev/null || true
  [[ -n "$sink_pid" ]] && kill "$sink_pid" 2>/dev/null || true
  [[ -n "$src_pid" ]] && wait "$src_pid" 2>/dev/null || true
  [[ -n "$sink_pid" ]] && wait "$sink_pid" 2>/dev/null || true
  exec 3>&- 2>/dev/null || true
  rm -f -- "$FIFO" "$FEED_FIFO"
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

rm -f -- "$FIFO" "$FEED_FIFO"
mkfifo -m 600 "$FIFO"
mkfifo -m 600 "$FEED_FIFO"

# Keep a read/write handle open so danmaku's open-for-write doesn't block
# before ffmpeg connects, and so the FIFO inode stays stable across source
# restarts (ffmpeg keeps reading the same pipe).
exec 3<>"$FIFO"

src_cmd=()
case "$SOURCE" in
  mock)
    src_cmd=(python3 "$DIR/mock_chat.py" --interval "$MOCK_INTERVAL")
    ;;
  youtube)
    src_cmd=(python3 "$DIR/youtube_chat.py")
    ;;
  file)
    [[ -n "$CHAT_FILE" ]] || { log "CHAT_FILE is required for CHAT_SOURCE=file"; exit 1; }
    src_cmd=(tail -n 0 -F "$CHAT_FILE")
    ;;
  none)
    src_cmd=(sleep infinity)
    ;;
  *)
    log "Unknown CHAT_SOURCE=$SOURCE"; exit 1
    ;;
esac

log "source=$SOURCE fifo=$FIFO ${WIDTH}x${HEIGHT}@${FPS} scale=$SCALE max=$MAX_MSGS speed=$SPEED message_duration=$CHAT_MESSAGE_DURATION random_y=$RANDOM_Y"

retry="$RETRY_DELAY"
while (( stop == 0 )); do
  # danmaku reads from a private feed pipe and writes frames to the FIFO that
  # ffmpeg is reading. Keeping the two PIDs separate lets us reconnect a dead
  # source without disturbing the FIFO inode ffmpeg already has open.
  "$DIR/danmaku" --size "${WIDTH}x${HEIGHT}" --fps "$FPS" --scale "$SCALE" --max "$MAX_MSGS" --speed "$SPEED" --message-duration "$CHAT_MESSAGE_DURATION" --color "$COLOR" --random-y "$RANDOM_Y" \
    <"$FEED_FIFO" >"$FIFO" 2>>"$CHAT_LOG" &
  sink_pid=$!

  "${src_cmd[@]}" >"$FEED_FIFO" 2>>"$CHAT_LOG" &
  src_pid=$!

  set +e
  wait -n "$src_pid" "$sink_pid"
  rc=$?
  kill "$src_pid" "$sink_pid" 2>/dev/null || true
  wait "$src_pid" 2>/dev/null || true
  wait "$sink_pid" 2>/dev/null || true
  set -e
  src_pid=""
  sink_pid=""

  (( stop == 0 )) || break

  log "source pipeline exited (rc=$rc); restarting in ${retry}s"
  sleep "$retry"
  retry=$(( retry < 60 ? retry * 2 : 60 ))
done
