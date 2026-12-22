//! On-demand time-window summary on the session's existing DNA broker. A
//! request reads one transcript snapshot; reset and shutdown retire it.
use super::*;
use crate::dna_broker::{self, ClientLease, Request, RequestId};
use madi_core::{
    dna::Priority,
    summary::{self, MINUTES, Section, Spoken},
};

#[cfg(test)]
mod tests;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum SummaryStatus {
    #[default]
    Idle,
    Generating,
    /// At least one section has text.
    Ready,
    Failed,
    ModelMissing,
}
#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SummarySnapshot {
    pub minutes: u32,
    pub status: SummaryStatus,
    /// Filled in one by one while generating.
    pub sections: Vec<Section>,
    /// Sections still waiting for the model.
    pub remaining: usize,
    pub saved: bool,
}
impl Default for SummarySnapshot {
    fn default() -> Self {
        Self {
            minutes: MINUTES[0],
            status: SummaryStatus::Idle,
            sections: Vec::new(),
            remaining: 0,
            saved: false,
        }
    }
}

#[derive(Default)]
pub(super) struct Summaries {
    client: Option<ClientLease>,
    /// Outstanding requests and the section each one fills.
    requests: Vec<(RequestId, usize)>,
}

impl Worker {
    /// Only names the user typed help a reader; "speaker 2" does not.
    fn spoken_lines(&self) -> Vec<Spoken> {
        self.store
            .lines()
            .iter()
            .map(|line| Spoken {
                start: line.start,
                end: line.end,
                text: match self.state.speaker_names.get(&line.speaker) {
                    Some(name) if !summary::is_placeholder(name) => {
                        format!("{name}: {}", line.text())
                    }
                    _ => line.text(),
                },
            })
            .collect()
    }
    pub(super) async fn summarize(&mut self, minutes: u32) {
        // Correction may still rename speakers or replace text underneath us.
        if self.busy()
            || self.state.reconciling
            || self.state.language_corrections_pending > 0
            || !MINUTES.contains(&minutes)
        {
            return;
        }
        if self.state.summary.status == SummaryStatus::Generating {
            if self.state.summary.minutes == minutes {
                return;
            }
            // Another length replaces the unfinished run and its queued turns.
            self.stop_summary().await;
        }
        let planned = summary::split(&self.spoken_lines(), minutes);
        if planned.is_empty() {
            return;
        }
        self.state.summary = SummarySnapshot {
            minutes,
            ..Default::default()
        };
        if self.summaries.client.is_none() {
            let Some(launch) = self.translations.reconcile_launch() else {
                self.state.summary.status = SummaryStatus::ModelMissing;
                self.publish();
                return;
            };
            match self.translations.broker.attach_owned(launch).await {
                Ok(client) => self.summaries.client = Some(client),
                Err(error) => {
                    eprintln!("summary admission: {error}");
                    self.state.summary.status = SummaryStatus::Failed;
                    self.publish();
                    return;
                }
            }
        }
        let Some(client) = self.summaries.client.as_ref().map(|lease| lease.client) else {
            return;
        };
        for (index, (section, prompt)) in planned.into_iter().enumerate() {
            self.state.summary.sections.push(section);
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
                Ok(id) => self.summaries.requests.push((id, index)),
                Err(error) => eprintln!("summary request: {error}"),
            }
        }
        self.settle_summary();
        self.publish();
    }
    fn settle_summary(&mut self) {
        let summary = &mut self.state.summary;
        summary.remaining = self.summaries.requests.len();
        summary.status = if summary.remaining > 0 {
            SummaryStatus::Generating
        } else if summary.sections.iter().any(|s| s.text.is_some()) {
            SummaryStatus::Ready
        } else {
            SummaryStatus::Failed
        };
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
        let requests = &mut self.summaries.requests;
        let Some(position) = requests.iter().position(|(id, _)| id == request) else {
            return;
        };
        let (_, index) = requests.remove(position);
        self.state.summary.sections[index].text = text.as_deref().and_then(summary::clean);
        self.settle_summary();
        self.publish();
    }
    /// Write the summary beside this session's own transcript.
    pub(super) async fn save_summary(&mut self) {
        if self.state.summary.status != SummaryStatus::Ready || self.state.summary.saved {
            return;
        }
        let text = summary::render(&self.state.summary.sections);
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
        self.summaries.requests.clear();
        if let Some(mut client) = self.summaries.client.take()
            && let Err(error) = client.detach().await
        {
            eprintln!("summary stop: {error}");
        }
    }
}
