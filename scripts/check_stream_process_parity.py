#!/usr/bin/env python3
"""Check the engine process supervisor's ordered event stream (pinned from the retired Swift app).

Real child pipes and JSONL barriers with a fixture engine; no recording or inference.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from pinned_reference import check

ROOT=Path(__file__).resolve().parents[1]
OUT=ROOT/'out/stream-process-parity'
REFERENCE=ROOT/'design/parity/stream-reference.json'


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--write-reference',action='store_true')
    args=parser.parse_args()
    OUT.mkdir(parents=True,exist_ok=True)
    cargo=os.environ.get('CARGO') or shutil.which('cargo') or str(Path.home()/'.cargo/bin/cargo')
    subprocess.run([cargo,'build','-p','madi-platform','--example','stream_process_oracle'],cwd=ROOT,check=True)
    def batch(stdout,json=b'',ack=False):
        return {'stdout':stdout.hex(),'json':json.hex(),'ack':ack}
    partial='{"t":"partial","t0":1,"text":"안녕"}\n'.encode()
    pos=partial.index('안'.encode())+1
    scenarios=[
        [batch('[caps] preview-fp other\n[stream] ready\n=== WORD TIMESTAMPS ===\n[0s-1s] 한글 🙂\n<<SEG_END>>\n'.encode(),b'{"t":"ready"}\n'+partial[:pos],True),batch(b'<<FLUSH_END>>',partial[pos:]+b'{"t":"flush_end"}\n{"t":"ready"}')],
        [batch(b'\xff\n<<PREVIEW_BEGIN>>\n<<FLUSH_END>>\n<<PREVIEW_END>>\n<<SEG_END>>\n',b'{"t":"ready"}\n',True),batch(b'[8] audio: 1s \xe2\x86\x92 7 chunk(s)')],
        [batch(b'diagnostic without newline',b'{"t":"ready"}\n')],
        [batch(b'<<SEG_END>>\n'*1000+b'[8] audio: 1s \xe2\x86\x92 7 chunk(s)',b'{"t":"ready"}\n')],
        [batch(b'[caps] old\n[caps] preview-fp\n<<FLUSH_END>>\r\n',b'bad\n\xff\n{\"t\":\"ready\"}\r\n')],
    ]
    cases=[{'exit':7,'batches':[{**b,'chunk':chunk} for b in batches]} for batches in scenarios for chunk in [1,2,7,64]]
    fixture=ROOT/'tests/parity/stream_fixture.py'
    executable=ROOT/'target/debug/examples'/('stream_process_oracle.exe' if sys.platform=='win32' else 'stream_process_oracle')
    all_output=bytearray()
    with tempfile.TemporaryDirectory(prefix='madi-stream-parity-') as directory:
        root=Path(directory)
        case_path=root/'case.json'
        for index,case in enumerate(cases):
            case_path.write_text(json.dumps(case),encoding='utf-8')
            actual=subprocess.run([str(executable),sys.executable,str(fixture),str(case_path),str(root)],stdout=subprocess.PIPE,check=True,timeout=15).stdout
            all_output.extend(str(index).encode()+b'\n'+actual)
    (OUT/'rust.events').write_bytes(all_output)
    report={'cases':len(cases),'corpusSha256':hashlib.sha256(json.dumps(cases,sort_keys=True).encode()).hexdigest(),'eventStreamSha256':hashlib.sha256(all_output).hexdigest()}
    (OUT/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    check(report,REFERENCE,args.write_reference)
    print(json.dumps(report,indent=2))


if __name__=='__main__': main()
