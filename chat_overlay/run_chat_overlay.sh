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

log() { printf '[%s] [chat] %s\n' "$(date '+%F %T')" "$*" >&2; }

cleanup() {
  local rc=$?
  trap - EXIT INT TERM HUP
  [[ -n "${src_pid:-}" ]] && kill "$src_pid" 2>/dev/null || true
  [[ -n "${danmaku_pid:-}" ]] && kill "$danmaku_pid" 2>/dev/null || true
  [[ -n "${src_pid:-}" ]] && wait "$src_pid" 2>/dev/null || true
  [[ -n "${danmaku_pid:-}" ]] && wait "$danmaku_pid" 2>/dev/null || true
  rm -f -- "$FIFO"
  exit "$rc"
}
trap cleanup EXIT INT TERM HUP

rm -f -- "$FIFO"
mkfifo -m 600 "$FIFO"

# Open FIFO read-write so danmaku stdout open doesn't block forever before ffmpeg connects.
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
"${src_cmd[@]}" 2>>"$CHAT_LOG" | \
  "$DIR/danmaku" --size "${WIDTH}x${HEIGHT}" --fps "$FPS" --scale "$SCALE" --max "$MAX_MSGS" --speed "$SPEED" --message-duration "$CHAT_MESSAGE_DURATION" --color "$COLOR" --random-y "$RANDOM_Y" \
  >"$FIFO" 2>>"$CHAT_LOG" &
danmaku_pid=$!

wait "$danmaku_pid"
