#!/usr/bin/env python3
"""Check caption projection against results pinned from the retired Swift app.

Language, caption, status, speaker label and meter. Which translation wins when several
are left and none is selected is not compared, and neither is window geometry.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import random
import subprocess
from pinned_reference import check

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'out/caption-parity'
REFERENCE = ROOT / 'design/parity/caption-reference.json'

def encoded(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':')).encode('utf-8')

def cases():
    rng = random.Random(2026110511)
    rows = []
    targets = [[], ['Korean'], ['English', 'Korean'], ['Korean', 'Japanese'],
               ['Japanese', 'Chinese', 'English', 'Korean']]
    texts = ['', 'source', '새로 인식한 문장', 'before\nnext', 'cafe\u0301', '  ']
    for i in range(1500):
        settings = dict(staffFontSize=26, patientFontSize=46, panelWidth=760,
                        minScaleFactor=0.9, patientPanelEnabled=False,
                        patientScreenIndex=None, patientLangOverride=rng.choice([None, '', 'Japanese', 'English', 'French']))
        row = dict(audience=['staff', 'patient'][i % 2], targets=targets[i % len(targets)],
                   settings=settings, uiLanguage=['ko', 'en', 'ja'][i % 3],
                   partial=rng.choice(texts), source=rng.choice(texts), names=rng.choice([{}, {'7': ''}, {'7': '이름'}, {'3': '다른 화자'}]),
                   numbers=rng.choice([{}, {'7': 2}]), level=rng.choice([0, .19999999, .2, .20000001, .6, 1]),
                   lines=[])
        ordered = sorted(row['targets'])
        lang = (settings['patientLangOverride'] if settings['patientLangOverride'] is not None else next((t for t in ordered if t != 'Korean'), ordered[0] if ordered else None)) if row['audience'] == 'patient' else (ordered[0] if ordered else None)
        # Several fallback values have no defined winner. Cover zero/single
        # fallback values and multi-language dictionaries with a selected key.
        values = [{}, {'Korean': '번역'}, {'English': ''}]
        if lang is not None:
            values += [{lang: '선택 번역', 'other': '다른 번역'}, {lang: '', 'other': '다른 번역'}]
        row['interim'] = rng.choice(values)
        for j in range(rng.randrange(5)):
            row['lines'].append(dict(text=f'committed {j}', end=j * rng.choice([10, 299, 300, 301]),
                                     speaker=rng.choice([7, 255, -1]), margin=rng.choice([.34, .35, 1]),
                                     translations=rng.choice(values)))
        rows.append(row)
    return rows

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--write-reference', action='store_true')
    a = p.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    payload = encoded(cases()); (OUT/'cases.json').write_bytes(payload)
    subprocess.run([os.environ.get('CARGO', 'cargo'), 'build', '--locked', '-p', 'madi-core', '--example', 'caption_oracle'], cwd=ROOT, check=True)
    binary = ROOT/'target/debug/examples'/('caption_oracle.exe' if os.name == 'nt' else 'caption_oracle')
    actual = json.loads(subprocess.check_output([str(binary)], input=payload))
    (OUT/'result.json').write_bytes(encoded(actual))
    report = dict(cases=len(actual), corpusSHA256=hashlib.sha256(payload).hexdigest(),
                  resultSHA256=hashlib.sha256(encoded(actual)).hexdigest())
    (OUT/'report.json').write_text(json.dumps(report, indent=2)+'\n', encoding='utf-8')
    check(report, REFERENCE, a.write_reference)
    print(json.dumps(report, indent=2))

if __name__ == '__main__':
    main()
