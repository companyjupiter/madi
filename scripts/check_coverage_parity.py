#!/usr/bin/env python3
"""Check W1 coverage decisions against results pinned from the retired Swift app.

Queue, one-retry decisions, gaps and counters; timestamps and turnaround are not compared.
"""
import argparse,hashlib,json,os,random,subprocess
from pathlib import Path
from pinned_reference import check
ROOT=Path(__file__).resolve().parents[1]
OUT=ROOT/'out/coverage-parity'
REFERENCE=ROOT/'design/parity/coverage-reference.json'
def encoded(v):return json.dumps(v,sort_keys=True,separators=(',',':'),ensure_ascii=False).encode('utf-8')
def cases():
 rng=random.Random(2026110531);result=[]
 for case in range(500):
  actions=[dict(type='feed',offset=0,audio='first.wav',hadSpeech=True),dict(type='previewWord'),dict(type='segmentEnd')]
  if case%2:actions.append(dict(type='word'))
  actions.append(dict(type='segmentEnd'))
  for i in range(40):
   kind=rng.choice(['feed','feed','word','word','previewWord','segmentEnd','segmentEnd','segmentEnd','retire','reset'])
   a=dict(type=kind)
   if kind=='feed':a.update(offset=rng.choice([0,.25,1.5,60.1,3601.8]),audio=f'clip-{i}.wav',hadSpeech=rng.choice([True,True,False]))
   actions.append(a)
  result.append(actions)
 return result
def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--write-reference',action='store_true');a=p.parse_args()
 OUT.mkdir(parents=True,exist_ok=True);data=cases();payload=encoded(data);(OUT/'corpus.json').write_bytes(payload)
 subprocess.run(['cargo','build','--locked','-p','madi-core','--example','coverage_oracle'],cwd=ROOT,check=True)
 exe=ROOT/'target/debug/examples'/('coverage_oracle.exe' if os.name=='nt' else 'coverage_oracle')
 got=json.loads(subprocess.check_output([str(exe)],input=payload));(OUT/'result.json').write_bytes(encoded(got))
 report=dict(cases=len(data),transitions=sum(map(len,data)),corpusSHA256=hashlib.sha256(payload).hexdigest(),resultSHA256=hashlib.sha256(encoded(got)).hexdigest())
 (OUT/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
 check(report,REFERENCE,a.write_reference);print(json.dumps(report,indent=2))
if __name__=='__main__':main()
