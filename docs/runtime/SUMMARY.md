# Meeting summary

`madi-core::summary` ports the overall and per-speaker summary from the shipping
Swift app: mode-derived templates, prompts, chunk folding and reply cleanup.
`FileWorkflow` runs it on the session's DNA broker at post-session priority.

- A summary is generated on request, after recording and automatic transcript
  correction finish. Reset, a new session and quit retire unfinished work.
- Changing the template discards both cached views. It is refused while busy.
- Saving writes the overall summary beside the transcript of the current session.
  Reopened transcripts have no save target, so only copying is offered.
- Transcripts above 24,000 UTF-8 bytes are condensed in 800-character chunks for
  up to four rounds. This is lossy and can take several minutes.

Differences from Swift: each view has its own fold state, so two requests cannot
mix their replies; and when every condense reply is empty the request fails
instead of summarizing an empty transcript. Unattended auto-save of summaries,
slides, recap cards and Q&A are not migrated.

Run `python3 scripts/check_summary_parity.py` on macOS to compare prompts and
cleanup with the Swift sources. The installed-model check is opt-in:

```bash
MADI_PROBE_BIN="$PWD/target/debug" MADI_PROBE_MODELS="$HOME/Library/Application Support/Madi" \
  cargo test -p madi-platform --lib actual_dna_summarizes -- --ignored --nocapture
```
