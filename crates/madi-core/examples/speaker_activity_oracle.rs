use madi_core::{
    speaker_activity::{energy, shares},
    transcript::{Line, Uuid, Word},
};
use serde::Deserialize;
use serde_json::{Value, json};
use std::io;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Case {
    lines: Vec<InputLine>,
    buckets: usize,
    span_end: Option<f64>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct InputLine {
    speaker: i64,
    start: f64,
    end: f64,
    overlap_speakers: Vec<i64>,
    words: Vec<f64>,
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let cases: Vec<Case> = serde_json::from_reader(io::stdin())?;
    let results: Vec<Value> = cases
        .into_iter()
        .map(|case| {
            let lines: Vec<Line> = case
                .lines
                .into_iter()
                .map(|line| Line {
                    id: Uuid::new_v4(),
                    speaker: line.speaker,
                    start: line.start,
                    end: line.end,
                    words: line
                        .words
                        .into_iter()
                        .map(|t0| Word::new(t0, t0, String::new(), 1.0))
                        .collect(),
                    overlap_speakers: line.overlap_speakers,
                    speaker_margin: 1.0,
                    translations: Default::default(),
                    stale_translations: Default::default(),
                    edited_translations: Default::default(),
                    suppressed_translations: Default::default(),
                    edited_text: None,
                })
                .collect();
            json!({
                "shares": shares(&lines),
                "energy": energy(&lines, case.buckets, case.span_end),
            })
        })
        .collect();
    serde_json::to_writer(io::stdout(), &results)?;
    Ok(())
}
