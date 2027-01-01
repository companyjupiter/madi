use super::*;
use crate::capture_pipeline::OwnedWav;
use madi_core::preview::{self, Scheduler, SourceGate};
use std::collections::VecDeque;

pub(super) struct LivePreview {
    pub scheduler: Scheduler<OwnedWav>,
    pub segments_pending: usize,
    /// The engine labels speakers up to the preview, not only up to the commit.
    /// Without it, rows printed just before a commit would briefly regroup the
    /// provisional text that commit is about to replace.
    pub labelled: bool,
    /// The engine can work out the speakers without decoding words.
    pub hears: bool,
    enabled: bool,
    /// The preview lane runs: the language is known and previews are on.
    words: bool,
    /// When each sentence still in the engine's queue ended.
    ended: VecDeque<Instant>,
    /// Finished sentences wait too long, so previews leave them the engine.
    behind: bool,
    source: SourceGate,
    /// When the running preview was sent, and when the next one may be.
    sent: Option<Instant>,
    resume: Option<Instant>,
    /// When each word behind `Snapshot::partial` was spoken.
    times: Vec<f64>,
}
/// A sentence that just ended waits for the running preview. A fast engine
/// never notices; a slow one leaves a third of its time to finished sentences.
fn pause_after(cost: Duration) -> Duration {
    if cost < Duration::from_millis(700) {
        Duration::ZERO
    } else {
        cost / 2
    }
}
/// A preview costs as much as a sentence. Once a sentence took longer than 4 s
/// to appear there is no room for both; below 3 s there is again.
fn falls_behind(behind: bool, waited: Duration) -> bool {
    waited > Duration::from_secs(if behind { 3 } else { 4 })
}
impl LivePreview {
    pub fn new(enabled: bool, language_selected: bool) -> Self {
        let mut scheduler = Scheduler::default();
        if language_selected {
            scheduler.start();
        }
        Self {
            scheduler,
            enabled,
            words: enabled && language_selected,
            ended: VecDeque::new(),
            behind: false,
            segments_pending: 0,
            labelled: false,
            hears: false,
            source: SourceGate::default(),
            sent: None,
            resume: None,
            times: Vec::new(),
        }
    }
    /// The engine takes sentences in order, so the first one in is the first out.
    pub fn sentences_pending(&mut self, count: usize, now: Instant) {
        self.segments_pending = count;
        while self.ended.len() > count {
            let waited = now.duration_since(self.ended.pop_front().unwrap());
            // On a Mac the engine is far ahead of any speaker.
            self.behind = cfg!(windows) && falls_behind(self.behind, waited);
        }
        self.ended.resize(count, now);
    }
}
impl Worker {
    pub(super) async fn pump_preview(&mut self) {
        let (Some(preview), Some(run)) = (&mut self.live_preview, self.run) else {
            return;
        };
        let aged = self.translations.last_preview_admit.is_none_or(|last| {
            last.elapsed()
                >= Duration::from_secs(if self.translations.policy.depth <= 6 {
                    2
                } else {
                    4
                })
        });
        let words = preview.words && !preview.behind;
        let admitted = if words {
            preview.resume.is_none_or(|at| Instant::now() >= at)
                // On a Mac both engines share one chip. On Windows the translation
                // has the processor to itself, or yields on the chip.
                && (cfg!(windows) || !self.translations.dna_busy || aged)
        } else {
            preview.hears
        };
        preview.scheduler.set_admitted(
            self.state.phase == ViewPhase::Recording
                && preview.segments_pending == 0
                && admitted
                && !self.closing,
        );
        if let Some((wav, offset)) = preview.scheduler.take_ready() {
            if !words {
                match self.session.hear(run, wav.clone(), offset).await {
                    Ok(true) => preview.scheduler.submitted(String::new()),
                    Ok(false) => preview.scheduler.retry((wav, offset)),
                    Err(error) => {
                        eprintln!("speakers ahead of the sentence: {error}");
                        preview.scheduler.stop();
                    }
                }
                return;
            }
            let shown = self
                .store
                .displayed_words(offset)
                .into_iter()
                .map(|word| word.text)
                .collect::<Vec<_>>();
            let forced = preview::forced_prefix(&shown, &preview.source.committed_text());
            match self
                .session
                .preview(run, wav.clone(), offset, forced.clone())
                .await
            {
                Ok(true) => {
                    preview.scheduler.submitted(forced);
                    preview.sent = Some(Instant::now());
                    self.translations.last_preview_admit = Some(Instant::now());
                }
                Ok(false) => {
                    // Capture/engine events can race this owner. The executor checks
                    // recording phase, language lock and committed backlog again.
                    preview.scheduler.retry((wav, offset));
                }
                Err(error) => {
                    // Preview is best-effort. Keep draining the authoritative
                    // engine fault/completion so committed text is finalized
                    // and archived even when this admission races teardown.
                    eprintln!("live preview admission: {error}");
                    preview.scheduler.stop();
                }
            }
        }
    }
    pub(super) fn partial_speakers(&self) -> Vec<preview::SpeakerRun> {
        match &self.live_preview {
            Some(preview) if preview.labelled => {
                preview::speaker_runs(&self.state.partial, &preview.times, |time| {
                    self.store.speaker_at(time)
                })
            }
            _ => Vec::new(),
        }
    }
    fn live_partial(&mut self, text: String, times: Vec<f64>) {
        if preview::bounded_partial(&text)
            && !personal_vocabulary::canonically_equal(&self.state.partial, &text)
        {
            if let Some(preview) = &mut self.live_preview {
                preview.source.commit(&text);
                preview.times = times;
            }
            self.state.partial = text;
            if self.render.is_none() {
                self.render = Some(Instant::now() + Duration::from_millis(33));
            }
        }
    }
    pub(super) fn preview_event(&mut self, event: &Event) -> bool {
        let Some(preview) = &mut self.live_preview else {
            return false;
        };
        let running = preview.scheduler.in_flight();
        let consumed = preview.scheduler.consume(event);
        if running
            && !preview.scheduler.in_flight()
            && let Some(sent) = preview.sent.take()
        {
            preview.resume = Some(Instant::now() + pause_after(sent.elapsed()));
        }
        if let Some(text) = consumed {
            if let Some(text) = text {
                let times = preview.scheduler.times().to_vec();
                self.live_partial(text, times);
            }
            return true;
        }
        match event {
            // SessionController consults the current toggle at language lock;
            // toggling after an already-started lane does not stop that lane.
            Event::LanguageDetected(_) => {
                preview.words |= self
                    .preferences
                    .as_ref()
                    .map_or(preview.enabled, |preferences| {
                        preferences.snapshot().settings.live_preview_enabled
                    });
                preview.scheduler.start()
            }
            Event::WordSectionBegin => preview.source.reset(),
            Event::Partial { t0, text } => {
                let shown = preview::trim_by_count(text, self.store.displayed_words(*t0).len());
                self.live_partial(shown, Vec::new());
            }
            _ => (),
        }
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_slow_previews_are_spaced_out() {
        assert_eq!(pause_after(Duration::from_millis(450)), Duration::ZERO);
        assert_eq!(pause_after(Duration::from_secs(2)), Duration::from_secs(1));
    }
    #[test]
    fn previews_stop_while_sentences_wait_too_long() {
        let after = |behind, tenths: u64| falls_behind(behind, Duration::from_millis(tenths * 100));
        assert!(!after(false, 39));
        assert!(after(false, 41));
        assert!(after(true, 31));
        assert!(!after(true, 29));
    }
    #[test]
    fn a_wait_runs_from_the_end_of_that_sentence() {
        let mut preview = LivePreview::new(true, true);
        let start = Instant::now();
        let at = |seconds| start + Duration::from_secs(seconds);
        preview.sentences_pending(1, at(0));
        preview.sentences_pending(2, at(3)); // the second one ends
        preview.sentences_pending(1, at(5)); // the first one took 5 s
        assert_eq!(preview.ended, [at(3)]);
        assert_eq!(preview.behind, cfg!(windows));
        preview.sentences_pending(0, at(5)); // the second one only 2
        assert!(!preview.behind);
        assert_eq!(preview.segments_pending, 0);
    }
}
