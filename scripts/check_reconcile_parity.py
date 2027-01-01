#!/usr/bin/env python3
"""Check the reconciliation grammar and reply aggregation against results pinned from the retired Swift app.

Prompt characters, grammar validation, language gates, ordered replies, PCM
cropping and one-shot output parsing; no model or transcript mutation.
"""
import argparse,hashlib,json,os,random,subprocess,struct
from pathlib import Path
from pinned_reference import check
ROOT=Path(__file__).resolve().parents[1]
OUT=ROOT/'out/reconcile-parity'
REFERENCE=ROOT/'design/parity/reconcile-reference.json'
def encoded(x): return json.dumps(x,ensure_ascii=False,sort_keys=True,separators=(',',':')).encode('utf-8')
def cases():
 rng=random.Random(2026110522)
 corpus=[]
 texts=['','plain text','한국어 대화','cafe\u0301','👩\u200d💻','🇰🇷','\r\n','\n','\t','\u200b',' /\u0301 ','नमस्ते','a\r\nb\nc','🏳️\u200d🌈']
 commands=['MERGE 3 1','MERGE 1 3','MERGE 2 1','MERGE 3 2','RELABEL 1 3','RELABEL 1 2','RELABEL 2 2','LANG 1 ko','LANG 1 ja','LANG 2 korean','LANG 3 한국어','RELABEL +0001 +2','RELABEL 0 1','LANG -1 en','MERGE -1 2','RELABEL 9223372036854775808 1','MERGE 1 1','RELABEL 1 999','LANG 1 fr','MERGE\u00a01 2','MERGE \u03011 2','merge\t1\t2','RELABEL 1 2 ignored','OK','OK','lang 1 Korean','LANG 1 한국어','not a command','/\u0301RELABEL 1 2']
 seps=[' / ','\n','\r\n','\u0085','\v','\f','\u2028','\u2029',' /\ufe0f ','\t/\t']
 for i in range(360):
  lines=[[rng.choice([-1,1,2,3]),rng.choice(texts)*rng.randrange(1,8)] for _ in range(i%13)]
  reply=rng.choice(seps).join(rng.choices(commands,k=i%38))
  if i<len(commands):reply=commands[i]
  corpus.append(dict(lines=lines,names={'1':'김','2':'Name\nTwo'},uncertain=[n for n in range(len(lines)) if n%2],risk=[n for n in range(len(lines)) if n%3==0],numbered=('\n'.join(f'{n+1} [S{s}] {t}' for n,(s,t) in enumerate(lines)) if i%2 else '\r\n'.join(rng.choices(texts,k=i%9))),budget=rng.choice([-1,0,1,2,3,9,20,800]),reply=reply,speakers=rng.choice([[],[1,2,3],[-1,1,2,3],[1,3]]),lineCount=rng.choice([0,1,4,10,99]),maxCorrections=rng.choice([-1,0,1,2,24]),allowed=rng.choice([None,[],[0],[0,1,3]]),language=rng.choice(['Korean','English','Japanese','Chinese','korean','Korean','한국어','']),sessionToken=rng.choice([None,50264,50259,50266,50260,999]),replies=[rng.choice([None,'',' \u200b ','OK',' ok ','OK','LANG 1 ja','MERGE 2 1\nRELABEL 1 2']) for _ in range(i%7)]))
 # Directed sequence proves direction, shared targets, no chains/cycles and first wins.
 corpus[0].update(reply='MERGE 3 1 / MERGE 2 1 / MERGE 1 3 / RELABEL 1 2 / RELABEL 1 3 / LANG 1 ja / LANG 1 ko',speakers=[1,2,3],lineCount=4,maxCorrections=24,allowed=[0])
 for i,c in enumerate(corpus):
  samples=struct.pack('<128h',*[j*511-32768 for j in range(128)])
  wav=bytearray(b'RIFF'+struct.pack('<I',36+len(samples))+b'WAVEfmt '+struct.pack('<IHHIIHH',16,1,1,16000,32000,2,16)+b'data'+struct.pack('<I',len(samples))+samples)
  if i%13==0:wav=wav[:i%45]
  elif i%13==1:wav[24:28]=struct.pack('<I',44100)
  elif i%13==2:wav[40:44]=struct.pack('<I',10000)
  elif i%13==3:wav[40:44]=struct.pack('<I',37)
  elif i%13==4:wav[12:16]=b'junk'
  elif i%13==5:wav[28:34]=b'xxxxxx' # Original crop validates selected header fields only.
  output=rng.choice(['noise\n=== TRANSCRIPTION ===\n\n  hello  \n world \n\nignored', '=== TRANSCRIPTION\n\u200b\n한국어\n[perf] end',' === TRANSCRIPTION\nignored','=== TRANSCRIPTION\n','=== TRANSCRIPTION\r\nline\r\n\r\n=== WORD TIMESTAMPS ===','=== TRANSCRIPTION\n \u0301first\nsecond\n=== end','=== TRANSCRIPTION\n[skip]\nnot used','banner\nno header'])
  c.update(wav=list(wav),cropStart=rng.choice([-1.,0.,.0000625,.00008,.003,1.]),cropEnd=rng.choice([0.,.002,.004,.008,1.]),cropPad=rng.choice([0.,.0000625,.2,-.001]),output=output)
 return corpus
def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--write-reference',action='store_true');a=p.parse_args()
 OUT.mkdir(parents=True,exist_ok=True);data=cases();payload=encoded(data);(OUT/'corpus.json').write_bytes(payload)
 subprocess.run(['cargo','build','--locked','-p','madi-core','--example','reconcile_oracle'],cwd=ROOT,check=True)
 binary=ROOT/'target/debug/examples'/('reconcile_oracle.exe' if os.name=='nt' else 'reconcile_oracle')
 actual=json.loads(subprocess.check_output([str(binary)],input=payload));(OUT/'result.json').write_bytes(encoded(actual))
 report=dict(cases=len(data),corpusSHA256=hashlib.sha256(payload).hexdigest(),resultSHA256=hashlib.sha256(encoded(actual)).hexdigest())
 (OUT/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
 check(report,REFERENCE,a.write_reference);print(json.dumps(report,indent=2))
if __name__=='__main__':main()
