# Nemotron 3 Diarization bench

Tools behind the numbers in [PORT_NEMOTRON.md](../../PORT_NEMOTRON.md). None of the
audio, models or reference transcripts are in the repository.

| File | Purpose |
|---|---|
| `nemo_stream.c` | Runs NVIDIA's own runtime and saves its probabilities (`.probs`) and segments (`.rttm`) |
| `compare_probs.py` | Compares two `.probs` files and shows when they start to differ |
| `live_engine.py` | Drives the Madi engine like the app does and measures how far speaker rows run behind the audio |
| `replay_capture.py` | Rebuilds the exact audio a live session heard, so both backends can be compared on real system audio |
| `../../test_diar_nemotron.zig` | Runs the port alone: speed, comparison with a `.probs` file, segments |

## Get the model and the reference runtime

- Model: `Nemotron-3-Diarization.q8_0.gguf` from
  <https://huggingface.co/nvidia/Nemotron-3-Diarization>, 107,012,128 bytes, SHA-256
  `08456d9e22cd9a323c0364d98375f3746d6e68507ebb705cd46438c534c7a3a1`.
- Runtime: the macOS arm64 Metal archive of NeMo-Speech.cpp v0.4.0. With `N` set to
  its folder:

```bash
clang -O2 -I"$N/include" nemo_stream.c -L"$N/lib" -lnemo_speech_asr_c -Wl,-rpath,"$N/lib" -o nemo_stream
```

## Compare the port with the reference

Run from `engine/metal`. Audio must be a 16 kHz mono 16-bit WAV without extra chunks
after the samples: the engine's WAV reader takes those for audio.

```bash
bash build.sh test_diar_nemotron.zig
nemo_stream MODEL.gguf meeting.wav ref/meeting
out/test_diar_nemotron MODEL.gguf meeting.wav ref/meeting.probs hyp/meeting.rttm hyp/meeting.probs
python3 bench/nemotron/compare_probs.py ref/meeting.probs hyp/meeting.probs
perl md-eval.pl -c 0.25 -r truth/meeting.rttm -s hyp/meeting.rttm
```

`md-eval.pl` comes from <https://github.com/usnistgov/SCTK>, the AMI references from
<https://github.com/BUTSpeechFIT/AMI-diarization-setup> (`only_words`).

## Measure the live engine

```bash
bash build.sh transcribe.zig
DIAR_BACKEND=nemotron DIAR_NEMOTRON_MODEL=MODEL.gguf \
  python3 bench/nemotron/live_engine.py out/transcribe model.q8.safetensors assets/WHISPER_BPE.bin meeting.wav out_dir
```

The app cuts at pauses and repeats up to 3 s between segments. That changes the
labels of the current method by several points, so measure accuracy with the same
pieces. From the repository root, `live_segments` writes them for a WAV file:

```bash
cargo run --release -p madi-core --example live_segments -- meeting.wav > meeting.tsv
```

Then add `--pieces meeting.tsv` to `live_engine.py`.
