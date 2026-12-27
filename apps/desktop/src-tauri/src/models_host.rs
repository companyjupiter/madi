use madi_core::model_setup::ModelSetupCommand;
use madi_platform::model_setup_service::{ModelSetupService, ModelSnapshot};
use std::sync::atomic::{AtomicU8, Ordering};
#[cfg(any(target_os = "macos", windows))]
use tauri::Emitter;
use tauri::Manager;

pub struct ModelsHost {
    pub(crate) service: Option<ModelSetupService>,
    #[cfg(target_os = "macos")]
    artwork: std::sync::OnceLock<serde_json::Value>,
    shutdown: AtomicU8,
    /// AppKit is waiting for a reply instead of an ordinary exit.
    #[cfg(target_os = "macos")]
    terminating: std::sync::atomic::AtomicBool,
}

/// Zero where the platform has no answer; model selection then stays small.
pub(crate) fn physical_memory() -> u64 {
    #[cfg(target_os = "macos")]
    return madi_platform::model_presentation::physical_memory();
    #[cfg(windows)]
    return madi_platform::windows_shell::physical_memory();
    #[cfg(not(any(target_os = "macos", windows)))]
    0
}
#[cfg(any(target_os = "macos", windows))]
pub(crate) fn translation_variant() -> madi_core::assets::TranslationVariant {
    madi_core::assets::TranslationVariant::selected(
        physical_memory(),
        translation_override().as_deref(),
    )
}
/// Windows translates on the CPU, where only the small model keeps up with a
/// live meeting, however much memory the PC has.
#[cfg(any(target_os = "macos", windows))]
fn translation_override() -> Option<String> {
    std::env::var("MADI_TRANSLATE_MODEL")
        .ok()
        .or_else(|| cfg!(windows).then(|| "2b".into()))
}

pub fn install(app: &mut tauri::App) -> Result<(), Box<dyn std::error::Error>> {
    #[cfg(target_os = "macos")]
    let host = {
        use madi_platform::{model_assets::Locations, model_presentation};
        let executable = std::env::current_exe()?;
        let locations = Locations {
            bundle_resources: app.path().resource_dir()?,
            bundle_executables: executable
                .parent()
                .ok_or("host executable directory missing")?
                .to_owned(),
            support: app.path().data_dir()?.join("Madi"),
        };
        let events = app.handle().clone();
        let service = ModelSetupService::new(
            locations,
            physical_memory(),
            translation_override().as_deref(),
            model_presentation::file_size,
            move |snapshot| {
                for label in ["main", "settings"] {
                    let _ = events.emit_to(label, "models-changed", &snapshot);
                }
            },
        );
        let background = service.clone();
        tauri::async_runtime::spawn(async move { background.fetch_speakers().await });
        ModelsHost {
            service: Some(service),
            artwork: std::sync::OnceLock::new(),
            shutdown: AtomicU8::new(0),
            terminating: Default::default(),
        }
    };
    #[cfg(windows)]
    let host = {
        let locations = crate::files_host::model_locations(app.handle())?;
        let events = app.handle().clone();
        let service = ModelSetupService::new(
            locations,
            physical_memory(),
            translation_override().as_deref(),
            |bytes| format!("{} MiB", bytes.div_ceil(1024 * 1024)),
            move |snapshot| {
                for label in ["main", "settings"] {
                    let _ = events.emit_to(label, "models-changed", &snapshot);
                }
                crate::files_host::prepare_live(&events);
            },
        );
        let background = service.clone();
        tauri::async_runtime::spawn(async move { background.fetch_speakers().await });
        ModelsHost {
            service: Some(service),
            shutdown: AtomicU8::new(0),
        }
    };
    #[cfg(not(any(target_os = "macos", windows)))]
    let host = ModelsHost {
        service: None,
        shutdown: AtomicU8::new(0),
    };
    app.manage(host);
    Ok(())
}

#[tauri::command]
pub async fn models_snapshot(
    window: tauri::WebviewWindow,
    host: tauri::State<'_, ModelsHost>,
) -> Result<Option<ModelSnapshot>, String> {
    crate::settings_host::known_window(&window)?;
    Ok(match &host.service {
        Some(service) => Some(service.snapshot().await),
        None => None,
    })
}

#[tauri::command]
pub async fn models_artwork(
    window: tauri::WebviewWindow,
    app: tauri::AppHandle,
    host: tauri::State<'_, ModelsHost>,
) -> Result<serde_json::Value, String> {
    if window.label() != "main" {
        return Err("unsupported window".into());
    }
    #[cfg(target_os = "macos")]
    {
        if let Some(artwork) = host.artwork.get() {
            return Ok(artwork.clone());
        }
        let (sender, mut receiver) = tauri::async_runtime::channel(1);
        let owner = app.clone();
        app.run_on_main_thread(move || {
            let host = owner.state::<ModelsHost>();
            let result = (|| {
                if let Some(artwork) = host.artwork.get() {
                    return Ok(artwork.clone());
                }
                let symbols = madi_platform::model_presentation::artwork()?;
                let value = serde_json::to_value(symbols).map_err(|error| error.to_string())?;
                let _ = host.artwork.set(value.clone());
                Ok(value)
            })();
            let _ = sender.try_send(result);
        })
        .map_err(|error| error.to_string())?;
        receiver.recv().await.ok_or("artwork worker stopped")?
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (app, host);
        Ok(serde_json::Value::Null)
    }
}

#[tauri::command]
pub async fn models_command(
    window: tauri::WebviewWindow,
    host: tauri::State<'_, ModelsHost>,
    command: ModelSetupCommand,
) -> Result<ModelSnapshot, String> {
    if window.label() != "main" {
        return Err("unsupported window".into());
    }
    host.service
        .as_ref()
        .ok_or("native model setup is unsupported on this platform")?
        .command(command)
        .await
}

pub fn on_run_event(app: &tauri::AppHandle, event: &tauri::RunEvent) {
    if let tauri::RunEvent::ExitRequested { api, code, .. } = event
        && !finished_or_begin(app, code.unwrap_or(0))
    {
        api.prevent_exit();
    }
}
/// AppKit's own quit request. True when the process may end now; otherwise the
/// shutdown below replies to AppKit when it is done.
#[cfg(target_os = "macos")]
pub fn on_terminate(app: &tauri::AppHandle) -> bool {
    if let Some(host) = app.try_state::<ModelsHost>() {
        host.terminating.store(true, Ordering::SeqCst);
    }
    finished_or_begin(app, 0)
}
/// Drain every owner once, however many ways the user asks to quit.
fn finished_or_begin(app: &tauri::AppHandle, code: i32) -> bool {
    let Some(host) = app.try_state::<ModelsHost>() else {
        return true;
    };
    let service = host.service.clone();
    match host
        .shutdown
        .compare_exchange(0, 1, Ordering::SeqCst, Ordering::SeqCst)
    {
        Ok(_) => {
            // Stop media immediately; accepted persistence/engine work may take
            // longer to drain before the final exit event.
            crate::playback_host::shutdown(app);
        }
        Err(2) => return true,
        Err(_) => return false,
    }
    let app = app.clone();
    tauri::async_runtime::spawn(async move {
        if let Err(error) = app.state::<crate::setup_host::SetupHost>().shutdown().await {
            eprintln!("preferences shutdown: {error}");
        }
        if let Err(error) = app.state::<crate::files_host::FilesHost>().shutdown().await {
            eprintln!("file shutdown: {error}");
        }
        // File edits finish their accepted learning writes before its owner exits.
        if let Err(error) = app
            .state::<crate::glossary_host::GlossaryHost>()
            .shutdown()
            .await
        {
            eprintln!("glossary shutdown: {error}");
        }
        if let Err(error) = app
            .state::<crate::workspace_host::WorkspaceHost>()
            .shutdown()
            .await
        {
            eprintln!("workspace shutdown: {error}");
        }
        if let Some(service) = service
            && let Err(error) = service.shutdown().await
        {
            eprintln!("model shutdown: {error}");
        }
        let host = app.state::<ModelsHost>();
        host.shutdown.store(2, Ordering::SeqCst);
        #[cfg(target_os = "macos")]
        if host.terminating.load(Ordering::SeqCst) {
            let _ = app.run_on_main_thread(madi_platform::app_termination::finish);
            return;
        }
        app.exit(code);
    });
    false
}
