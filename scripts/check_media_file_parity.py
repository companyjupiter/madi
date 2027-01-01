#!/usr/bin/env python3
"""Check file staging policy against results pinned from the retired Swift app.

Synthetic files only: no UI is opened and no media is decoded. Media types come
from the macOS type registry, so this check needs macOS.
"""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import subprocess
import tempfile

from pinned_reference import check

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "out/media-file-parity"
REFERENCE = ROOT / "design/parity/media-file-reference.json"
# Declared by some macOS versions or installed apps only, so their acceptance is not pinned.
HOST_TYPES = {".mkv", ".webm", ".ogg", ".opus"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write-reference", action="store_true")
    args = parser.parse_args()
    if platform.system() != "Darwin":
        raise SystemExit("Media type registration requires macOS")
    OUT.mkdir(parents=True, exist_ok=True)
    subprocess.run(["cargo", "build", "--locked", "-p", "madi-platform", "--example", "media_file_oracle"], cwd=ROOT, check=True)
    with tempfile.TemporaryDirectory(prefix="madi-staging-oracle-") as temporary:
        folder = Path(temporary) / "fixtures"
        folder.mkdir()
        paths = []
        # Known audio/video, known non-media, uppercase, unknown, absent and dot
        # extensions. These names are fixtures, never actual user filenames.
        for index, suffix in enumerate(("wav", "WAV", "mp3", "mp4", "mov", "m4a", "mkv", "webm", "flac", "aiff", "aac", "ogg", "opus", "avi", "mpeg", "pdf", "txt", "png", "zip", "madiunknown", "")):
            path = folder / (f"회의 👩🏽‍💻 fixture {index}" + (f".{suffix}" if suffix else ""))
            path.write_bytes(b"fixture")
            paths.append(path)
        for size in (0, 1, 1023, 1024, 1025, 1048575, 1048576, 1101004, 1101005, 1310720, 1572864, 1835008, 2359296, 12345678):
            path = folder / f"size-{size}.wav"
            with path.open("wb") as output:
                output.truncate(size)
            paths.append(path)
        alias = folder / "shortcut.wav"
        alias.symlink_to("size-12345678.wav")
        paths += [folder / ".hidden", folder / "missing.wav", folder, alias]
        payload = json.dumps([str(path) for path in paths], ensure_ascii=False).encode()
        result = json.loads(subprocess.check_output([str(ROOT / "target/debug/examples/media_file_oracle")], input=payload))
    for path, record in zip(paths, result, strict=True):
        if path.suffix in HOST_TYPES:
            del record["accepted"]
        if path == folder:
            del record["summary"]["sizeLabel"]  # depends on the file system
    report = {
        "cases": len(paths),
        "acceptedExtensions": sorted({path.suffix for path, record in zip(paths, result) if record.get("accepted")}),
        "resultSHA256": hashlib.sha256(json.dumps(result, sort_keys=True, ensure_ascii=False).encode()).hexdigest(),
    }
    (OUT / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    check(report, REFERENCE, args.write_reference)
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
