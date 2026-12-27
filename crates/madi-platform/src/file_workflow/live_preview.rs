use super::*;
use crate::capture_pipeline::OwnedWav;
use madi_core::preview::{self, Scheduler, SourceGate};

pub(super) struct LivePreview {
    pub scheduler: Scheduler<OwnedWav>,
    pub segments_pending: usize,
    /// The engine labels speakers up to the preview, not only up to the commit.
    /// Without it, rows printed just before a commit would briefly regroup the
    /// provisional text that commit is about to replace.
    pub labelled: bool,
    enabled: bool,
    source: SourceGate,
    /// When each word behind `Snapshot::partial` was spoken.
    times: Vec<f64>,
}
impl LivePreview {
    pub fn new(enabled: bool, language_selected: bool) -> Self {
        let mut scheduler = Scheduler::default();
        if enabled && language_selected {
            scheduler.start();
        }
        Self {
            scheduler,
            enabled,
            segments_pending: 0,
            labelled: false,
            source: SourceGate::default(),
            times: Vec::new(),
        }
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
        preview.scheduler.set_admitted(
            self.state.phase == ViewPhase::Recording
                && preview.segments_pending == 0
                && (!self.translations.dna_busy || aged)
                && !self.closing,
        );
        if let Some((wav, offset)) = preview.scheduler.take_ready() {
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
        if let Some(text) = preview.scheduler.consume(event) {
            if let Some(text) = text {
                let times = preview.scheduler.times().to_vec();
                self.live_partial(text, times);
            }
            return true;
        }
        match event {
            // SessionController consults the current toggle at language lock;
            // toggling after an already-started lane does not stop that lane.
            Event::LanguageDetected(_)
                if self
                    .preferences
                    .as_ref()
                    .map_or(preview.enabled, |preferences| {
                        preferences.snapshot().settings.live_preview_enabled
                    }) =>
            {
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
