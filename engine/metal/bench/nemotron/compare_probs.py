#!/usr/bin/env python3
"""Compare two .probs files from the same audio: compare_probs.py A.probs B.probs

Prints the overall difference and the first moments where the two part ways, to
tell a systematic error (large from the start) from rounding that feeds back
through the speaker cache (tiny until one cache update chooses another frame).
"""
import array
import struct
import sys


def load(path):
    data = open(path, "rb").read()
    start, frames, speakers = struct.unpack("<3i", data[:12])
    assert start == 0, path
    probs = array.array("f")
    probs.frombytes(data[20:20 + frames * speakers * 4])
    return probs, frames, speakers


a, frames, k = load(sys.argv[1])
b, frames_b, k_b = load(sys.argv[2])
assert (frames, k) == (frames_b, k_b), (frames, k, frames_b, k_b)
worst = [0.0] * frames
total = flips = 0
for f in range(frames):
    for s in range(k):
        x, y = a[f * k + s], b[f * k + s]
        d = abs(x - y)
        total += d
        flips += (x > 0.5) != (y > 0.5)
        if d > worst[f]:
            worst[f] = d
print(f"mean|dp|={total / (frames * k):.2e} max|dp|={max(worst):.3f} flips@0.5={flips}/{frames * k}")
for level in (0.001, 0.01, 0.05, 0.2):
    first = next((f for f in range(frames) if worst[f] > level), None)
    print(f"  first |dp|>{level}: " + ("never" if first is None else f"{first / 100:.2f}s"))
per_minute = [sum(worst[i:i + 6000]) / len(worst[i:i + 6000]) for i in range(0, frames, 6000)]
print("  mean per-frame worst by minute: " + " ".join(f"{v:.4f}" for v in per_minute))
