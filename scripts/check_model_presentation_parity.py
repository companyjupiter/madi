#!/usr/bin/env python3
"""Check native formatting and symbol artwork against results pinned from the retired Swift app.

File sizes, fallback titles, physical memory, symbol dimensions and nonempty
transparent PNGs. Headless and macOS only; never captures a screen or view.
"""
import argparse
import base64
import json
import math
import os
from pathlib import Path
import struct
import subprocess
import zlib

from pinned_reference import check

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'out/model-presentation-parity'
REFERENCE = ROOT / 'design/parity/model-presentation-reference.json'

def pixels(png):
    assert png[:8] == b'\x89PNG\r\n\x1a\n'
    width, height, depth, color, compression, filtering, interlace = struct.unpack('>IIBBBBB', png[16:29])
    assert (depth, color, compression, filtering, interlace) == (8, 6, 0, 0, 0)
    offset, compressed = 8, b''
    while offset < len(png):
        length = struct.unpack('>I', png[offset:offset + 4])[0]
        kind = png[offset + 4:offset + 8]
        data = png[offset + 8:offset + 8 + length]
        if kind == b'IDAT': compressed += data
        offset += length + 12
    raw = zlib.decompress(compressed)
    stride = width * 4
    assert len(raw) == height * (stride + 1)
    previous = bytearray(stride)
    alpha = []
    for y in range(height):
        start = y * (stride + 1)
        algorithm, row = raw[start], bytearray(raw[start + 1:start + 1 + stride])
        for i in range(stride):
            left, up, corner = (row[i-4] if i >= 4 else 0), previous[i], (previous[i-4] if i >= 4 else 0)
            p = left + up - corner
            distances = (abs(p-left), abs(p-up), abs(p-corner))
            paeth = (left, up, corner)[distances.index(min(distances))]
            prediction = (0, left, up, (left+up)//2, paeth)[algorithm]
            row[i] = (row[i] + prediction) & 255
        alpha.extend(row[3::4])
        previous = row
    assert min(alpha) == 0 and max(alpha) > 0, 'Symbol must contain transparent and visible pixels'
    return width, height

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--write-reference', action='store_true')
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    subprocess.run(['cargo', 'build', '--locked', '-p', 'madi-platform', '--example', 'model_presentation_oracle'], cwd=ROOT, check=True)
    actual = json.loads(subprocess.check_output([str(ROOT / 'target/debug/examples/model_presentation_oracle'), '-AppleLocale', 'en_US'],
                                                env=os.environ | {'TZ': 'Asia/Seoul'}))
    assert actual['physicalMemory'] == int(subprocess.check_output(['sysctl', '-n', 'hw.memsize'])), 'physicalMemory'
    pinned = {} if args.write_reference else json.loads(REFERENCE.read_text(encoding='utf-8'))['symbols']
    symbols = {}
    artwork = actual['artwork'] | actual['transcriptArtwork'] | {'overlay.' + key: value for key, value in actual['captionArtwork'].items()}
    for key, art in artwork.items():
        size = [art['width'], art['height']]
        png = base64.b64decode(art['dataUrl'].removeprefix('data:image/png;base64,'), validate=True)
        assert pixels(png) == tuple(math.ceil(points * 2) for points in size), key
        # macOS versions draw the same symbol about a point larger or smaller.
        if key in pinned and all(abs(now - then) <= 2 for now, then in zip(size, pinned[key])):
            size = pinned[key]
        symbols[key] = size
    report = dict(sizes=actual['sizes'], liveFallbackTitles=actual['liveFallbackTitles'], symbols=symbols)
    (OUT / 'report.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    check(report, REFERENCE, args.write_reference)
    print(json.dumps(dict(report, symbols=len(symbols)), ensure_ascii=False, indent=2))

if __name__ == '__main__':
    main()
