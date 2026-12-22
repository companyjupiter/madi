#!/usr/bin/env python3
"""Compare Rust summary prompts and reply cleanup to the shipping Swift code."""
import hashlib
import json
from pathlib import Path
import platform
import random
import subprocess
import unicodedata

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'out/summary-parity'
SOURCES = [ROOT / 'apps/macos/Sovereign/Transcript' / name for name in
           ('MeetingMode.swift', 'SummaryTemplate.swift', 'SummaryReplySanitizer.swift')]


def corpus():
    lines = ['[요약] 핵심', '[요약]', '[액션]', '[결정]', '[요점]', '[용어]', '[문답]', '[후속]', '[기타]',
             ' [용어] x', '[요약', '■ 김부장: 보고', '- 할 일', '- 할 일 ', '\t- 할 일', '', ' ', '\u3000', '\u200b',
             '</think>', '초안</think>', '가\u0301', '한글', '👩‍💻', '\r', '- a\r', '\u2028', '\u0085']
    cases = ['', '\n\n', *lines]
    for tag in lines[1:9]:
        cases.append(tag + '\n' + '\n'.join(f'- 항목 {i}' for i in range(20)))
    rng = random.Random(12232026)
    for _ in range(3000):
        parts = [rng.choice(lines) if rng.random() < .7 else f'- {rng.randrange(30)}'
                 for _ in range(rng.randrange(1, 30))]
        text = '\n'.join(parts)
        cases.extend([text, unicodedata.normalize('NFD', text)])
    return cases


def encoded(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':')).encode()


def main():
    if platform.system() != 'Darwin':
        raise SystemExit('Live summary comparison requires macOS Foundation')
    OUT.mkdir(parents=True, exist_ok=True)
    inputs = corpus()
    payload = encoded(inputs)
    subprocess.run(['cargo', 'build', '--locked', '-p', 'madi-core', '--example', 'summary_oracle'], cwd=ROOT, check=True)
    metadata = json.loads(subprocess.check_output(['cargo', 'metadata', '--no-deps', '--format-version', '1'], cwd=ROOT))
    rust = json.loads(subprocess.check_output([str(Path(metadata['target_directory']) / 'debug/examples/summary_oracle')], input=payload))
    oracle = ROOT / 'tests/parity/SummaryOracle.swift'
    subprocess.run(['swiftc', *map(str, SOURCES), str(oracle), '-o', str(OUT / 'swift-oracle')], check=True)
    swift = json.loads(subprocess.check_output([str(OUT / 'swift-oracle')], input=payload))
    mismatches = [{'kind': kind, 'index': i, 'input': inputs[i] if kind == 'replies' else None, 'expected': a, 'actual': b}
                  for kind in ('modes', 'prompts', 'replies')
                  for i, (a, b) in enumerate(zip(swift[kind], rust[kind], strict=True)) if a != b]
    (OUT / 'mismatches.json').write_bytes(encoded(mismatches))
    paths = [*SOURCES, oracle, ROOT / 'crates/madi-core/src/summary.rs']
    report = {'status': 'passed' if not mismatches else 'failed', 'cases': len(inputs), 'mismatches': len(mismatches),
              'corpusSHA256': hashlib.sha256(payload).hexdigest(),
              'sources': {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths},
              'scope': 'Mode defaults, overall/condense prompts and reply cleanup. Chunk folding and the speaker prompt are private to SummaryEngine and covered by Rust tests only.'}
    (OUT / 'report.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    print(json.dumps(report, indent=2))
    raise SystemExit(bool(mismatches))


if __name__ == '__main__':
    main()
