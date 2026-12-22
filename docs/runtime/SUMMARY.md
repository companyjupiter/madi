# Summary

`madi-core::summary` splits a transcript by the clock, every 5 or 10 minutes, and
asks the model to restate each part in a few plain lines. The model does not
choose the sections and is not asked to sort talk into decisions, tasks or roles.
`FileWorkflow` runs it on the session's DNA broker at post-session priority.

- A summary is generated on request, after recording and automatic transcript
  correction finish. Reset, a new session and quit retire unfinished work.
- Sections appear one by one. Changing the length replaces an unfinished run.
- Silent windows are skipped, and a closing part under one minute joins the one
  before it. A part above 24,000 UTF-8 bytes is split so that nothing is dropped.
- Instructions follow the transcript's script: Korean, Japanese or English. The
  model otherwise answers in the language of its instructions.
- Only speaker names the user typed reach the model. Placeholder labels such as
  `화자 1` make it write a script instead of a summary.
- Saving writes the summary beside the transcript of the current session.
  Reopened transcripts have no save target, so only copying is offered.

This intentionally differs from the Swift app, whose templates and folding are
not used. The model is small and can still misstate a detail. To judge real
output, print the summary of any transcript file:

```bash
MADI_PROBE_BIN="$PWD/target/debug" MADI_PROBE_MODELS="$HOME/Library/Application Support/Madi" \
MADI_PROBE_TRANSCRIPT=/path/to/transcript.md \
  cargo test -p madi-platform --lib actual_dna_summarizes -- --ignored --nocapture
```
