#!/usr/bin/env python3
"""Check the translation client's state machine (pinned from the retired Swift app).

Deterministic broker callbacks and clocks; the process transport is checked separately.
"""
import argparse,hashlib,json,os,random,subprocess
from pathlib import Path
from pinned_reference import check
ROOT=Path(__file__).resolve().parents[1];OUT=ROOT/'out/translation-client-parity';REFERENCE=ROOT/'design/parity/translation-client-reference.json'
def encoded(x):return json.dumps(x,ensure_ascii=False,sort_keys=True,separators=(',',':')).encode('utf-8')
def translate(text,targets=None,index=0,kind='committed',forced=None,time=0):return dict(op='translate',text=text,targets=targets or ['English'],id=f'00000000-0000-0000-0000-{index:012x}',kind=kind,forced=forced or {},time=time)
# The real transport flattens LF inside replies, so callbacks do too. Source
# texts keep their CRLF probes.
def complete(text='Hello.',last=False):return dict(op='complete',text=text.replace('\n',' ') if text is not None else None,last=last)
def cases():
    config=dict(priority='English',maxPending=0,shedAt=6,guarantee=3)
    sequences=[
      [translate('안녕하세요'),dict(op='ready',fp=True),complete(),dict(op='partial',text='Hello',ns=80_000_000),dict(op='partial',text='Hello',ns=80_000_001),complete('Hello.'),translate('좋은 아침'),complete('Good morning.'),translate('시작',kind='interim',forced={'English':'Hello'}),complete('Hello tail.')],
      [dict(op='ready',fp=False),translate('oldsource'),complete(),translate('newsource'),complete('oldsource'),complete('Translated answer.')],
      [dict(op='ready',fp=True),translate('text',['Chinese','English','Japanese']),complete(None),complete('Answer.'),complete(),complete('日本語です'),complete(),complete('你好')],
      [dict(op='ready',fp=True),translate('one'),complete(),complete('one'),complete('one'),translate('two'),complete('0123456789. '+'long answer '*30),translate('three'),complete('')],
      [dict(op='ready',fp=True),translate('one',['English','French']),translate('two',['English','French'],index=1),translate('interim',['English','French'],index=2,kind='interim',forced={'English':'%%FP bad','French':'prefix\nnext'}),complete(),complete('answer'),complete('answer'),complete('answer'),complete('answer')],
    ]
    rng=random.Random(2026110503);values=['안녕하세요','你好','cafe\u0301','café','old source','new source','text\r\nnext','text\nnext','', ' \u200b ', 'ΟΣ','one => two']
    for _ in range(160):
      ops=[dict(op='ready',fp=rng.choice([True,False]))]
      for i in range(40):
        choice=rng.choice(['translate']*4+['complete']*3+['partial'])
        if choice=='translate':ops.append(translate(rng.choice(values),rng.choice([['English'],['English','Korean'],['French','Chinese','English'],['Café','Café']]),rng.randrange(3),rng.choice(['committed','interim']),{'English':rng.choice(['shown','%%FP injection','%%FP\u0301 preserved','prefix\nnext',''])},rng.choice([0,2.9,3,6,9,30])))
        elif choice=='complete':ops.append(complete(rng.choice(values+['answer.',None,'<think>oops','Yes. Yes. Yes.','long answer '*30]),rng.choice([False,True])))
        else:ops.append(dict(op='partial',text=rng.choice(values+['Answer.','Now: Hello.']).replace('\n',' '),ns=rng.choice([0,80_000_000,80_000_001,160_000_001,500_000_000,1_000_000_000])))
      sequences.append(ops)
    return [dict(config={**config,**(dict(priority=rng.choice([None,'English','French']),maxPending=rng.choice([0,2,4]),shedAt=rng.choice([0,2,6]),guarantee=rng.choice([0,3])) if i>=5 else {})},ops=ops+[dict(op='stop')]) for i,ops in enumerate(sequences)]
def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--write-reference',action='store_true');a=p.parse_args()
 OUT.mkdir(parents=True,exist_ok=True);corpus=cases();payload=encoded(corpus);(OUT/'cases.json').write_bytes(payload)
 subprocess.run([os.environ.get('CARGO','cargo'),'build','--locked','-p','madi-core','--example','translation_client_oracle'],cwd=ROOT,check=True)
 binary=ROOT/'target/debug/examples'/('translation_client_oracle.exe' if os.name=='nt' else 'translation_client_oracle')
 actual=json.loads(subprocess.check_output([str(binary)],input=payload));(OUT/'result.json').write_bytes(encoded(actual))
 report=dict(cases=len(corpus),operations=sum(len(c['ops']) for c in corpus),corpusSHA256=hashlib.sha256(payload).hexdigest(),resultSHA256=hashlib.sha256(encoded(actual)).hexdigest())
 (OUT/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
 check(report,REFERENCE,a.write_reference)
 print(json.dumps(report,indent=2))
if __name__=='__main__':main()
