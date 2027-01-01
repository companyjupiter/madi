#!/usr/bin/env python3
"""Check speaker name conflicts against results pinned from the retired Swift app.

The portable comparison and its table (name_fold.rs) must match the case folding
captured from Foundation, including canonical equivalence and case expansions.
On macOS the native comparison must agree with it.
"""
import argparse,hashlib,json,os,platform,random,re,subprocess,unicodedata
from pathlib import Path
from pinned_reference import check
ROOT=Path(__file__).resolve().parents[1]
OUT=ROOT/'out/reconcile-names-parity'
TABLE=ROOT/'crates/madi-core/src/reconcile/name_fold.rs'
REFERENCE=ROOT/'design/parity/reconcile-names-reference.json'
def encoded(x):return json.dumps(x,ensure_ascii=False,separators=(',',':'),sort_keys=True).encode()
def corpus():
 rows=[]
 for line in TABLE.read_text(encoding='utf-8').splitlines():
  match=re.fullmatch(r'\s*\(\'\\u\{([0-9a-f]+)\}\', "(.*?)"\),',line)
  if match:rows.append((chr(int(match[1],16)),''.join(chr(int(n,16)) for n in re.findall(r'\\u\{([0-9a-f]+)\}',match[2]))))
 candidates=[(chr(r['scalar']),r['fold']) for r in json.loads((ROOT/'design/parity/reconcile-name-candidates.json').read_text(encoding='utf-8'))]
 assert rows==candidates,'name_fold.rs differs from the captured Foundation folding'
 pairs=[]
 for a,b in candidates:pairs.extend([(a,b),(a,'#'+b),('A'+a+'ß','a'+b+'SS'),(a+'\u0301',b+'\u0301')])
 names=['Alice','ALICE','alice','Bob','Straße','STRASSE','é','e\u0301','É','e','E','İ','i','I','ı','ΟΣ','οσ','ος','ὈΣ','ﬃ','FFI','K','k','K','Ａ','A','김','김','\u200b','', 'a\u200b','a','Å','A\u030a','A\u0301\u0323','a\u0323\u0301','Σ\u0345','σ\u0345','ᾈ','ἀι','👩\u200d💻','👩💻']
 pairs.extend((a,b) for a in names for b in names)
 pairs.extend([('ᾀ','α\u0313\u0345'),('α\u0313\u0345','ἀι'),('A\u0345','aι'),('Σ\u0345','σι'),('\u0345\u0301','\u0301\u0345')])
 for n in [1,2,62,63,64,65,66,100]:
  pairs.extend([('A'+'\u0301'*n,'a'+'\u0301'*n),('A'+'\u0301'*n+'\u0345','a'+'\u0301'*n+'ι')])
 rng=random.Random(20261105)
 mapping=dict(candidates)
 pool=[a for a,b in candidates]+names+['\u0301','\u0345','\0','\u0323']
 for i in range(4000):
  left=''.join(rng.choices(pool,k=1+i%7))
  right=''.join(mapping.get(c,c) for c in left)
  pairs.append((left,right))
  if i%2==0:pairs.append((left+'\u0301',right+'\u0301'))
 return pairs,rows
def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--write-reference',action='store_true');a=p.parse_args()
 OUT.mkdir(parents=True,exist_ok=True);pairs,rows=corpus();payload=encoded(pairs);(OUT/'corpus.json').write_bytes(payload)
 subprocess.run(['cargo','build','--locked','-p','madi-platform','--example','reconcile_names_oracle'],cwd=ROOT,check=True)
 exe=ROOT/'target/debug/examples'/('reconcile_names_oracle.exe' if os.name=='nt' else 'reconcile_names_oracle')
 actual=json.loads(subprocess.check_output([str(exe)],input=payload));(OUT/'result.json').write_bytes(encoded(actual))
 if platform.system()=='Darwin':
  # Older macOS versions do not know the newest characters; compare the long-established ones.
  known=lambda text:all(unicodedata.ucd_3_2_0.category(c)!='Cn' for c in text)
  changed=[pair for pair,native,portable in zip(pairs,actual['native'],actual['portable'],strict=True) if native!=portable and known(''.join(pair))]
  assert not changed,('Native name comparison differs',changed[:20])
 report=dict(cases=len(pairs),foldMappings=len(rows),corpusSHA256=hashlib.sha256(payload).hexdigest(),portableResultSHA256=hashlib.sha256(encoded(actual['portable'])).hexdigest(),foldTableSHA256=hashlib.sha256(TABLE.read_bytes()).hexdigest())
 (OUT/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
 check(report,REFERENCE,a.write_reference);print(json.dumps(report,indent=2))
if __name__=='__main__':main()
