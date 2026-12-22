//! On-demand meeting summary on the session's existing DNA broker. A request
//! reads one transcript snapshot; reset and shutdown retire unfinished work.
use super::*;
use crate::dna_broker::{self, ClientLease, Request, RequestId};
use madi_core::{
    dna::Priority,
    summary::{self, Fold, Step, Template, View},
    transcript::UNKNOWN_SPEAKER,
};

#[cfg(test)]
mod tests;

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum SummaryState {
    #[default]
    Idle,
    Generating,
    Ready {
        text: String,
    },
    Failed,
    ModelMissing,
}
#[derive(Clone, Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SummarySnapshot {
    /// None until the first request derives it from the meeting mode.
    pub template: Option<Template>,
    pub overall: SummaryState,
    pub speakers: SummaryState,
    pub saved: bool,
}
impl SummarySnapshot {
    fn view(&mut self, view: View) -> &mut SummaryState {
        match view {
            View::Overall => &mut self.overall,
            View::Speakers => &mut self.speakers,
        }
    }
    fn busy(&self) -> bool {
        [&self.overall, &self.speakers].contains(&&SummaryState::Generating)
    }
}

struct Job {
    view: View,
    fold: Fold,
    requests: Vec<RequestId>,
}
#[derive(Default)]
pub(super) struct Summaries {
    client: Option<ClientLease>,
    jobs: Vec<Job>,
}

impl Worker {
    fn attributed_lines(&self) -> Vec<String> {
        self.store
            .lines()
            .iter()
            .map(|line| {
                let name = if line.speaker == UNKNOWN_SPEAKER {
                    "미확인".into()
                } else {
                    self.state
                        .speaker_names
                        .get(&line.speaker)
                        .cloned()
                        .unwrap_or_else(|| format!("화자{}", line.speaker))
                };
                format!("{name}: {}", line.text())
            })
            .collect()
    }
    pub(super) async fn summarize(&mut self, view: View, template: Option<Template>) {
        // Correction may still rename speakers or replace text underneath us.
        if self.busy()
            || self.state.reconciling
            || self.state.language_corrections_pending > 0
            || self.store.lines().is_empty()
        {
            return;
        }
        let mode = self
            .preferences
            .as_ref()
            .map_or_else(Default::default, |p| p.snapshot().setup.meeting_mode);
        let (default, suffix) = summary::for_mode(mode);
        let current = self.state.summary.template;
        let template = template.or(current).unwrap_or(default);
        if current != Some(template) {
            // Both cached views were shaped by the old template.
            if self.state.summary.busy() {
                return;
            }
            self.state.summary = SummarySnapshot {
                template: Some(template),
                ..Default::default()
            };
        }
        if *self.state.summary.view(view) == SummaryState::Generating {
            return;
        }
        if self.summaries.client.is_none() {
            let Some(launch) = self.translations.reconcile_launch() else {
                *self.state.summary.view(view) = SummaryState::ModelMissing;
                self.publish();
                return;
            };
            match self.translations.broker.attach_owned(launch).await {
                Ok(client) => self.summaries.client = Some(client),
                Err(error) => {
                    eprintln!("summary admission: {error}");
                    *self.state.summary.view(view) = SummaryState::Failed;
                    self.publish();
                    return;
                }
            }
        }
        *self.state.summary.view(view) = SummaryState::Generating;
        if view == View::Overall {
            self.state.summary.saved = false;
        }
        let (fold, step) = Fold::start(&self.attributed_lines(), view, template, suffix);
        let job = Job {
            view,
            fold,
            requests: Vec::new(),
        };
        self.advance_summary(job, step).await;
        self.publish();
    }
    /// Submit a step, or publish its result. A refused submission counts as an
    /// empty reply so the round still drains.
    async fn advance_summary(&mut self, mut job: Job, mut step: Step) {
        loop {
            match step {
                Step::Done(text) => {
                    *self.state.summary.view(job.view) =
                        text.map_or(SummaryState::Failed, |text| SummaryState::Ready { text });
                    return;
                }
                Step::Waiting => break,
                Step::Submit(prompts) => {
                    step = Step::Waiting;
                    let Some(client) = self.summaries.client.as_ref().map(|lease| lease.client)
                    else {
                        step = Step::Done(None);
                        continue;
                    };
                    for prompt in prompts {
                        let request = Request::Turn {
                            prompt,
                            preserve_newlines: true,
                        };
                        match self
                            .translations
                            .broker
                            .submit(client, request, Priority::PostSession)
                            .await
                        {
                            Ok(id) => job.requests.push(id),
                            Err(error) => {
                                eprintln!("summary request: {error}");
                                step = job.fold.complete(None);
                            }
                        }
                    }
                }
            }
        }
        self.summaries.jobs.push(job);
    }
    pub(super) async fn summary_event(&mut self, event: &dna_broker::Event) {
        let dna_broker::Event::Completed {
            client,
            request,
            text,
        } = event
        else {
            return;
        };
        if self
            .summaries
            .client
            .as_ref()
            .is_none_or(|lease| lease.client != *client)
        {
            return;
        }
        let Some(index) = self
            .summaries
            .jobs
            .iter()
            .position(|job| job.requests.contains(request))
        else {
            return;
        };
        let mut job = self.summaries.jobs.remove(index);
        job.requests.retain(|id| id != request);
        let step = job.fold.complete(text.as_deref());
        let done = matches!(step, Step::Done(_));
        self.advance_summary(job, step).await;
        if done {
            self.publish();
        }
    }
    /// Write the overall summary beside this session's own transcript.
    pub(super) async fn save_summary(&mut self) {
        let SummaryState::Ready { text } = self.state.summary.overall.clone() else {
            return;
        };
        if self.state.summary.saved {
            return;
        }
        let writer = self.archive_writer.clone();
        let result = tokio::task::spawn_blocking(move || {
            let mut writer = writer
                .lock()
                .map_err(|_| io::Error::other("archive writer unavailable"))?;
            Ok::<_, io::Error>((
                writer.save_summary(&text),
                writer.last_error().map(str::to_owned),
            ))
        })
        .await
        .map_err(io::Error::other)
        .and_then(|result| result);
        match result {
            Ok((saved, error)) => {
                self.state.summary.saved = saved;
                self.state.archive.error = error;
                if saved {
                    self.state.archive.write_revision =
                        self.state.archive.write_revision.wrapping_add(1);
                }
            }
            Err(error) => self.state.archive.error = Some(error.to_string()),
        }
        self.publish();
    }
    pub(super) async fn stop_summary(&mut self) {
        self.summaries.jobs.clear();
        if let Some(mut client) = self.summaries.client.take()
            && let Err(error) = client.detach().await
        {
            eprintln!("summary stop: {error}");
        }
    }
}
