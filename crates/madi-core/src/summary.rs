//! Post-session summary policy from SummaryEngine, SummaryTemplate and
//! SummaryReplySanitizer. Prompt wording is model-probed: keep it byte-for-byte.
//! The host submits prompts and feeds replies back; this module does no IO.
use crate::{
    setup::MeetingMode,
    transcript::{trim_whitespace_and_newlines, whitespace},
};
use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;
use unicode_normalization::UnicodeNormalization;
use unicode_segmentation::UnicodeSegmentation;

const CHUNK_CHARS: usize = 800;
/// Largest transcript, in UTF-8 bytes, sent to the final prompt whole. Folding
/// is lossy, so anything that fits the engine's context goes one-shot.
pub const ONE_SHOT_BYTES: usize = 24_000;
const DEFAULT_BULLET_CAP: usize = 12;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Template {
    Meeting,
    Lecture,
    Interview,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum View {
    Overall,
    Speakers,
}

/// Default template and prompt nudge derived from the meeting shape.
pub fn for_mode(mode: MeetingMode) -> (Template, &'static str) {
    match mode {
        MeetingMode::General => (Template::Meeting, ""),
        MeetingMode::OneOnOne => (
            Template::Meeting,
            " 1:1 회의이므로 합의된 결정과 후속 조치를 특히 강조하세요.",
        ),
        MeetingMode::Standup => (
            Template::Meeting,
            " 스탠드업이므로 각자의 액션과 블로커를 특히 강조하세요.",
        ),
        MeetingMode::Interview => (Template::Interview, ""),
        MeetingMode::Lecture => (Template::Lecture, ""),
    }
}

impl Template {
    pub fn final_prompt(self, view: View, transcript: &str, suffix: &str) -> String {
        if view == View::Speakers {
            return format!(
                "다음 회의록을 화자별로 정리하세요. 회의록과 같은 언어로. 각 화자마다 '■ 이름: 핵심 발언 1문장. 맡은 일: - 할 일'(맡은 일 없으면 그 부분 생략). 다른 말 없이 이 형식만. 회의록: {transcript}{suffix}"
            );
        }
        match self {
            Self::Meeting => format!(
                "다음 회의록을 요약하세요. 회의록과 같은 언어로 답하세요. 형식: [요약] 핵심을 2-4문장. [액션] 각 줄 '- 담당자: 할 일'(없으면 생략). [결정] 각 줄 '- 결정사항'(없으면 생략). 다른 말 없이 이 형식만. 회의록: {transcript}{suffix}"
            ),
            Self::Lecture => format!(
                "다음 강의/발표 전사를 요약하세요. 반드시 전사와 같은 언어로만 답하세요(전사가 영어면 영어로). 형식: [요약] 핵심을 2-4문장. [요점] 각 줄을 - 요점 형태로 3-5개. [용어] 전사에 등장한 용어 중 가장 중요한 3개만 각 줄 - 용어: 한 줄 설명(없으면 생략). 따옴표 없이, 다른 말 없이 이 형식만. 전사: {transcript}{suffix}"
            ),
            Self::Interview => format!(
                "다음 인터뷰/상담 전사를 요약하세요. 반드시 전사와 같은 언어로만 답하세요(전사가 영어면 영어로). 형식: [요약] 핵심을 2-4문장. [문답] 주요 문답 최대 5쌍, 질문은 - Q: 로 쓰고 바로 아랫줄에 답변을 - A: 로. [후속] 앞으로 하기로 한 일만 각 줄 - 이름: 할 일(없으면 생략). 따옴표 없이, 다른 말 없이 이 형식만. 전사: {transcript}{suffix}"
            ),
        }
    }
    /// What an over-budget chunk must preserve on the way down.
    pub fn condense_prompt(self, chunk: &str) -> String {
        match self {
            Self::Meeting => format!(
                "다음 회의 내용을 화자(이름)·핵심·결정·할 일을 보존하며 간결히 요약하세요. 회의록과 같은 언어로, 군더더기 없이. 내용: {chunk}"
            ),
            Self::Lecture => format!(
                "다음 강의 내용을 주제·핵심 요점·용어(정의)를 보존하며 간결히 요약하세요. 전사와 같은 언어로, 군더더기 없이. 내용: {chunk}"
            ),
            Self::Interview => format!(
                "다음 인터뷰 내용을 질문·답변 짝(누가 물었고 뭐라 답했는지)·후속 조치를 보존하며 간결히 요약하세요. 전사와 같은 언어로, 군더더기 없이. 내용: {chunk}"
            ),
        }
    }
}

fn characters(text: &str) -> usize {
    text.graphemes(true).count()
}

fn section_cap(line: &str) -> Option<usize> {
    [
        ("[요약]", 12),
        ("[액션]", 12),
        ("[결정]", 12),
        ("[요점]", 5),
        ("[용어]", 5),
        ("[문답]", 10),
        ("[후속]", 6),
    ]
    .iter()
    .find_map(|(tag, cap)| line.starts_with(tag).then_some(*cap))
}

/// Keep the final answer when the small model leaks "</think>" and restates.
fn strip_think<'a>(reply: &'a str, head: &str) -> &'a str {
    if !reply.contains("</think>") {
        return reply;
    }
    let carrying = reply
        .split("</think>")
        .filter(|part| part.nfc().collect::<String>().contains(head))
        .last();
    let best = carrying.unwrap_or_else(|| {
        // Swift's max(by:) keeps the first of equally long segments.
        reply.split("</think>").fold("", |best, part| {
            if characters(part) > characters(best) {
                part
            } else {
                best
            }
        })
    });
    trim_whitespace_and_newlines(best)
}

/// Guard small-model repetition loops, think leaks and padded sections. A
/// healthy reply passes through unchanged.
pub fn sanitize(reply: &str, view: View) -> String {
    let head = match view {
        View::Overall => "[요약]",
        View::Speakers => "■",
    };
    let mut out = Vec::new();
    let mut seen = BTreeSet::new();
    let (mut blank_run, mut cap, mut in_section) = (0, DEFAULT_BULLET_CAP, 0);
    for raw in strip_think(reply, head).split('\n') {
        // Swift String identity is canonical equivalence.
        let line: String = raw.trim_matches(whitespace).nfc().collect();
        if line.is_empty() {
            blank_run += 1;
            if blank_run == 1 {
                out.push(raw);
            }
            continue;
        }
        blank_run = 0;
        let section = line
            .starts_with('[')
            .then(|| section_cap(&line).unwrap_or(DEFAULT_BULLET_CAP));
        if !seen.insert(line) {
            continue;
        }
        if let Some(section) = section {
            cap = section;
            in_section = 0;
        } else {
            in_section += 1;
            if in_section > cap {
                continue;
            }
        }
        out.push(raw);
    }
    trim_whitespace_and_newlines(&out.join("\n")).to_owned()
}

#[derive(Debug, PartialEq, Eq)]
pub enum Step {
    /// Submit in order, then pass every reply to `Fold::complete`.
    Submit(Vec<String>),
    Waiting,
    Done(Option<String>),
}

/// One summary request. Transcripts beyond the one-shot budget are condensed in
/// chunks, then folded until one request fits.
#[derive(Debug)]
pub struct Fold {
    view: View,
    template: Template,
    suffix: &'static str,
    round: usize,
    remaining: usize,
    parts: Vec<String>,
    last: bool,
}
impl Fold {
    /// `lines` are speaker-attributed ("이름: 발언").
    pub fn start(
        lines: &[String],
        view: View,
        template: Template,
        suffix: &'static str,
    ) -> (Self, Step) {
        let mut fold = Self {
            view,
            template,
            suffix,
            round: 0,
            remaining: 0,
            parts: Vec::new(),
            last: false,
        };
        let joined = lines.join(" / ").replace('\n', " ");
        let full = trim_whitespace_and_newlines(&joined);
        let step = if full.is_empty() {
            Step::Done(None)
        } else if full.len() <= ONE_SHOT_BYTES {
            fold.finish_with(full)
        } else {
            fold.next_round(&chunks(lines))
        };
        (fold, step)
    }
    fn finish_with(&mut self, text: &str) -> Step {
        self.last = true;
        self.remaining = 1;
        Step::Submit(vec![self.template.final_prompt(
            self.view,
            text,
            self.suffix,
        )])
    }
    fn next_round(&mut self, texts: &[String]) -> Step {
        self.round += 1;
        let batches = batches(texts);
        // Swift asks for a summary of nothing when every condense reply failed;
        // that invites an invented meeting, so report the failure instead.
        let Some(first) = batches.first() else {
            return Step::Done(None);
        };
        if batches.len() == 1 || self.round > 4 {
            let text: String = first.join(" ").graphemes(true).take(CHUNK_CHARS).collect();
            return self.finish_with(&text);
        }
        self.remaining = batches.len();
        self.parts.clear();
        Step::Submit(
            batches
                .iter()
                .map(|batch| self.template.condense_prompt(&batch.join(" ")))
                .collect(),
        )
    }
    pub fn complete(&mut self, reply: Option<&str>) -> Step {
        if self.remaining == 0 {
            return Step::Waiting;
        }
        self.remaining -= 1;
        let reply = trim_whitespace_and_newlines(reply.unwrap_or_default());
        if self.last {
            let text = sanitize(reply, self.view);
            return Step::Done((!text.is_empty()).then_some(text));
        }
        // Clean each part so a repetition loop cannot compound between rounds.
        let text = sanitize(reply, View::Overall);
        if !text.is_empty() {
            self.parts.push(text);
        }
        if self.remaining > 0 {
            return Step::Waiting;
        }
        let parts = std::mem::take(&mut self.parts);
        self.next_round(&parts)
    }
}

/// Group whole lines; one over-budget line remains its own chunk.
fn chunks(lines: &[String]) -> Vec<String> {
    let mut out = Vec::new();
    let mut current = String::new();
    for line in lines {
        let merged = if current.is_empty() {
            line.clone()
        } else {
            format!("{current} / {line}")
        };
        if characters(&merged) > CHUNK_CHARS && !current.is_empty() {
            out.push(std::mem::replace(&mut current, line.clone()));
        } else {
            current = merged;
        }
    }
    if !current.is_empty() {
        out.push(current);
    }
    out
}
fn batches(texts: &[String]) -> Vec<Vec<&str>> {
    let mut out = Vec::new();
    let mut current: Vec<&str> = Vec::new();
    let mut length = 0;
    for text in texts {
        let count = characters(text);
        if length + count + 3 > CHUNK_CHARS && !current.is_empty() {
            out.push(std::mem::replace(&mut current, vec![text]));
            length = count;
        } else {
            current.push(text);
            length += count + 3;
        }
    }
    if !current.is_empty() {
        out.push(current);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn submitted(step: Step) -> Vec<String> {
        match step {
            Step::Submit(prompts) => prompts,
            other => panic!("expected prompts, got {other:?}"),
        }
    }

    #[test]
    fn fitting_transcript_is_sent_whole_and_reply_is_cleaned() {
        let lines = ["김: 안녕\n하세요".into(), "이: 네".into()];
        let (mut fold, step) = Fold::start(&lines, View::Overall, Template::Meeting, " 강조");
        let prompts = submitted(step);
        assert_eq!(prompts.len(), 1);
        assert!(prompts[0].ends_with("회의록: 김: 안녕 하세요 / 이: 네 강조"));
        assert_eq!(
            fold.complete(Some("초안</think>\n[요약] 끝\n")),
            Step::Done(Some("[요약] 끝".into()))
        );
        assert_eq!(fold.complete(Some("late")), Step::Waiting);
    }

    #[test]
    fn long_transcript_folds_until_one_request_fits() {
        let lines: Vec<String> = (0..300)
            .map(|i| format!("김: {i} {}", "가".repeat(60)))
            .collect();
        let (mut fold, step) = Fold::start(&lines, View::Overall, Template::Lecture, "");
        let mut prompts = submitted(step);
        assert!(prompts.len() > 1);
        assert!(prompts.iter().all(|p| p.starts_with("다음 강의 내용을")));
        let mut rounds = 0;
        loop {
            rounds += 1;
            assert!(rounds <= 5);
            let mut next = Step::Waiting;
            for i in 0..prompts.len() {
                next = fold.complete(Some(&format!("part {rounds}-{i} {}", "나".repeat(100))));
            }
            match next {
                Step::Submit(p) => prompts = p,
                Step::Done(text) => {
                    assert!(text.is_some());
                    break;
                }
                Step::Waiting => panic!("round did not advance"),
            }
        }
        assert!(prompts[0].starts_with("다음 강의/발표 전사를"));
    }

    #[test]
    fn empty_and_wholly_failed_requests_report_failure() {
        let blank = [" \n".to_string()];
        assert_eq!(
            Fold::start(&blank, View::Overall, Template::Meeting, "").1,
            Step::Done(None)
        );
        let lines: Vec<String> = (0..300)
            .map(|_| format!("김: {}", "가".repeat(60)))
            .collect();
        let (mut fold, step) = Fold::start(&lines, View::Speakers, Template::Meeting, "");
        let count = submitted(step).len();
        for _ in 1..count {
            assert_eq!(fold.complete(None), Step::Waiting);
        }
        assert_eq!(fold.complete(None), Step::Done(None));
    }

    #[test]
    fn sanitizer_caps_sections_and_drops_repeated_lines() {
        let terms: String = (0..9).map(|i| format!("- t{i}\n")).collect();
        let reply = format!("[요약] a\n\n\n[용어]\n{terms}[기타]\n- x\n- x\n");
        assert_eq!(
            sanitize(&reply, View::Overall),
            "[요약] a\n\n[용어]\n- t0\n- t1\n- t2\n- t3\n- t4\n[기타]\n- x"
        );
        assert_eq!(sanitize("■ 김: a</think>메모", View::Speakers), "■ 김: a");
    }
}
