#!/usr/bin/env python3
"""Drive the live engine like the app does and time its speaker rows.

    live_engine.py ENGINE MODEL.safetensors BPE.bin AUDIO.wav OUT_DIR

Sends 10 s segments, with a preview of the open window every second
(--no-previews to leave them out). The app cuts at pauses and repeats up to 3 s
between segments, which changes the labels: use --pieces to measure what it
does. DIAR_BACKEND and other engine settings pass
through the environment. Audio is sent as fast as the engine takes it, so
"behind" is audio time only: how much audio the engine had received when a
speaker row for a given moment appeared. Processing time is reported apart.

Writes OUT_DIR/<id>.rttm (all SPK and SPKOV rows) and OUT_DIR/<id>.log.
"""
import argparse
import json
import os
import subprocess
import tempfile
import time
import wave
from pathlib import Path

RATE = 16000


def write_wav(path, frames):
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(frames)


def percentile(values, q):
    values = sorted(values)
    return round(values[min(len(values) - 1, int(len(values) * q))], 3) if values else None


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("engine")
    p.add_argument("model")
    p.add_argument("bpe")
    p.add_argument("audio")
    p.add_argument("out")
    p.add_argument("--segment", type=float, default=10)
    p.add_argument("--preview", type=float, default=1)
    p.add_argument("--no-previews", action="store_true")
    p.add_argument("--pieces", help="rows of `start<TAB>seconds` from the live_segments example, instead of fixed segments")
    p.add_argument("--seconds", type=float, help="use only the first part of the audio")
    args = p.parse_args()

    with wave.open(args.audio) as w:
        assert (w.getframerate(), w.getnchannels(), w.getsampwidth()) == (RATE, 1, 2), "need 16 kHz mono 16-bit"
        pcm = w.readframes(w.getnframes() if args.seconds is None else int(args.seconds * RATE))
    total = len(pcm) // 2 / RATE
    name = Path(args.audio).stem
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    spk, ov, rows, fixes, behind, job_ms = [], [], [], 0, [], {"seg": [], "preview": []}
    log = open(out / f"{name}.log", "w")

    with tempfile.TemporaryDirectory(dir=out) as tmp:
        tmp = Path(tmp).resolve()
        env = {**os.environ, "STREAM": "1", "DIAR": "1", "AUDIO_CTX": "auto", "STREAM_WAV_ROOTS": str(tmp)}
        eng = subprocess.Popen([args.engine, args.model, "/dev/null", args.bpe], env=env, text=True,
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log)
        caps = ""

        def read_until(marker, heard):
            nonlocal fixes, caps
            for line in eng.stdout:
                log.write(line)
                f = line.split()
                if f and f[0] in ("SPK", "SPKOV"):
                    t, dur = float(f[1]), float(f[3])
                    (spk if f[0] == "SPK" else ov).append((t, dur, f[2]))
                    if heard is not None:
                        behind.append((heard - t, dur))
                elif f and f[0] == "SPKFIX":
                    fixes += 1
                elif line.startswith("[caps]"):
                    caps = line
                if line.startswith(marker):
                    return
            raise SystemExit(f"engine stopped before {marker}; see {log.name}")

        def job(kind, line, marker, heard):
            t = time.monotonic()
            eng.stdin.write(line + "\n")
            eng.stdin.flush()
            read_until(marker, heard)
            job_ms[kind].append((time.monotonic() - t) * 1000)

        read_until("[stream] ready", None)
        previews = not args.no_previews
        if args.pieces:
            pieces = [tuple(map(float, row.split())) for row in open(args.pieces)]
            pieces = [(start, min(total, start + d)) for start, d in pieces if start < total]
        else:
            count = int(-(-total // args.segment))
            pieces = [(i * args.segment, min(total, (i + 1) * args.segment)) for i in range(count)]
        heard = 0.0
        for start, end in pieces:
            wav = tmp / "window.wav"
            t = heard + args.preview
            while previews and t < end:
                write_wav(wav, pcm[int(start * RATE) * 2:int(t * RATE) * 2])
                at = f" %%AT {start:.3f}" if "preview-at" in caps else ""
                job("preview", f"PREVIEW {wav}{at}", "<<PREVIEW_END>>", t)
                t += args.preview
            write_wav(wav, pcm[int(start * RATE) * 2:int(end * RATE) * 2])
            job("seg", f"{start:.3f} {wav}", "<<SEG_END>>", end)
            heard = end
        eng.stdin.write("FLUSH\n")
        eng.stdin.flush()
        read_until("<<FLUSH_END>>", total)
        eng.stdin.close()
        eng.wait(timeout=60)
    log.close()

    with open(out / f"{name}.rttm", "w") as f:
        for t, dur, who in sorted(spk + ov):
            f.write(f"SPEAKER {name} 1 {t:.3f} {dur:.3f} <NA> <NA> spk{who} <NA> <NA>\n")
    # How long each 0.1 s of labelled speech waited, in audio time.
    waits = [b - i / 10 for b, dur in behind for i in range(max(1, round(dur * 10)))]
    print(json.dumps({
        "id": name, "audio_s": round(total, 1), "speakers": len({w for _, _, w in spk + ov}),
        "spk_rows": len(spk), "spkov_rows": len(ov), "spkfix_rows": fixes,
        "behind_s": {"p50": percentile(waits, .5), "p90": percentile(waits, .9)},
        "segment_ms": {"p50": percentile(job_ms["seg"], .5), "p95": percentile(job_ms["seg"], .95)},
        "preview_ms": {"p50": percentile(job_ms["preview"], .5), "p95": percentile(job_ms["preview"], .95)},
    }))


if __name__ == "__main__":
    main()
