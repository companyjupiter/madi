#!/usr/bin/env python3
"""Check review listening, flagged words, spacing and navigation (pinned from the retired Swift app)."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import random
import subprocess
import uuid

from pinned_reference import check

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'out/review-parity'
REFERENCE = ROOT / 'design/parity/review-reference.json'

def encoded(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':')).encode('utf-8')

def cases():
    rng = random.Random(2026110517)
    texts = ['', ' ', '\t', '\n', '\u200b', '\u00a0', ' word ', '검토', 'cafe\u0301', ',', '.', '!', '?', '…', '!\ufe0f', ',\u0301', '🙂', '👩\u200d💻', '\t\nword\n\t']
    controllers = []
    for case in range(800):
        versions = []
        for v in range(3):
            lines = []
            for li in range(rng.randrange(4)):
                words = [dict(text=rng.choice(texts), conf=rng.choice([0, .35, .549999999999, .55, .550000000001, .8, .9, 1]), t0=li*5 + wi*.25, t1=li*5+wi*.25+rng.choice([0,.125,.25])) for wi in range(rng.randrange(7))]
                lines.append(dict(id=str(uuid.UUID(int=li+1)), words=words))
            versions.append(dict(lines=lines, threshold=[.55,.9,.35][v]))
        # Explicit empty-leading-word and strict threshold cases complement random traces.
        if case < len(texts):
            versions[0]['lines'] = [dict(id=str(uuid.UUID(int=1)), words=[dict(text='',conf=.4,t0=0,t1=.25),dict(text=texts[case],conf=.55,t0=.25,t1=.5),dict(text='last',conf=.4,t0=.5,t1=.75)])]
        actions = [dict(type='toggle',canPlay=True),dict(type='refresh',version=0),dict(type='toggle',canPlay=False),dict(type='toggle',canPlay=True)]
        for _ in range(26):
            kind = rng.choice(['refresh','toggle','advance','advance','stop','jump'])
            action = dict(type=kind)
            if kind == 'refresh': action['version'] = rng.randrange(3)
            if kind == 'toggle': action['canPlay'] = rng.choice([True,False])
            if kind == 'jump': action['delta'] = rng.choice([-11,-2,-1,0,1,2,11])
            actions.append(action)
        controllers.append(dict(versions=versions,actions=actions))
    navigation=[]
    for i in range(400):
        count=i%12
        words=[dict(lineId=str(uuid.UUID(int=j//3+1)),wordIndex=j%3,text=f'word {j} 검토') for j in range(count)]
        index=None if not count or i%17==0 else rng.randrange(count)
        navigation.append(dict(words=words,index=index,delta=rng.choice([-13,-1,0,1,13]),draft=rng.choice(['edited','', '  ', '다음'])) )
    return dict(controllers=controllers,navigation=navigation)

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--write-reference',action='store_true')
    a=p.parse_args()
    OUT.mkdir(parents=True,exist_ok=True)
    data=cases();payload=encoded(data);(OUT/'corpus.json').write_bytes(payload)
    subprocess.run(['cargo','build','--locked','-p','madi-core','--example','review_oracle'],cwd=ROOT,check=True)
    binary=ROOT/'target/debug/examples'/('review_oracle.exe' if os.name=='nt' else 'review_oracle')
    actual=dict(native=json.loads(subprocess.check_output([str(binary)],input=payload)),navigation=json.loads(subprocess.check_output(['node','tests/parity/review_frontend_oracle.mjs'],cwd=ROOT,input=payload)))
    (OUT/'rust-and-frontend.json').write_bytes(encoded(actual))
    report=dict(controllerCases=len(data['controllers']),transitions=sum(len(c['actions']) for c in data['controllers']),navigationCases=len(data['navigation']),corpusSHA256=hashlib.sha256(payload).hexdigest(),resultSHA256=hashlib.sha256(encoded(actual)).hexdigest())
    (OUT/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    check(report,REFERENCE,a.write_reference)
    print(json.dumps(report,indent=2))

if __name__=='__main__':main()
