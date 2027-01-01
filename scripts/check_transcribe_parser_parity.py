#!/usr/bin/env python3
"""Check stateful decoding of the engine's stdout (pinned from the retired Swift app)."""
import hashlib
import argparse
import itertools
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
OUT = ROOT / "out/transcribe-parser-parity"
REFERENCE = ROOT / "design/parity/transcribe-reference.json"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write-reference", action="store_true")
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    cargo = os.environ.get("CARGO") or shutil.which("cargo") or str(Path.home() / ".cargo/bin/cargo")
    subprocess.run([cargo, "build", "-p", "madi-protocol", "--example", "transcribe_oracle"], cwd=ROOT, check=True)
    controls = ["[stream] ready (model)", "=== WORD TIMESTAMPS ===", "=== SEGMENT ===",
                "<<PREVIEW_BEGIN>>", "<<PREVIEW_END>>", "<<FLUSH_END>>", "<<SEG_END>>", "SPKOVRESET",
                "[8] audio: 12s → 5 chunk(s)", "[perf] chunk 2: 10ms",
                "[lang] locked token 50264 margin 2.60", "[lang] detected token 50259 (en)",
                "[lang] probe 1 token 50264", "SPKNAME 2 김 부장", "SPK 2.5 1", "SPKFIX 2.5 1 1.5 0.4",
                "SPKOV 2.5 3 bad bad", "«partial 1.25» 한글 日本語 🙂", "[1.0s-2.5s] hello «conf 0.91»",
                "[3s-4s] 다음 단어", "diagnostic", ""]
    # All short state transitions, then long deterministic interleavings.
    cases = [list(case) for case in itertools.product(controls, repeat=2)]
    rng = random.Random(47)
    cases += [[rng.choice(controls) for _ in range(80)] for _ in range(50)]
    numbers = ["0", "-0", "+2", "12.5", ".25", "1e-3", "1e309", "1e-324", "nan", "-nan", "INF",
               "0x1p2", "0x1.8p1", "0x1P2", "0X1p2", "0xAbp2", "0x1", "0x1.2", "-0x1p-2",
               "0x1p99999999999999999999", "0x1p-99999999999999999", "0x1.00000000000008p0",
               "0x1.00000000000008001p0", "0x1.00000000000018p0", "0x1p-1075", "0x1.1p-1075",
               "0x1.fffffffffffff8p1023", "nan(3)", "nan()", "nan(foo)", "nan(0x123)", "-nan(3)",
               "nan(18446744073709551616)", "nan(2251799813685248)", "bad", "", "1_000", "１２", "1\t", "1 "]
    # Exact and rounded hexadecimal values across normal/subnormal bounds.
    numbers += [f"{'-' if rng.randrange(2) else ''}0x{rng.randrange(1,16):x}.{rng.getrandbits(80):020x}p{rng.randint(-1150,1100)}" for _ in range(500)]
    for number in numbers:
        for tag in ["SPK", "SPKFIX", "SPKOV"]:
            cases.append([f"{tag} {number} 2 {number} {number}", f"{tag} 1 {number}"])
        cases.append(["=== WORD TIMESTAMPS ===", f"[{number}s-2s] text «conf {number}»", f"«partial {number}» text"])
    for cp in [9, 10, 11, 12, 13, 0x85, 0xa0, 0x1680, *range(0x2000, 0x200c), 0x2028, 0x2029, 0x202f, 0x205f, 0x3000, 0xfeff]:
        ch = chr(cp)
        cases.append([ch + line + ch for line in controls])
    for number in ["12", "12x", "12²", "١٢", "12٣", "1️⃣", "9223372036854775808", "-2"]:
        cases.append([f"[perf] chunk {number}: done", f"[lang] locked token {number} (en)", f"[8] audio: 2s → {number} chunks"])
    payload = bytearray(struct.pack("<I", len(cases)))
    for lines in cases:
        payload.extend(struct.pack("<I", len(lines)))
        for line in lines:
            raw = line.encode()
            payload.extend(struct.pack("<I", len(raw)))
            payload.extend(raw)
    executable = ROOT / "target/debug/examples" / ("transcribe_oracle.exe" if sys.platform == "win32" else "transcribe_oracle")
    events = subprocess.run([str(executable)], input=payload, stdout=subprocess.PIPE, check=True).stdout
    (OUT / "rust.events").write_bytes(events)
    report = {"cases": len(cases), "events": sum(map(len, cases)),
              "corpusSha256": hashlib.sha256(payload).hexdigest(),
              "eventStreamSha256": hashlib.sha256(events).hexdigest()}
    (OUT / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    check(report, REFERENCE, args.write_reference)
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
