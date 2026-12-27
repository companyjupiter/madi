//! A live speech engine that loads its model before anyone presses Record.
//! It holds one idle process; a meeting takes it over when the settings still fit.
use crate::{
    asr_config::{LiveSettings, Resources},
    diagnostics,
    engine_process::{EngineProcess, Launch},
};
use madi_core::session::Token;
use std::{
    io,
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
};
use tempfile::TempDir;

#[derive(Default)]
struct State {
    settings: Option<LiveSettings>,
    /// The engine reads recordings only below the folder it was started with,
    /// so meetings that may use the waiting engine record below this one.
    root: Option<TempDir>,
    /// Kept after a failed start too: trying again needs new settings.
    engine: Option<(Launch, Option<EngineProcess>)>,
}
#[derive(Clone, Default)]
pub struct Standby(Arc<Mutex<State>>);

impl Standby {
    pub fn configure(&self, settings: LiveSettings) {
        self.lock().settings = Some(settings);
    }
    pub fn root(&self) -> Option<PathBuf> {
        self.lock().root.as_ref().map(|root| root.path().to_owned())
    }
    /// Starts the engine for the configured settings unless it already waits.
    pub fn ensure(&self, resources: &Resources, scratch_parent: &Path) -> io::Result<()> {
        let mut state = self.lock();
        let Some(settings) = &state.settings else {
            return Ok(());
        };
        let settings = settings.clone();
        if state.root.is_none() {
            state.root = Some(
                tempfile::Builder::new()
                    .prefix("madi-live-")
                    .tempdir_in(scratch_parent)?,
            );
        }
        let root = state.root.as_ref().unwrap().path();
        let launch = resources.live_launch(root, &settings)?;
        if state.engine.as_ref().is_some_and(|(l, _)| *l == launch) {
            return Ok(());
        }
        state.engine = None;
        diagnostics::note(format_args!("loading the speech model ahead of time"));
        let engine = EngineProcess::spawn(launch.clone(), Token::default(), scratch_parent);
        let (engine, result) = match engine {
            Ok(engine) => (Some(engine), Ok(())),
            Err(error) => (None, Err(error)),
        };
        state.engine = Some((launch, engine));
        result
    }
    /// The waiting engine, if it was started exactly like `launch` and still runs.
    /// Everything it has printed so far is still in its queue.
    pub fn take(&self, launch: &Launch) -> Option<EngineProcess> {
        let (waiting, engine) = self.lock().engine.take()?;
        engine.filter(|engine| waiting == *launch && engine.running())
    }
    pub async fn shutdown(&self) -> io::Result<()> {
        let mut state = std::mem::take(&mut *self.lock());
        match state.engine.take() {
            Some((_, Some(mut engine))) => {
                engine.terminate();
                engine.wait().await
            }
            _ => Ok(()),
        }
    }
    fn lock(&self) -> std::sync::MutexGuard<'_, State> {
        self.0.lock().unwrap_or_else(|e| e.into_inner())
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use crate::engine_process::Event;
    use madi_protocol::{stream::Output, transcribe};
    use std::{os::unix::fs::PermissionsExt, time::Duration};

    fn resources(folder: &Path, script: &str) -> Resources {
        let engine = folder.join("engine");
        std::fs::write(&engine, format!("#!/bin/sh\n{script}\n")).unwrap();
        std::fs::set_permissions(&engine, std::fs::Permissions::from_mode(0o755)).unwrap();
        Resources {
            executable: engine,
            model: "model".into(),
            bpe: "bpe".into(),
            assets: folder.into(),
            speaker_model: None,
        }
    }
    fn settings(language: i64) -> LiveSettings {
        LiveSettings {
            common: crate::asr_config::FileSettings {
                language_token: Some(language),
                ..Default::default()
            },
            language_candidates: Vec::new(),
        }
    }

    #[tokio::test]
    async fn a_meeting_takes_over_the_engine_that_fits_its_settings() {
        let folder = tempfile::tempdir().unwrap();
        let resources = resources(folder.path(), "echo '[stream] ready'\ncat > /dev/null");
        let standby = Standby::default();
        standby.ensure(&resources, folder.path()).unwrap();
        assert!(
            standby.root().is_none(),
            "nothing starts before it is asked for"
        );

        standby.configure(settings(50264));
        standby.ensure(&resources, folder.path()).unwrap();
        let root = standby.root().unwrap();
        let launch = resources.live_launch(&root, &settings(50264)).unwrap();
        let mut engine = standby.take(&launch).expect("the waiting engine");
        let token = Token::default();
        engine.adopt(token);
        let ready = tokio::time::timeout(Duration::from_secs(10), async {
            loop {
                let message = engine.next().await.expect("ready");
                assert_eq!(message.token, token);
                if message.event == Event::Protocol(Output::Stdout(transcribe::Event::Ready)) {
                    break;
                }
            }
        });
        ready.await.expect("the ready line waits in the queue");
        assert!(
            standby.take(&launch).is_none(),
            "one engine serves one meeting"
        );

        standby.ensure(&resources, folder.path()).unwrap();
        let other = resources.live_launch(&root, &settings(50259)).unwrap();
        assert!(
            standby.take(&other).is_none(),
            "other settings need another engine"
        );
        engine.terminate();
        engine.wait().await.unwrap();
        standby.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn an_engine_that_ended_is_neither_used_nor_restarted_in_a_loop() {
        let folder = tempfile::tempdir().unwrap();
        let resources = resources(folder.path(), "echo x >> starts; exit 3");
        let standby = Standby::default();
        standby.configure(settings(50264));
        standby.ensure(&resources, folder.path()).unwrap();
        tokio::time::timeout(Duration::from_secs(10), async {
            while standby
                .lock()
                .engine
                .as_ref()
                .unwrap()
                .1
                .as_ref()
                .unwrap()
                .running()
            {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .unwrap();
        for _ in 0..3 {
            standby.ensure(&resources, folder.path()).unwrap();
        }
        assert_eq!(
            std::fs::read_to_string(folder.path().join("starts")).unwrap(),
            "x\n"
        );
        let launch = resources
            .live_launch(&standby.root().unwrap(), &settings(50264))
            .unwrap();
        assert!(standby.take(&launch).is_none());
    }
}
