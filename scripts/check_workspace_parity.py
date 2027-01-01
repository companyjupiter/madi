#!/usr/bin/env python3
"""Check the workspace scan, recent list and meeting statistics (pinned from the retired Swift app).

Hidden files, natural sorting, depth and item limits, symlinks, summaries, time
zones, DST and week/year edges. Needs macOS: hidden flags and Foundation calendars.
"""
import argparse
import datetime
import hashlib
import itertools
import json
import os
from pathlib import Path
import platform
import stat
import subprocess
import tempfile

from pinned_reference import check

ROOT=Path(__file__).resolve().parents[1]
OUT=ROOT/'out/workspace-parity'
REFERENCE=ROOT/'design/parity/workspace-reference.json'

def cases():
    result=[]
    for now,zone,(first,minimum) in itertools.product(
        ('2026-01-01T00:00:00','2026-03-08T07:00:00','2026-11-01T06:00:00','2026-11-04T02:00:00','2026-12-31T23:59:59','2011-12-30T12:00:00','1969-12-31T23:59:59'),
        ('UTC','Asia/Seoul','America/New_York','Pacific/Apia'),((1,1),(2,4))):
        timestamp=datetime.datetime.fromisoformat(now).replace(tzinfo=datetime.timezone.utc).timestamp()
        meetings=[]
        for index,offset in enumerate((0,1,-1,604799,604800,604801,-86400,-604800,-1209600,-3024000,-3628800,-60*60*23.5)):
            text=f'- **[00:00] Speaker {index%4}** first *low*\n- **[00:{index:02}] 미확인** next\n'
            if index==2:text='# unrecognized summary'
            if index==3:text='- **[00:00] Name** \n- **[00:00] Speaker 255** * *\n'
            meetings.append(dict(date=timestamp+offset,markdown=text))
        result.append(dict(now=timestamp,zone=zone,firstWeekday=first,minDays=minimum,meetings=meetings))
    result.append(dict(now=0,zone='UTC',firstWeekday=1,minDays=1,meetings=[]))
    return result

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--write-reference',action='store_true')
    args=parser.parse_args()
    if platform.system()!='Darwin':raise SystemExit('The workspace check requires macOS')
    OUT.mkdir(parents=True,exist_ok=True)
    subprocess.run(['cargo','build','--locked','-p','madi-platform','--example','workspace_native_oracle'],cwd=ROOT,check=True)
    with tempfile.TemporaryDirectory(prefix='madi-workspace-parity-') as temporary:
        base=Path(temporary).resolve();tree=base/'tree';tree.mkdir();wide=base/'wide';wide.mkdir()
        names=['meeting 10.md','meeting 2.md','meeting 1.md','회의.md','회의 요약.md','회의 요약 2.MD','É.md','A.txt','.hidden.md','sub/meeting.md','sub/.hidden/deep.md','a/b/c/visible.md','a/b/c/d/too-deep.md']
        for index,name in enumerate(names):
            path=tree/name;path.parent.mkdir(parents=True,exist_ok=True);path.write_text('- **[00:01] Speaker 0** words\n',encoding='utf-8');os.utime(path,(1700000000+index,1700000000+index))
        flagged=tree/'hidden-flag.md';flagged.write_text('hidden',encoding='utf-8');os.chflags(flagged,stat.UF_HIDDEN)
        (tree/'alias.md').symlink_to(tree/'meeting 1.md');(tree/'loop').symlink_to(tree,target_is_directory=True)
        for index in range(2007):
            path=wide/f'item {index}.md';path.touch();os.utime(path,(1700000000,1700000000))
        payload=dict(roots=[str(tree),str(wide),str(base/'missing')],cases=cases());data=json.dumps(payload,ensure_ascii=False).encode()
        # Name sorting follows the user's language.
        def run(locale,language):
            return json.loads(subprocess.check_output([str(ROOT/'target/debug/examples/workspace_native_oracle'),'-AppleLocale',locale,'-AppleLanguages',f'({language})'],input=data))
        rust=run('en_US','en');korean=run('ko_KR','ko')
    (OUT/'rust.json').write_text(json.dumps(rust,ensure_ascii=False),encoding='utf-8')
    (OUT/'rust-korean.json').write_text(json.dumps(korean,ensure_ascii=False),encoding='utf-8')
    def count(nodes):return sum(1+count(node['children'] or []) for node in nodes)
    assert len(rust['scans'][1]['nodes'])==2000
    report=dict(scanFixtures=len(payload['roots']),scanNodes=sum(count(scan['nodes']) for scan in rust['scans']),calendarCases=len(payload['cases']),
        statsCorpusSHA256=hashlib.sha256(json.dumps(payload['cases'],sort_keys=True).encode()).hexdigest(),
        resultSHA256=hashlib.sha256(json.dumps(rust,sort_keys=True).encode()).hexdigest(),
        koreanResultSHA256=hashlib.sha256(json.dumps(korean,sort_keys=True).encode()).hexdigest())
    (OUT/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    check(report,REFERENCE,args.write_reference)
    print(json.dumps(report,indent=2))
if __name__=='__main__':main()
