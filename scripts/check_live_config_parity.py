#!/usr/bin/env python3
"""Check live launch and capture settings against results pinned from the retired Swift app.

Launch options, language candidates, multi-target window and preview settings; no engine
and no capture hardware. `hearAhead` came later and is checked on its own.
"""
import argparse
import hashlib
import itertools
import json
import os
from pathlib import Path
import subprocess
from check_asr_config_parity import KEYS
from pinned_reference import check

ROOT=Path(__file__).resolve().parents[1]
OUT=ROOT/'out/live-config-parity'
REFERENCE=ROOT/'design/parity/live-config-reference.json'


def encoded(value):
    return json.dumps(value,ensure_ascii=False,sort_keys=True,separators=(',',':')).encode()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--write-reference',action='store_true')
    args=parser.parse_args()
    OUT.mkdir(parents=True,exist_ok=True)
    cases=[]
    targets=[[],['Korean'],['English'],['Korean','Japanese'],['English','Japanese'],['Korean','English','Japanese'],['English','Chinese','Japanese','Korean'],['Other','Korean']]
    for i,(speaker,language,target,memory,window,preview) in enumerate(itertools.product((0,2,3,4,5),(None,'English','Chinese','Korean','Japanese'),targets,(24*(1<<30)-1,24*(1<<30)),(5,7,10),(True,False))):
        cases.append(dict(speakerCount=speaker,inputLanguage=language,restoredLanguage=None,targets=target,physicalMemory=memory,window=window,preview=preview,source=('mic','system','both')[i%3],diarize=i%4<2,osd=i%2==0,biasTerms=[] if i%3==0 else ['마디','Rust/Tauri','two words','line\nbreak']))
    for language in (None,'English'):
        for token in (50265,50264,99999): cases.append(dict(cases[0],inputLanguage=language,restoredLanguage=token,targets=['Korean','Japanese']))
    payload=encoded(cases)
    subprocess.run([os.environ.get('CARGO','cargo'),'build','--locked','-p','madi-platform','--example','live_config_oracle'],cwd=ROOT,check=True)
    binary=ROOT/'target/debug/examples'/('live_config_oracle.exe' if os.name=='nt' else 'live_config_oracle')
    env={k:v for k,v in os.environ.items() if k not in KEYS}
    result=json.loads(subprocess.check_output([str(binary)],input=payload,env=env))
    # A slow Windows engine works out the speakers early. The pinned results have no such setting.
    for case,actual in zip(cases,result,strict=True):
        assert actual['capture'].pop('hearAhead')==(os.name=='nt' and case['diarize']),'hearAhead is for Windows with speakers on'
    (OUT/'result.json').write_bytes(encoded(result))
    report=dict(cases=len(cases),corpusSHA256=hashlib.sha256(payload).hexdigest(),resultSHA256=hashlib.sha256(encoded(result)).hexdigest())
    (OUT/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    check(report,REFERENCE,args.write_reference)
    print(json.dumps(report,indent=2))


if __name__=='__main__': main()
