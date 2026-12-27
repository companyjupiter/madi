//! Side-panel talk shares and speech graph, ported from the shipping Swift
//! `TranscriptStore.displaySpeakerShares` and `EnergyArc`.
use crate::transcript::{Line, UNKNOWN_SPEAKER};
use serde::Serialize;
use std::collections::BTreeMap;

/// Buckets the Swift side panel asks for: fine enough for short pauses to show.
pub const ENERGY_BUCKETS: usize = 64;

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SpeakerShare {
    pub speaker: i64,
    pub seconds: f64,
    pub fraction: f64,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BucketShare {
    pub speaker: i64,
    pub share: f64,
}

/// `values[i]` and `speaker_mix[i]` describe the same slice of the meeting.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Energy {
    pub values: Vec<f64>,
    pub speaker_mix: Vec<Vec<BucketShare>>,
    pub span_start: f64,
    pub span_end: f64,
}

/// Speaking time per speaker, longest first. Swift leaves equal times in hash
/// order; the lower speaker id goes first here so rows never swap by themselves.
pub fn shares(lines: &[Line]) -> Vec<SpeakerShare> {
    let mut times = BTreeMap::<i64, f64>::new();
    for line in lines {
        *times.entry(line.speaker).or_default() += (line.end - line.start).max(0.0);
    }
    let total = times.values().sum::<f64>().max(0.001);
    longest_first(times)
        .into_iter()
        .map(|(speaker, seconds)| SpeakerShare {
            speaker,
            seconds,
            fraction: seconds / total,
        })
        .collect()
}

fn longest_first(times: BTreeMap<i64, f64>) -> Vec<(i64, f64)> {
    let mut sorted: Vec<_> = times.into_iter().collect();
    sorted.sort_by(|a, b| b.1.total_cmp(&a.1));
    sorted
}

/// Speaking density, word rate, quick hand-offs and overlap per time bucket,
/// normalized to the busiest one. `live_end` extends the span to the recording
/// clock, so silence since the last line shows as a low tail.
pub fn energy(lines: &[Line], buckets: usize, live_end: Option<f64>) -> Energy {
    let count = buckets.max(1);
    let live_end = live_end.unwrap_or(0.0);
    if lines.is_empty() {
        return Energy {
            span_end: live_end.max(0.0),
            ..Energy::default()
        };
    }
    let start = lines.iter().fold(f64::MAX, |t, line| t.min(line.start));
    let end = lines
        .iter()
        .fold(0.0_f64, |t, line| t.max(line.end))
        .max(live_end);
    let width = (end - start) / count as f64;
    if width.is_nan() || width <= 0.0 {
        return Energy {
            span_start: start,
            span_end: end,
            ..Energy::default()
        };
    }
    let bucket = |time: f64| (((time - start) / width) as i64).clamp(0, count as i64 - 1) as usize;
    let mut speech = vec![0.0; count];
    let mut overlap = vec![0.0; count];
    let mut turns = vec![0.0; count];
    let mut words = vec![0.0; count];
    let mut speakers = vec![BTreeMap::<i64, f64>::new(); count];

    // Only hand-offs under two seconds count: a lone line after a long silence
    // must not add energy.
    for pair in lines.windows(2) {
        if pair[1].speaker != pair[0].speaker && pair[1].start - pair[0].end < 2.0 {
            turns[bucket(pair[1].start)] += 1.0;
        }
    }
    for line in lines {
        let (from, to) = (start.max(line.start), end.min(line.end));
        if to <= from {
            continue;
        }
        for word in &line.words {
            if word.t0 >= start && word.t0 < end {
                words[bucket(word.t0)] += 1.0;
            }
        }
        for index in bucket(from)..=bucket(to) {
            let left = start + index as f64 * width;
            let covered = to.min(left + width) - from.max(left);
            if covered > 0.0 {
                speech[index] += covered;
                overlap[index] += covered * line.overlap_speakers.len() as f64;
                *speakers[index].entry(line.speaker).or_default() += covered;
            }
        }
    }
    // Density saturates as soon as anyone talks, so rate, turns and overlap
    // carry the variation within continuous speech.
    let raw: Vec<f64> = (0..count)
        .map(|b| {
            let density = (speech[b] / width).min(1.0);
            let rate = (words[b] / width / 3.5).min(1.0);
            let turn = (turns[b] / 2.0_f64).min(1.0);
            let overlapped = (overlap[b] / width).min(1.0);
            0.40 * density + 0.25 * rate + 0.22 * turn + 0.13 * overlapped
        })
        .collect();
    let peak = raw.iter().copied().fold(0.0, f64::max);
    let values = if peak > 0.0 {
        raw.iter()
            .map(|value| (value / peak).clamp(0.0, 1.0).powf(0.75))
            .collect()
    } else {
        raw
    };
    // A third colour in a column of about ten dots is noise.
    let speaker_mix = speakers
        .into_iter()
        .map(|times| {
            let mut top = longest_first(times);
            top.truncate(2);
            let total: f64 = top.iter().map(|(_, seconds)| seconds).sum();
            top.into_iter()
                .map(|(speaker, seconds)| BucketShare {
                    speaker,
                    share: seconds / total,
                })
                .collect()
        })
        .collect();
    Energy {
        values,
        speaker_mix,
        span_start: start,
        span_end: end,
    }
}

#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SpeakerActivity {
    /// Voices with a stable number. A voice still being separated is listed in
    /// `shares` but not counted: most of those join an existing speaker.
    pub speakers_found: usize,
    pub shares: Vec<SpeakerShare>,
    pub energy: Energy,
}

/// How far the recording clock has got, for the graph's right edge.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Clock {
    /// File, finished or reopened transcript: the lines are the whole span.
    Stopped,
    Paused(f64),
    Recording(f64),
}

/// Snapshots go out about 30 times a second while the level meter moves, so
/// nothing here is recomputed unless its input changed.
#[derive(Debug, Default)]
pub struct Tracker {
    shares_key: Option<u64>,
    energy_key: Option<(Option<u64>, Option<u64>)>,
    shares: Vec<SpeakerShare>,
    energy: Energy,
}
impl Tracker {
    /// `revision` must change whenever `lines` does.
    pub fn update(
        &mut self,
        lines: &[Line],
        revision: u64,
        clock: Clock,
        numbered: impl Fn(i64) -> bool,
    ) -> SpeakerActivity {
        if self.shares_key != Some(revision) {
            self.shares = shares(lines);
            self.shares_key = Some(revision);
        }
        // While recording, the graph follows the lines once per second instead
        // of rescanning a long meeting on every word.
        let (key, end) = match clock {
            Clock::Stopped => ((Some(revision), None), None),
            Clock::Paused(seconds) => ((Some(revision), Some(whole(seconds))), Some(seconds)),
            Clock::Recording(seconds) => ((None, Some(whole(seconds))), Some(seconds)),
        };
        if self.energy_key != Some(key) {
            self.energy = energy(lines, ENERGY_BUCKETS, end.map(|end| whole(end) as f64));
            self.energy_key = Some(key);
        }
        SpeakerActivity {
            speakers_found: self
                .shares
                .iter()
                .filter(|share| share.speaker != UNKNOWN_SPEAKER && numbered(share.speaker))
                .count(),
            shares: self.shares.clone(),
            energy: self.energy.clone(),
        }
    }
}
fn whole(seconds: f64) -> u64 {
    seconds.max(0.0) as u64
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::transcript::{Uuid, Word};

    fn line(speaker: i64, start: f64, end: f64, words: usize) -> Line {
        let step = (end - start) / words.max(1) as f64;
        Line {
            id: Uuid::new_v4(),
            speaker,
            start,
            end,
            words: (0..words)
                .map(|i| {
                    let t0 = start + i as f64 * step;
                    Word::new(t0, t0 + step, "word".into(), 1.0)
                })
                .collect(),
            overlap_speakers: Vec::new(),
            speaker_margin: 1.0,
            translations: Default::default(),
            stale_translations: Default::default(),
            edited_translations: Default::default(),
            suppressed_translations: Default::default(),
            edited_text: None,
        }
    }

    #[test]
    fn shares_are_longest_first_with_a_stable_order_for_ties() {
        let lines = [
            line(4, 0.0, 2.0, 2),
            line(7, 2.0, 8.0, 6),
            line(1, 8.0, 10.0, 2),
            line(7, 12.0, 11.0, 1),
        ];
        let result = shares(&lines);
        assert_eq!(
            result
                .iter()
                .map(|s| (s.speaker, s.seconds, s.fraction))
                .collect::<Vec<_>>(),
            [(7, 6.0, 0.6), (1, 2.0, 0.2), (4, 2.0, 0.2)]
        );
        assert!(shares(&[]).is_empty());
    }

    #[test]
    fn a_zero_length_transcript_has_no_graph_and_no_division_by_zero() {
        let result = shares(&[line(0, 3.0, 3.0, 1)]);
        assert_eq!((result[0].seconds, result[0].fraction), (0.0, 0.0));
        let graph = energy(&[line(0, 3.0, 3.0, 1)], 8, None);
        assert!(graph.values.is_empty());
        assert_eq!((graph.span_start, graph.span_end), (3.0, 3.0));
        assert_eq!(energy(&[], 8, Some(4.0)).span_end, 4.0);
    }

    #[test]
    fn graph_separates_speakers_and_leaves_silence_empty() {
        let lines = [line(0, 0.0, 2.0, 8), line(1, 6.0, 8.0, 2)];
        let graph = energy(&lines, 8, Some(10.0));
        assert_eq!((graph.span_start, graph.span_end), (0.0, 10.0));
        assert_eq!(graph.values.len(), 8);
        assert_eq!(graph.values[0], 1.0);
        assert_eq!(graph.values[3], 0.0);
        assert!(graph.speaker_mix[3].is_empty());
        assert_eq!(graph.values[7], 0.0);
        assert_eq!(graph.speaker_mix[0][0].speaker, 0);
        assert_eq!(graph.speaker_mix[5][0].speaker, 1);
        assert!(graph.values[5] < graph.values[0]);
    }

    #[test]
    fn a_bucket_keeps_its_two_longest_speakers() {
        let lines = [
            line(0, 0.0, 5.0, 1),
            line(1, 5.0, 8.0, 1),
            line(2, 8.0, 10.0, 1),
        ];
        let graph = energy(&lines, 1, None);
        assert_eq!(
            graph.speaker_mix[0]
                .iter()
                .map(|s| (s.speaker, s.share))
                .collect::<Vec<_>>(),
            [(0, 0.625), (1, 0.375)]
        );
    }

    #[test]
    fn tracker_recomputes_only_when_its_input_changes() {
        let mut tracker = Tracker::default();
        let first = [line(0, 0.0, 4.0, 4)];
        let both = [line(0, 0.0, 4.0, 4), line(1, 4.0, 8.0, 4)];
        let known = |_| true;
        let start = tracker.update(&first, 1, Clock::Recording(5.1), known);
        // Same revision and second: the lines are not read again.
        assert_eq!(
            tracker.update(&both, 1, Clock::Recording(5.9), known),
            start
        );
        // A new revision updates the shares at once, the graph a second later.
        let next = tracker.update(&both, 2, Clock::Recording(5.95), known);
        assert_eq!(next.shares.len(), 2);
        assert_eq!(next.energy, start.energy);
        let later = tracker.update(&both, 2, Clock::Recording(9.0), known);
        assert_eq!(later.energy.span_end, 9.0);
        // The clock stands still while paused, so late lines count at once.
        let paused = tracker.update(&first, 3, Clock::Paused(9.0), known);
        assert_ne!(paused.energy, later.energy);
        let stopped = tracker.update(&both, 4, Clock::Stopped, known);
        assert_eq!(stopped.energy.span_end, 8.0);
    }

    #[test]
    fn found_speakers_exclude_unknown_and_unnumbered_voices() {
        let lines = [
            line(0, 0.0, 4.0, 4),
            line(3, 4.0, 5.0, 1),
            line(UNKNOWN_SPEAKER, 5.0, 6.0, 1),
        ];
        let result = Tracker::default().update(&lines, 1, Clock::Stopped, |id| id != 3);
        assert_eq!(result.speakers_found, 1);
        assert_eq!(result.shares.len(), 3);
    }
}
