#!/usr/bin/env python3
"""Lean YouTube Live Chat poller.

Outputs lines as: author<TAB>message
Requires: YOUTUBE_API_KEY (API key) and YOUTUBE_LIVE_CHAT_ID, or
          YOUTUBE_API_KEY and YOUTUBE_VIDEO_ID to resolve liveChatId.

This uses the public liveChatMessages endpoint (API key is enough for reading
public live chat). For private/owner-only cases, swap in OAuth credentials.
"""
import argparse, json, os, sys, time, urllib.parse, urllib.request

API = 'https://www.googleapis.com/youtube/v3'

def get_json(url, params):
    params = {k:v for k,v in params.items() if v is not None and v != ''}
    req = urllib.request.Request(API + url + '?' + urllib.parse.urlencode(params))
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.loads(r.read().decode('utf-8', 'replace'))

def resolve_live_chat_id(api_key, video_id):
    data = get_json('/videos', {'part':'liveStreamingDetails','id':video_id,'key':api_key})
    items = data.get('items', [])
    if not items:
        raise SystemExit(f'No video found for {video_id}')
    det = items[0].get('liveStreamingDetails', {})
    chat_id = det.get('activeLiveChatId')
    if not chat_id:
        raise SystemExit('Video has no activeLiveChatId (is the stream live?)')
    return chat_id

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--api-key', default=os.getenv('YOUTUBE_API_KEY',''))
    ap.add_argument('--live-chat-id', default=os.getenv('YOUTUBE_LIVE_CHAT_ID',''))
    ap.add_argument('--video-id', default=os.getenv('YOUTUBE_VIDEO_ID',''))
    ap.add_argument('--poll-fallback', type=float, default=3.0)
    ap.add_argument('--max-messages', type=int, default=200)
    a = ap.parse_args()
    if not a.api_key:
        raise SystemExit('Set YOUTUBE_API_KEY or pass --api-key')
    chat_id = a.live_chat_id
    if not chat_id:
        if not a.video_id:
            raise SystemExit('Set YOUTUBE_LIVE_CHAT_ID or YOUTUBE_VIDEO_ID')
        chat_id = resolve_live_chat_id(a.api_key, a.video_id)
        print(f'resolved liveChatId={chat_id}', file=sys.stderr, flush=True)

    page = None
    seen = set()
    while True:
        try:
            data = get_json('/liveChat/messages', {
                'part': 'snippet,authorDetails',
                'liveChatId': chat_id,
                'maxResults': 200,
                'pageToken': page,
                'key': a.api_key,
            })
            for item in data.get('items', []):
                mid = item.get('id')
                if mid and mid in seen:
                    continue
                if mid:
                    seen.add(mid)
                    if len(seen) > 5000:
                        seen = set(list(seen)[-2500:])
                author = item.get('authorDetails', {}).get('displayName', 'chat')
                msg = item.get('snippet', {}).get('displayMessage', '')
                msg = msg.replace('\n', ' ').replace('\r', ' ').replace('\t', ' ').strip()
                if msg:
                    sys.stdout.write(f'{author}\t{msg}\n')
                    sys.stdout.flush()
            page = data.get('nextPageToken', page)
            wait = float(data.get('pollingIntervalMillis', a.poll_fallback*1000)) / 1000.0
        except KeyboardInterrupt:
            break
        except Exception as e:
            print(f'youtube_chat error: {e}', file=sys.stderr, flush=True)
            wait = a.poll_fallback
        time.sleep(max(1.0, wait))

if __name__ == '__main__':
    main()
