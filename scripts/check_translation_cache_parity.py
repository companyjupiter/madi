#!/usr/bin/env python3
"""Check FAQ and interim translation reuse (pinned from the retired Swift app)."""
import argparse, hashlib, json, os, random, subprocess, sys
from pathlib import Path
from pinned_reference import check
ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'out/translation-cache-parity'
REFERENCE = ROOT / 'design/parity/translation-cache-reference.json'
SWEEP = 4096
def encoded(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':')).encode('utf-8')
def case(text='', entries=None, queries=None, ops=None, capacity=15):
    return dict(text=text,entries=entries,queries=queries or [],ops=ops or [],capacity=capacity)
def cases():
    rows = []
    # Every Unicode scalar goes through the normalizers, so that a changed
    # category table or case mapping shows.
    for first in range(0, 0x110000, SWEEP):
        text = ''.join(chr(i) for i in range(first, first+SWEEP) if not 0xd800 <= i <= 0xdfff)
        rows.append(case(text))
    seed = json.loads((ROOT/'crates/madi-core/src/translation/faq_starter.json').read_text(encoding='utf-8'))
    queries = [text for entry in seed for text in entry.values()]
    queries += ['시술후 3일간 사우나와 격한 운동은 피해주세요','시술 후 5일간 사우나와 격한 운동은 피해 주세요.','네.','痛みはありますか','아픈가요','xxxx']
    seed_case=case(queries[0],queries=queries);seed_case['includeSeed']=True;rows.append(seed_case)
    entries = [{'English':'CAFÉ here!','Korean':'여기에서 말합니다.'},{'English':'abcd','Japanese':'あいうえ'},{'English':'same source','Japanese':'old answer'},{'English':'SAME source!','Japanese':'new answer'}]
    rows.append(case('cafe\u0301 here?', entries=entries, queries=['cafe\u0301 here?','CAFÉ HERE','여기에서말합니다','same source','old answer','abcd','ABC','あいうえ']))
    values = ['', ' \u200b ', 'a\nb','a b','a\r\nb',' a\r\nb ', 'café source','cafe\u0301 source','ΟΣ word','οσ word','abc.','ab\u0301cd','👩🏽\u200d💻abcd','hello world','안녕하세요','你好世界','日本語です']
    rng = random.Random(2026110505)
    for index in range(120):
        ops=[]
        for _ in range(60):
            op=rng.choice(['put']*4+['get']*3+['peek']*2+['clear'])
            row=dict(op=op,source=rng.choice(values))
            if op=='put':row['translations']=rng.choice([{}, {'English':'answer'}, {'Japanese':'日本語です'},{'English':'','Korean':'번역'},{'English':'updated','Japanese':'更新'}])
            ops.append(row)
        rows.append(case(values[index%len(values)],ops=ops,capacity=rng.choice([-1,0,1,3,15])))
    return rows
def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--write-reference',action='store_true');a=p.parse_args()
    OUT.mkdir(parents=True,exist_ok=True);corpus=cases();payload=encoded(corpus);(OUT/'cases.json').write_bytes(payload)
    subprocess.run([os.environ.get('CARGO','cargo'),'build','--locked','-p','madi-platform','--example','translation_cache_oracle'],cwd=ROOT,check=True)
    binary=ROOT/'target/debug/examples'/('translation_cache_oracle.exe' if os.name=='nt' else 'translation_cache_oracle')
    actual=json.loads(subprocess.check_output([str(binary)],input=payload));(OUT/'result.json').write_bytes(encoded(actual))
    report=dict(cases=len(corpus),unicodeScalars=0x110000-2048,operations=sum(len(c['ops']) for c in corpus),corpusSHA256=hashlib.sha256(payload).hexdigest(),resultSHA256=hashlib.sha256(encoded(actual)).hexdigest())
    (OUT/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    check(report,REFERENCE,a.write_reference)
    if sys.platform=='darwin':
        # The macOS app normalizes through Foundation. Its Unicode tables follow the
        # OS version, so only the sweep over every scalar may differ.
        foundation=json.loads(subprocess.check_output([str(binary),'--native-foundation'],input=payload));(OUT/'foundation-result.json').write_bytes(encoded(foundation))
        swept=0x110000//SWEEP
        assert foundation[swept:]==actual[swept:],'Foundation normalization changed'
    print(json.dumps(report,indent=2))
if __name__=='__main__':main()
