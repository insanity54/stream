#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#ifndef usleep
int usleep(unsigned int usec);
#endif

// Lean danmaku overlay: reads UTF-8 lines from stdin ("author\tmessage" or
// just "message"), renders scrolling right-to-left text into a transparent
// RGBA frame, and writes rawvideo frames to stdout. Designed to be piped/FIFO'd
// into ffmpeg as: -f rawvideo -pix_fmt rgba -s WxH -r FPS -i -
//
// No external deps: built-in 5x7 ASCII glyphs, scaled. Non-ASCII bytes are
// rendered as '?' to keep the hot path simple and fast.

typedef enum {
    EFFECT_SOLID = 0,
    EFFECT_FLASH,
    EFFECT_GLOW,
    EFFECT_RAINBOW,
    EFFECT_PATTERN,
    EFFECT_WAVE = 6
} EffectType;

typedef struct {
  char *text;
  int x;
  int y;
  int w;
  int speed;
  int active;
  unsigned int color;      // base / solid color
  EffectType effect;
  unsigned int effect_color1;  // for flash
  unsigned int effect_color2;  // for flash
  unsigned int wave_color1;    // wave effect colour 1
  unsigned int wave_color2;    // wave effect colour 2
  unsigned int glow_colors[8];
  int glow_n;
  unsigned int pattern_colors[32];
  int pattern_n;
  int start_frame;
} Msg;

static const uint8_t FONT5X7[96][5] = {
  {0x00,0x00,0x00,0x00,0x00}, {0x00,0x00,0x5f,0x00,0x00}, {0x00,0x07,0x00,0x07,0x00},
  {0x14,0x7f,0x14,0x7f,0x14}, {0x24,0x2a,0x7f,0x2a,0x12}, {0x23,0x13,0x08,0x64,0x62},
  {0x36,0x49,0x55,0x22,0x50}, {0x00,0x05,0x03,0x00,0x00}, {0x00,0x1c,0x22,0x41,0x00},
  {0x00,0x41,0x22,0x1c,0x00}, {0x14,0x08,0x3e,0x08,0x14}, {0x08,0x08,0x3e,0x08,0x08},
  {0x00,0x50,0x30,0x00,0x00}, {0x08,0x08,0x08,0x08,0x08}, {0x00,0x60,0x60,0x00,0x00},
  {0x20,0x10,0x08,0x04,0x02}, {0x3e,0x51,0x49,0x45,0x3e}, {0x00,0x42,0x7f,0x40,0x00},
  {0x42,0x61,0x51,0x49,0x46}, {0x21,0x41,0x45,0x4b,0x31}, {0x18,0x14,0x12,0x7f,0x10},
  {0x27,0x45,0x45,0x45,0x39}, {0x3c,0x4a,0x49,0x49,0x30}, {0x01,0x71,0x09,0x05,0x03},
  {0x36,0x49,0x49,0x49,0x36}, {0x06,0x49,0x49,0x29,0x1e}, {0x00,0x36,0x36,0x00,0x00},
  {0x00,0x56,0x36,0x00,0x00}, {0x08,0x14,0x22,0x41,0x00}, {0x14,0x14,0x14,0x14,0x14},
  {0x00,0x41,0x22,0x14,0x08}, {0x02,0x01,0x51,0x09,0x06}, {0x32,0x49,0x79,0x41,0x3e},
  {0x7e,0x11,0x11,0x11,0x7e}, {0x7f,0x49,0x49,0x49,0x36}, {0x3e,0x41,0x41,0x41,0x22},
  {0x7f,0x41,0x41,0x22,0x1c}, {0x7f,0x49,0x49,0x49,0x41}, {0x7f,0x09,0x09,0x09,0x01},
  {0x3e,0x41,0x49,0x49,0x7a}, {0x7f,0x08,0x08,0x08,0x7f}, {0x00,0x41,0x7f,0x41,0x00},
  {0x20,0x40,0x41,0x3f,0x01}, {0x7f,0x08,0x14,0x22,0x41}, {0x7f,0x40,0x40,0x40,0x40},
  {0x7f,0x02,0x0c,0x02,0x7f}, {0x7f,0x04,0x08,0x10,0x7f}, {0x3e,0x41,0x41,0x41,0x3e},
  {0x7f,0x09,0x09,0x09,0x06}, {0x3e,0x41,0x51,0x21,0x5e}, {0x7f,0x09,0x19,0x29,0x46},
  {0x46,0x49,0x49,0x49,0x31}, {0x01,0x01,0x7f,0x01,0x01}, {0x3f,0x40,0x40,0x40,0x3f},
  {0x1f,0x20,0x40,0x20,0x1f}, {0x3f,0x40,0x38,0x40,0x3f}, {0x63,0x14,0x08,0x14,0x63},
  {0x07,0x08,0x70,0x08,0x07}, {0x61,0x51,0x49,0x45,0x43}, {0x00,0x7f,0x41,0x41,0x00},
  {0x02,0x04,0x08,0x10,0x20}, {0x00,0x41,0x41,0x7f,0x00}, {0x04,0x02,0x01,0x02,0x04},
  {0x40,0x40,0x40,0x40,0x40}, {0x00,0x01,0x02,0x04,0x00}, {0x20,0x54,0x54,0x54,0x78},
  {0x7f,0x48,0x44,0x44,0x38}, {0x38,0x44,0x44,0x44,0x20}, {0x38,0x44,0x44,0x48,0x7f},
  {0x38,0x54,0x54,0x54,0x18}, {0x08,0x7e,0x09,0x01,0x02}, {0x0c,0x52,0x52,0x52,0x3e},
  {0x7f,0x08,0x04,0x04,0x78}, {0x00,0x44,0x7d,0x40,0x00}, {0x20,0x40,0x44,0x3d,0x00},
  {0x7f,0x10,0x28,0x44,0x00}, {0x00,0x41,0x7f,0x40,0x00}, {0x7c,0x04,0x18,0x04,0x78},
  {0x7c,0x08,0x04,0x04,0x78}, {0x38,0x44,0x44,0x44,0x38}, {0x7c,0x14,0x14,0x14,0x08},
  {0x08,0x14,0x14,0x18,0x7c}, {0x7c,0x08,0x04,0x04,0x08}, {0x48,0x54,0x54,0x54,0x20},
  {0x04,0x3f,0x44,0x40,0x20}, {0x3c,0x40,0x40,0x20,0x7c}, {0x1c,0x20,0x40,0x20,0x1c},
  {0x3c,0x40,0x30,0x40,0x3c}, {0x44,0x28,0x10,0x28,0x44}, {0x0c,0x50,0x50,0x50,0x3c},
  {0x44,0x64,0x54,0x4c,0x44}, {0x00,0x08,0x36,0x41,0x00}, {0x00,0x00,0x7f,0x00,0x00},
  {0x00,0x41,0x36,0x08,0x00}, {0x10,0x08,0x08,0x10,0x08}, {0x00,0x00,0x00,0x00,0x00},
};

static int W = 720, H = 480, FPS = 15, SCALE = 2, MAX_MSGS = 40, BASE_SPEED = 3, PAD = 4;
static int LANE_H = 18;
static uint32_t COLOR = 0xFFFFFFFFu;
static int RANDOM_Y = 1; // default: random vertical position
static int MESSAGE_DURATION_MS = 5000; // 5 s per message (time to scroll right-to-left)
static int FRAME = 0;

static void die(const char *m) { perror(m); exit(1); }

static uint64_t now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000u + (uint64_t)ts.tv_nsec / 1000000u;
}

static void sleep_until(uint64_t target_ms) {
  struct timespec ts;
  uint64_t n = now_ms();
  if (n >= target_ms) return;
  uint64_t d = target_ms - n;
  ts.tv_sec = (time_t)(d / 1000u);
  ts.tv_nsec = (long)((d % 1000u) * 1000000u);
  nanosleep(&ts, NULL);
}

static void set_nonblock(int fd) {
  int fl = fcntl(fd, F_GETFL, 0);
  if (fl >= 0) fcntl(fd, F_SETFL, fl | O_NONBLOCK);
}

static int glyph_w(void) { return 6 * SCALE; } // 5 px + spacing

static int text_w(const char *s) {
  int n = 0;
  for (const unsigned char *p = (const unsigned char *)s; *p; p++) n += (*p < 128) ? 1 : 1;
  return n * glyph_w();
}

static void draw_glyph(uint8_t *img, int x, int y, unsigned char ch, uint32_t rgba) {
  if (ch < 32 || ch > 127) ch = '?';
  const uint8_t *g = FONT5X7[ch - 32];
  uint8_t r = (rgba >> 24) & 0xFF, gc = (rgba >> 16) & 0xFF, b = (rgba >> 8) & 0xFF, a = rgba & 0xFF;
  for (int cx = 0; cx < 5; cx++) {
    uint8_t col = g[cx];
    for (int cy = 0; cy < 7; cy++) {
      if (!(col & (1u << cy))) continue;
      for (int sy = 0; sy < SCALE; sy++) {
        int py = y + cy * SCALE + sy;
        if (py < 0 || py >= H) continue;
        for (int sx = 0; sx < SCALE; sx++) {
          int px = x + cx * SCALE + sx;
          if (px < 0 || px >= W) continue;
          size_t off = ((size_t)py * (size_t)W + (size_t)px) * 4u;
          // Simple outline for readability.
          uint8_t *p = img + off;
          p[0] = r; p[1] = gc; p[2] = b; p[3] = a;
        }
      }
    }
  }
}

static uint32_t hsv_to_rgb(float h, float s, float v) {
  float r, g, b;
  int i = (int)(h * 6);
  float f = h * 6 - i;
  float p = v * (1 - s);
  float q = v * (1 - f * s);
  float t = v * (1 - (1 - f) * s);
  switch (i % 6) {
    case 0: r = v; g = t; b = p; break;
    case 1: r = q; g = v; b = p; break;
    case 2: r = p; g = v; b = t; break;
    case 3: r = p; g = q; b = v; break;
    case 4: r = t; g = p; b = v; break;
    case 5: r = v; g = p; b = q; break;
    default: r = v; g = p; b = p; break;
  }
  uint8_t R = (uint8_t)(r * 255), G = (uint8_t)(g * 255), B = (uint8_t)(b * 255);
  return (R << 24) | (G << 16) | (B << 8) | 0xFF;
}

static uint32_t get_msg_color(Msg *m, int char_index) {
  int age = FRAME - m->start_frame;
  switch (m->effect) {
    case EFFECT_FLASH:
      return ((age / 4) % 2 == 0) ? m->effect_color1 : m->effect_color2;
    case EFFECT_GLOW: {
      if (m->glow_n <= 0) return m->color;
      int idx = (age / 5) % m->glow_n;
      return m->glow_colors[idx];
    }
    case EFFECT_RAINBOW: {
      float hue = (char_index / 20.0f + age * 0.02f);
      hue = hue - (int)hue;
      return hsv_to_rgb(hue, 1.0f, 1.0f);
    }
    case EFFECT_PATTERN: {
      if (m->pattern_n <= 0) return m->color;
      int idx = (char_index / 2) % m->pattern_n;
      return m->pattern_colors[idx];
    }
    case EFFECT_WAVE:
      return (char_index % 2 == 0) ? m->wave_color1 : m->wave_color2;
    case EFFECT_SOLID:
    default:
      return m->color;
  }
}

static void draw_text(Msg *m, uint8_t *img, int x, int y) {
  int cx = x;
  int char_idx = 0;
  for (const unsigned char *p = (const unsigned char *)m->text; *p; p++) {
    unsigned char ch = *p;
    if (ch >= 128) { ch = '?'; }
    uint32_t rgba = get_msg_color(m, char_idx);
    // black shadow
    draw_glyph(img, cx + 1, y + 1, ch, 0x000000CCu);
    // Wave effect: each character bobs up/down ~0.5em (~3.5*SCALE) in a sine pattern
    int wave_off = 0;
    if (m->effect == EFFECT_WAVE) {
      int amp = 3 * SCALE;                // amplitude = 3*SCALE pixels ≈ 0.5em
      double angle = 2.0f * acos(-1.0f) * ((char_idx * 0.08f + FRAME * 0.025f));
      wave_off = (int)(amp * sin(angle));
    }
    draw_glyph(img, cx, y + wave_off, ch, rgba);
    cx += glyph_w();
    char_idx++;
    if (cx > W) break;
  }
}

static int lane_free(Msg *msgs, int n, int lane, int x) {
  int y = PAD + lane * LANE_H;
  for (int i = 0; i < n; i++) {
    if (!msgs[i].active) continue;
    if (msgs[i].y != y) continue;
    if (msgs[i].x + msgs[i].w + 40 > x) return 0;
  }
  return 1;
}

static const char *parse_color_prefix(const char *text, Msg *m) {
  m->effect = EFFECT_SOLID;
  m->color = COLOR;

  if (!strncmp(text, "yellow:", 7)) { m->color = 0xFFFFFF00u; return text + 7; }
  if (!strncmp(text, "red:", 4)) { m->color = 0xFF3333FFu; return text + 4; }
  if (!strncmp(text, "green:", 6)) { m->color = 0x33FF33FFu; return text + 6; }
  if (!strncmp(text, "cyan:", 5)) { m->color = 0x33FFFFFFu; return text + 5; }
  if (!strncmp(text, "purple:", 7)) { m->color = 0xFF33FFFFu; return text + 7; }
  if (!strncmp(text, "white:", 6)) { m->color = 0xFFFFFFFFu; return text + 6; }
  if (!strncmp(text, "flash1:", 7)) {
    m->effect = EFFECT_FLASH;
    m->effect_color1 = 0xFF3333FFu; m->effect_color2 = 0xFFFF33FFu;
    return text + 7;
  }
  if (!strncmp(text, "flash2:", 7)) {
    m->effect = EFFECT_FLASH;
    m->effect_color1 = 0x33FFFFFFu; m->effect_color2 = 0x3333FFFFu;
    return text + 7;
  }
  if (!strncmp(text, "flash3:", 7)) {
    m->effect = EFFECT_FLASH;
    m->effect_color1 = 0x33FF33FFu; m->effect_color2 = 0x006600FFu;
    return text + 7;
  }
  if (!strncmp(text, "glow1:", 6)) {
    m->effect = EFFECT_GLOW;
    m->glow_colors[0] = 0xFF3333FFu; m->glow_colors[1] = 0xFF9900FFu;
    m->glow_colors[2] = 0xFFFF33FFu; m->glow_colors[3] = 0x33FF33FFu;
    m->glow_colors[4] = 0x33FFFFFFu; m->glow_n = 5;
    return text + 6;
  }
  if (!strncmp(text, "glow2:", 6)) {
    m->effect = EFFECT_GLOW;
    m->glow_colors[0] = 0xFF3333FFu; m->glow_colors[1] = 0xFF33FFFFu;
    m->glow_colors[2] = 0x3333FFFFu; m->glow_colors[3] = 0x660000FFu;
    m->glow_n = 4;
    return text + 6;
  }
  if (!strncmp(text, "glow3:", 6)) {
    m->effect = EFFECT_GLOW;
    m->glow_colors[0] = 0xFFFFFFFFu; m->glow_colors[1] = 0x33FF33FFu;
    m->glow_colors[2] = 0xFFFFFFFFu; m->glow_colors[3] = 0x33FFFFFFu;
    m->glow_n = 4;
    return text + 6;
  }
  if (!strncmp(text, "rainbow:", 8)) { m->effect = EFFECT_RAINBOW; return text + 8; }
  if (!strncmp(text, "wave:", 5)) { m->effect = EFFECT_WAVE; m->wave_color1 = 0xFF0000FFu; m->wave_color2 = 0x00FFFF00u; return text + 5; }
  if (text[0] == 'p' && strncmp(text, "pattern", 7) == 0) {
    const char *colon = strchr(text + 7, ':');
    if (colon) {
      m->effect = EFFECT_PATTERN;
      int plen = (int)(colon - (text + 7));
      m->pattern_n = 0;
      for (int i = 0; i < plen && m->pattern_n < 32; i++) {
        char c = text[7 + i];
        uint32_t col = 0xFFFFFFFFu;
        switch (c) {
          case 'q': col = 0x000000FFu; break;
          case '3': col = 0xFFFF33FFu; break;
          case 'r': col = 0xFF3333FFu; break;
          case 'g': col = 0x33FF33FFu; break;
          case 'b': col = 0x3333FFFFu; break;
          case 'c': col = 0x33FFFFFFu; break;
          case 'm': col = 0xFF33FFFFu; break;
          case 'w': col = 0xFFFFFFFFu; break;
          case 'o': col = 0xFF9900FFu; break;
          case 'p': col = 0xFF33FFFFu; break;
          case '1': col = 0x3333FFFFu; break;
          case '2': col = 0x33FF33FFu; break;
          case '4': col = 0xFF3333FFu; break;
          case '5': col = 0xFF33FFFFu; break;
          case '6': col = 0x33FFFFFFu; break;
          case '7': col = 0xFFFFFFFFu; break;
          case '8': col = 0x808080FFu; break;
          case '9': col = 0x000000FFu; break;
          case '0': col = 0xFFFFFFFFu; break;
          default: col = 0xFFFFFFFFu; break;
        }
        m->pattern_colors[m->pattern_n++] = col;
      }
      return colon + 1;
    }
  }
  return text; // no prefix
}

static void push_msg(Msg *msgs, int n, char *line) {
  size_t len = strlen(line);
  while (len && (line[len-1] == '\n' || line[len-1] == '\r')) line[--len] = 0;
  if (!len) { free(line); return; }

  char *text = line;
  char *tab = strchr(line, '\t');
  if (tab) { *tab = 0; text = tab + 1; if (!*text) { free(line); return; } }

  int slot = -1;
  for (int i = 0; i < n; i++) if (!msgs[i].active) { slot = i; break; }
  if (slot < 0) { free(line); return; }

  int lanes = (H - PAD * 2) / LANE_H;
  if (lanes < 1) lanes = 1;
  int lane = -1;

  if (RANDOM_Y) {
    // try random lanes until one is free
    for (int tries = 0; tries < lanes * 2; tries++) {
      int l = rand() % lanes;
      if (lane_free(msgs, n, l, W)) { lane = l; break; }
    }
  } else {
    // deterministic lane selection
    for (int tries = 0; tries < lanes; tries++) {
      int l = (int)((now_ms() / 100u + (uint64_t)tries * 17u) % (uint64_t)lanes);
      if (lane_free(msgs, n, l, W)) { lane = l; break; }
    }
  }
  if (lane < 0) lane = rand() % lanes;

  Msg *m = &msgs[slot];
  const char *msg_text = parse_color_prefix(text, m);
  m->text = strdup(msg_text);
  if (!m->text) { free(line); return; }
  m->x = W;
  m->y = PAD + lane * LANE_H;
  m->w = text_w(m->text);
  // Every message scrolls the full screen width plus its own width in exactly
  // MESSAGE_DURATION_MS milliseconds (same display duration for all messages).
  // Required frames = (MESSAGE_DURATION_MS / 1000) * FPS; speed = (W + w) / frames.
  int total_px = W + m->w;
  int total_frames = (MESSAGE_DURATION_MS / 1000) * FPS;
  m->speed = ((total_px + total_frames - 1) / total_frames);
  if (m->speed == 0 || m->speed < 1) m->speed = 1;
  m->active = 1;
  m->start_frame = FRAME;
  free(line);
}

static int read_lines(Msg *msgs, int nmsgs) {
  static char buf[4096];
  static size_t used = 0;
  for (;;) {
    ssize_t r = read(STDIN_FILENO, buf + used, sizeof(buf) - 1 - used);
    if (r > 0) {
      used += (size_t)r;
      buf[used] = 0;
      char *start = buf;
      for (;;) {
        char *nl = strchr(start, '\n');
        if (!nl) break;
        *nl = 0;
        char *line = strdup(start);
        if (line) push_msg(msgs, nmsgs, line);
        start = nl + 1;
      }
      size_t rem = strlen(start);
      memmove(buf, start, rem);
      used = rem;
      if (used == sizeof(buf) - 1) used = 0; // drop overlong line
      continue;
    }
    if (r == 0) return 0; // EOF
    if (errno == EAGAIN || errno == EWOULDBLOCK) return 1;
    return 0;
  }
}

static void parse_args(int argc, char **argv) {
  for (int i = 1; i < argc; i++) {
    if (!strcmp(argv[i], "--size") && i + 1 < argc) {
      if (sscanf(argv[++i], "%dx%d", &W, &H) != 2) die("bad --size");
    } else if (!strcmp(argv[i], "--fps") && i + 1 < argc) { FPS = atoi(argv[++i]); }
    else if (!strcmp(argv[i], "--scale") && i + 1 < argc) { SCALE = atoi(argv[++i]); }
    else if (!strcmp(argv[i], "--max") && i + 1 < argc) { MAX_MSGS = atoi(argv[++i]); }
    else if (!strcmp(argv[i], "--speed") && i + 1 < argc) { BASE_SPEED = atoi(argv[++i]); }
    else if (!strcmp(argv[i], "--color") && i + 1 < argc) { COLOR = (uint32_t)strtoul(argv[++i], NULL, 0); }
    else if (!strcmp(argv[i], "--message-duration") && i + 1 < argc) { MESSAGE_DURATION_MS = atoi(argv[++i]) * 1000; }
    else if (!strcmp(argv[i], "--random-y") && i + 1 < argc) { RANDOM_Y = atoi(argv[++i]); }
    else if (!strcmp(argv[i], "--help")) {
      fprintf(stderr, "Usage: danmaku --size WxH --fps N --scale N --max N --speed N --message-duration N --color 0xRRGGBBAA --random-y 0|1 [prefixes like yellow:red:wave:flash1:...]\n");
      exit(0);
    }
  }
  if (W < 64 || H < 64 || FPS < 1 || SCALE < 1 || MAX_MSGS < 1 || BASE_SPEED < 1 || MESSAGE_DURATION_MS < 100) die("bad args");
  LANE_H = (7 * SCALE) + 6;
  srand((unsigned int)time(NULL));
}

int main(int argc, char **argv) {
  parse_args(argc, argv);
  set_nonblock(STDIN_FILENO);
  size_t frame_sz = (size_t)W * (size_t)H * 4u;
  uint8_t *frame = calloc(1, frame_sz);
  Msg *msgs = calloc((size_t)MAX_MSGS, sizeof(Msg));
  if (!frame || !msgs) die("alloc");

  uint64_t frame_ms = 1000u / (uint64_t)FPS;
  uint64_t next = now_ms();
  int stdin_open = 1;
  int source_eof = 0;

  while (1) {
    if (stdin_open) {
      stdin_open = read_lines(msgs, MAX_MSGS);
      // Source closed: finish this frame, then exit so the supervisor can
      // restart the pipeline instead of rendering blank frames forever.
      if (!stdin_open) source_eof = 1;
    }
    memset(frame, 0, frame_sz);
    FRAME++;   // advance frame counter each render pass

    for (int i = 0; i < MAX_MSGS; i++) {
      Msg *m = &msgs[i];
      if (!m->active) continue;
      m->x -= m->speed;
      if (m->x + m->w < 0) {
        free(m->text); m->text = NULL; m->active = 0;
        continue;
      }
      draw_text(m, frame, m->x, m->y);
    }

    size_t off = 0;
    while (off < frame_sz) {
      ssize_t w = write(STDOUT_FILENO, frame + off, frame_sz - off);
      if (w > 0) { off += (size_t)w; continue; }
      if (w < 0 && (errno == EINTR)) continue;
      if (w < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) { usleep(1000); continue; }
      goto done; // pipe closed
    }

    if (source_eof) break;

    next += frame_ms;
    sleep_until(next);
    uint64_t n = now_ms();
    if (n > next + frame_ms * 2u) next = n; // don't spiral on stall
  }
done:
  for (int i = 0; i < MAX_MSGS; i++) free(msgs[i].text);
  free(msgs); free(frame);
  return 0;
}
