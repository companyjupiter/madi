//! Time-window summary. The clock alone decides the sections; the model only
//! restates what one window says, so it never sorts talk into roles, decisions
//! or tasks. The host submits prompts and feeds replies back; no IO here.
use crate::transcript::trim_whitespace_and_newlines;
use serde::Serialize;
use std::collections::BTreeSet;
use unicode_normalization::UnicodeNormalization;

/// Window lengths the user can pick, in minutes. The first is the default.
pub const MINUTES: [u32; 2] = [5, 10];
/// A closing window shorter than this joins the one before it.
const SHORT_TAIL_SECONDS: f64 = 60.;
/// Largest section, in UTF-8 bytes, that fits one model request.
const SECTION_BYTES: usize = 24_000;
/// Stops a runaway list. Ordinary replies stay below it, so nothing is cut off.
const MAX_POINTS: usize = 10;
/// Sections longer than this ask for more lines.
const LONG_SECTION_SECONDS: f64 = 6. * 60.;

/// One transcript line. `text` already carries any name worth showing.
#[derive(Clone, Debug)]
pub struct Spoken {
    pub start: f64,
    pub end: f64,
    pub text: String,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Section {
    pub start: f64,
    pub end: f64,
    /// None while the model works, and afterwards if it gave nothing usable.
    pub text: Option<String>,
}

/// Split by the clock and pair every section with its prompt. Silent windows
/// are skipped; a window too large for one request becomes several sections.
pub fn split(lines: &[Spoken], minutes: u32) -> Vec<(Section, String)> {
    let window = f64::from(minutes.max(1)) * 60.;
    let index = |line: &Spoken| (line.start.max(0.) / window).floor();
    let last_end = lines.iter().fold(0_f64, |end, line| end.max(line.end));
    let mut groups: Vec<(f64, Vec<&Spoken>)> = Vec::new();
    for line in lines {
        if trim_whitespace_and_newlines(&line.text).is_empty() {
            continue;
        }
        let at = index(line);
        let bytes = |group: &[&Spoken]| group.iter().map(|l| l.text.len() + 1).sum::<usize>();
        match groups.last_mut() {
            Some((window, group))
                if *window == at && bytes(group) + line.text.len() < SECTION_BYTES =>
            {
                group.push(line);
            }
            _ => groups.push((at, vec![line])),
        }
    }
    if let [.., (before, body), (tail, rest)] = groups.as_mut_slice()
        && *before + 1. == *tail
        && last_end - *tail * window < SHORT_TAIL_SECONDS
    {
        body.append(rest);
        groups.pop();
    }
    let boundary = |at: usize| groups[at].0 * window;
    let shared = |a: usize, b: usize| groups[a].0 == groups[b].0;
    (0..groups.len())
        .map(|i| {
            let (at, group) = &groups[i];
            // Pieces of one oversized window are told apart by their own lines.
            let start = if i > 0 && shared(i - 1, i) {
                group[0].start
            } else {
                boundary(i)
            };
            let end = if i + 1 == groups.len() {
                last_end
            } else if shared(i, i + 1) {
                groups[i + 1].1[0].start
            } else {
                (*at + 1.) * window
            };
            let text = group
                .iter()
                .map(|line| trim_whitespace_and_newlines(&line.text))
                .collect::<Vec<_>>()
                .join("\n");
            let section = Section {
                start,
                end: end.max(start),
                text: None,
            };
            let long = section.end - section.start > LONG_SECTION_SECONDS;
            (section, prompt(&text, long))
        })
        .collect()
}

/// Placeholder labels, saved or shown for people nobody named, tell a reader
/// nothing and make the model write a script instead of a summary.
pub fn is_placeholder(name: &str) -> bool {
    ["화자", "Speaker", "話者"].iter().any(|label| {
        name.trim()
            .strip_prefix(label)
            .is_some_and(|rest| rest.trim().chars().all(|c| c.is_ascii_digit()))
    })
}

/// The model answers in the language of its instructions, whatever they ask for,
/// so the instructions follow the transcript's own script.
fn prompt(text: &str, long: bool) -> String {
    let lines = if long { "5~8" } else { "3~5" };
    let (mut hangul, mut kana, mut other) = (0, 0, 0);
    for c in text.chars().filter(|c| c.is_alphabetic()) {
        match c {
            '\u{ac00}'..='\u{d7a3}' | '\u{1100}'..='\u{11ff}' => hangul += 1,
            '\u{3040}'..='\u{30ff}' => kana += 1,
            _ => other += 1,
        }
    }
    let instructions = if hangul * 2 > other + kana {
        format!(
            "다음은 녹음을 받아쓴 글의 한 구간입니다. 무슨 이야기가 나왔는지 나온 주제를 하나도 빠뜨리지 말고 순서대로 {lines}줄로 짧게 요약하세요. 각 줄은 '- '로 시작하고 40자 이내의 자연스러운 우리말 문장 하나로 쓰며, '~하기로 했다', '~하자는 의견이 나왔다', '~라고 했다'처럼 끝내세요. 앞으로 할 일을 이미 한 것처럼 쓰지 말고, 말하지 않은 의견이나 결론을 덧붙이지 마세요. 제목 없이 이 줄들만 쓰세요."
        )
    } else if kana * 5 > other {
        format!(
            "次は録音を書き起こした文章の一区間です。話された話題を漏らさず、順番どおりに{lines}行で短く要約してください。各行は「- 」で始め、40字以内のやさしい一文を「〜した」「〜である」の形で書いてください。話された事実だけを書き、意見や結論を加えないでください。見出しは付けず、日本語でこの行だけを書いてください。"
        )
    } else {
        format!(
            "Below is one part of a recording transcript. Summarize what was said, in order and covering every topic, in {lines} short lines. Start each line with '- ' and write one plain sentence of at most 15 words. Use your own words instead of copying lines. State only what was said; add no opinions or conclusions. Write in the same language as the transcript, with no title, only these lines."
        )
    };
    format!("{instructions}\n\n{text}")
}

/// Reduce a small model's reply to a few plain points: drop leaked reasoning,
/// headings, emphasis and repeated lines.
pub fn clean(reply: &str) -> Option<String> {
    let answer = reply
        .rsplit("</think>")
        .find(|part| !trim_whitespace_and_newlines(part).is_empty())?;
    let mut seen = BTreeSet::new();
    let points: Vec<String> = answer
        .lines()
        .filter_map(|line| {
            let plain: String = line.nfc().collect::<String>().replace("**", "");
            let plain = plain.trim();
            if plain.starts_with('#') || plain.starts_with("```") || plain.starts_with("<think") {
                return None;
            }
            let point = plain.trim_start_matches(['-', '•', '*', '·']).trim();
            (!point.is_empty() && seen.insert(point.to_owned())).then(|| format!("- {point}"))
        })
        .take(MAX_POINTS)
        .collect();
    (!points.is_empty()).then(|| points.join("\n"))
}

/// Plain text for the clipboard and the saved file.
pub fn render(sections: &[Section]) -> String {
    sections
        .iter()
        .filter_map(|section| {
            let text = section.text.as_ref()?;
            let (start, end) = (clock(section.start), clock(section.end));
            Some(format!("[{start} – {end}]\n{text}"))
        })
        .collect::<Vec<_>>()
        .join("\n\n")
}
fn clock(seconds: f64) -> String {
    let seconds = seconds.max(0.) as u64;
    let (hours, minutes, seconds) = (seconds / 3600, seconds / 60 % 60, seconds % 60);
    if hours > 0 {
        format!("{hours}:{minutes:02}:{seconds:02}")
    } else {
        format!("{minutes:02}:{seconds:02}")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn line(start: f64, text: &str) -> Spoken {
        Spoken {
            start,
            end: start + 4.,
            text: text.into(),
        }
    }
    fn ranges(lines: &[Spoken], minutes: u32) -> Vec<(f64, f64)> {
        split(lines, minutes)
            .iter()
            .map(|(section, _)| (section.start, section.end))
            .collect()
    }

    #[test]
    fn the_clock_decides_sections_and_silence_is_skipped() {
        let lines = [
            line(3., "하나"),
            line(299., "둘"),
            line(300., "셋"),
            line(1000., "넷"),
        ];
        assert_eq!(ranges(&lines, 5), [(0., 300.), (300., 600.), (900., 1004.)]);
        assert_eq!(ranges(&lines, 10), [(0., 600.), (600., 1004.)]);
        let sections = split(&lines, 5);
        assert!(sections[0].1.ends_with("\n\n하나\n둘"));
        assert!(sections[1].1.ends_with("\n\n셋"));
        assert!(split(&[line(0., " \n")], 5).is_empty());
    }

    #[test]
    fn short_tail_joins_only_the_adjacent_window() {
        assert_eq!(
            ranges(&[line(10., "가"), line(320., "나")], 5),
            [(0., 324.)]
        );
        assert_eq!(
            ranges(&[line(10., "가"), line(620., "나")], 5),
            [(0., 300.), (600., 624.)]
        );
        assert_eq!(ranges(&[line(10., "가")], 5), [(0., 14.)]);
    }

    #[test]
    fn oversized_window_splits_without_losing_lines() {
        let lines: Vec<_> = (0..30)
            .map(|i| line(f64::from(i), &format!("{i}번 {}", "가".repeat(600))))
            .collect();
        let sections = split(&lines, 5);
        assert!(sections.len() > 1);
        assert_eq!(sections[0].0.end, sections[1].0.start);
        assert_eq!(sections.last().unwrap().0.end, 33.);
        for i in 0..30 {
            let marker = format!("\n{i}번 ");
            assert_eq!(sections.iter().filter(|s| s.1.contains(&marker)).count(), 1);
        }
    }

    #[test]
    fn instructions_follow_the_transcript_language() {
        assert!(prompt("김부장: API 설계를 봤어요", false).starts_with("다음은"));
        assert!(prompt("API の設計を確認しました", false).starts_with("次は"));
        assert!(prompt("김부장: We looked at the new design today", false).starts_with("Below"));
    }

    #[test]
    fn placeholders_are_not_names() {
        assert!(
            ["화자 1", "화자2", "Speaker 3", "話者 4", "화자"]
                .iter()
                .all(|n| is_placeholder(n))
        );
        assert!(
            !["김부장", "화자 김", "Speaker Kim"]
                .iter()
                .any(|n| is_placeholder(n))
        );
    }

    #[test]
    fn replies_become_a_few_plain_points() {
        let reply = "초안</think>\n## 요약\n**- 예산을 늘렸다.**\n• 예산을 늘렸다.\n\n* 일정은 그대로다.\n다음 주에 다시 본다.";
        assert_eq!(
            clean(reply).unwrap(),
            "- 예산을 늘렸다.\n- 일정은 그대로다.\n- 다음 주에 다시 본다."
        );
        let looping: String = (0..20).map(|i| format!("- {i}\n")).collect();
        assert_eq!(clean(&looping).unwrap().lines().count(), MAX_POINTS);
        assert_eq!(clean("- 끝</think>\n"), Some("- 끝".into()));
        assert_eq!(clean(" \n</think>"), None);
    }

    #[test]
    fn rendering_labels_time_and_omits_failed_sections() {
        let section = |start, end, text: Option<&str>| Section {
            start,
            end,
            text: text.map(Into::into),
        };
        let sections = [
            section(0., 300., Some("- 가")),
            section(300., 600., None),
            section(3600., 3661., Some("- 나")),
        ];
        assert_eq!(
            render(&sections),
            "[00:00 – 05:00]\n- 가\n\n[1:00:00 – 1:01:01]\n- 나"
        );
    }
}
