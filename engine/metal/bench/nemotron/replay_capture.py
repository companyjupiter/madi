#!/usr/bin/env python3
"""Join the WAVs a live session wrote back into one recording.

    replay_capture.py CAPTURE_DIR OUT.wav [--offsets OUT.tsv]

CAPTURE_DIR holds `NNNNN-segXXXXX.wav` and `NNNNN-preview-N.wav` in the order the
app wrote them (hard links made while the session ran; the app deletes its own).
Consecutive segments may overlap, so each one is placed where its first sound
occurs in the audio so far. The result can go to live_engine.py, which then
gives every backend exactly the same real system audio.
"""
import argparse
import array
import pathlib
import wave

RATE = 16000


def read(path):
    with wave.open(str(path)) as w:
        assert (w.getframerate(), w.getnchannels(), w.getsampwidth()) == (RATE, 1, 2), path
        return array.array("h", w.readframes(w.getnframes()))


p = argparse.ArgumentParser()
p.add_argument("capture", type=pathlib.Path)
p.add_argument("out")
p.add_argument("--offsets")
args = p.parse_args()

audio = array.array("h")
rows = []
for path in sorted(args.capture.glob("*-seg*.wav")):
    pcm = read(path)
    at = len(audio)
    # Digital silence matches anywhere, so look for the first real sound.
    first = next((i for i, v in enumerate(pcm) if v), len(pcm))
    probe = pcm[first : first + RATE // 5].tobytes()
    window = max(0, len(audio) - 3 * RATE)
    recent = audio[window:].tobytes()
    hit = recent.find(probe) if probe else -1
    while hit >= 0 and hit % 2:
        hit = recent.find(probe, hit + 1)
    if hit >= 0 and window + hit // 2 >= first:
        at = window + hit // 2 - first
    audio[at:] = pcm
    rows.append((at / RATE, len(pcm) / RATE, path.name))

with wave.open(args.out, "wb") as w:
    w.setparams((1, 2, RATE, 0, "NONE", ""))
    w.writeframes(audio.tobytes())
if args.offsets:
    pathlib.Path(args.offsets).write_text("".join(f"{a:.3f}\t{d:.3f}\t{n}\n" for a, d, n in rows))
print(f"{len(rows)} segments, {len(audio) / RATE:.1f} s, peak {max(map(abs, audio), default=0)}")
