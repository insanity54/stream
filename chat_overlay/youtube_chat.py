#!/usr/bin/env python3
"""Lean YouTube Live Chat poller.

Outputs lines as: author<TAB>message

Primary mode uses YouTube's internal live-chat endpoint: it reads the watch
page for the live-chat continuation token and polls that directly. This needs
no API key and, importantly, does not consume YouTube Data API quota (the
public API's 10k daily units run out after a couple of hours of polling).

If YOUTUBE_LIVE_CHAT_ID is set and YOUTUBE_VIDEO_ID is not, it falls back to
the public Data API (which requires YOUTUBE_API_KEY).
"""
import argparse
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

WATCH_URL = 'https://www.youtube.com/watch?v={vid}&hl=en&gl=US'
INNERTUBE_URL = 'https://www.youtube.com/youtubei/v1/live_chat/get_live_chat'
API = 'https://www.googleapis.com/youtube/v3'
USER_AGENT = ('Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/124.0 Safari/537.36')

_last_error_log = 0.0


def log(msg, throttle=10.0):
    """Log to stderr, suppressing repeats that arrive faster than `throttle`."""
    global _last_error_log
    now = time.monotonic()
    if throttle and now - _last_error_log < throttle:
        return
    _last_error_log = now
    print(msg, file=sys.stderr, flush=True)


def http_json(url, data=None, headers=None, timeout=25):
    hdrs = {'User-Agent': USER_AGENT, 'Accept-Language': 'en-US,en;q=0.9'}
    if headers:
        hdrs.update(headers)
    body = None
    if data is not None:
        body = json.dumps(data).encode('utf-8')
        hdrs.setdefault('Content-Type', 'application/json')
    req = urllib.request.Request(url, data=body, headers=hdrs)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read().decode('utf-8', 'replace'))


def text_of(obj):
    """Extract text from a YouTube 'simpleText'/'runs' object."""
    if not isinstance(obj, dict):
        return ''
    if isinstance(obj.get('simpleText'), str):
        return obj['simpleText']
    return ''.join(run.get('text', '') for run in obj.get('runs', [])
                   if isinstance(run, dict))


def fetch_live_chat_config(video_id):
    """Return (continuation, innertube_key, client_version) for a live video."""
    url = WATCH_URL.format(vid=urllib.parse.quote(video_id, safe=''))
    req = urllib.request.Request(url, headers={
        'User-Agent': USER_AGENT,
        'Accept-Language': 'en-US,en;q=0.9',
    })
    with urllib.request.urlopen(req, timeout=25) as r:
        html = r.read().decode('utf-8', 'replace')

    token = None
    patterns = (
        r'"liveChatRenderer":\{"continuations":\[\{"reloadContinuationData":\{"continuation":"([^"]+)"',
        r'"liveChatRenderer":\{"continuations":\[\{"invalidationContinuationData":\{"continuation":"([^"]+)"',
        r'"liveChatRenderer".{0,600}?"continuation":"([^"]+)"',
    )
    for pattern in patterns:
        m = re.search(pattern, html, re.S)
        if m:
            token = m.group(1)
            break
    if not token:
        raise RuntimeError('stream is not live or live chat is unavailable')

    key = re.search(r'"INNERTUBE_API_KEY":"([^"]+)"', html)
    version = re.search(r'"INNERTUBE_CLIENT_VERSION":"([^"]+)"', html)
    return (
        urllib.parse.unquote(token),
        key.group(1) if key else '',
        version.group(1) if version else '2.20240101.00.00',
    )


def live_chat_messages(continuation):
    """Yield (id, author, message) tuples from a live-chat continuation."""
    for action in continuation.get('actions', []):
        item = action.get('addChatItemAction', {}).get('item', {})
        for kind in ('liveChatTextMessageRenderer',
                     'liveChatPaidMessageRenderer',
                     'liveChatPaidStickerRenderer',
                     'liveChatMembershipItemRenderer'):
            renderer = item.get(kind)
            if not renderer:
                continue
            author = text_of(renderer.get('authorName')) or 'chat'
            message = text_of(renderer.get('message'))
            if not message and kind == 'liveChatPaidMessageRenderer':
                message = text_of(renderer.get('purchaseAmountText'))
            if not message and kind == 'liveChatPaidStickerRenderer':
                message = text_of(renderer.get('purchaseAmountText'))
            if message:
                yield renderer.get('id'), author, message
            break


def next_continuation(continuation):
    for entry in continuation.get('continuations', []):
        for kind in ('invalidationContinuationData', 'timedContinuationData',
                     'reloadContinuationData'):
            data = entry.get(kind)
            if data and data.get('continuation'):
                return data['continuation'], data.get('timeoutMs')
    return None, None


def poll_innertube(video_id, poll_fallback):
    seen = set()
    token = key = version = None
    retry = 5.0

    while True:
        try:
            if not token:
                token, key, version = fetch_live_chat_config(video_id)
                log(f'youtube_chat: resolved live chat for {video_id}', throttle=0)

            url = INNERTUBE_URL + ('?key=' + urllib.parse.quote(key) if key else '')
            data = http_json(url, {
                'context': {'client': {
                    'clientName': 'WEB',
                    'clientVersion': version,
                    'hl': 'en',
                    'gl': 'US',
                }},
                'continuation': token,
            }, headers={
                'Content-Type': 'application/json',
                'X-YouTube-Client-Name': '1',
                'X-YouTube-Client-Version': version,
            })

            lc = data.get('continuationContents', {}).get('liveChatContinuation', {})
            if data.get('error'):
                raise RuntimeError(str(data['error'].get('message', 'live chat error')))
            for mid, author, message in live_chat_messages(lc):
                if mid:
                    if mid in seen:
                        continue
                    seen.add(mid)
                    if len(seen) > 5000:
                        seen = set(list(seen)[-2500:])
                message = message.replace('\n', ' ').replace('\r', ' ')
                message = message.replace('\t', ' ').strip()
                if message:
                    sys.stdout.write(f'{author}\t{message}\n')
                    sys.stdout.flush()

            new_token, timeout_ms = next_continuation(lc)
            if new_token:
                token = new_token
            retry = 5.0
            wait = float(timeout_ms) / 1000.0 if timeout_ms else poll_fallback
            time.sleep(min(max(wait, 1.0), 10.0))
        except urllib.error.HTTPError as e:
            # 400/403/404/410 usually mean an expired token or the stream ended.
            log(f'youtube_chat: HTTP {e.code}; refreshing live chat token')
            token = None
            time.sleep(retry)
            retry = min(retry * 2, 60.0)
        except Exception as e:
            log(f'youtube_chat error: {e}')
            token = None if isinstance(e, RuntimeError) else token
            time.sleep(retry)
            retry = min(retry * 2, 60.0)


def poll_api(api_key, chat_id, poll_fallback):
    """Legacy fallback: public Data API (consumes quota)."""
    page = None
    seen = set()
    while True:
        try:
            data = http_json(API + '/liveChat/messages?' + urllib.parse.urlencode({
                'part': 'snippet,authorDetails',
                'liveChatId': chat_id,
                'maxResults': 200,
                'pageToken': page,
                'key': api_key,
            }))
            for item in data.get('items', []):
                mid = item.get('id')
                if mid and mid in seen:
                    continue
                if mid:
                    seen.add(mid)
                    if len(seen) > 5000:
                        seen = set(list(seen)[-2500:])
                author = item.get('authorDetails', {}).get('displayName', 'chat')
                message = item.get('snippet', {}).get('displayMessage', '')
                message = message.replace('\n', ' ').replace('\r', ' ')
                message = message.replace('\t', ' ').strip()
                if message:
                    sys.stdout.write(f'{author}\t{message}\n')
                    sys.stdout.flush()
            page = data.get('nextPageToken', page)
            wait = float(data.get('pollingIntervalMillis', poll_fallback * 1000)) / 1000.0
        except KeyboardInterrupt:
            break
        except Exception as e:
            log(f'youtube_chat error: {e}')
            wait = poll_fallback
        time.sleep(max(1.0, wait))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--api-key', default=os.getenv('YOUTUBE_API_KEY', ''))
    ap.add_argument('--live-chat-id', default=os.getenv('YOUTUBE_LIVE_CHAT_ID', ''))
    ap.add_argument('--video-id', default=os.getenv('YOUTUBE_VIDEO_ID', ''))
    ap.add_argument('--poll-fallback', type=float, default=3.0)
    ap.add_argument('--max-messages', type=int, default=200)
    a = ap.parse_args()

    if a.video_id:
        poll_innertube(a.video_id, a.poll_fallback)
    elif a.live_chat_id:
        if not a.api_key:
            raise SystemExit('Set YOUTUBE_API_KEY to use YOUTUBE_LIVE_CHAT_ID')
        poll_api(a.api_key, a.live_chat_id, a.poll_fallback)
    else:
        raise SystemExit('Set YOUTUBE_VIDEO_ID (or YOUTUBE_LIVE_CHAT_ID + YOUTUBE_API_KEY)')


if __name__ == '__main__':
    try:
        main()
    except KeyboardInterrupt:
        pass
