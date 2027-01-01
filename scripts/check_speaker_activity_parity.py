#!/usr/bin/env python3
"""Check speaker shares and the speech graph (pinned from the retired Swift app)."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import random
import subprocess

from pinned_reference import check

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'out/speaker-activity-parity'
REFERENCE = ROOT / 'design/parity/speaker-activity-reference.json'


def encoded(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':')).encode('utf-8')


def line(speaker, start, end, words=(), overlap=()):
    return dict(speaker=speaker, start=start, end=end, words=list(words), overlapSpeakers=list(overlap))


def cases():
    rng = random.Random(2026122717)
    result = [
        dict(lines=[], buckets=64, spanEnd=None),
        dict(lines=[], buckets=64, spanEnd=12.0),
        dict(lines=[line(0, 0, 0)], buckets=64, spanEnd=None),
        dict(lines=[line(0, 5, 5, [5])], buckets=64, spanEnd=None),
        dict(lines=[line(0, 5, 5, [5])], buckets=64, spanEnd=9.0),
        dict(lines=[line(0, 4, 3, [4])], buckets=64, spanEnd=None),
        dict(lines=[line(0, 0, 10, range(10))], buckets=0, spanEnd=None),
        dict(lines=[line(255, 1, 2, [1.5]), line(0, 30, 31, [30.5])], buckets=1, spanEnd=60.0),
        # Equal talk time: the lower speaker number comes first.
        dict(lines=[line(3, 0, 2, [0, 1]), line(1, 2, 4, [2, 3])], buckets=30, spanEnd=None),
    ]
    for case in range(600):
        speakers = [rng.choice([0, 1, 2, 3, 4, 5, 9, 17, 255]) for _ in range(rng.randrange(1, 7))]
        cursor, before, lines = rng.uniform(0, 40), 0.0, []
        for _ in range(rng.randrange(1, 90)):
            # At most two lines overlap. Three voices filling one bucket would
            # tie, and which of them is dropped is not pinned.
            start = max(before, cursor + rng.choice([-.6, 0, .2, 1.9, 2.0, 2.1, 25]) * rng.random())
            end = start + rng.uniform(.05, 14)
            words = sorted(rng.uniform(start, end) for _ in range(rng.randrange(28)))
            lines.append(line(rng.choice(speakers), start, end, words, rng.sample(range(5), rng.choice([0, 0, 0, 1, 2]))))
            before, cursor = cursor, max(cursor, end)
        end = None if case % 3 == 0 else float(math.floor(cursor + rng.choice([-5, 0, 3, 90])))
        result.append(dict(lines=lines, buckets=rng.choice([64, 64, 64, 30, 8, 1]), spanEnd=end))
    return result


def canonical(results):
    """Round to nine places and order equal times by speaker number."""
    def ordered(rows, key):
        rows = [{name: value if name == 'speaker' else round(float(value), 9) + 0.0 for name, value in row.items()} for row in rows]
        return sorted(rows, key=lambda row: (-row[key], row['speaker']))
    return [dict(shares=ordered(r['shares'], 'seconds'), energy=dict(
        values=[round(float(v), 9) + 0.0 for v in r['energy']['values']],
        speakerMix=[ordered(m, 'share') for m in r['energy']['speakerMix']],
        spanStart=round(float(r['energy']['spanStart']), 9), spanEnd=round(float(r['energy']['spanEnd']), 9))) for r in results]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--write-reference', action='store_true')
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    corpus = cases()
    payload = encoded(corpus)
    (OUT / 'corpus.json').write_bytes(payload)
    subprocess.run(['cargo', 'build', '--locked', '-p', 'madi-core', '--example', 'speaker_activity_oracle'], cwd=ROOT, check=True)
    binary = ROOT / 'target/debug/examples' / ('speaker_activity_oracle.exe' if os.name == 'nt' else 'speaker_activity_oracle')
    raw = json.loads(subprocess.check_output([str(binary)], input=payload))
    actual = canonical(raw)
    (OUT / 'rust.json').write_bytes(encoded(actual))
    # The result must already be in the canonical order.
    for index, result in enumerate(raw):
        order = [[s['speaker'] for s in rows] for rows in [result['shares'], *result['energy']['speakerMix']]]
        expected = [[s['speaker'] for s in rows] for rows in [actual[index]['shares'], *actual[index]['energy']['speakerMix']]]
        assert order == expected, index
    report = dict(cases=len(corpus), lines=sum(len(c['lines']) for c in corpus),
                  corpusSHA256=hashlib.sha256(payload).hexdigest(), resultSHA256=hashlib.sha256(encoded(actual)).hexdigest())
    (OUT / 'report.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    check(report, REFERENCE, args.write_reference)
    print(json.dumps(report, indent=2))


if __name__ == '__main__':
    main()
