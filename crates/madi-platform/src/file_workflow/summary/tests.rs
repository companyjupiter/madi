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
async fn request(w: &FileWorkflow, view: View, template: Option<Template>) -> Snapshot {
    w.edit(w.snapshot().generation, Edit::Summarize { view, template })
        .await
        .unwrap()
}
fn ready(text: &str) -> SummaryState {
    SummaryState::Ready { text: text.into() }
}

#[tokio::test]
async fn summary_uses_names_saves_beside_transcript_and_template_drops_both_views() {
    let (root, w, _, path) = setup(false, true, WORDS).await;
    let done = start(&w, path).await;
    assert_eq!(done.summary.overall, SummaryState::Idle);
    w.edit(
        done.generation,
        Edit::SpeakerName {
            speaker: 1,
            name: "김부장".into(),
        },
    )
    .await
    .unwrap();

    let state = request(&w, View::Overall, None).await;
    assert_eq!(state.summary.overall, SummaryState::Generating);
    assert_eq!(state.summary.template, Some(Template::Meeting));
    // A second press and a template switch are inert while generating.
    let state = request(&w, View::Overall, Some(Template::Lecture)).await;
    assert_eq!(state.summary.template, Some(Template::Meeting));
    let prompt = turn(root.path(), 1).await;
    assert!(prompt.starts_with("다음 회의록을 요약하세요."), "{prompt}");
    assert!(prompt.contains("김부장: Row1. / 화자2: Row2."), "{prompt}");
    assert!(prompt.contains("미확인: Row4."), "{prompt}");
    answer(
        root.path(),
        1,
        "[요약] 핵심\n[액션]\n- 김부장: 보고\n- 김부장: 보고",
    );
    let expected = "[요약] 핵심\n[액션]\n- 김부장: 보고";
    let state = until(&w, |s| s.summary.overall == ready(expected)).await;

    let transcript = state.archive.transcript.clone().unwrap();
    let state = w.edit(state.generation, Edit::SaveSummary).await.unwrap();
    assert!(state.summary.saved, "{:?}", state.archive.error);
    let stem = transcript.file_stem().unwrap().to_string_lossy();
    let saved = transcript.with_file_name(format!("{stem} 요약.md"));
    assert!(std::fs::read_to_string(saved).unwrap().contains(expected));

    request(&w, View::Speakers, None).await;
    assert!(
        turn(root.path(), 2)
            .await
            .starts_with("다음 회의록을 화자별로")
    );
    answer(root.path(), 2, "■ 김부장: 보고");
    let state = until(&w, |s| s.summary.speakers == ready("■ 김부장: 보고")).await;
    assert_eq!(state.summary.overall, ready(expected));

    let state = request(&w, View::Speakers, Some(Template::Lecture)).await;
    assert_eq!(state.summary.overall, SummaryState::Idle);
    assert!(!state.summary.saved);
    turn(root.path(), 3).await;
    answer(root.path(), 3, "");
    until(&w, |s| s.summary.speakers == SummaryState::Failed).await;
    w.shutdown().await.unwrap();
}

#[tokio::test]
async fn missing_model_is_reported_and_retry_remains_possible() {
    let (_root, w, _, path) = setup(false, false, WORDS).await;
    start(&w, path).await;
    for _ in 0..2 {
        let state = request(&w, View::Overall, None).await;
        assert_eq!(state.summary.overall, SummaryState::ModelMissing);
    }
    w.shutdown().await.unwrap();
}

#[tokio::test]
async fn reset_and_quit_retire_unfinished_summaries() {
    let (root, w, _, path) = setup(false, true, WORDS).await;
    let done = start(&w, path.clone()).await;
    request(&w, View::Overall, None).await;
    turn(root.path(), 1).await;
    let state = timeout(Duration::from_secs(15), w.reset(done.generation))
        .await
        .unwrap()
        .unwrap();
    assert_eq!(state.summary.overall, SummaryState::Idle);
    let again = start(&w, path).await;
    assert_eq!(again.summary.overall, SummaryState::Idle);
    request(&w, View::Overall, None).await;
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
    let state = request(&w, View::Overall, None).await;
    assert_eq!(state.summary.overall, SummaryState::Idle);
    turn(root.path(), 1).await;
    answer(root.path(), 1, "OK");
    until(&w, |s| !s.reconciling).await;
    let state = request(&w, View::Overall, None).await;
    assert_eq!(state.summary.overall, SummaryState::Generating);
    turn(root.path(), 2).await;
    answer(root.path(), 2, "[요약] 끝");
    until(&w, |s| s.summary.overall == ready("[요약] 끝")).await;
    w.shutdown().await.unwrap();
}

#[cfg(target_os = "macos")]
#[tokio::test]
#[ignore = "requires explicitly selected installed DNA model and engine"]
async fn actual_dna_summarizes_short_and_folded_meetings() {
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
    let meeting = [
        (0, "다음 주 금요일에 신제품을 출시하기로 결정하겠습니다."),
        (1, "그러면 제가 수요일까지 보도자료 초안을 작성하겠습니다."),
        (0, "좋습니다. 예산은 오백만 원으로 확정합니다."),
        (1, "배포 전 테스트는 목요일에 제가 진행하겠습니다."),
    ];
    // The second transcript exceeds ONE_SHOT_BYTES, so it must fold.
    for repeat in [1, 64] {
        let count = meeting.len() * repeat;
        let mut markdown = "# Transcript\n\n".to_owned();
        let mut bytes = 0;
        for i in 0..count {
            let (speaker, text) = meeting[i % meeting.len()];
            let item = if repeat == 1 {
                String::new()
            } else {
                format!("안건 {}번. ", i / 4 + 1)
            };
            let at = i * 5;
            bytes += format!("화자{speaker}: {item}{text}").len() + 3;
            markdown.push_str(&format!(
                "- **[{:02}:{:02}] 화자 {}** {item}{text}\n",
                at / 60,
                at % 60,
                speaker + 1
            ));
        }
        assert_eq!(bytes > summary::ONE_SHOT_BYTES, repeat > 1);
        let path = root.path().join(format!("meeting-{repeat}.md"));
        std::fs::write(&path, markdown).unwrap();
        let opened = w.open_archive(w.snapshot().generation, path).await.unwrap();
        assert_eq!(opened.lines.len(), count);
        for view in [View::Overall, View::Speakers] {
            if repeat > 1 && view == View::Speakers {
                continue;
            }
            let began = Instant::now();
            request(&w, view, None).await;
            let state = timeout(Duration::from_secs(1200), async {
                loop {
                    let s = w.snapshot();
                    if !s.summary.clone().busy() {
                        return s;
                    }
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
            })
            .await
            .unwrap();
            let result = state.summary.clone().view(view).clone();
            eprintln!(
                "lines={} {view:?} {:?}\n{result:?}\n",
                count,
                began.elapsed()
            );
            let SummaryState::Ready { text } = result else {
                panic!("summary did not complete")
            };
            assert!(text.contains(if view == View::Overall {
                "[요약]"
            } else {
                "■"
            }));
        }
    }
    w.shutdown().await.unwrap();
}
