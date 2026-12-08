# GV-USB2 → RTMP → HLS (or YouTube Live)

`stream_gvusb2.sh` captures composite/S-video and stereo audio from an I-O Data
GV-USB2 with ffmpeg and pushes a single H.264/AAC stream to an RTMP ingest
server. The server (nginx-rtmp, SRS, Wowza, …) produces the `.m3u8` playlist
and `.ts` segments. In `--mode youtube` the script instead pushes directly to
YouTube Live (`rtmp://a.rtmp.youtube.com/live2/<stream key>`) with YouTube's
keyframe and audio settings.

## Script usage

```bash
# chmod +x stream_gvusb2.sh
./stream_gvusb2.sh --url rtmp://localhost/live/gvusb2

# S-video input instead of composite
./stream_gvusb2.sh --url rtmp://localhost/live/gvusb2 --input svideo

# Stream directly to YouTube Live
./stream_gvusb2.sh --youtube YOUR_STREAM_KEY

# See the exact ffmpeg command without running it
./stream_gvusb2.sh --url rtmp://localhost/live/gvusb2 --dry-run

# Verify both devices with a 2-second local capture (no server needed)
./stream_gvusb2.sh --check
```

Everything is configurable by flag or environment variable; run
`./stream_gvusb2.sh --help` for the full list. Common overrides:

| Variable / flag | Default | Purpose |
|---|---|---|
| `ENV_FILE` / `--env-file` | `.env` beside script | Config file to load; `--no-env` disables it |
| `MODE` / `--mode` | `rtmp` | `rtmp` (generic server) or `youtube` |
| `YOUTUBE_KEY` / `--key`, `--youtube` | none | YouTube live stream key (prefer `.env`) |
| `YOUTUBE_INGEST` / `--ingest` | `rtmp://a.rtmp.youtube.com/live2` | Ingest base used in youtube mode |
| `VIDEO_DEVICE` / `--device` | auto-detect | `/dev/videoX` |
| `ALSA_DEVICE` / `--audio` | `hw:CARD=GVUSB2,DEV=0` | GV-USB2 sound card (card name is uppercase on this driver) |
| `VIDEO_STANDARD` / `--standard` | `ntsc` | `ntsc` (native 720x480 @ 29.97) or `pal` (720x576 @ 25) |
| `VIDEO_SIZE` / `--size` | `640x480` | Video dimensions; default 640x480 for NTSC (native 720x480) |
| `VIDEO_INPUT` / `--input` | `composite` | `composite` or `svideo` |
| `VIDEO_BITRATE` / `--video-bitrate` | `3000k` | H.264 bitrate |
| `GOP` / `--gop` | `60` | Keyframe interval (~2 s); keep aligned with HLS segment length |
| `PRESET` / `--preset` | `veryfast` | x264 preset; try `superfast`/`ultrafast` on weak CPUs |
| `TUNE` / `--tune` | none | x264 tune, e.g. `zerolatency` for live/low CPU |
| `DEINTERLACE` / `--no-deinterlace` | on | `yadif` by default; disable only if you want interlaced H.264 |
| `RECONNECT_DELAY`, `MAX_RETRIES` | `5`, `0` | RTMP reconnect backoff; `0` = retry forever |
| `STALL_TIMEOUT` / `--stall-timeout` | `5` | Kill ffmpeg if no `-progress` update for N seconds; `0` disables |
| `CHAT_OVERLAY` / `--chat` | `0` | Enable danmaku chat overlay |
| `CHAT_SOURCE` / `--chat-source` | `mock` | `mock`, `youtube`, `file`, or `none` |
| `CHAT_FPS` / `--chat-fps` | `30` (NTSC) / `25` (PAL) | Overlay FPS; auto-derived from the video capture standard when not explicitly set; use `--chat-fps N` to override |
| `CHAT_MESSAGE_DURATION` / `--chat-message-duration` | `5` | Seconds each message takes to scroll right-to-left (same for every message; longer text scrolls faster because it travels farther in the same time) |
| `CHAT_RANDOM_Y` / `--chat-random-y` | `0` | `1` = random vertical lane per message, `0` = deterministic |

The script automatically retries if ffmpeg exits or stalls. Ctrl-C stops
cleanly.

## 30-day / fault-tolerant operation

For long unattended runs:

- Run locally in `screen` or as a `systemd --user` service (below), not over a
  fragile SSH/mosh session. The script traps `INT`, `TERM`, and `HUP`.
- `STALL_TIMEOUT=5` (default) uses ffmpeg `-progress` and kills ffmpeg when no
  progress is written for 5 s, then retries after `RECONNECT_DELAY`. This
  catches the “RTMP dropped but ffmpeg is still alive” case quickly.
- A clean ffmpeg exit (code 0) is treated as a disconnect and retried; live
  streams should not end cleanly on their own.
- `MAX_RETRIES=0` means retry forever. Keep it at 0 for 30-day runs.
- Watch for the GV-USB2 device disappearing after USB/power issues. If
  `/dev/video0` or the ALSA card goes away, fix the hardware/driver and the next
  retry will pick it up.

Optional `systemd --user` service (`~/.config/systemd/user/stream-gvusb2.service`):

```ini
[Unit]
Description=GV-USB2 YouTube stream
After=network-online.target sound.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=%h/Documents/stream
ExecStart=%h/Documents/stream/stream_gvusb2.sh
Restart=always
RestartSec=10
# journalctl --user -u stream-gvusb2 -f
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=default.target
```

Then:

```bash
systemctl --user daemon-reload
systemctl --user enable --now stream-gvusb2
loginctl enable-linger $USER   # keeps user services running after logout
```

## Configuration with .env and direnv

Copy the template and fill in only the values you need (`.env` is gitignored):

```bash
cp .env.example .env
chmod 600 .env
# uncomment MODE=youtube and set YOUTUBE_KEY=... in .env
```

direnv is installed and hooked into `~/.bashrc` on this machine (login shells
pick it up through `~/.profile`), and this project's `.envrc` is already
allowed. Just `cd` here in a new shell and the values are exported; leaving the
directory unloads them. On another machine:

```bash
sudo apt install direnv                       # Debian/Ubuntu
echo 'eval "$(direnv hook bash)"' >> ~/.bashrc
cd /path/to/stream && direnv allow            # once per project directory
```

The script also reads `.env` beside itself if direnv is not installed, so both
workflows behave the same. Precedence is: command-line flags > existing
environment (including direnv) > `.env` > built-in defaults. Use
`ENV_FILE=/path/to/file` or `--env-file /path/to/file` for another file, and
`--no-env` to skip `.env` loading entirely.

## Chat overlay (danmaku, lean/experimental)

A small C renderer (`chat_overlay/danmaku.c`) draws right-to-left scrolling chat
onto a transparent RGBA rawvideo FIFO that ffmpeg overlays on the camera.
It's intentionally dependency-light (built-in 5x7 bitmap font, no libfreetype)
to run on low-power CPUs like the J3710.

```bash
# build once
make -C chat_overlay

# local mock chat (no YouTube API)
./stream_gvusb2.sh --chat --chat-source mock

# YouTube Live chat (no API key needed; uses the video id)
YOUTUBE_VIDEO_ID=... ./stream_gvusb2.sh --chat --chat-source youtube
# or the legacy Data API path: YOUTUBE_API_KEY=... YOUTUBE_LIVE_CHAT_ID=...
```

Notes:

- The overlay is off by default; enable with `--chat` or `CHAT_OVERLAY=1`.
- `mock` is for testing. `youtube` reads the watch page and polls YouTube's
  internal live-chat endpoint, so it needs no API key and does not consume the
  Data API quota (polling `liveChatMessages.list` used to exhaust the daily
  quota after a couple of hours). Setting `YOUTUBE_LIVE_CHAT_ID` instead uses
  the legacy API-key path. OAuth/private chats still need extending
  `chat_overlay/youtube_chat.py`.
- If a chat source dies, `run_chat_overlay.sh` restarts it with backoff
  (`CHAT_RETRY_DELAY`, default 5 s) while keeping the ffmpeg FIFO connected.
- Tuning: `CHAT_FPS`, `CHAT_SCALE`, `CHAT_MAX_MSGS`, `CHAT_SPEED`, `CHAT_MESSAGE_DURATION`, `CHAT_COLOR=0xRRGGBBAA`. Lower FPS/max/speed reduces CPU. `CHAT_FPS` auto-matches the capture framerate (30 for NTSC, 25 for PAL) when unset; set `--chat-fps N` to override.
  `CHAT_COLOR=0xRRGGBBAA`. Lower FPS/max/speed reduces CPU.
- This adds an ffmpeg input + overlay filter, so watch CPU before committing to
  a 30-day run. On the Pentium J3710, start with defaults and monitor `top`.

## YouTube Live mode

```bash
./stream_gvusb2.sh --youtube STREAM_KEY
# equivalent forms:
./stream_gvusb2.sh --mode youtube --key STREAM_KEY
YOUTUBE_KEY=STREAM_KEY ./stream_gvusb2.sh --mode youtube
```

`--youtube KEY` appends the key to the default ingest
`rtmp://a.rtmp.youtube.com/live2`. Use `--ingest` to change the base (for
example an `rtmps://` ingest), or pass a full URL with `--url` if you prefer;
`--key` and `--url` are mutually exclusive in youtube mode. `--check` still
works without a key, since it only captures locally.

YouTube mode adjusts the encoder settings:

- GOP is set to ~2 seconds (60 frames at 29.97 fps, 50 at 25 fps), with closed
  GOPs and scene-cut keyframes disabled. An explicit `--gop` is respected but
  warned about if it is far from 2 seconds.
- Audio defaults to AAC-LC at 160 kbps (48 kHz stereo).
- Video defaults to 3000 kbps, within YouTube's 720p30 guidance; values above
  4500 kbps print a warning.

Find the stream key in YouTube Studio → Go Live → Stream settings. Treat it
like a password: put it in `.env` as `YOUTUBE_KEY=...` rather than typing it on
the command line (shell history), keep `.env` at mode `600`, and never commit
it. `--dry-run` prints the full URL including the key, so don't share that
output. The key itself is not logged while streaming.

## Prerequisites

- `ffmpeg` built with `libx264`, `aac`, `v4l2` and `alsa` support.
- The GV-USB2 kernel driver loaded. With the common out-of-tree driver:
  `sudo insmod gvusb2-sound.ko` and `sudo insmod gvusb2-video.ko` (or load via
  DKMS). The ALSA card is named `GVUSB2` by this driver; check with `arecord -l`.
- Your user in the `video` and `audio` groups (or run with `sudo`), otherwise
  `v4l2-ctl --set-input` / `--set-standard` may only warn and continue.

Confirm the devices are visible:

```bash
v4l2-ctl --list-devices
arecord -L | grep -i gvusb2
```

## Minimal nginx-rtmp HLS server

```nginx
worker_processes 1;
events { worker_connections 1024; }

http {
    server {
        listen 8080;
        location /hls {
            types { application/vnd.apple.mpegurl m3u8; video/mp2t ts; }
            alias /var/www/hls;
            add_header Cache-Control no-cache;
        }
    }
}

rtmp {
    server {
        listen 1935;
        chunk_size 4096;

        application live {
            live on;
            hls on;
            hls_path /var/www/hls;
            hls_fragment 2s;
            hls_playlist_length 10s;
        }
    }
}
```

Then the viewer URL is `http://<server>:8080/hls/gvusb2.m3u8` for the stream
key `gvusb2`. Make sure `hls_fragment` matches the script's GOP (2 s at 29.97
fps with `--gop 60`) so segments start on keyframes.


## stream time

### Goals

* [x] 6 hours
* [x] 12 hours
* [ ] 24 hours
* [ ] 30 days

### Records

  * 2026-11-30 2:18:00
  * 
