use madi_core::{
    setup::MeetingMode,
    summary::{self, Template, View},
};
use serde_json::{Value, json};
use std::io::{self, Read};

fn main() {
    let mut bytes = String::new();
    io::stdin().read_to_string(&mut bytes).unwrap();
    let inputs: Vec<String> = serde_json::from_str(&bytes).unwrap();
    let modes: Vec<Value> = ["general", "oneOnOne", "standup", "interview", "lecture"]
        .iter()
        .map(|name| {
            let mode: MeetingMode = serde_json::from_value(json!(name)).unwrap();
            let (template, suffix) = summary::for_mode(mode);
            json!([template, suffix])
        })
        .collect();
    let prompts: Vec<Value> = [Template::Meeting, Template::Lecture, Template::Interview]
        .iter()
        .map(|template| {
            json!([
                template.final_prompt(View::Overall, "{t}", "{s}"),
                template.condense_prompt("{t}")
            ])
        })
        .collect();
    let replies: Vec<Value> = inputs
        .iter()
        .map(|text| {
            json!([
                summary::sanitize(text, View::Overall),
                summary::sanitize(text, View::Speakers)
            ])
        })
        .collect();
    println!(
        "{}",
        json!({"modes": modes, "prompts": prompts, "replies": replies})
    );
}
