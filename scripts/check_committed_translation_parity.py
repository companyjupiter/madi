#!/usr/bin/env python3
"""Check fragment grouping, sentence boundaries and language routing against results pinned from the retired Swift app."""
import argparse
import hashlib
import json
import os
import random
import subprocess
from pathlib import Path
from pinned_reference import check

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'out/committed-translation-parity'
REFERENCE = ROOT / 'design/parity/committed-translation-reference.json'

def encoded(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':')).encode('utf-8')

def cases():
    rng = random.Random(2026110504)
    texts = ['', ' ', '\n', '\r\n', 'one', 'one two.', 'one two three.', 'one two three', 'a\tb\tc', 'a\r\nb c',
             'go.\n', 'go.\u200b', 'go.\u0301', '한글 English', '漢한', '漢漢한', '漢字かな', '1234', 'café', 'cafe\u0301',
             'a' * 219, 'a' * 220, 'a' * 221, '👩🏽\u200d💻' * 220, '말。', '말！', '말？', '말…']
    rows = []
    for i in range(360):
        lines = []
        end = 0.0
        for index in range(rng.randrange(0, 45)):
            start = end + rng.choice([-1, 0, 2.999999999, 3, 3.000000001, 4])
            end = start + rng.choice([0, 0.5, 2])
            lines.append(dict(id=f'00000000-0000-0000-0000-{index:012x}', speaker=rng.choice([0, 1, 2, 255]), text=rng.choice(texts), start=start, end=end, undecided=rng.choice([True, False])))
        rows.append(dict(text=texts[i % len(texts)], maxWords=rng.choice([0, 1, 2, 3]), softMaxWords=rng.choice([1, 3, 5]), lines=lines, maxGap=rng.choice([-1, 0, 3, 5]), deferTrailing=bool(i % 2)))
    return rows

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--write-reference', action='store_true')
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    corpus = cases()
    payload = encoded(corpus)
    (OUT / 'cases.json').write_bytes(payload)
    subprocess.run([os.environ.get('CARGO', 'cargo'), 'build', '--locked', '-p', 'madi-core', '--example', 'committed_translation_oracle'], cwd=ROOT, check=True)
    binary = ROOT / 'target/debug/examples' / ('committed_translation_oracle.exe' if os.name == 'nt' else 'committed_translation_oracle')
    actual = json.loads(subprocess.check_output([str(binary)], input=payload))
    (OUT / 'result.json').write_bytes(encoded(actual))
    report = dict(cases=len(corpus), lines=sum(len(c['lines']) for c in corpus), corpusSHA256=hashlib.sha256(payload).hexdigest(), resultSHA256=hashlib.sha256(encoded(actual)).hexdigest())
    (OUT / 'report.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    check(report, REFERENCE, args.write_reference)
    print(json.dumps(report, indent=2))

if __name__ == '__main__':
    main()
