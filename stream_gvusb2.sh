#!/usr/bin/env bash
# stream_gvusb2.sh — stream an I-O Data GV-USB2 (composite/S-video + stereo audio)
# to an RTMP ingest server. The server (nginx-rtmp, SRS, Wowza, ...) generates
# the HLS .m3u8 playlist and .ts segments for viewers. A YouTube mode pushes
# directly to YouTube Live with encoder settings that match its requirements.
#
# Quick start (generic RTMP server):
#   ./stream_gvusb2.sh --url rtmp://server.example/live/gvusb2
#   RTMP_URL=rtmp://server.example/live/gvusb2 ./stream_gvusb2.sh --input svideo
#
# Quick start (YouTube Live):
#   ./stream_gvusb2.sh --youtube YOUR_STREAM_KEY
#   YOUTUBE_KEY=YOUR_STREAM_KEY ./stream_gvusb2.sh --mode youtube --input svideo
#
# Config can live in .env (copy .env.example) and be loaded by direnv;
# the script also reads .env itself as a fallback. See README.md.
#
# Local 2-second capture test (no server required):
#   ./stream_gvusb2.sh --check
#
# See README.md for a minimal nginx-rtmp HLS configuration.

set -Eeuo pipefail

log()  { printf '[%s] %s\n' "$(date '+%F %T')" "$*" >&2; }
warn() { log "WARNING: $*"; }
die()  { log "ERROR: $*"; exit 1; }

# ------------------------------------------------------------- .env loading
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
CHAT_DIR="$SCRIPT_DIR/chat_overlay"
ENV_FILE="${ENV_FILE:-$SCRIPT_DIR/.env}"
LOAD_ENV=1

# Handle these before the defaults so values from .env count as configuration.
for (( i=1; i<=$#; i++ )); do
  case "${!i}" in
    --env-file)
      if (( i < $# )); then j=$((i + 1)); ENV_FILE=${!j}; fi
      ;;
    --no-env) LOAD_ENV=0 ;;
  esac
done

load_env_file() {
  [[ -f "$ENV_FILE" ]] || return 0
  local line key value quote len
  while IFS= read -r line || [[ -n "$line" ]]; do
    # Trim whitespace and skip blanks/comments.
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -z "$line" || "$line" == \#* ]] && continue
    line=${line#export }
    [[ "$line" == *=* ]] || continue

    key=${line%%=*}
    value=${line#*=}
    key="${key%"${key##*[![:space:]]}"}"
    [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] \
      || { warn "Ignoring invalid line in $ENV_FILE: $line"; continue; }

    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    # Inline comments are allowed after unquoted values.
    if [[ "$value" != \"*\" && "$value" != \'*\' ]]; then
      value=${value%%[[:space:]]#*}
      value="${value%"${value##*[![:space:]]}"}"
    fi
    # Strip matching quotes; double-quoted values understand \n, \" and \\.
    if (( ${#value} >= 2 )) && [[ "$value" == \"*\" || "$value" == \'*\' ]]; then
      quote=${value:0:1}
      [[ "${value: -1}" == "$quote" ]] \
        || { warn "Ignoring unterminated quote in $ENV_FILE: $line"; continue; }
      len=${#value}
      value=${value:1:len-2}
      if [[ "$quote" == '"' ]]; then
        local qpat='\"' qrep='"' bpat='\\' brep='\'
        value=${value//\\n/$'\n'}
        value=${value//"$qpat"/"$qrep"}
        value=${value//"$bpat"/"$brep"}
      fi
    fi

    # Real environment (direnv or shell) and CLI flags win over .env values.
    if ! declare -p "$key" >/dev/null 2>&1; then
      printf -v "$key" '%s' "$value"
      export "$key"
    fi
  done < "$ENV_FILE"
}

if (( LOAD_ENV )); then
  load_env_file
fi

# ------------------------------------------------------------------ defaults
# Every value below can be overridden with an environment variable, .env, or a flag.
VIDEO_DEVICE="${VIDEO_DEVICE:-}"                    # empty = auto-detect
ALSA_DEVICE="${ALSA_DEVICE:-hw:CARD=GVUSB2,DEV=0}"
RTMP_URL="${RTMP_URL:-}"
MODE="${MODE:-rtmp}"                                # rtmp | youtube
YOUTUBE_INGEST="${YOUTUBE_INGEST:-rtmp://a.rtmp.youtube.com/live2}"
YOUTUBE_KEY="${YOUTUBE_KEY:-}"                      # YouTube live stream key (secret)
VIDEO_STANDARD="${VIDEO_STANDARD:-ntsc}"            # ntsc | pal
VIDEO_INPUT="${VIDEO_INPUT:-composite}"             # composite | svideo
PIXEL_FORMAT="${PIXEL_FORMAT:-uyvy422}"
FRAMERATE="${FRAMERATE:-}"                          # filled in from standard below
VIDEO_SIZE="${VIDEO_SIZE:-}"                        # filled in from standard below
VIDEO_BITRATE="${VIDEO_BITRATE:-3000k}"
AUDIO_BITRATE_EXPLICIT=0
[[ -n "${AUDIO_BITRATE:-}" ]] && AUDIO_BITRATE_EXPLICIT=1
AUDIO_BITRATE="${AUDIO_BITRATE:-128k}"
GOP_EXPLICIT=0
[[ -n "${GOP:-}" ]] && GOP_EXPLICIT=1
GOP="${GOP:-60}"                                    # 2 s keyframe interval at 29.97
PRESET="${PRESET:-veryfast}"
TUNE="${TUNE:-}"                                    # x264 tune, e.g. zerolatency
HWENC="${HWENC:-x264}"                              # x264 | vaapi
VAAPI_DEVICE="${VAAPI_DEVICE:-/dev/dri/renderD128}"
LIBVA_DRIVER_NAME="${LIBVA_DRIVER_NAME:-i965}"
LIBVA_DRIVERS_PATH="${LIBVA_DRIVERS_PATH:-}"
DEINTERLACE="${DEINTERLACE:-1}"                     # 0=off, 1=hw deinterlace_vaapi, 2=sw bwdif
RECONNECT_DELAY="${RECONNECT_DELAY:-5}"             # seconds between RTMP retries
MAX_RETRIES="${MAX_RETRIES:-0}"                     # 0 = retry forever
STALL_TIMEOUT="${STALL_TIMEOUT:-60}"                  # kill ffmpeg if no progress for N s; 0 = off (default 1 min)
WIFI_ADAPTER_1="${WIFI_ADAPTER_1:-wlp2s0}"            # Primary adapter (connected to G5)
WIFI_ADAPTER_2="${WIFI_ADAPTER_2:-wlx24ec99a751a4}"   # Secondary adapter (disconnected)
CHAT_OVERLAY="${CHAT_OVERLAY:-0}"                   # 1 = overlay danmaku chat
CHAT_SOURCE="${CHAT_SOURCE:-mock}"                  # mock | youtube | file | none
CHAT_FPS="${CHAT_FPS:-}"
CHAT_SCALE="${CHAT_SCALE:-2}"
CHAT_MAX_MSGS="${CHAT_MAX_MSGS:-40}"
CHAT_SPEED="${CHAT_SPEED:-3}"
CHAT_MESSAGE_DURATION="${CHAT_MESSAGE_DURATION:-5}"
CHAT_COLOR="${CHAT_COLOR:-0xFFFFFFFF}"
CHAT_RANDOM_Y="${CHAT_RANDOM_Y:-0}"
CHAT_FIFO="${CHAT_FIFO:-/tmp/gvusb2-chat.rgba}"
CHAT_LOG="${CHAT_LOG:-/tmp/gvusb2-chat.log}"
CHAT_FILE="${CHAT_FILE:-}"
CHAT_MOCK_INTERVAL="${CHAT_MOCK_INTERVAL:-1.5}"
CHAT_RETRY_DELAY="${CHAT_RETRY_DELAY:-5}"
YOUTUBE_API_KEY="${YOUTUBE_API_KEY:-}"
YOUTUBE_LIVE_CHAT_ID="${YOUTUBE_LIVE_CHAT_ID:-}"
YOUTUBE_VIDEO_ID="${YOUTUBE_VIDEO_ID:-}"
DRY_RUN=0
CHECK_ONLY=0

usage() {
  cat <<'EOF'
Usage: stream_gvusb2.sh [options]

Options:
  -u, --url URL          RTMP ingest URL, e.g. rtmp://host/live/streamkey
                         (or set RTMP_URL in the environment)
      --mode NAME        rtmp (default) | youtube (YouTube-optimized profile)
      --key KEY          YouTube live stream key (or set YOUTUBE_KEY)
      --ingest URL       YouTube ingest base
                          (default: rtmp://a.rtmp.youtube.com/live2)
      --youtube KEY      shorthand for --mode youtube --key KEY
      --env-file PATH    read config from PATH (default: .env beside the script)
      --no-env           skip .env loading (direnv/shell env still applies)
      --device DEV       v4l2 device, e.g. /dev/video0 (default: auto-detect)
      --audio DEV        ALSA device (default: hw:CARD=GVUSB2,DEV=0)
      --input NAME       composite | svideo  (default: composite)
      --standard NAME    ntsc | pal          (default: ntsc)
      --framerate RATE   e.g. 60000/1001 or 25
      --size WxH         e.g. 720x480 (NTSC) or 720x576 (PAL)
      --pix-fmt FMT      v4l2 pixel format (default: uyvy422)
      --video-bitrate N  e.g. 3000k
      --audio-bitrate N  e.g. 128k
      --gop N            keyframe interval in frames (default: 60)
      --preset NAME      x264 preset (default: veryfast)
      --tune NAME        x264 tune (e.g. zerolatency, film; default: none)
      --hwenc NAME       x264 (default) | vaapi (CherryView/Intel i965 VAAPI)
      --vaapi-device DEV VAAPI render node (default: /dev/dri/renderD128)
      --vaapi-driver NAME libva driver name (default: i965)
      --vaapi-drivers-path PATH directory with custom i965_drv_video.so
      --no-deinterlace   DEINTERLACE=0 (1=hw vaapi, 2=sw bwdif; default 1)
      --reconnect N      seconds between retries (default: 5)
      --max-retries N    give up after N attempts; 0 = forever (default)
      --stall-timeout N  kill ffmpeg if it makes no progress for N s
                          (default: 5; 0 disables)
      --chat             enable danmaku chat overlay
      --chat-source NAME mock (default) | youtube | file | none
      --chat-file PATH   file to tail when --chat-source file
      --chat-fps N       overlay fps (default: 15)
      --chat-scale N     bitmap font scale (default: 2)
      --chat-max N       max active messages (default: 40)
      --chat-speed N     pixels per frame (default: 3)
      --chat-speed N     pixels per frame (default: 3)
      --chat-message-duration N  seconds per message; every message takes the same time to scroll across the screen (default: 5)
      --chat-color HEX   0xRRGGBBAA (default: 0xFFFFFFFF)
      --check            capture 2 seconds to /dev/null instead of streaming
      --dry-run          print the ffmpeg command without running it
  -h, --help             show this help

YouTube examples:
  ./stream_gvusb2.sh --youtube YOUR_STREAM_KEY
  YOUTUBE_KEY=YOUR_STREAM_KEY ./stream_gvusb2.sh --mode youtube --input svideo

Environment equivalents: ENV_FILE, VIDEO_DEVICE, ALSA_DEVICE, RTMP_URL, MODE,
YOUTUBE_INGEST, YOUTUBE_KEY, VIDEO_STANDARD, VIDEO_INPUT, PIXEL_FORMAT,
FRAMERATE, VIDEO_SIZE, VIDEO_BITRATE, AUDIO_BITRATE, GOP, PRESET, TUNE, HWENC,
VAAPI_DEVICE, LIBVA_DRIVER_NAME, LIBVA_DRIVERS_PATH, DEINTERLACE,
RECONNECT_DELAY, MAX_RETRIES, STALL_TIMEOUT, CHAT_OVERLAY, CHAT_SOURCE,
CHAT_FPS, CHAT_SCALE, CHAT_MAX_MSGS, CHAT_SPEED, CHAT_MESSAGE_DURATION,
CHAT_COLOR, CHAT_FIFO, CHAT_LOG, CHAT_FILE, CHAT_MOCK_INTERVAL, YOUTUBE_API_KEY,
YOUTUBE_LIVE_CHAT_ID, YOUTUBE_VIDEO_ID. Values may also be placed in .env.
EOF
}

# ---------------------------------------------------------------- arg parsing
while (( $# )); do
  case "$1" in
    -u|--url)         [[ $# -ge 2 ]] || die "$1 needs a value"; RTMP_URL=$2; shift 2 ;;
    --mode)           [[ $# -ge 2 ]] || die "$1 needs a value"; MODE=$2; shift 2 ;;
    --key|--stream-key) [[ $# -ge 2 ]] || die "$1 needs a value"; YOUTUBE_KEY=$2; shift 2 ;;
    --ingest)         [[ $# -ge 2 ]] || die "$1 needs a value"; YOUTUBE_INGEST=$2; shift 2 ;;
    --youtube)        [[ $# -ge 2 ]] || die "$1 needs a value"; MODE=youtube; YOUTUBE_KEY=$2; shift 2 ;;
    --env-file)       [[ $# -ge 2 ]] || die "$1 needs a value"; shift 2 ;;  # handled in pre-scan
    --no-env)         shift ;;
    --device)         [[ $# -ge 2 ]] || die "$1 needs a value"; VIDEO_DEVICE=$2; shift 2 ;;
    --audio)          [[ $# -ge 2 ]] || die "$1 needs a value"; ALSA_DEVICE=$2; shift 2 ;;
    --input)          [[ $# -ge 2 ]] || die "$1 needs a value"; VIDEO_INPUT=$2; shift 2 ;;
    --standard)       [[ $# -ge 2 ]] || die "$1 needs a value"; VIDEO_STANDARD=$2; shift 2 ;;
    --framerate)      [[ $# -ge 2 ]] || die "$1 needs a value"; FRAMERATE=$2; shift 2 ;;
    --size)           [[ $# -ge 2 ]] || die "$1 needs a value"; VIDEO_SIZE=$2; shift 2 ;;
    --pix-fmt)        [[ $# -ge 2 ]] || die "$1 needs a value"; PIXEL_FORMAT=$2; shift 2 ;;
    --video-bitrate)  [[ $# -ge 2 ]] || die "$1 needs a value"; VIDEO_BITRATE=$2; shift 2 ;;
    --audio-bitrate)  [[ $# -ge 2 ]] || die "$1 needs a value"; AUDIO_BITRATE=$2; AUDIO_BITRATE_EXPLICIT=1; shift 2 ;;
    --gop)            [[ $# -ge 2 ]] || die "$1 needs a value"; GOP=$2; GOP_EXPLICIT=1; shift 2 ;;
    --preset)         [[ $# -ge 2 ]] || die "$1 needs a value"; PRESET=$2; shift 2 ;;
    --tune)           [[ $# -ge 2 ]] || die "$1 needs a value"; TUNE=$2; shift 2 ;;
    --hwenc)          [[ $# -ge 2 ]] || die "$1 needs a value"; HWENC=$2; shift 2 ;;
    --vaapi-device)   [[ $# -ge 2 ]] || die "$1 needs a value"; VAAPI_DEVICE=$2; shift 2 ;;
    --vaapi-driver)   [[ $# -ge 2 ]] || die "$1 needs a value"; LIBVA_DRIVER_NAME=$2; shift 2 ;;
    --vaapi-drivers-path) [[ $# -ge 2 ]] || die "$1 needs a value"; LIBVA_DRIVERS_PATH=$2; shift 2 ;;
    --reconnect)      [[ $# -ge 2 ]] || die "$1 needs a value"; RECONNECT_DELAY=$2; shift 2 ;;
    --max-retries)    [[ $# -ge 2 ]] || die "$1 needs a value"; MAX_RETRIES=$2; shift 2 ;;
    --stall-timeout)  [[ $# -ge 2 ]] || die "$1 needs a value"; STALL_TIMEOUT=$2; shift 2 ;;
    --chat)           CHAT_OVERLAY=1; shift ;;
    --no-chat)        CHAT_OVERLAY=0; shift ;;
    --chat-source)    [[ $# -ge 2 ]] || die "$1 needs a value"; CHAT_SOURCE=$2; shift 2 ;;
    --chat-file)      [[ $# -ge 2 ]] || die "$1 needs a value"; CHAT_FILE=$2; shift 2 ;;
    --chat-fps)       [[ $# -ge 2 ]] || die "$1 needs a value"; CHAT_FPS=$2; shift 2 ;;
    --chat-scale)     [[ $# -ge 2 ]] || die "$1 needs a value"; CHAT_SCALE=$2; shift 2 ;;
    --chat-max)       [[ $# -ge 2 ]] || die "$1 needs a value"; CHAT_MAX_MSGS=$2; shift 2 ;;
    --chat-speed)     [[ $# -ge 2 ]] || die "$1 needs a value"; CHAT_SPEED=$2; shift 2 ;;
    --chat-message-duration) [[ $# -ge 2 ]] || die "$1 needs a value"; CHAT_MESSAGE_DURATION=$2; shift 2 ;;
    --chat-random-y)  [[ $# -ge 2 ]] || die "$1 needs a value"; CHAT_RANDOM_Y=$2; shift 2 ;;
    --chat-color)     [[ $# -ge 2 ]] || die "$1 needs a value"; CHAT_COLOR=$2; shift 2 ;;
    --no-deinterlace) DEINTERLACE=0; shift ;;
    --check)          CHECK_ONLY=1; shift ;;
    --dry-run)        DRY_RUN=1; shift ;;
    -h|--help)        usage; exit 0 ;;
    *)                die "Unknown option: $1 (try --help)" ;;
  esac
done

# ------------------------------------------------------------------ validation
command -v ffmpeg >/dev/null 2>&1 || die "ffmpeg is not installed or not in PATH"

case "$VIDEO_STANDARD" in
  ntsc|pal) ;;
  *) die "VIDEO_STANDARD must be 'ntsc' or 'pal' (got: $VIDEO_STANDARD)" ;;
esac
case "$VIDEO_INPUT" in
  composite|svideo) ;;
  *) die "VIDEO_INPUT must be 'composite' or 'svideo' (got: $VIDEO_INPUT)" ;;
esac
case "$DEINTERLACE" in
  0|1|2) ;;
  *) die "DEINTERLACE must be 0, 1 or 2 (got: $DEINTERLACE)" ;;
esac
[[ "$MAX_RETRIES" =~ ^[0-9]+$ ]] || die "MAX_RETRIES must be a non-negative integer"
[[ "$RECONNECT_DELAY" =~ ^[0-9]+$ ]] || die "RECONNECT_DELAY must be a non-negative integer"
[[ "$STALL_TIMEOUT" =~ ^[0-9]+$ ]] || die "STALL_TIMEOUT must be a non-negative integer"
[[ "$CHAT_OVERLAY" =~ ^[01]$ ]] || die "CHAT_OVERLAY must be 0 or 1"
case "$CHAT_SOURCE" in mock|youtube|file|none) ;; *) die "CHAT_SOURCE must be mock, youtube, file or none";; esac
case "$HWENC" in x264|vaapi) ;; *) die "HWENC must be 'x264' or 'vaapi' (got: $HWENC)";; esac
for n in CHAT_SCALE CHAT_MAX_MSGS CHAT_SPEED; do
  [[ "${!n}" =~ ^[0-9]+$ ]] || die "$n must be a positive integer"
  (( ${!n} > 0 )) || die "$n must be a positive integer"
done
[[ "$CHAT_MESSAGE_DURATION" =~ ^[0-9]+([.][0-9]+)?$ ]] || die "CHAT_MESSAGE_DURATION must be a positive number (seconds)"
[[ "$CHAT_RANDOM_Y" =~ ^[01]$ ]] || die "CHAT_RANDOM_Y must be 0 or 1"

# NTSC/PAL defaults; explicit flags/env vars still win.
if [[ "$VIDEO_STANDARD" == pal ]]; then
  FRAMERATE=${FRAMERATE:-25}
  VIDEO_SIZE=${VIDEO_SIZE:-720x576}
else
  FRAMERATE=${FRAMERATE:-60000/1001}
  VIDEO_SIZE=${VIDEO_SIZE:-640x480}
fi

# Derive CHAT_FPS from the video capture framerate when not explicitly set,
# so the overlay scrolls in sync with the source (~59.94 → 60 for NTSC, 25 for PAL).
if [[ -z "$CHAT_FPS" ]]; then
  if [[ "$FRAMERATE" == */* ]]; then
    num=${FRAMERATE%%/*}
    den=${FRAMERATE##*/}
    CHAT_FPS=$(( (num + den/2) / den ))
  else
    CHAT_FPS=$FRAMERATE
  fi
fi

# Round a (possibly rational) frame rate to a 2-second GOP, e.g. 60000/1001 -> 120.
two_second_gop() {
  local rate=$1 num den
  if [[ "$rate" == */* ]]; then
    num=${rate%%/*}
    den=${rate##*/}
    [[ "$num" =~ ^[0-9]+$ && "$den" =~ ^[0-9]+$ ]] && (( den > 0 )) \
      || die "Invalid framerate '$rate' for keyframe calculation"
    printf '%s\n' $(( (2 * num + den / 2) / den ))
  else
    awk -v r="$rate" 'BEGIN { printf "%.0f\n", r * 2 }'
  fi
}

case "$MODE" in
  rtmp|youtube) ;;
  *) die "MODE must be 'rtmp' or 'youtube' (got: $MODE)" ;;
esac
[[ "$GOP" =~ ^[0-9]+$ ]] && (( GOP > 0 )) || die "GOP must be a positive integer"

# Report the state of the configured WiFi adapters. A wireless link can drop
# for seconds at a time, so the resilience loop benefits from knowing which
# adapter is currently carrying traffic.
wifi_status() {
  local dev
  for dev in "$WIFI_ADAPTER_1" "$WIFI_ADAPTER_2"; do
    [[ -z "$dev" ]] && continue
    if [[ -d "/sys/class/net/$dev" ]]; then
      local state="DOWN"
      if [[ -r "/sys/class/net/$dev/operstate" ]]; then
        state=$(cat "/sys/class/net/$dev/operstate" 2>/dev/null || echo unknown)
      fi
      local carrier="?"
      if [[ -r "/sys/class/net/$dev/carrier" ]]; then
        carrier=$(cat "/sys/class/net/$dev/carrier" 2>/dev/null || echo '?')
      fi
      log "WiFi $dev: operstate=$state carrier=$carrier"
    else
      log "WiFi $dev: not present"
    fi
  done
}

if [[ "$MODE" == youtube ]]; then
  # YouTube requires keyframes about every 2 seconds and AAC-LC stereo audio.
  target_gop=$(two_second_gop "$FRAMERATE")
  if (( GOP_EXPLICIT == 0 )); then
    GOP=$target_gop
  elif (( GOP < target_gop * 9 / 10 || GOP > target_gop * 11 / 10 )); then
    warn "YouTube needs ~2 s keyframes; --gop $GOP at ${FRAMERATE} fps is not ~$target_gop"
  fi
  if (( AUDIO_BITRATE_EXPLICIT == 0 )); then
    AUDIO_BITRATE=160k
  fi

  kbps=${VIDEO_BITRATE%[kKmM]}
  unit=${VIDEO_BITRATE##*[0-9]}
  if [[ "$kbps" =~ ^[0-9]+$ && "$unit" =~ ^[kK]$ ]] && (( kbps > 4500 )); then
    warn "YouTube recommends at most 4500k for 720p30; VIDEO_BITRATE=$VIDEO_BITRATE may be too high"
  fi

  # --key builds the URL from the ingest base; --url is also accepted as-is.
  if [[ -n "$YOUTUBE_KEY" && -n "$RTMP_URL" ]]; then
    die "Use either --key/--youtube or --url, not both in youtube mode"
  fi
  if [[ -n "$YOUTUBE_KEY" ]]; then
    [[ "$YOUTUBE_KEY" =~ ^[A-Za-z0-9_-]+$ ]] \
      || die "Invalid YouTube stream key (letters, digits, '-' and '_' only)"
    YOUTUBE_INGEST=${YOUTUBE_INGEST%/}
    [[ "$YOUTUBE_INGEST" =~ ^rtmps?:// ]] \
      || die "YOUTUBE_INGEST must be an rtmp:// or rtmps:// URL"
    RTMP_URL="$YOUTUBE_INGEST/$YOUTUBE_KEY"
  elif (( CHECK_ONLY == 0 )); then
    [[ -n "$RTMP_URL" ]] \
      || die "Set --key/--youtube KEY or YOUTUBE_KEY to stream to YouTube"
    [[ "$RTMP_URL" =~ ^rtmps?:// ]] \
      || die "Set --url to an rtmp:// or rtmps:// URL"
  fi
elif (( CHECK_ONLY == 0 && DRY_RUN == 0 )); then
  [[ "$RTMP_URL" =~ ^rtmps?:// ]] || die "Set RTMP_URL (or --url) to an rtmp:// or rtmps:// URL"
fi

# ------------------------------------------------------------- device discovery
detect_video_device() {
  [[ -n "$VIDEO_DEVICE" ]] && { printf '%s\n' "$VIDEO_DEVICE"; return 0; }

  if command -v v4l2-ctl >/dev/null 2>&1; then
    local found
    found=$(v4l2-ctl --list-devices 2>/dev/null \
              | grep -i -A5 'gv[-_ ]\?usb2' \
              | grep -o '/dev/video[0-9]*' | head -n1 || true)
    [[ -n "$found" ]] && { printf '%s\n' "$found"; return 0; }
  fi

  [[ -e /dev/video0 ]] && { printf '/dev/video0\n'; return 0; }
  return 1
}

if ! VIDEO_DEVICE=$(detect_video_device); then
  die "Could not find the GV-USB2 video device. Plug it in or set VIDEO_DEVICE=/dev/videoX"
fi
[[ -e "$VIDEO_DEVICE" ]] || die "Video device $VIDEO_DEVICE does not exist"

if command -v arecord >/dev/null 2>&1; then
  arecord -L 2>/dev/null | grep -qi 'gv[-_ ]\?usb2' \
    || warn "ALSA card 'GVUSB2' was not found by name; set --audio if needed (using $ALSA_DEVICE)"
fi

# ----------------------------------------------------------- capture settings
configure_capture() {
  command -v v4l2-ctl >/dev/null 2>&1 || { warn "v4l2-ctl not found; skipping input/standard setup"; return 0; }

  local idx=0
  [[ "$VIDEO_INPUT" == svideo ]] && idx=1

  if ! v4l2-ctl -d "$VIDEO_DEVICE" --set-input "$idx" >/dev/null 2>&1; then
    warn "Could not set input to $VIDEO_INPUT; try 'sudo v4l2-ctl -d $VIDEO_DEVICE --set-input $idx'"
  fi

  if ! v4l2-ctl -d "$VIDEO_DEVICE" --set-standard "$VIDEO_STANDARD" >/dev/null 2>&1; then
    warn "Could not set standard to $VIDEO_STANDARD; set it manually with v4l2-ctl if the picture is wrong"
  fi
}
configure_capture

# --------------------------------------------------------------- ffmpeg command
BUF_SIZE=$(( ${VIDEO_BITRATE%[kKmM]} * 2 ))${VIDEO_BITRATE##*[0-9]}
CHAT_W=${VIDEO_SIZE%x*}
CHAT_H=${VIDEO_SIZE#*x}
# The GV-USB2 delivers its native capture size only (720x480 NTSC / 720x576 PAL)
# and effectively ignores smaller -video_size requests. Only emit a scale filter
# when the requested VIDEO_SIZE differs from the native size, so a stream set to
# native resolution skips the CPU-heavy swscale pass entirely.
if [[ "$VIDEO_STANDARD" == pal ]]; then
  NATIVE_W=720; NATIVE_H=576
else
  NATIVE_W=720; NATIVE_H=480
fi
SCALE_FILTER=""
if [[ "$CHAT_W" != "$NATIVE_W" || "$CHAT_H" != "$NATIVE_H" ]]; then
  SCALE_FILTER=",scale=${CHAT_W}:${CHAT_H}"
fi
if [[ "$HWENC" == vaapi ]]; then
  # DEINTERLACE=1: hardware VPP deinterlace after hwupload (GPU, ~free).
  # DEINTERLACE=2: software bwdif before upload (better quality at 480p, ~1.6x on J3710).
  DEINT_PRE=""
  DEINT_POST=""
  if [[ "$DEINTERLACE" == 1 ]]; then
    DEINT_POST=",deinterlace_vaapi"
  elif [[ "$DEINTERLACE" == 2 ]]; then
    DEINT_PRE=",bwdif=0"
  fi
  VIDEO_FILTER="setdar=4/3${SCALE_FILTER}${DEINT_PRE},format=nv12,hwupload${DEINT_POST}"
else
  VIDEO_FILTER="setdar=4/3${SCALE_FILTER}"
fi
if (( CHAT_OVERLAY == 1 )); then
  if [[ "$HWENC" == vaapi ]]; then
    CHAT_CHAIN="overlay=0:0:format=yuv420:shortest=0:eof_action=repeat${SCALE_FILTER}"
    VIDEO_FILTER="setdar=4/3${DEINT_PRE}[cam];[cam][2:v]${CHAT_CHAIN},format=nv12,hwupload${DEINT_POST}[outv]"
  else
    CHAT_CHAIN="overlay=0:0:format=auto:shortest=0:eof_action=repeat${SCALE_FILTER}"
    VIDEO_FILTER="setdar=4/3[cam];[cam][2:v]${CHAT_CHAIN}[outv]"
  fi
fi

build_ffmpeg_cmd() {
  # All arguments passed in become the output portion of the command.
  FFMPEG_CMD=(ffmpeg -hide_banner -y)
  if [[ "$HWENC" == vaapi ]]; then
    FFMPEG_CMD+=(-vaapi_device "$VAAPI_DEVICE")
  fi
  FFMPEG_CMD+=(
      -f v4l2
      -framerate "$FRAMERATE"
      -video_size "$VIDEO_SIZE"
      -input_format "$PIXEL_FORMAT"
      -thread_queue_size 2048
      -i "$VIDEO_DEVICE"
      -f alsa
      -ac 2
      -ar 48000
      -thread_queue_size 2048
      -i "$ALSA_DEVICE"
  )

  if (( CHAT_OVERLAY == 1 )); then
    FFMPEG_CMD+=(
      -f rawvideo
      -pix_fmt rgba
      -video_size "${CHAT_W}x${CHAT_H}"
      -framerate "$CHAT_FPS"
      -thread_queue_size 256
      -i "$CHAT_FIFO"
      -filter_complex "fps=30,${VIDEO_FILTER}"
      -map "[outv]"
      -map 1:a:0
    )
  else
    # -vf is an OUTPUT option: it must come after all inputs, next to -map.
    FFMPEG_CMD+=(
      -map 0:v:0 -map 1:a:0
      -vf "fps=30,${VIDEO_FILTER}"
    )
  fi

  if [[ "$HWENC" == vaapi ]]; then
    FFMPEG_CMD+=(
      -c:v h264_vaapi
      -b:v "$VIDEO_BITRATE"
      -maxrate "$VIDEO_BITRATE"
      -bufsize "$BUF_SIZE"
      -g "$GOP"
      -fps_mode:v cfr
      -af aresample=async=1:first_pts=0
    )
    # vaapi/VCE on CherryView does not support ilme/ildct; frames pass through.
    if [[ "$MODE" == youtube ]]; then
      FFMPEG_CMD+=(-profile:a aac_low -flags +global_header)
    fi
  else
    FFMPEG_CMD+=(
      -c:v libx264
      -preset "$PRESET"
    )
    [[ -n "$TUNE" ]] && FFMPEG_CMD+=(-tune "$TUNE")
    FFMPEG_CMD+=(
      -b:v "$VIDEO_BITRATE"
      -maxrate "$VIDEO_BITRATE"
      -bufsize "$BUF_SIZE"
      -g "$GOP"
      -keyint_min "$GOP"
      -sc_threshold 0
      -pix_fmt yuv420p
      -fps_mode:v cfr
      -af aresample=async=1:first_pts=0
    )
    if [[ "$DEINTERLACE" == 0 ]]; then
      FFMPEG_CMD+=(-flags +ilme+ildct -top 1)
    fi
    if [[ "$MODE" == youtube ]]; then
      # AAC-LC, closed GOPs and no scene-cut keyframes keep YouTube happy.
      FFMPEG_CMD+=(
        -profile:a aac_low
        -x264-params "keyint=$GOP:min-keyint=$GOP:scenecut=0:open-gop=0"
        -flags +global_header
      )
    fi
  fi

  FFMPEG_CMD+=(
      -c:a aac
      -b:a "$AUDIO_BITRATE"
      -ar 48000
      -ac 2
      "$@"
  )
}

log "Mode: $MODE"
log "Video: $VIDEO_DEVICE  ${VIDEO_SIZE}@${FRAMERATE}  input=$VIDEO_INPUT ($VIDEO_STANDARD)"
log "Audio: $ALSA_DEVICE  stereo 48 kHz"
if [[ "$HWENC" == vaapi ]]; then
  log "Encoding: h264_vaapi ${VIDEO_BITRATE}, GOP ${GOP}, AAC ${AUDIO_BITRATE}, vaapi_device=$VAAPI_DEVICE, filter: ${VIDEO_FILTER}"
else
  log "Encoding: libx264 ${VIDEO_BITRATE} preset=${PRESET}${TUNE:+ tune=$TUNE}, GOP ${GOP}, AAC ${AUDIO_BITRATE}, filter: ${VIDEO_FILTER}"
fi
log "Resilience: reconnect ${RECONNECT_DELAY}s, stall timeout ${STALL_TIMEOUT}s, max retries ${MAX_RETRIES}"
(( CHAT_OVERLAY == 1 )) && log "Chat overlay: source=$CHAT_SOURCE ${VIDEO_SIZE%@*}@${CHAT_FPS}fps scale=$CHAT_SCALE max=$CHAT_MAX_MSGS speed=$CHAT_SPEED message_duration=${CHAT_MESSAGE_DURATION}s random_y=$CHAT_RANDOM_Y"
wifi_status

# ------------------------------------------------------------------- dry run
if (( DRY_RUN == 1 )); then
  build_ffmpeg_cmd -f flv "$RTMP_URL"
  for a in "${FFMPEG_CMD[@]}"; do
    if [[ "$a" =~ [[:space:]\;\[\]\'\"\\\$\`\(\)\&\|\<\>\*?] ]]; then
      printf "'%s' " "${a//\'/\'\\\'\'}"
    else
      printf '%s ' "$a"
    fi
  done
  printf '\n'
  exit 0
fi

# -------------------------------------------------------------- check mode
if (( CHECK_ONLY == 1 )); then
  build_ffmpeg_cmd -t 2 -f null -
  log "Running a 2-second local capture test..."
  "${FFMPEG_CMD[@]}" || die "Capture test failed"
  log "Capture test OK"
  exit 0
fi

# ---------------------------------------------------------------- streaming
stop=0
ffmpeg_pid=""
progress_file=""
progress_pid=""
chat_pid=""
if [[ "$HWENC" == vaapi ]]; then
  [[ -e "$VAAPI_DEVICE" ]] || die "VAAPI device $VAAPI_DEVICE does not exist"
fi

cleanup_chat() {
  exec 3>&- 2>/dev/null || true
  if [[ -n "$chat_pid" ]]; then
    kill "$chat_pid" 2>/dev/null || true
    wait "$chat_pid" 2>/dev/null || true
    chat_pid=""
  fi
  if (( CHAT_OVERLAY == 1 )); then
    rm -f -- "$CHAT_FIFO"
  fi
}

cleanup_progress() {
  if [[ -n "$progress_pid" ]]; then
    kill "$progress_pid" 2>/dev/null || true
    wait "$progress_pid" 2>/dev/null || true
    progress_pid=""
  fi
  if [[ -n "$progress_file" ]]; then
    rm -f -- "${progress_file}.stalled" "$progress_file"
    progress_file=""
  fi
}

cleanup() {
  stop=1
  if [[ -n "$ffmpeg_pid" ]] && kill -0 "$ffmpeg_pid" 2>/dev/null; then
    kill -TERM "$ffmpeg_pid" 2>/dev/null || true
    wait "$ffmpeg_pid" 2>/dev/null || true
  fi
  cleanup_progress
  cleanup_chat
}
trap cleanup INT TERM HUP

start_chat_overlay() {
  (( CHAT_OVERLAY == 1 )) || return 0
  [[ -x "$CHAT_DIR/danmaku" ]] || die "Chat overlay enabled but $CHAT_DIR/danmaku is missing; run: make -C $CHAT_DIR  (or gcc -O2 -o chat_overlay/danmaku chat_overlay/danmaku.c)"
  [[ -x "$CHAT_DIR/run_chat_overlay.sh" ]] || die "Missing $CHAT_DIR/run_chat_overlay.sh"
  CHAT_FIFO="$CHAT_FIFO" CHAT_LOG="$CHAT_LOG" CHAT_WIDTH="$CHAT_W" CHAT_HEIGHT="$CHAT_H" \
    CHAT_FPS="$CHAT_FPS" CHAT_SCALE="$CHAT_SCALE" CHAT_MAX_MSGS="$CHAT_MAX_MSGS" \
    CHAT_SPEED="$CHAT_SPEED" CHAT_MESSAGE_DURATION="$CHAT_MESSAGE_DURATION" \
    CHAT_RANDOM_Y="$CHAT_RANDOM_Y" CHAT_COLOR="$CHAT_COLOR" CHAT_SOURCE="$CHAT_SOURCE" \
    CHAT_FILE="$CHAT_FILE" CHAT_MOCK_INTERVAL="$CHAT_MOCK_INTERVAL" \
    CHAT_RETRY_DELAY="$CHAT_RETRY_DELAY" \
    YOUTUBE_VIDEO_ID="$YOUTUBE_VIDEO_ID" \
    "$CHAT_DIR/run_chat_overlay.sh" &
  chat_pid=$!
  for _ in $(seq 1 50); do
    [[ -p "$CHAT_FIFO" ]] && break
    sleep 0.1
  done
  [[ -p "$CHAT_FIFO" ]] || warn "Chat overlay FIFO $CHAT_FIFO not ready yet"
}

build_ffmpeg_cmd -f flv "$RTMP_URL"
if [[ "$HWENC" == vaapi ]]; then
  [[ -n "$LIBVA_DRIVERS_PATH" ]] && export LIBVA_DRIVERS_PATH
  export LIBVA_DRIVER_NAME
fi
start_chat_overlay
if [[ "$MODE" == youtube && -n "$YOUTUBE_KEY" ]]; then
  log "Streaming to YouTube Live at $YOUTUBE_INGEST/<key hidden> (Ctrl-C to stop)"
else
  log "Streaming to $RTMP_URL (Ctrl-C to stop)"
fi

attempt=1
while (( stop == 0 )); do
  log "RTMP connection attempt $attempt"
  wifi_status
  attempt_started=$(date +%s)

  cmd=("${FFMPEG_CMD[@]}")
  if (( STALL_TIMEOUT > 0 )); then
    progress_file=$(mktemp "${TMPDIR:-/tmp}/gvusb2-progress.XXXXXX")
    # ffmpeg appends progress blocks; monitor the file mtime from outside.
    for i in "${!cmd[@]}"; do
      if [[ "${cmd[$i]}" == "-f" && "${cmd[$((i + 1))]:-}" == "flv" ]]; then
        cmd=(
          "${cmd[@]:0:$i}"
          -progress "$progress_file"
          -stats_period 5
          "${cmd[@]:$i}"
        )
        break
      fi
    done
  fi

  "${cmd[@]}" &
  ffmpeg_pid=$!

  stalled=0
  stall_flag=""
  if (( STALL_TIMEOUT > 0 )); then
    stall_flag="${progress_file}.stalled"
    rm -f -- "$stall_flag"
    (
      last_change=$attempt_started
      last_sig=""
      while kill -0 "$ffmpeg_pid" 2>/dev/null; do
        sleep 5
        kill -0 "$ffmpeg_pid" 2>/dev/null || break
        if [[ -e "$progress_file" ]]; then
          sig=$(stat -c '%Y:%s' "$progress_file" 2>/dev/null || echo 0:0)
          tail_sig=$(tail -n 4 "$progress_file" 2>/dev/null | tr '\n' '|' || true)
          sig="$sig:$tail_sig"
        else
          sig="missing"
        fi
        if [[ "$sig" != "$last_sig" ]]; then
          last_sig=$sig
          last_change=$(date +%s)
        fi
        now=$(date +%s)
        if (( now - last_change >= STALL_TIMEOUT )); then
          log "No ffmpeg progress for ${STALL_TIMEOUT}s; killing stalled ffmpeg"
          : > "$stall_flag"
          kill -TERM "$ffmpeg_pid" 2>/dev/null || true
          sleep 10
          kill -KILL "$ffmpeg_pid" 2>/dev/null || true
          break
        fi
      done
    ) &
    progress_pid=$!
  fi

  if wait "$ffmpeg_pid"; then
    rc=0
  else
    rc=$?
  fi
  ffmpeg_pid=""

  if (( STALL_TIMEOUT > 0 )); then
    stalled=0
    [[ -n "$stall_flag" && -e "$stall_flag" ]] && stalled=1
    rm -f -- "$stall_flag"
    cleanup_progress
  fi

  (( stop != 0 )) && break

  if (( CHAT_OVERLAY == 1 )) && [[ -n "$chat_pid" ]] && ! kill -0 "$chat_pid" 2>/dev/null; then
    log "Chat overlay exited; restarting it"
    wait "$chat_pid" 2>/dev/null || true
    chat_pid=""
    start_chat_overlay
  fi

  if (( stalled == 1 )); then
    log "ffmpeg stalled (rc=$rc); retrying in ${RECONNECT_DELAY}s"
  elif (( rc == 0 )); then
    # A live RTMP stream should not end cleanly on its own; treat as retryable.
    log "ffmpeg exited cleanly; treating as disconnected and retrying in ${RECONNECT_DELAY}s"
  else
    log "ffmpeg exited with code $rc; retrying in ${RECONNECT_DELAY}s"
  fi

  if (( MAX_RETRIES > 0 && attempt >= MAX_RETRIES )); then
    die "Giving up after $attempt attempt(s); last ffmpeg exit code $rc"
  fi

  sleep "$RECONNECT_DELAY"
  ((attempt++))
done

log "Stopped"
exit 0
