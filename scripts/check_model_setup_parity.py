#!/usr/bin/env python3
"""Check first-run entry and download totals against results pinned from the retired Swift app.

Existing installs, explicit first-run choice, missing engine and missing-only
totals; no download or UI execution.
"""
import argparse
import hashlib
import itertools
import json
import os
from pathlib import Path
import subprocess

from pinned_reference import check

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "out/model-setup-parity"
REFERENCE = ROOT / "design/parity/model-setup-reference.json"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write-reference", action="store_true")
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    subprocess.run(["cargo", "build", "--locked", "-p", "madi-platform", "--example", "model_setup_oracle"], cwd=ROOT, check=True)
    cases = [dict(requiredModelReady=required, translationModelReady=translation,
                  translationEngineAvailable=engine, choice=choice, variant=variant)
             for required, translation, engine, choice, variant in itertools.product(
                 (False, True), (False, True), (False, True),
                 (None, "transcriptionOnly", "recommended"), ("quality4B", "realtime2B"))]
    payload = json.dumps(cases, sort_keys=True).encode()
    suffix = ".exe" if os.name == "nt" else ""
    rust = json.loads(subprocess.check_output([str(ROOT / "target/debug/examples" / ("model_setup_oracle" + suffix))], input=payload))
    report = dict(cases=len(cases), corpusSHA256=hashlib.sha256(payload).hexdigest(),
                  resultSHA256=hashlib.sha256(json.dumps(rust, sort_keys=True).encode()).hexdigest())
    (OUT / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    check(report, REFERENCE, args.write_reference)
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
