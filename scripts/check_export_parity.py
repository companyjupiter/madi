#!/usr/bin/env python3
"""Check SRT/VTT cues and complete editor-aware JSON against results pinned from the retired Swift app.

Exact SRT/VTT UTF-8, cue float bits/text and complete JSON data including editor analysis,
plus, on macOS, the exact JSON file bytes wherever the speaker order is defined. Other
systems lay the same JSON out differently.
"""
import argparse
import copy
import hashlib
import itertools
import json
import os
from pathlib import Path
import platform
import random
import subprocess
import uuid
from check_archive_parity import corpus as archive_corpus,word,line
from pinned_reference import check

ROOT=Path(__file__).resolve().parents[1];OUT=ROOT/'out/export-parity';REFERENCE=ROOT/'design/parity/export-reference.json'
FORMAT_REFERENCE=ROOT/'design/parity/export-format-reference.json'

def corpus():
    cases,fixture_words=archive_corpus()
    def case(name,lines,settings=None,spec=None):
        for index,value in enumerate(lines):value['id']=str(uuid.UUID(int=index+1))
        cases.append(dict(name=name,lines=lines,names={'0':'Ada','1':'이름'},settings=settings or {},spec=spec or {}))
    tokens=['Um,','UH…','음','으음','음음','어어','like','그','저','uh-huh','hmm','é','e\u0301','ΟΣ','ος','Σ','σ','',',','word','next','\u200b Um, \u200b',' \u0301mark','*\u0301','👩‍👩‍👧‍👦',' \t ','\r\n']
    rng=random.Random(2724)
    sample=[]
    for index in range(8):
        words=[word(text,rng.choice([.3,.8,.9,1]),index*30+j*.4) for j,text in enumerate(rng.choices(tokens,k=12))]
        sample.append(line(words,start=index*30,end=index*30+6,speaker=index%3))
    for values in itertools.product((False,True),repeat=6):
        settings=dict(zip(('enabled','fillers','silences','chapters','retakes','highlights'),values))
        case('toggles-'+str(values),copy.deepcopy(sample),settings)
    for width,rows,cps,duration,labelled in itertools.product((1,12,42),(0,1,2),(3,17),(.04,7),(None,False,True)):
        spec=dict(maxCharsPerLine=width,maxLines=rows,maxCPS=cps,maxDur=duration,speakerLabels=labelled)
        case('caption-'+str(spec),copy.deepcopy(sample[:3]),spec=spec)
    for edited in ('','edited source now',' \u0301alpha\t\u0301beta\r\ngamma','\u200bretained\u200b','👩‍👩‍👧‍👦 family .','a\nb\tc'):
        for start,end in ((-0.0,0),(-3,-1),(0,0),(2,1),(3,8),(59.999,60.001)):
            case('edited-'+repr(edited)+str((start,end)),[line([word('raw never returns')],start=start,end=end,editedText=edited)])
    repeated=['this','is','a','test']
    for confidence,threshold,min_tokens in itertools.product((.3,.9,1),(.5,.7,1),(0,3,5)):
        lines=[line([word(text,.9 if i==0 else confidence,start=i*4+j*.5) for j,text in enumerate(repeated)],start=i*4,end=i*4+3,editedText='overridden' if i==2 else None) for i in range(4)]
        case('retake-'+str((confidence,threshold,min_tokens)),lines,dict(retakeSim=threshold,retakeMinTokens=min_tokens))
    case('nullable-upgrade-settings',copy.deepcopy(sample),dict(enabled=None,fillers=None,silenceMinGap=None,hlMinWords=7))
    for index in range(90):
        lines=[];start=-.5
        for i in range(rng.randrange(1,15)):
            start+=rng.choice([0,.5,1,3,30]);words=[]
            for j,text in enumerate(rng.choices(tokens,k=rng.randrange(0,15))):words.append(word(text,rng.choice([0,.3,.55,.8,1]),start+j*.1))
            lines.append(line(words,start=start,end=start+rng.choice([0,1,2]),speaker=rng.choice([-1,0,1,2,255]),editedText=rng.choice([None,None,'edited text'])))
        case('random-'+str(index),lines,dict(silenceMinGap=rng.choice([0,.1,.6,1]),silencePad=rng.choice([0,.1,1]),chapterGap=rng.choice([0,2.5]),chapterMinLen=rng.choice([0,20]),hlMinPause=rng.choice([0,1,2])))
    return cases,fixture_words

def formatted(results):
    files=[]
    for result in results:
        durations=[speaker['talk_seconds'] for speaker in result['json']['speakers']]
        if len(set(durations))==len(durations):files.append(result['jsonUtf8'])
    return files

def canonical(results):
    # Speakers with equal durations have no defined order. Preserve descending
    # duration; only ties are canonicalized.
    for result in results:
        result.pop('jsonUtf8',None)
        result['json']['speakers'].sort(key=lambda s:(-s['talk_seconds'],s['speaker']))
    return results

def main():
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--write-reference',action='store_true');args=parser.parse_args()
    OUT.mkdir(parents=True,exist_ok=True)
    subprocess.run(['cargo','build','--locked','-p','madi-platform','--example','export_oracle'],cwd=ROOT,check=True)
    cases,fixture_words=corpus();payload=json.dumps(cases,ensure_ascii=False,sort_keys=True).encode();suffix='.exe' if os.name=='nt' else ''
    results=json.loads(subprocess.check_output([str(ROOT/'target/debug/examples'/('export_oracle'+suffix))],input=payload))
    files=formatted(results);results=canonical(results)
    report=dict(cases=len(cases),fixtureWords=fixture_words,captionCues=sum(len(r['cues']) for r in results),
        corpusSHA256=hashlib.sha256(payload).hexdigest(),resultSHA256=hashlib.sha256(json.dumps(results,sort_keys=True).encode()).hexdigest())
    format_report={} if platform.system()!='Darwin' else dict(formattedFiles=len(files),formatSHA256=hashlib.sha256(json.dumps(files).encode()).hexdigest())
    (OUT/'report.json').write_text(json.dumps(report|format_report,indent=2)+'\n',encoding='utf-8')
    check(report,REFERENCE,args.write_reference)
    if format_report:check(format_report,FORMAT_REFERENCE,args.write_reference)
    print(json.dumps(report|format_report,indent=2))
if __name__=='__main__':main()
