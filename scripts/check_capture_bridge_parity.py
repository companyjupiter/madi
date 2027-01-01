#!/usr/bin/env python3
"""Exercise the linked Swift→Rust capture ABI without opening audio devices.

Replays audio through the native macOS bridge and checks PCM, segments and lifecycle.
16 kHz input needs no rate conversion: its full result is pinned from the retired Swift
app. Converted PCM belongs to the macOS version, so there only its length, its
independence from the callback size and the segment order are checked.
"""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import struct
import subprocess
import wave
from pinned_reference import check

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "out/capture-bridge-parity"
REFERENCE = ROOT / "design/parity/capture-bridge-reference.json"
BINARY = ROOT / "target/debug/examples/capture_bridge_oracle"


def run(command, **options):
    return subprocess.run(command, cwd=ROOT, check=True, **options)


def replay(cases):
    return json.loads(run([str(BINARY)], input=json.dumps(cases).encode(), capture_output=True, timeout=90).stdout)


def portable(result):
    if result["name"].startswith("16000-"):
        return result
    return {"name": result["name"], "events": result["events"], "cancelEvents": result["cancelEvents"],
            "segments": [segment["hadSpeech"] for segment in result["segments"]]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write-reference", action="store_true")
    args = parser.parse_args()
    if platform.system() != "Darwin":
        raise SystemExit("native capture bridge gate requires macOS; no simulated PASS")
    OUT.mkdir(parents=True, exist_ok=True)
    run([os.environ.get("CARGO", "cargo"), "build", "--locked", "-p", "madi-platform", "--example", "capture_bridge_oracle"])
    fixtures = []
    results = []
    for rate, channels in [(16000, 1), (44100, 1), (48000, 2), (96000, 2)]:
        path = OUT / f"fixture-{rate}-{channels}.wav"
        data = bytearray()
        # 13 seconds spans the short first window, steady window and final tail.
        # Include voiced, quiet, silent, and saturated channel mixtures.
        frames = rate * 13 + 137
        for i in range(frames):
            second = i / rate
            amplitude = 0 if 4 <= second < 5 else (120 if 7 <= second < 8 else 24000)
            for channel in range(channels):
                value = round(amplitude * math.sin(2 * math.pi * (237 + channel * 313) * second))
                if 10 <= second < 10.01:
                    value = -32768 if (i + channel) % 2 else 32767
                data.extend(struct.pack("<h", value))
        with wave.open(str(path), "wb") as wav:
            wav.setnchannels(channels); wav.setsampwidth(2); wav.setframerate(rate)
            wav.writeframes(data)
        fixtures.append({"name": path.name, "sha256": hashlib.sha256(path.read_bytes()).hexdigest()})
        pair = replay([{"name": f"{rate}-{channels}-{chunk}", "path": str(path), "chunk": chunk} for chunk in (4096, 997)])
        assert pair[0]["pcmSHA256"] == pair[1]["pcmSHA256"], f"{path.name}: callback size changed the PCM"
        for result in pair:
            assert abs(result["sampleCount"] - frames * 16000 / rate) < 1, f"{result['name']}: audio lost or added"
            assert sum(segment["bodyCount"] for segment in result["segments"]) == sum(result["chunks"]) == result["sampleCount"], result["name"]
        results += pair
    (OUT / "result.json").write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")
    # Error delivery, final acknowledgement and cleanup also work if open fails.
    failed = replay([{"name": "missing", "path": str(OUT / "does-not-exist.wav"), "chunk": 4096}])[0]
    assert failed["events"][-1] == "stopped" and len(failed["events"]) == 2
    assert failed["events"][0].startswith("fault:") and failed["sampleCount"] == 0
    # No developer-library path may be needed when the native bridge is linked.
    libraries = run(["otool", "-L", str(BINARY)], capture_output=True, encoding="utf-8").stdout
    for line in libraries.splitlines()[1:]:
        assert not any(marker in line for marker in ("/Applications/", "/Users/", "/opt/homebrew/")), line
    report = {
        "cases": len(results), "segments": sum(len(result["segments"]) for result in results),
        "corpusSHA256": hashlib.sha256(json.dumps(fixtures).encode()).hexdigest(),
        "resultSHA256": hashlib.sha256(json.dumps([portable(result) for result in results], sort_keys=True).encode()).hexdigest(),
    }
    (OUT / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    check(report, REFERENCE, args.write_reference)
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
