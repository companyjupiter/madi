#!/usr/bin/env python3
"""Check W2 restart and retained-queue behavior against results pinned from the retired Swift app.

Queue timestamps, retry flags, word counter, recovery count, namespace-break
signal and ordered feeds on an injected clock; no process or scheduling.
"""
import argparse
import hashlib
import json
import os
import random
import subprocess
from pathlib import Path

from pinned_reference import check

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'out/hang-watchdog-parity'
REFERENCE = ROOT / 'design/parity/hang-watchdog-reference.json'


def encoded(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':'), ensure_ascii=False).encode('utf-8')


def cases():
    rng = random.Random(2026110542)
    result = []
    for case in range(600):
        now = 0.0
        actions = []
        for i in range(60):
            now += rng.choice([-10, 0, .1, 5, 44.9, 45, 45.1, 90])
            kind = rng.choice(['feed', 'feed', 'activity', 'word', 'end', 'tick', 'tick', 'tick', 'retire', 'reset'])
            action = dict(type=kind, now=now)
            if kind == 'feed':
                action.update(offset=i / 4, audio=f'{case}-{i}.wav', speech=rng.choice([True, False]))
            if kind == 'tick':
                action.update(phase=rng.choice(['recording', 'recording', 'paused', 'flushing', 'done', 'idle']), replace=rng.choice([True, True, False]))
            actions.append(action)
        result.append(actions)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--write-reference', action='store_true')
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    data = cases()
    payload = encoded(data)
    (OUT / 'corpus.json').write_bytes(payload)
    subprocess.run(['cargo', 'build', '--locked', '-p', 'madi-core', '--example', 'hang_watchdog_oracle'], cwd=ROOT, check=True)
    exe = ROOT / 'target/debug/examples' / ('hang_watchdog_oracle.exe' if os.name == 'nt' else 'hang_watchdog_oracle')
    result = json.loads(subprocess.check_output([str(exe)], input=payload))
    (OUT / 'result.json').write_bytes(encoded(result))
    report = dict(cases=len(data), transitions=sum(map(len, data)), corpusSHA256=hashlib.sha256(payload).hexdigest(), resultSHA256=hashlib.sha256(encoded(result)).hexdigest())
    (OUT / 'report.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    check(report, REFERENCE, args.write_reference)
    print(json.dumps(report, indent=2))


if __name__ == '__main__':
    main()
