#!/usr/bin/env python3
import argparse, os, random, sys, time

USERS = ['alice','bob','chatfan','retro','gvusb2','speedrun','toad','viewer']

# Base messages — plain text; style prefixes (yellow:, red:, etc.) are
# prepended at emission time with STYLE_CHANCE probability so the danmaku
# renderer applies the colour/effect without needing manual formatting.
BASE_MSGS = [
    'hello from chat!', 'this is danmaku', 'nice capture', 'pog', 'lfg',
    'can you hear audio?', 'looking good', 'scrolling text test 1234567890',
    'BILIBILI STYLE', 'let us gooooooooo', 'signal is clean', 'wow',
]

# Style prefixes understood by danmaku.parse_color_prefix:
STYLE_PREFIXES = [
    'yellow:', 'red:', 'green:', 'cyan:', 'purple:', 'white:',
    'flash1:', 'flash2:', 'flash3:', 'glow1:', 'glow2:', 'glow3:',
    'rainbow:', 'wave:',
]
STYLE_CHANCE = 0.3      # 30 % of normal messages get a random style prefix
STYLE_EVERY = 4         # every Nth message is a style self-test (see below)

_style_idx = 0

def style_test_msg():
    """Return '<prefix><prefix>' (e.g. 'yellow:yellow', 'flash1:flash1'),
    cycling through all known modifiers. The renderer strips the first
    prefix and applies the style, so the raw message makes it obvious
    which modifier is being exercised."""
    global _style_idx
    p = STYLE_PREFIXES[_style_idx % len(STYLE_PREFIXES)]
    _style_idx += 1
    return f"{p}{p[:-1]}"   # 'yellow:' + 'yellow' -> 'yellow:yellow'

def maybe_style(msg):
    """Prepend a random style prefix with STYLE_CHANCE probability."""
    if random.random() < STYLE_CHANCE:
        return f"{random.choice(STYLE_PREFIXES)}{msg}"
    return msg

# ------------------------------------------------------------------ messages
# Original messages (kept for continuity) + 50+ new ones.
ALL_MSGS = list(BASE_MSGS)

# 50+ new random messages covering typical chat topics
NEW_MSGS = [
    'great stream!', 'awesome capture', 'love the overlay', 'cool effect',
    'question about latency', 'can we get more fps?', 'is this live?',
    'nice bitrate', 'smooth scrolling', 'good job', 'keep it up',
    'where are you from', 'subscribed', 'check out my channel',
    'what bitrate are you using', 'what preset', 'hardware encode?',
    'vaapi or x264?', 'cpu usage looks low', 'butter smooth',
    'chat feels alive', 'scrolling is nice', 'font is readable',
    'love the colors', 'pattern looks great', 'rainbow is nice',
    'glow effect cute', 'flash is cool', 'style is on point',
    'overlay quality', 'render looks good', 'hardware encode win',
    'j3710 performance', 'low cpu usage', 'efficient stream',
    'stable bitrate', 'consistent fps', 'good keyframe',
    'scene cut handled', 'gop looks good', 'audio sync fine',
    'no lag detected', 'connection stable', 'reconnect fast',
    'stream is reliable', 'viewer count up', 'chat active',
    'new follower', 'donation alert', 'bits cheer',
    'raid incoming', 'hype train', 'emote spamming',
    'chat is fast', 'messages flying', 'rapid fire',
    'burst mode', 'interval adjusted', 'burst size',
    'more messages please', 'fewer messages', 'quiet mode',
    'lurking viewer', 'silent chat', 'reading chat',
    'afk viewer', 'brb', 'be right back',
    'back in a sec', 'gonna grab snack', 'afk for a bit',
    'stream schedule', 'next stream', 'stream delay',
    'stream will resume', 'be right back', 'back soon',
    'see you next time', 'thanks for watching', 'goodbye',
    'catch you later', 'take care', 'have a good one',
    'same time next week', 'different day', 'same stream',
    'same place', 'same time', 'same chat',
    'new viewers', 'returning viewers', 'loyal viewers',
    'casual viewer', 'regular', 'super chat',
    'thank you', 'appreciate', 'support',
    'follow', 'subscribe', 'like', 'heart',
    'thumbs up', 'thumbs down', 'smile',
    'laugh', 'cry', 'wink', 'kiss', 'hand',
    'point up', 'point down', 'point left',
    'point right', 'peace', 'thumbs',
    'ok hand', 'fist', 'surrender',
    'punch', 'wave', 'raise hand',
    'cross arms', 'muscle', 'flexed biceps',
    'love you', 'heart eyes', 'kissing heart',
    'smiling hearts', 'heart with arrow',
    'revolving hearts', 'blue heart',
    'green heart', 'broken heart', 'yellow heart',
    'purple heart', 'white heart', 'orange heart',
]
ALL_MSGS.extend(NEW_MSGS)

def emit_message(i):
    u = random.choice(USERS)
    if i % STYLE_EVERY == STYLE_EVERY - 1:
        # Style self-test: raw text reads e.g. "yellow:yellow" so it is
        # obvious which modifier prefix this message exercises.
        m = style_test_msg()
    else:
        m = random.choice(ALL_MSGS)
        # Randomly apply a style prefix so the danmaku renderer colours it.
        m = maybe_style(m)
    sys.stdout.write(f'{u}\t{m} #{i}\n')
    sys.stdout.flush()

def main():
    p = argparse.ArgumentParser()
    p.add_argument('--interval', type=float, default=1.5)
    p.add_argument('--count', type=int, default=0, help='0=forever')
    p.add_argument('--burst', type=int, default=1)
    a = p.parse_args()
    i = 0
    try:
        while a.count == 0 or i < a.count:
            for _ in range(max(1, a.burst)):
                emit_message(i)
                i += 1
            time.sleep(max(0.05, a.interval))
    except KeyboardInterrupt:
        pass
    except BrokenPipeError:
        try:
            sys.stdout.close()
        except Exception:
            pass

if __name__ == '__main__':
    main()