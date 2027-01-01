#!/usr/bin/env python3
"""Check first-run cancel/retry/continue visibility against results pinned from the retired Swift app.

Every required/translation model state; no UI rendering or network execution.
"""
import argparse
import hashlib
import itertools
import json
import os
from pathlib import Path
import subprocess

from pinned_reference import check

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'out/model-gate-parity'
REFERENCE = ROOT / 'design/parity/model-gate-reference.json'

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--write-reference', action='store_true')
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    subprocess.run(['cargo', 'build', '--locked', '-p', 'madi-platform', '--example', 'model_gate_oracle'], cwd=ROOT, check=True)
    cases = [dict(required=required, translation=translation, choice=choice, engine=engine)
             for required, translation, choice, engine in itertools.product(
                 ('idle', 'checking', 'downloading', 'verifying', 'ready', 'cancelled', 'failed'),
                 ('idle', 'downloading', 'verifying', 'ready', 'failed'),
                 (None, 'transcriptionOnly', 'recommended'), (False, True))]
    payload = json.dumps(cases, sort_keys=True).encode()
    suffix = '.exe' if os.name == 'nt' else ''
    rust = json.loads(subprocess.check_output([str(ROOT / 'target/debug/examples' / ('model_gate_oracle' + suffix))], input=payload))
    report = dict(cases=len(cases), corpusSHA256=hashlib.sha256(payload).hexdigest(),
                  resultSHA256=hashlib.sha256(json.dumps(rust, sort_keys=True).encode()).hexdigest())
    (OUT / 'report.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    check(report, REFERENCE, args.write_reference)
    print(json.dumps(report, indent=2))

if __name__ == '__main__':
    main()
