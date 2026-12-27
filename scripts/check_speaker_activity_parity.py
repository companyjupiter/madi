#!/usr/bin/env python3
"""Compare speaker shares and the speech graph with the shipping Swift code."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import random
import subprocess

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'out/speaker-activity-parity'
REFERENCE = ROOT / 'design/parity/speaker-activity-reference.json'
ENERGY = ROOT / 'apps/macos/Sovereign/Transcript/EnergyArc.swift'
STORE = ROOT / 'apps/macos/Sovereign/Transcript/TranscriptStore.swift'


def encoded(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':')).encode('utf-8')


def line(speaker, start, end, words=(), overlap=()):
    return dict(speaker=speaker, start=start, end=end, words=list(words), overlapSpeakers=list(overlap))


def cases():
    rng = random.Random(2026122717)
    result = [
        dict(lines=[], buckets=64, spanEnd=None),
        dict(lines=[], buckets=64, spanEnd=12.0),
        dict(lines=[line(0, 0, 0)], buckets=64, spanEnd=None),
        dict(lines=[line(0, 5, 5, [5])], buckets=64, spanEnd=None),
        dict(lines=[line(0, 5, 5, [5])], buckets=64, spanEnd=9.0),
        dict(lines=[line(0, 4, 3, [4])], buckets=64, spanEnd=None),
        dict(lines=[line(0, 0, 10, range(10))], buckets=0, spanEnd=None),
        dict(lines=[line(255, 1, 2, [1.5]), line(0, 30, 31, [30.5])], buckets=1, spanEnd=60.0),
        # Equal talk time: Swift leaves the order to the hash seed.
        dict(lines=[line(3, 0, 2, [0, 1]), line(1, 2, 4, [2, 3])], buckets=30, spanEnd=None),
    ]
    for case in range(600):
        speakers = [rng.choice([0, 1, 2, 3, 4, 5, 9, 17, 255]) for _ in range(rng.randrange(1, 7))]
        cursor, before, lines = rng.uniform(0, 40), 0.0, []
        for _ in range(rng.randrange(1, 90)):
            # At most two lines overlap. Three voices filling one bucket would
            # tie, and Swift then drops an arbitrary one of them.
            start = max(before, cursor + rng.choice([-.6, 0, .2, 1.9, 2.0, 2.1, 25]) * rng.random())
            end = start + rng.uniform(.05, 14)
            words = sorted(rng.uniform(start, end) for _ in range(rng.randrange(28)))
            lines.append(line(rng.choice(speakers), start, end, words, rng.sample(range(5), rng.choice([0, 0, 0, 1, 2]))))
            before, cursor = cursor, max(cursor, end)
        end = None if case % 3 == 0 else float(math.floor(cursor + rng.choice([-5, 0, 3, 90])))
        result.append(dict(lines=lines, buckets=rng.choice([64, 64, 64, 30, 8, 1]), spanEnd=end))
    return result


SWIFT = r'''
import Foundation
struct Word: Decodable { let t0: Double; init(from d: Decoder) throws { t0 = try d.singleValueContainer().decode(Double.self) } }
struct Line: Decodable { let speaker: Int; let start: Double; let end: Double; let overlapSpeakers: [Int]; let words: [Word] }
struct Case: Decodable { let lines: [Line]; let buckets: Int; let spanEnd: Double? }
__SNAPSHOT__
final class Store {
    let displayLines: [Line]
    private var displayRevision: UInt64 = 1
    private var speakerShareCacheRevision: UInt64? = nil
    private var speakerShareCache: [SpeakerShareSnapshot] = []
    init(_ lines: [Line]) { displayLines = lines }
    __SHARES__
}
@main struct Main {
    static func main() throws {
        let cases = try JSONDecoder().decode([Case].self, from: FileHandle.standardInput.readDataToEndOfFile())
        let results: [[String: Any]] = cases.map { c in
            let e = EnergyArc.snapshot(lines: c.lines, buckets: c.buckets, spanEnd: c.spanEnd)
            return [
                "shares": Store(c.lines).displaySpeakerShares().map { ["speaker": $0.speaker, "seconds": $0.seconds, "fraction": $0.fraction] as [String: Any] },
                "energy": ["values": e.values, "spanStart": e.spanStart, "spanEnd": e.spanEnd,
                           "speakerMix": e.speakerMix.map { $0.map { ["speaker": $0.speaker, "share": $0.share] as [String: Any] } }] as [String: Any],
            ]
        }
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: results, options: [.sortedKeys]))
    }
}
'''


def canonical(results):
    """Round to nine places and give equal times the order Rust uses.

    Swift sums and sorts a hash-seeded Dictionary, so its last bits and the
    order of exact ties change from run to run.
    """
    def ordered(rows, key):
        rows = [{name: value if name == 'speaker' else round(float(value), 9) + 0.0 for name, value in row.items()} for row in rows]
        return sorted(rows, key=lambda row: (-row[key], row['speaker']))
    return [dict(shares=ordered(r['shares'], 'seconds'), energy=dict(
        values=[round(float(v), 9) + 0.0 for v in r['energy']['values']],
        speakerMix=[ordered(m, 'share') for m in r['energy']['speakerMix']],
        spanStart=round(float(r['energy']['spanStart']), 9), spanEnd=round(float(r['energy']['spanEnd']), 9))) for r in results]


def compare(want, got, path='result'):
    if isinstance(want, dict):
        assert want.keys() == got.keys(), path
        for key in want:
            compare(want[key], got[key], f'{path}.{key}')
    elif isinstance(want, list):
        assert len(want) == len(got), (path, len(want), len(got))
        for index, pair in enumerate(zip(want, got)):
            compare(*pair, f'{path}[{index}]')
    else:
        assert abs(want - got) <= 2e-9, (path, want, got)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--rust-only', action='store_true')
    parser.add_argument('--write-reference', action='store_true')
    args = parser.parse_args()
    assert not (args.rust_only and args.write_reference)
    OUT.mkdir(parents=True, exist_ok=True)
    corpus = cases()
    payload = encoded(corpus)
    (OUT / 'corpus.json').write_bytes(payload)
    subprocess.run(['cargo', 'build', '--locked', '-p', 'madi-core', '--example', 'speaker_activity_oracle'], cwd=ROOT, check=True)
    binary = ROOT / 'target/debug/examples' / ('speaker_activity_oracle.exe' if os.name == 'nt' else 'speaker_activity_oracle')
    raw = json.loads(subprocess.check_output([str(binary)], input=payload))
    actual = canonical(raw)
    (OUT / 'rust.json').write_bytes(encoded(actual))
    # Rust's own order must already be the canonical one.
    for index, result in enumerate(raw):
        order = [[s['speaker'] for s in rows] for rows in [result['shares'], *result['energy']['speakerMix']]]
        expected = [[s['speaker'] for s in rows] for rows in [actual[index]['shares'], *actual[index]['energy']['speakerMix']]]
        assert order == expected, index
    if not args.rust_only:
        assert platform.system() == 'Darwin'
        source = STORE.read_text(encoding='utf-8')
        start = source.index('struct SpeakerShareSnapshot')
        snapshot = source[start:source.index('\n}', start) + 2]
        start = source.index('    func displaySpeakerShares()')
        body = source[start:source.index('\n    }', start) + 6]
        driver = OUT / 'SpeakerActivityOracle.swift'
        driver.write_text(SWIFT.replace('__SNAPSHOT__', snapshot).replace('__SHARES__', body), encoding='utf-8')
        oracle = OUT / 'swift-oracle'
        subprocess.run(['xcrun', 'swiftc', '-parse-as-library', str(ENERGY), str(driver), '-o', str(oracle)], check=True)
        expected = canonical(json.loads(subprocess.check_output([str(oracle)], input=payload)))
        (OUT / 'swift.json').write_bytes(encoded(expected))
        compare(expected, actual)
    report = dict(cases=len(corpus), lines=sum(len(c['lines']) for c in corpus),
                  corpusSHA256=hashlib.sha256(payload).hexdigest(), resultSHA256=hashlib.sha256(encoded(actual)).hexdigest(),
                  sources={s.relative_to(ROOT).as_posix(): hashlib.sha256(s.read_bytes()).hexdigest() for s in (ENERGY, STORE)})
    if args.write_reference:
        REFERENCE.write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    else:
        assert report == json.loads(REFERENCE.read_text(encoding='utf-8')), 'Speaker activity reference changed'
    report.update(status='passed', nativeSwiftRun=not args.rust_only,
                  scope='Unchanged shipping EnergyArc and displaySpeakerShares body with Line/Word input scaffolding, compared to nine decimal places. No SwiftUI drawing.')
    (OUT / 'report.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    print(json.dumps(report, indent=2))


if __name__ == '__main__':
    main()
