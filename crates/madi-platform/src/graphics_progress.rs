//! How far the Windows speech engines are with moving to the graphics chip.
//! Each engine writes the percent it has reached to a file of its own, and its
//! supervisor looks there until it reads 100. Transcription works meanwhile.
use std::{
    path::{Path, PathBuf},
    sync::{
        LazyLock, Mutex,
        atomic::{AtomicU64, Ordering},
    },
};
use tokio::sync::watch;

static ENGINES: Mutex<Vec<(u64, u8)>> = Mutex::new(Vec::new());
static SHOWN: LazyLock<watch::Sender<Option<u8>>> = LazyLock::new(|| watch::Sender::new(None));

/// The percent of the engine that needs longest, or `None` when none is busy.
pub fn watch() -> watch::Receiver<Option<u8>> {
    SHOWN.subscribe()
}

pub(crate) struct Report {
    path: PathBuf,
    engine: u64,
    finished: bool,
}
impl Report {
    pub fn new(path: PathBuf) -> Self {
        static NEXT: AtomicU64 = AtomicU64::new(0);
        Self {
            path,
            engine: NEXT.fetch_add(1, Ordering::Relaxed),
            // Only the Windows engines write one.
            finished: !cfg!(any(windows, test)),
        }
    }
    pub fn path(&self) -> &Path {
        &self.path
    }
    pub fn finished(&self) -> bool {
        self.finished
    }
    pub fn look(&mut self) {
        // The engine may be just writing it: then the next look finds it.
        let Some(percent) = std::fs::read_to_string(&self.path)
            .ok()
            .and_then(|text| text.trim().parse::<u8>().ok())
        else {
            return;
        };
        self.finished = percent >= 100;
        self.show((!self.finished).then_some(percent));
    }
    fn show(&self, percent: Option<u8>) {
        let mut engines = ENGINES.lock().unwrap_or_else(|e| e.into_inner());
        engines.retain(|(engine, _)| *engine != self.engine);
        engines.extend(percent.map(|percent| (self.engine, percent)));
        let least = engines.iter().map(|(_, percent)| *percent).min();
        SHOWN.send_if_modified(|shown| std::mem::replace(shown, least) != least);
    }
}
impl Drop for Report {
    /// An engine that ended prepares nothing any more.
    fn drop(&mut self) {
        self.show(None);
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use crate::engine_process::{EngineProcess, Launch};
    use madi_core::session::Token;
    use std::time::Duration;

    // One test, because what is shown belongs to the whole app.
    #[tokio::test]
    async fn the_slowest_engine_is_shown_until_it_is_ready_or_gone() {
        let folder = tempfile::tempdir().unwrap();
        let path = |name| folder.path().join(name);
        let write = |name, text: &str| std::fs::write(path(name), text).unwrap();
        let mut shown = watch();
        let (mut a, mut b) = (Report::new(path("a")), Report::new(path("b")));
        a.look();
        assert_eq!(*shown.borrow(), None, "nothing written yet");
        write("a", "40");
        a.look();
        write("b", "5");
        b.look();
        assert_eq!(*shown.borrow(), Some(5));
        write("b", "");
        b.look();
        assert_eq!(*shown.borrow(), Some(5), "a half-written report is skipped");
        write("b", "100");
        b.look();
        assert!(b.finished());
        assert_eq!(*shown.borrow(), Some(40));
        drop(a);
        assert_eq!(*shown.borrow(), None);

        let launch = Launch {
            executable: "/bin/sh".into(),
            arguments: ["-c", "printf 30 > \"$MADI_GRAPHICS_PROGRESS\"; read end"]
                .map(Into::into)
                .into(),
            working_directory: folder.path().into(),
            environment: Default::default(),
        };
        let mut engine = EngineProcess::spawn(launch, Token::default(), folder.path()).unwrap();
        let limit = Duration::from_secs(10);
        tokio::time::timeout(limit, shown.wait_for(|percent| *percent == Some(30)))
            .await
            .expect("the engine's own report is found")
            .unwrap();
        engine.terminate();
        engine.wait().await.unwrap();
        assert_eq!(*shown.borrow(), None, "an ended engine prepares nothing");
    }
}
