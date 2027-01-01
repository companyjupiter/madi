#!/usr/bin/env python3
"""Check the model manifest and file integrity against results pinned from the retired Swift app.

Manifest, memory/override selection, full integrity and hashing on temporary files; no
downloads and no writes to the model folder.
"""
import argparse
import hashlib
import itertools
import json
import os
from pathlib import Path
import subprocess
import tempfile
from pinned_reference import check

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "out/asset-manifest-parity"
REFERENCE = ROOT / "design/parity/asset-manifest-reference.json"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write-reference", action="store_true")
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    subprocess.run(["cargo", "build", "--locked", "-p", "madi-platform", "--example", "asset_manifest_oracle"], cwd=ROOT, check=True)
    memories = [0, 8 * (1 << 30), 12 * (1 << 30) - 1, 12 * (1 << 30), 16 * (1 << 30), 32 * (1 << 30), 64 * (1 << 30)]
    overrides = [None, "", "2b", "4b", "2B", "4B", " 2b", "4b ", "invalid", "２b"]
    suffix = ".exe" if os.name == "nt" else ""
    binary = ROOT / "target/debug/examples" / ("asset_manifest_oracle" + suffix)
    with tempfile.TemporaryDirectory(prefix="madi-asset-parity-") as temporary:
        folder = Path(temporary)
        files = []
        contents = [b"", b"abc", "한국어 model 👩🏽‍💻".encode(), bytes(range(256)) * 32768 + b"tail"]
        for index, data in enumerate(contents):
            path = folder / f"fixture-{index}.bin"
            path.write_bytes(data)
            digest = hashlib.sha256(data).hexdigest()
            for size, expected in itertools.product((len(data), len(data) + 1), (digest, "0" * 64, digest.upper())):
                files.append(dict(path=path.name, size=size, sha256=expected, hashInput=True))
        trusted = folder / "fixture-1.bin"
        link = folder / "link.bin"
        link.symlink_to(trusted)
        files.extend([
            dict(path=link.name, size=3, sha256=hashlib.sha256(b"abc").hexdigest(), hashInput=True),
            dict(path="missing", size=3, sha256="0" * 64, hashInput=False),
            dict(path=".", size=1, sha256="0" * 64, hashInput=False),
        ])
        corpus = dict(memories=memories, overrides=overrides, files=files)
        payload = dict(corpus, files=[dict(case, path=str(folder / case["path"])) for case in files])
        result = json.loads(subprocess.check_output([str(binary)], input=json.dumps(payload, ensure_ascii=False).encode()))
        # Originals, including the large buffer-boundary fixture, stay untouched.
        assert all((folder / f"fixture-{index}.bin").read_bytes() == data for index, data in enumerate(contents))
        assert link.is_symlink()
    report = {
        "assets": len(result["assets"]), "selectionCases": len(result["choices"]), "integrityCases": len(result["files"]),
        "corpusSHA256": hashlib.sha256(json.dumps(corpus, ensure_ascii=False, sort_keys=True).encode()).hexdigest(),
        "resultSHA256": hashlib.sha256(json.dumps(result, ensure_ascii=False, sort_keys=True).encode()).hexdigest(),
    }
    (OUT / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    check(report, REFERENCE, args.write_reference)
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
