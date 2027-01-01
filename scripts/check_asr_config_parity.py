#!/usr/bin/env python3
"""Check file-mode launch arguments/options against results pinned from the retired Swift app.

Launch construction and setup mapping only: no process is launched and no user/model
files are read.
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
OUT = ROOT / "out/asr-config-parity"
REFERENCE = ROOT / "design/parity/asr-config-reference.json"
KEYS = "CONF DIAR OSD ENC_F16_CACHE DIAR_MAXK DIAR_K VAD_PROB WHISPER_LANG_ID PROMPT APP_FILE STREAM AUDIO_CTX PARTIALS LANG_CANDIDATES DIAR_ANCHOR STREAM_WAV_ROOTS VOICEPRINTS".split()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write-reference", action="store_true")
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    subprocess.run(["cargo", "build", "--locked", "-p", "madi-platform", "--example", "asr_config_oracle"], cwd=ROOT, check=True)
    cases = [dict(speakerCount=count, inputLanguage=language, diarize=diarize, osd=osd, physicalMemory=memory, biasTerms=terms, defaults=False)
             for count, language, diarize, osd, memory, terms in itertools.product(
                 (0, 2, 3, 4, 5), (None, "English", "Chinese", "Korean", "Japanese"), (False, True), (False, True),
                 (24 * (1 << 30) - 1, 24 * (1 << 30), 32 * (1 << 30)), ([], ["마디", "Rust/Tauri", "two words", "line\nbreak"]))]
    cases.append(dict(cases[0], defaults=True))
    payload = json.dumps(cases, ensure_ascii=False).encode()
    # Normal app launches only. Clearing keys inherited from a parent shell has
    # its own Rust test.
    environment = {key: value for key, value in os.environ.items() if key not in KEYS}
    suffix = ".exe" if os.name == "nt" else ""
    result = json.loads(subprocess.check_output([str(ROOT / "target/debug/examples" / ("asr_config_oracle" + suffix))], input=payload, env=environment))
    report = {
        "cases": len(cases),
        "corpusSHA256": hashlib.sha256(payload).hexdigest(),
        "resultSHA256": hashlib.sha256(json.dumps(result, ensure_ascii=False, sort_keys=True).encode()).hexdigest(),
    }
    (OUT / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    check(report, REFERENCE, args.write_reference)
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
