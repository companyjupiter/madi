# Version history

Released builds are published to the S3 `stable` channel and served through
CloudFront; the in-app updater reads `channels/stable/latest.json`. Release
mechanics and the git-tag rule are in [docs/RELEASE.md](RELEASE.md).

**Current `stable`: 1.1.0** (2027-01-03, `v1.1.0`). Live meetings on the Mac tell speakers apart with
NVIDIA's Nemotron 3 Diarization, the speaker panel is back, and long recordings are cut in pauses
instead of every 30 seconds. It is the first version with a Windows installer, a test version.
**1.0.2** (2026-12-27, `v1.0.2`): past meetings open from the first screen, and a
translation can be corrected in the Detail view. It also fixes the title bar color and the
**Detail** button in the English app. **1.0.1** (2026-12-23, `v1.0.1`) fixes words that could go missing from
the end of a segment while another app was using the GPU, and builds the speech engine with
Zig 0.17.1. **1.0.0** (2026-12-23, `v1.0.0`): the Swift application is replaced by a
new Tauri application, signed with a Developer ID and notarized. It adds summaries in 5- or
10-minute sections, leaves out several Swift features (listed in [CHANGELOG.md](../CHANGELOG.md)),
and moves Madi's own code to Apache-2.0. **0.4.1** (2026-09-20, `v0.4.1`, build 781): a licensing and notices release: Madi's own code became AGPL-3.0 and the license
text ships inside the app, the third-party notices gained Sparkle and DNA3.0-2B, the
prebuilt translate engines carry their own free binary license, and the exported
summary deck says "Madi". Transcription and translation behave exactly as in 0.4.0
(identical engine binaries). **0.4.0** (2026-09-16, build 767) brought: non-English live line structure W/X5 (a weak speaker label cannot break a
sentence; a weak-label island between two rows of one speaker joins that speaker),
PreviewTrim (the gray preview starts where the committed text ends), Korean file-mode
chunk dropouts 6/37 → 0 (F2), edited-row cascade fix (E1), stream-stop finalize (S3),
language-correction gate (L2), number-formatter guards 4/5, translation runaway ×7 and
example-replay retry, video import bounded by duration with streaming decode (F1).
0.3.22 → 0.3.29 were the local verification builds of those rounds and were never
published. **Only the current stable binary stays published**: every earlier DMG was
retired from S3 and the active index on 2026-09-16 (`v0.1.0` … `v0.3.21`) or
2026-09-20 (`v0.4.0`). Their exact source tags and archival GitHub Release notes were
restored on 2026-09-23; the tag → commit map is kept in
[docs/RELEASE.md](RELEASE.md). Everything below is history only — none of those
DMGs are downloadable.

Previously published versions (history): 0.1.0 → 0.1.5 below, then **0.1.6**
(2026-07-31, Sparkle self-update), **0.1.7** (2026-08-05, translation display stability:
NE-measured stable-prefix policy), **0.1.8** (2026-08-10, sentence hand-off without
erasure + stability ledger file), **0.1.9** (2026-08-11, surface-correction rebind),
**0.2.0** (2026-08-30, decided-once boundary ledger — mid-session re-clusters no longer
collapse live rows), **0.3.0** (2026-08-31, summary templates + live summary tab),
**0.3.1** (2026-09-02, engine headroom batch: seed prefill, forced-prefix preview and
interim, context example), **0.3.7** (2026-09-03, live profiling rounds P0–P4: main-thread
saturation, translation backlog, line-count-proportional CPU, STT loop guard), then
**0.3.21** (2026-09-08, build 742): language gate
P5/P6 and the Hangul-only glossary prompt (P6-2), memory M1–M3, line joins L1/L2,
translation bounds T7–T9, debug mode D1, deferred speaker numbers S1, turn grouping U1,
seam view rules X1/X2/X4, full encoder context on quiet input (A1), input level readout.
0.3.8 → 0.3.20 were the local verification builds of those rounds (ad-hoc signed, one
per PERF_LOG entry) and were never published.

| version | published | tag | highlights |
|---|---|---|---|
| **0.1.5** | 2026-07-26 | `v0.1.5` | Stable speaker numbers — the main speaker keeps *Speaker 1* instead of drifting as the clusterer renumbers; `화자분리중…` while a label is undecided, with a 300 s commit timeout (#229). DNA3 translate engine 0.1.5: footprint −40%, prefill −54% at B=14. Corrected translate tier memory constants (#228). Per-turn DNA watchdog + engine relaunch (#227). Side-panel redesign (#220), input-picker drop-up fix (#217). |
| **0.1.4** | 2026-07-22 | `v0.1.4` | Korean diarization robustness (#226), countdown start-admission fix (#225), first-run model onboarding (#224), system-audio permission UX (#223). |
| 0.1.3 | 2026-07-22 | — | Same source as 0.1.4 (`450e527`), rebuilt and republished the same day. No separate tag: `v0.1.4` already marks that tree, so a second tag would only make `git describe` ambiguous. |
| **0.1.2** | 2026-07-20 | `v0.1.2` | M1 / 8 GB live translation on the DNA3-2B tier (#221) and its 8 GB guide (#222); reproducible local S3 releases across operators (#219). |
| **0.1.1** | 2026-07-20 | `v0.1.1` | Live-diarization silence-birth fix (#218); updates made independent of GitHub delivery (#215). |
| **0.1.0** | 2026-07-19 | `v0.1.0` | First official stable release. Diarization on/off toggle (#216), S3 release channel. |
