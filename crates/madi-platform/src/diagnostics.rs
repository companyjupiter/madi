//! A timing log for computers nobody else can look at. It names stages, seconds
//! and exit codes, never words, audio or file names, so the user can send it.
use std::{
    fmt::Arguments,
    fs::{File, OpenOptions},
    io::Write,
    path::Path,
    sync::{Mutex, OnceLock},
    time::Instant,
};

struct Log {
    started: Instant,
    file: Mutex<File>,
}
static LOG: OnceLock<Log> = OnceLock::new();
const LIMIT: u64 = 256 * 1024;

/// Notes are dropped until this is called, and when the file cannot be written.
pub fn start(path: &Path, header: &str) {
    if let Some(folder) = path.parent() {
        let _ = std::fs::create_dir_all(folder);
    }
    if std::fs::metadata(path).is_ok_and(|m| m.len() > LIMIT) {
        let _ = std::fs::remove_file(path);
    }
    if let Ok(mut file) = OpenOptions::new().create(true).append(true).open(path) {
        let _ = writeln!(file, "\n== {header}");
        let _ = LOG.set(Log {
            started: Instant::now(),
            file: Mutex::new(file),
        });
    }
}
pub fn note(text: Arguments) {
    if let Some(log) = LOG.get()
        && let Ok(mut file) = log.file.lock()
    {
        let _ = writeln!(file, "{:9.2} {text}", log.started.elapsed().as_secs_f64());
    }
}

/// The engine's loading steps ("[3] front-end weights loaded") and the time each
/// piece of audio took ("[time] sentence 4.0 s: …"). Anything else it prints can
/// hold what was said.
pub(crate) fn engine_timing(line: &str) -> bool {
    if let Some(rest) = line.strip_prefix("[time] ") {
        return ["preview ", "sentence ", "speakers "]
            .iter()
            .any(|kind| rest.starts_with(kind))
            && rest.ends_with(" ms")
            && rest.len() < 160
            && rest.is_ascii();
    }
    let b = line.as_bytes();
    b.len() < 120 && b.len() > 3 && b[0] == b'[' && (b'1'..=b'7').contains(&b[1]) && b[2] == b']'
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_steps_and_times_reach_the_log() {
        assert!(engine_timing("[5] encoder weights loaded (32 layers)"));
        assert!(engine_timing(
            "[time] preview 4.0 s: speakers 80, sound 20, encoder 900, words 300 for 12 of 12 tokens in 1 passes, all 1310 ms"
        ));
        assert!(engine_timing(
            "[time] speakers ahead of the sentence, all 410 ms"
        ));
        for line in [
            "[prompt] biasing 2 word(s)",
            "[00:01.2] hello",
            "[12] x",
            "[time] to go",
            "[time] sentence 안녕 ms",
            "hello",
            "",
        ] {
            assert!(!engine_timing(line), "{line}");
        }
    }
}
