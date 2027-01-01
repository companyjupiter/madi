#!/usr/bin/env python3
"""Check restored preferences against results pinned from the retired Swift app.

Stored values, font buttons, response-speed floors and caption decoding/clamps,
on synthetic fixtures only. The reference also holds every case as Foundation
reads it (`normalized`, without default values), so the restoration runs on any
system; a new case needs its row there. On macOS the native reader must restore
the same preferences from the raw case.
"""
import argparse, hashlib, itertools, json, os, platform, subprocess
from pathlib import Path
from pinned_reference import check
ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT/'out/preferences-parity'
REFERENCE = ROOT/'design/parity/preferences-reference.json'
def digest(value): return hashlib.sha256(json.dumps(value, ensure_ascii=False, sort_keys=True).encode()).hexdigest()
def cases():
    result = [{}]
    for mode, count, diarize in itertools.product(['general','oneOnOne','standup','interview','lecture','future'],[-1,0,1,2,3,4,5,6,255],[None,False,True]):
        value = dict(meetingMode=mode,fixedSpeakerCount=count)
        if diarize is not None: value['diarizeEnabled']=diarize
        result.append(value)
    values = [False,True,-2,0,1,2,22.5,'','true','false','YES','NO','1','0','22.5','en','ja','ko','light','dark','system',[],['x'],{'x':'y'}]
    for key, value in itertools.product(['languageTokenID','fixedSpeakerCount','diarizeEnabled','audioSource','meetingMode','uiLanguage','appearance','transcriptViewMode','transcriptFontSize','translateTargets','liveWindowSeconds','translateTailSeconds','livePreviewEnabled','aiReconcileEnabled','debugCapture','vadConfThreshold','captionSettings.v1'],values):
        result.append({key:value})
    for token in [-2**63,0,1,50259,50260,50264,50266,99999,2**32,2**63-1]:
        result.append(dict(languageTokenID=token,translateTargets=['Korean','English','Japanese','Chinese'],meetingMode='lecture',fixedSpeakerCount=4,diarizeEnabled=True))
    for targets in [[],['Japanese']*3,['Korean','English','Japanese','Chinese','unknown'],['é','e\u0301','가','가','👨‍👩‍👧','🧑','a','A','😀','💡'],['e\u0301','é'],['가','가'],['',' ', 'É','E\u0301','ß','ss','𝄞','\U0001f600']]:
        result.append(dict(translateTargets=targets))
    for size in [-100,-0.0,0,1,11.5,12,16,33,34,35,100,1e100]: result.append(dict(transcriptFontSize=size))
    caption=dict(staffFontSize=26,patientFontSize=46,panelWidth=760,minScaleFactor=0.9,patientPanelEnabled=False)
    blobs=[{},dict(caption),dict(caption,patientScreenIndex=2,patientLangOverride="Japanese"),dict(caption,staffFontSize=-50,patientFontSize=150,panelWidth=100,minScaleFactor=2)]
    for key in caption:
        for value in [None,"bad",True,-0.0,-1,0,1,14,24,48,96,480,1400]: blobs.append(dict(caption,**{key:value}))
        value=dict(caption);value.pop(key);blobs.append(value)
    for key in ('patientScreenIndex','patientLangOverride'):
        for value in [None,True,False,0,1,-1,2.5,'','Japanese','unknown',[],{},-2**63,2**63-1,2**63]: blobs.append(dict(caption,**{key:value}))
    result += [{'__captionJSON':json.dumps(value,ensure_ascii=False)} for value in blobs]
    result += [{'__captionJSON':'invalid JSON'}]
    for targets,window in itertools.product([[],['Korean'],['Korean','Japanese'],['English','Japanese'],['Korean','English','Japanese']],[5,7,10,4.5]): result.append(dict(translateTargets=targets,liveWindowSeconds=window))
    return result

def main():
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--write-reference',action='store_true');args=parser.parse_args()
    OUT.mkdir(parents=True,exist_ok=True)
    corpus=cases();normalized=json.loads(REFERENCE.read_text(encoding='utf-8'))['normalized']
    assert len(normalized)==len(corpus),'Every case needs its normalized row in the reference'
    subprocess.run(['cargo','build','--locked','-p','madi-platform','--example','preferences_oracle'],cwd=ROOT,check=True)
    exe=ROOT/('target/debug/examples/preferences_oracle'+('.exe' if os.name=='nt' else ''))
    def rust(values,*options):return json.loads(subprocess.check_output([str(exe),*options],input=json.dumps(values,ensure_ascii=False).encode()))
    result=rust(normalized,'--normalized')
    if platform.system()=='Darwin':
        for case,native,portable in zip(corpus,rust(corpus),result,strict=True):assert native==portable,(case,native,portable)
    report=dict(cases=len(corpus),fontStepSnapshots=sum(len(value['fontSteps']) for value in result),captionBlobCases=sum('__captionJSON' in case for case in corpus),corpusSHA256=digest(corpus),resultSHA256=digest(result))
    (OUT/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    check(dict(report,normalized=normalized),REFERENCE,args.write_reference);print(json.dumps(report,indent=2))
if __name__=='__main__':main()
