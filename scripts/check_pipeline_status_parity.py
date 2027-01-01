#!/usr/bin/env python3
"""Check pipeline priority and localized transcript status against results pinned from the retired Swift app.

Pipeline state, warning, gap times and activity text; no UI or timer scheduling.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import random
import subprocess

from pinned_reference import check

ROOT=Path(__file__).resolve().parents[1]
OUT=ROOT/'out/pipeline-status-parity'
REFERENCE=ROOT/'design/parity/pipeline-status-reference.json'
def encode(v):return json.dumps(v,sort_keys=True,separators=(',',':'),ensure_ascii=False).encode('utf-8')
def cases():
    rng=random.Random(2026110508)
    phases=['idle','countingDown','engineStarting','ready','recording','paused','processing','flushing','done','error']
    results=[]
    for i in range(1000):
        kind=phases[i%len(phases)]
        phase=dict(kind=kind)
        if kind=='error':phase['message']='오류 · failure'
        if kind=='countingDown':phase['remaining']=3
        s=dict(phase=phase,languageCorrectionsPending=rng.choice([0,0,0,0,2]),reconciling=rng.random()<.15,chunksDone=rng.choice([0,1,2,3,11]),chunksTotal=rng.choice([0,3,7,12]),translateBacklog=rng.choice([0,0,0,4]),translateQueuedLines=rng.choice([0,0,0,1,2,7]),translateQueueDepth=rng.choice([0,0,0,1,2,12]),micSilent=rng.choice([False,False,True]),segmentsInFlight=rng.choice([0,0,1,4]),backfillRemaining=rng.choice([0,0,1,6]),captureEndedReason=rng.choice([None,None,'','capture ended']),coverageGaps=rng.choice([[],[],[0.9,59.9,60.1],[93.9,9.2,3661.9,9.2]]),hangRecoveries=rng.choice([0,0,1,7]))
        if i<40:
            for key in ['languageCorrectionsPending','translateBacklog','translateQueuedLines','translateQueueDepth','backfillRemaining']:s[key]=0
            s['reconciling']=False;s['micSilent']=False
            if i>=10:s['translateQueueDepth']=1
            if i>=20:s['translateBacklog']=4
            if i>=30:s['languageCorrectionsPending']=2
        results.extend(dict(signals=s,language=lang) for lang in ['ko','en','ja'])
    return results
def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--write-reference',action='store_true');a=p.parse_args()
    OUT.mkdir(parents=True,exist_ok=True)
    corpus=cases();payload=encode(corpus);(OUT/'corpus.json').write_bytes(payload)
    subprocess.run(['cargo','build','--locked','-p','madi-core','--example','pipeline_status_oracle'],cwd=ROOT,check=True)
    exe=ROOT/'target/debug/examples'/('pipeline_status_oracle.exe' if os.name=='nt' else 'pipeline_status_oracle')
    got=json.loads(subprocess.check_output([str(exe)],input=payload));(OUT/'result.json').write_bytes(encode(got))
    report=dict(cases=len(corpus),pipelineKinds=sorted(set(v['pipeline']['kind'] for v in got)),languages=['ko','en','ja'],corpusSHA256=hashlib.sha256(payload).hexdigest(),resultSHA256=hashlib.sha256(encode(got)).hexdigest())
    (OUT/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    check(report,REFERENCE,a.write_reference);print(json.dumps(report,indent=2))
if __name__=='__main__':main()
