#!/usr/bin/env python3
"""Check live-preview scheduling, text policy and typewriter frames against results pinned from the retired Swift app."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import random
import re
import subprocess

from pinned_reference import check

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'out/preview-parity'
REFERENCE = ROOT / 'design/parity/preview-reference.json'
TYPEWRITER = ROOT / 'apps/desktop/src/useShownInterim.ts'


def encoded(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':')).encode()


def cases():
    values = ['', 'hello world', '별이 파편이 사방', '별 파편이 사방으로', 'Hello, world!',
              '日本語の字幕。', 'café', 'cafe\u0301', '한글', '한글', '👩🏽‍💻 family 👨‍👩‍👧‍👦',
              'a  b c', ' a\tb\nc ', '\u200bhello\u200b', 'a \u0301b c', '  ', '?! …', 'İ ΣΟΣ']
    result = []
    rng = random.Random(51322)
    for _ in range(350):
        text, gate, forced = rng.choices(values, k=3)
        result.append(dict(kind='trim', committed=rng.choices(values, k=rng.randrange(4)),
                           gate=gate, words=rng.choices(values+['.', ',', '!', '?', '…'], k=rng.randrange(6)),
                           forced=forced, text=text, count=rng.randrange(6)))
    for n in (0, 1, 511, 512, 513):
        for unit in ('한', '👩🏽‍💻', 'e\u0301'):
            result.append(dict(kind='trim', committed=[], gate='', words=[unit*n], forced='', text=unit*n, count=0))
    for fast in (True, False):
        for stall in (0, 1, 3, 5):
            sequences = [
                ['Hello. today is cloud', 'hello today is clear', 'new one', 'new two', 'new three four five', None, 'reset window'],
                ['café 한글', 'cafe\u0301 한글 more', 'café 한글 more tail', '', None, ''],
            ] + [rng.choices(values, k=20) for _ in range(25)]
            result += [dict(kind='gate', maxStall=stall, fastFirst=fast, sequence=sequence) for sequence in sequences]
    feed = lambda n: dict(op='feed', id=str(n), offset=n/2)
    event = lambda name, text='': dict(op='event', event=name, text=text)
    start = dict(op='start'); stop = dict(op='stop')
    operations = [feed(0), start, dict(op='admit', value=False), feed(1), feed(2),
                  dict(op='admit', value=True), feed(3), feed(4), event('begin'), event('word',' forced '),
                  event('word','0'), event('word','tail'), event('partial'), event('segment'), event('end'),
                  event('begin'), event('word','next'), event('end'), stop, feed(5), event('flush'), start, feed(6)]
    result.append(dict(kind='scheduler', operations=operations))
    options = [start, stop, dict(op='admit', value=False), dict(op='admit', value=True),
               event('begin'), event('end'), event('partial'), event('word',' 한글 '), event('word','!'), event('segment'), event('flush')]
    for _ in range(35):
        result.append(dict(kind='scheduler', operations=[rng.choice(options+[feed(i)]) for i in range(60)]))
    dedupes = [
        ('The thing that I think will save', 'will save us as a world'),
        ('goes the wrong way and', 'goes the wrong way. A lot of mistakes.'),
        ("Where's your ring? They didn't give you. They didn't yet. No, I'm going to.", "But it is so great. Where's your ring? They didn't give you... They didn't yet. No, I'm gonna"),
        ('I think that is right, and we should move on. Let me explain the plan.', 'I think that we should try again'),
    ] + [(rng.choice(values), rng.choice(values)) for _ in range(250)]
    result += [dict(kind='dedupe', tail=tail, hypothesis=hypothesis, minAnchor=anchor) for tail, hypothesis in dedupes for anchor in (1,3,6)]
    for n in (1,2,3,40,41,120,121,512):
        for unit in ('한', '👩🏽‍💻', 'e\u0301'):
            result.append(dict(kind='typing', shown='', target=unit*n))
    result += [dict(kind='typing', shown=a, target=b) for a,b in [('', ''), ('abc',''), ('abc','ab'), ('abc','abd'), ('cafe\u0301','café'), ('café','cafe\u0301 next')]]
    return result


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--write-reference',action='store_true')
    args=parser.parse_args()
    OUT.mkdir(parents=True,exist_ok=True)
    payload=encoded(cases())
    (OUT/'cases.json').write_bytes(payload)
    subprocess.run([os.environ.get('CARGO','cargo'),'build','--locked','-p','madi-core','--example','preview_oracle'],cwd=ROOT,check=True)
    exe=ROOT/'target/debug/examples'/('preview_oracle.exe' if os.name=='nt' else 'preview_oracle')
    rust=json.loads(subprocess.check_output([str(exe)],input=payload))
    frontend=json.loads(subprocess.check_output(['node',str(ROOT/'tests/parity/preview_frontend_oracle.mjs')],input=payload))
    actual=[a if c['kind'] in ('trim','gate','scheduler') else b for c,a,b in zip(cases(),rust,frontend,strict=True)]
    (OUT/'result.json').write_bytes(encoded(actual))
    tick=re.search(r'setTimeout\(step, (\d+)\)',TYPEWRITER.read_text(encoding='utf-8'))
    report=dict(cases=len(actual),corpusSHA256=hashlib.sha256(payload).hexdigest(),resultSHA256=hashlib.sha256(encoded(actual)).hexdigest(),typewriterTickMilliseconds=int(tick[1]))
    (OUT/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    check(report,REFERENCE,args.write_reference)
    print(json.dumps(report,indent=2))


if __name__=='__main__':main()
