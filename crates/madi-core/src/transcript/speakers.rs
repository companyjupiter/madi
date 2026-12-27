use super::Line;
use serde::Serialize;
use std::collections::BTreeMap;

pub const UNKNOWN_SPEAKER: i64 = 255;
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct SpeakerNumbers {
    pub numbers: BTreeMap<i64, u64>,
    next: u64,
}
impl Default for SpeakerNumbers {
    fn default() -> Self {
        Self {
            numbers: BTreeMap::new(),
            next: 1,
        }
    }
}
impl SpeakerNumbers {
    pub fn assign(&mut self, id: i64) -> Option<u64> {
        if id == UNKNOWN_SPEAKER {
            return None;
        }
        if let Some(number) = self.numbers.get(&id) {
            return Some(*number);
        }
        let number = self.next;
        self.next += 1;
        self.numbers.insert(id, number);
        Some(number)
    }
    pub fn assign_all(&mut self, ids: impl IntoIterator<Item = i64>) {
        for id in ids {
            self.assign(id);
        }
    }
    pub fn merge(&mut self, from: i64, into: i64) {
        match (
            self.numbers.get(&from).copied(),
            self.numbers.get(&into).copied(),
        ) {
            (Some(a), Some(b)) => {
                self.numbers.insert(into, a.min(b));
                self.numbers.insert(from, a.min(b));
            }
            (Some(a), None) => {
                self.numbers.insert(into, a);
            }
            _ => (),
        }
    }
    pub fn reset(&mut self) {
        *self = Self::default();
    }
    /// Names for a saved transcript: the user's, and for everyone else the
    /// number on screen. Engine ids start at 0 and leave gaps, so a file that
    /// used them would call the same person by another number. A speaker the
    /// screen still shows as undecided gets the number that would come next.
    pub fn labels(&self, lines: &[Line], names: &BTreeMap<i64, String>) -> BTreeMap<i64, String> {
        let mut numbers = self.clone();
        numbers.assign_all(lines.iter().map(|line| line.speaker));
        numbers.assign_all(lines.iter().flat_map(|line| line.overlap_speakers.clone()));
        let mut labels: BTreeMap<_, _> = numbers
            .numbers
            .into_iter()
            .map(|(id, number)| (id, format!("Speaker {number}")))
            .collect();
        labels.extend(names.clone());
        labels
    }
    /// The numbers written in a reopened transcript, where the id of an unnamed
    /// speaker is its number. `None` for a file from before 1.0.3 that has a
    /// "Speaker 0", which the screen never shows: number that one afresh.
    pub fn written(lines: &[Line], names: &BTreeMap<i64, String>) -> Option<Self> {
        let ids = || lines.iter().map(|line| line.speaker);
        let mut numbers = Self::default();
        for id in ids().filter(|id| *id != UNKNOWN_SPEAKER && !names.contains_key(id)) {
            let number = u64::try_from(id).ok().filter(|number| *number > 0)?;
            numbers.numbers.insert(id, number);
            numbers.next = numbers.next.max(number.saturating_add(1));
        }
        numbers.assign_all(ids());
        Some(numbers)
    }
    pub fn is_deciding(margin: f64, age: f64) -> bool {
        margin < 0.35 && age < 300.0
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::transcript::archive::parse;

    fn numbers(text: &str) -> Option<BTreeMap<i64, u64>> {
        let parsed = parse(text).unwrap();
        SpeakerNumbers::written(&parsed.lines, &parsed.names).map(|numbers| numbers.numbers)
    }

    #[test]
    fn a_reopened_transcript_keeps_its_written_numbers() {
        let text = "- **[00:01] Speaker 3** a\n- **[00:02] 김부장** b\n- **[00:03] Speaker 1** c\n- **[00:04] 미확인** d\n";
        // The named speaker comes after the written numbers.
        assert_eq!(numbers(text).unwrap(), [(1, 1), (3, 3), (4, 4)].into());
        assert_eq!(numbers("- **[00:01] Speaker 0** a\n"), None);
    }

    #[test]
    fn saved_labels_follow_the_screen_and_never_repeat_a_number() {
        let mut lines = parse("- **[00:01] Speaker 7** a\n- **[00:02] Speaker 1** b\n")
            .unwrap()
            .lines;
        lines[0].overlap_speakers = vec![0, UNKNOWN_SPEAKER];
        let mut shown = SpeakerNumbers::default();
        shown.assign(1);
        let labels = shown.labels(&lines, &BTreeMap::from([(1, "김부장".into())]));
        let wanted = [(0, "Speaker 3"), (1, "김부장"), (7, "Speaker 2")];
        assert_eq!(labels, wanted.map(|(id, name)| (id, name.into())).into());
        assert_eq!(shown.numbers.len(), 1, "saving does not number anyone");
    }
}
