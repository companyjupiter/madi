#!/usr/bin/env python3
"""Check streamed decoding of the translation engine's output (pinned from the retired Swift app)."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import random
import shutil
import struct
import subprocess
import sys

from pinned_reference import check

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "out" / "translate-parser-parity"
REFERENCE = ROOT / "design/parity/translate-reference.json"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write-reference", action="store_true")
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    cargo = os.environ.get("CARGO") or shutil.which("cargo") or str(Path.home() / ".cargo/bin/cargo")
    subprocess.run([cargo, "build", "-p", "madi-protocol", "--example", "translate_oracle"], check=True, cwd=ROOT)
    streams = [
        b"Loading\n[caps] pfxcache fp max\nREADY\n> PFX_OK 2 40\n",
        ("READY\n> [chat] 58 tokens\n[perf] prefill: 58 tok in 1ms\n"
         "레이저 치료後 🙂\n[perf] generation: 4 tok in 1ms\n> "
         "[chat] 3 tokens\n[perf] prefill: 3 tok\nBonjour\n[perf] generation: 1 tok\n").encode(),
        "[perf] prefill: 3 tok\n[요약] 첫 줄\n\n[액션] 둘째 줄\n[perf] generation: 2 tok\n".encode(),
        b"> [warn] oversized\n[perf] generation: 0 tok in 0ms\n> [perf] prefill: 2 tok\nHello\n[perf] generation: 1 tok\n",
        b"[perf] prefill\n\xf0\x9f\x99\x82\xea\xb0\x80\n[perf] generation: 2 tok\n",
        b"invalid \xff control\nREADY\n[perf] prefill\nok\xffmore\n[perf] generation: 1 tok\n",
        b"PFX_OK -2 20\nPFX_OK +3\nPFX_OK 999999999999999999999999\n[caps]  fp  max \n",
        b"[perf] prefill\nunfinished",
    ]
    # The trimmed characters are not the ones Rust's trim removes. Include
    # zero-width and line-separator edge cases.
    for cp in [0x09, 0x0b, 0x0c, 0x20, 0x85, 0xa0, 0x1680, *range(0x2000, 0x200c),
               0x2028, 0x2029, 0x202f, 0x205f, 0x3000, 0xfeff]:
        ch = chr(cp)
        streams.append(f">{ch}READY{ch}\n[perf] prefill\n{ch}한글{ch}\n[perf] generation\n".encode())
    cases = []
    rng = random.Random(47)
    for stream in streams:
        for preserve in (False, True):
            cases.append((preserve, [bytes([b]) for b in stream]))
            for split in range(len(stream) + 1):
                cases.append((preserve, [stream[:split], stream[split:]]))
            for _ in range(12):
                chunks = []
                position = 0
                while position < len(stream):
                    end = min(len(stream), position + rng.randint(1, 23))
                    chunks.append(stream[position:end])
                    position = end
                cases.append((preserve, chunks))
    payload = bytearray(struct.pack("<I", len(cases)))
    for preserve, chunks in cases:
        payload.extend(struct.pack("<BI", preserve, len(chunks)))
        for chunk in chunks:
            payload.extend(struct.pack("<I", len(chunk)))
            payload.extend(chunk)
    executable = ROOT / "target/debug/examples" / ("translate_oracle.exe" if sys.platform == "win32" else "translate_oracle")
    events = subprocess.run([str(executable)], input=payload, stdout=subprocess.PIPE, check=True, timeout=60).stdout
    (OUT / "rust.events").write_bytes(events)
    report = {"cases": len(cases), "corpusSha256": hashlib.sha256(payload).hexdigest(),
              "eventStreamSha256": hashlib.sha256(events).hexdigest()}
    (OUT / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    check(report, REFERENCE, args.write_reference)
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
