#!/usr/bin/env python3
"""Read-only official protocol probe. Never reads auth files or prints credentials."""
import argparse
import datetime as dt
import json
import os
import selectors
import shutil
import subprocess
import time

parser = argparse.ArgumentParser()
parser.add_argument('--proxy', action='store_true', help='probe existing daemon instead of an owned stdio server')
args = parser.parse_args()
cli = os.environ.get('CODEX_USAGE_CLI') or shutil.which('codex')
if not cli:
    raise SystemExit('Codex CLI not found')
command = [cli, 'app-server', 'proxy'] if args.proxy else [cli, '-c', 'analytics.enabled=false', 'app-server', '--stdio']
process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
selector = selectors.DefaultSelector()
selector.register(process.stdout, selectors.EVENT_READ)

def send(message):
    process.stdin.write((json.dumps(message) + '\n').encode())
    process.stdin.flush()

def local_date(seconds):
    return dt.datetime.fromtimestamp(seconds).astimezone().isoformat() if seconds is not None else None

send({'id': 1, 'method': 'initialize', 'params': {'clientInfo': {'name': 'codex_usage_probe', 'version': '1.0.0'}, 'capabilities': {'experimentalApi': True}}})
pending = {2, 3}
buffer = b''
try:
    deadline = time.monotonic() + 25
    while pending and time.monotonic() < deadline:
        for key, _ in selector.select(1):
            chunk = os.read(key.fileobj.fileno(), 262144)
            if not chunk:
                raise SystemExit('app-server disconnected')
            buffer += chunk
            while b'\n' in buffer:
                line, buffer = buffer.split(b'\n', 1)
                message = json.loads(line)
                if message.get('id') == 1:
                    if 'error' in message:
                        raise SystemExit(str(message['error']))
                    send({'method': 'initialized'})
                    send({'id': 2, 'method': 'account/rateLimits/read', 'params': {}})
                    send({'id': 3, 'method': 'account/usage/read', 'params': {}})
                elif message.get('id') in pending:
                    pending.discard(message['id'])
                    if 'error' in message:
                        print(json.dumps({'methodId': message['id'], 'error': message['error']}, ensure_ascii=False))
                        continue
                    result = message.get('result', {})
                    if message['id'] == 2:
                        buckets = result.get('rateLimitsByLimitId') or {'codex': result.get('rateLimits', {})}
                        windows = []
                        for bucket_id, bucket in buckets.items():
                            for key in ['primary', 'secondary']:
                                window = bucket.get(key)
                                if window:
                                    windows.append({'bucket': bucket_id, 'window': key, 'remainingPercent': 100-window['usedPercent'], 'durationMinutes': window.get('windowDurationMins'), 'resetsAtLocal': local_date(window.get('resetsAt'))})
                        resets = result.get('rateLimitResetCredits')
                        print(json.dumps({'observedLocallyAt': dt.datetime.now().astimezone().isoformat(), 'accountIdAvailable': bool(result.get('accountId')), 'windows': windows, 'availableResetCount': resets.get('availableCount') if resets else None, 'resetDetails': [{'status': c['status'], 'expiresAtLocal': local_date(c.get('expiresAt'))} for c in (resets.get('credits') or [])] if resets else None}, ensure_ascii=False, indent=2))
                    else:
                        buckets = result.get('dailyUsageBuckets') or []
                        print(json.dumps({'dailyBucketCount': len(buckets), 'latestDailyBucket': buckets[-1] if buckets else None, 'dateTimezone': 'not specified by protocol'}, ensure_ascii=False, indent=2))
    if pending:
        raise SystemExit('Protocol timeout; no assumption that other clients broadcast to this connection')
finally:
    process.terminate()
    try:
        process.wait(timeout=3)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()
