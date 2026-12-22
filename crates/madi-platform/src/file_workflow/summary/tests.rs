use super::super::reconciliation::tests::{WORDS, answer, setup, start, until};
use super::*;
use std::path::Path;
use tokio::time::timeout;

async fn turn(root: &Path, n: usize) -> String {
    timeout(Duration::from_secs(15), async {
        loop {
            if let Ok(text) = std::fs::read_to_string(root.join(format!("turn-{n}"))) {
                return text;
            }
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
    })
    .await
    .expect("summary turn deadline")
}
async fn request(w: &FileWorkflow, minutes: u32) -> Snapshot {
    w.edit(w.snapshot().generation, Edit::Summarize { minutes })
        .await
        .unwrap()
}
/// Reopen the saved transcript with lines spread over the clock.
async fn spread(root: &Path, w: &FileWorkflow, times: &[&str]) {
    let mut markdown = "# Transcript\n\n".to_owned();
    for (i, time) in times.iter().enumerate() {
        markdown.push_str(&format!("- **[{time}] 화자 {}** Row{i}.\n", i % 2 + 1));
    }
    let path = root.join("spread.md");
    std::fs::write(&path, markdown).unwrap();
    let opened = w.open_archive(w.snapshot().generation, path).await.unwrap();
    assert_eq!(opened.lines.len(), times.len());
}
fn texts(state: &Snapshot) -> Vec<Option<&str>> {
    let sections = &state.summary.sections;
    sections.iter().map(|s| s.text.as_deref()).collect()
}

#[tokio::test]
async fn summary_uses_given_names_and_saves_beside_transcript() {
    let (root, w, _, path) = setup(false, true, WORDS).await;
    let done = start(&w, path).await;
    assert_eq!(done.summary.status, SummaryStatus::Idle);
    let name = Edit::SpeakerName {
        speaker: 1,
        name: "김부장".into(),
    };
    w.edit(done.generation, name).await.unwrap();
    assert_eq!(request(&w, 7).await.summary.status, SummaryStatus::Idle);
    let sent: Edit = serde_json::from_str(r#"{"type":"summarize","minutes":10}"#).unwrap();
    assert!(matches!(sent, Edit::Summarize { minutes: 10 }));

    let state = request(&w, 5).await;
    assert_eq!(state.summary.status, SummaryStatus::Generating);
    assert_eq!(texts(&state), [None]);
    // A second press is inert while generating.
    assert_eq!(request(&w, 5).await.summary.remaining, 1);
    let prompt = turn(root.path(), 1).await;
    // Unnamed speakers stay out of the prompt.
    assert!(prompt.contains("김부장: Row1."), "{prompt}");
    assert!(!prompt.contains("화자"), "{prompt}");
    answer(root.path(), 1, "## 요약\n- 보고를 했다.\n- 보고를 했다.");
    let state = until(&w, |s| s.summary.status == SummaryStatus::Ready).await;
    assert_eq!(texts(&state), [Some("- 보고를 했다.")]);

    let transcript = state.archive.transcript.clone().unwrap();
    let state = w.edit(state.generation, Edit::SaveSummary).await.unwrap();
    assert!(state.summary.saved, "{:?}", state.archive.error);
    let stem = transcript.file_stem().unwrap().to_string_lossy();
    let saved = transcript.with_file_name(format!("{stem} 요약.md"));
    let saved = std::fs::read_to_string(saved).unwrap();
    assert!(saved.contains("]\n- 보고를 했다."), "{saved}");
    w.shutdown().await.unwrap();
}

#[tokio::test]
async fn sections_arrive_one_by_one_and_a_failed_one_stays_empty() {
    let (root, w, _, path) = setup(false, true, WORDS).await;
    start(&w, path).await;
    spread(root.path(), &w, &["00:10", "05:10", "12:00"]).await;
    assert_eq!(request(&w, 5).await.summary.remaining, 3);
    turn(root.path(), 1).await;
    answer(root.path(), 1, "- 첫째");
    let state = until(&w, |s| s.summary.remaining == 2).await;
    assert_eq!(state.summary.status, SummaryStatus::Generating);
    assert_eq!(texts(&state), [Some("- 첫째"), None, None]);
    turn(root.path(), 2).await;
    answer(root.path(), 2, "");
    turn(root.path(), 3).await;
    answer(root.path(), 3, "- 셋째");
    let state = until(&w, |s| s.summary.status == SummaryStatus::Ready).await;
    assert_eq!(texts(&state), [Some("- 첫째"), None, Some("- 셋째")]);
    w.shutdown().await.unwrap();
}

#[tokio::test]
async fn another_length_replaces_the_unfinished_run() {
    let (root, w, _, path) = setup(false, true, WORDS).await;
    start(&w, path).await;
    spread(root.path(), &w, &["00:10", "05:10", "12:00"]).await;
    request(&w, 5).await;
    turn(root.path(), 1).await;
    let state = timeout(Duration::from_secs(15), request(&w, 10))
        .await
        .unwrap();
    assert_eq!((state.summary.minutes, state.summary.remaining), (10, 2));
    assert_eq!(texts(&state), [None, None]);
    w.shutdown().await.unwrap();
}

#[tokio::test]
async fn missing_model_is_reported_and_retry_remains_possible() {
    let (_root, w, _, path) = setup(false, false, WORDS).await;
    start(&w, path).await;
    for _ in 0..2 {
        let state = request(&w, 5).await;
        assert_eq!(state.summary.status, SummaryStatus::ModelMissing);
    }
    w.shutdown().await.unwrap();
}

#[tokio::test]
async fn reset_and_quit_retire_unfinished_summaries() {
    let (root, w, _, path) = setup(false, true, WORDS).await;
    let done = start(&w, path.clone()).await;
    request(&w, 5).await;
    turn(root.path(), 1).await;
    let state = timeout(Duration::from_secs(15), w.reset(done.generation))
        .await
        .unwrap()
        .unwrap();
    assert_eq!(state.summary.status, SummaryStatus::Idle);
    assert!(state.summary.sections.is_empty());
    let again = start(&w, path).await;
    assert_eq!(again.summary.status, SummaryStatus::Idle);
    request(&w, 5).await;
    timeout(Duration::from_secs(15), w.shutdown())
        .await
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn summary_waits_for_the_corrected_transcript() {
    let (root, w, _, path) = setup(true, true, WORDS).await;
    start(&w, path).await;
    until(&w, |s| s.reconciling).await;
    assert_eq!(request(&w, 5).await.summary.status, SummaryStatus::Idle);
    turn(root.path(), 1).await;
    answer(root.path(), 1, "OK");
    until(&w, |s| !s.reconciling).await;
    request(&w, 5).await;
    turn(root.path(), 2).await;
    answer(root.path(), 2, "- 끝");
    until(&w, |s| s.summary.status == SummaryStatus::Ready).await;
    w.shutdown().await.unwrap();
}

/// Prints the summary of a transcript file for a person to judge.
#[cfg(target_os = "macos")]
#[tokio::test]
#[ignore = "requires explicitly selected installed DNA model and engine"]
async fn actual_dna_summarizes_a_transcript_file() {
    let required = |name| PathBuf::from(std::env::var_os(name).expect(name));
    let (root, config, _) = crate::file_session::tests::fixture("", WORDS);
    let resources = translation::Resources::new(
        crate::model_assets::Locations {
            bundle_resources: root.path().into(),
            bundle_executables: required("MADI_PROBE_BIN"),
            support: required("MADI_PROBE_MODELS"),
        },
        madi_core::assets::TranslationVariant::Quality4B,
    );
    let w = FileWorkflow::with_translation(config, None, Some(resources), |_| {}).unwrap();
    let transcript = required("MADI_PROBE_TRANSCRIPT");
    w.open_archive(w.snapshot().generation, transcript)
        .await
        .unwrap();
    for minutes in MINUTES {
        let began = Instant::now();
        request(&w, minutes).await;
        let state = timeout(Duration::from_secs(1200), async {
            loop {
                let state = w.snapshot();
                if state.summary.status != SummaryStatus::Generating {
                    return state;
                }
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
        })
        .await
        .unwrap();
        let text = summary::render(&state.summary.sections);
        if let Some(path) = std::env::var_os("MADI_PROBE_SNAPSHOT") {
            std::fs::write(path, serde_json::to_vec(&state).unwrap()).unwrap();
        }
        eprintln!("== {minutes} min, {:?}\n{text}\n", began.elapsed());
        assert!(state.summary.sections.iter().all(|s| s.text.is_some()));
    }
    w.shutdown().await.unwrap();
}
