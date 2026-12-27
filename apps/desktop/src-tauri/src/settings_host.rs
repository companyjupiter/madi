//! One native Settings window, backed by the same app-owned stores as main.
use madi_platform::model_setup_service::{ManagementCommand, ModelLocations, ModelSnapshot};
#[cfg(target_os = "macos")]
use tauri::Emitter;
use tauri::Manager;

pub fn known_window(window: &tauri::WebviewWindow) -> Result<(), String> {
    if matches!(window.label(), "main" | "settings") {
        Ok(())
    } else {
        Err("unsupported window".into())
    }
}
fn show(app: &tauri::AppHandle) -> Result<(), String> {
    let window = app
        .get_webview_window("settings")
        .ok_or("settings window unavailable")?;
    window
        .show()
        .and_then(|_| window.set_focus())
        .map_err(|error| error.to_string())
}
pub fn close_window(window: &tauri::WebviewWindow) {
    // Swift's AppDelegate terminates after the last visible window closes.
    // Tauri retains the hidden Settings WebView; it must not keep the app alive.
    let another_visible = window.app_handle().webview_windows().values().any(|other| {
        matches!(other.label(), "main" | "settings")
            && other.label() != window.label()
            && other.is_visible().unwrap_or(false)
    });
    if another_visible {
        let _ = window.hide();
    } else {
        // ExitRequested joins live capture/ASR/archive before the loop ends.
        window.app_handle().exit(0);
    }
}
pub fn install(app: &mut tauri::App) -> tauri::Result<()> {
    let window = app
        .get_webview_window("settings")
        .expect("settings window configured");
    let hidden = window.clone();
    window.on_window_event(move |event| {
        if let tauri::WindowEvent::CloseRequested { api, .. } = event {
            api.prevent_close();
            close_window(&hidden);
        }
    });
    let menu = tauri::menu::Menu::default(app.handle())?;
    let item = tauri::menu::MenuItem::with_id(
        app,
        "madi-settings",
        "Settings…",
        true,
        Some("CmdOrCtrl+,"),
    )?;
    if let Some(tauri::menu::MenuItemKind::Submenu(first)) = menu.items()?.first() {
        first.insert(&item, 1)?;
        #[cfg(target_os = "macos")]
        match madi_platform::app_updates::start() {
            Ok(true) => {
                let title = "Check for Updates…";
                let update =
                    tauri::menu::MenuItem::with_id(app, "madi-update", title, true, None::<&str>)?;
                first.insert(&update, 1)?;
            }
            Ok(false) => {}
            Err(error) => eprintln!("updates: {error}"),
        }
    }
    app.set_menu(menu)?;
    app.on_menu_event(|app, event| {
        #[cfg(target_os = "macos")]
        if event.id().as_ref() == "madi-update" {
            let _ = app.run_on_main_thread(madi_platform::app_updates::check);
        }
        if event.id().as_ref() == "madi-settings"
            && let Err(error) = show(app)
        {
            eprintln!("settings: {error}");
        }
    });
    Ok(())
}
#[tauri::command]
pub async fn settings_open(window: tauri::WebviewWindow) -> Result<(), String> {
    known_window(&window)?;
    show(window.app_handle())
}
#[tauri::command]
pub async fn settings_metadata(window: tauri::WebviewWindow) -> Result<serde_json::Value, String> {
    known_window(&window)?;
    #[cfg(target_os = "macos")]
    {
        let translation = match &window.state::<crate::models_host::ModelsHost>().service {
            Some(service) => service.snapshot().await.state.translation_engine_available,
            None => false,
        };
        let preferences = crate::setup_host::service(window.app_handle())
            .await?
            .snapshot();
        let language = match preferences.presentation.ui_language {
            madi_core::preferences::UILanguage::Ko => "ko",
            madi_core::preferences::UILanguage::En => "en",
            madi_core::preferences::UILanguage::Ja => "ja",
        };
        let strings: serde_json::Value =
            serde_json::from_str(include_str!("../../src/settings-strings.generated.json"))
                .map_err(|error| error.to_string())?;
        let labels = ["Recording", "Save", "Translation", "Glossary", "Model"]
            .map(|key| strings[key][language].as_str().unwrap_or(key).to_owned());
        let (sender, mut receiver) = tauri::async_runtime::channel(1);
        let app = window.app_handle().clone();
        app.run_on_main_thread(move || {
            let result = (|| {
                let mut metadata = madi_platform::settings_native::metadata()?;
                if window.label() == "settings" {
                    let events = window.clone();
                    // The main-thread closure owns the live Tauri window.
                    unsafe {
                        madi_platform::settings_toolbar::configure(
                            window.ns_window().map_err(|error| error.to_string())?,
                            labels,
                            translation,
                            preferences.revision,
                            Box::new(move |tab| {
                                let _ = events.emit_to("settings", "settings-tab-changed", tab);
                            }),
                        )
                    }?;
                    metadata["nativeToolbar"] = true.into();
                }
                Ok::<_, String>(metadata)
            })();
            let _ = sender.try_send(result);
        })
        .map_err(|error| error.to_string())?;
        receiver
            .recv()
            .await
            .ok_or("settings metadata worker stopped")?
    }
    #[cfg(not(target_os = "macos"))]
    {
        Ok(serde_json::json!({"screens":[],"artwork":null}))
    }
}
#[tauri::command]
pub async fn settings_model_locations(
    window: tauri::WebviewWindow,
) -> Result<Option<ModelLocations>, String> {
    known_window(&window)?;
    let host = window.state::<crate::models_host::ModelsHost>();
    match &host.service {
        Some(service) => Ok(Some(service.locations().await)),
        None => Ok(None),
    }
}
#[tauri::command]
pub async fn settings_models_command(
    window: tauri::WebviewWindow,
    command: ManagementCommand,
) -> Result<ModelSnapshot, String> {
    known_window(&window)?;
    window
        .state::<crate::models_host::ModelsHost>()
        .service
        .as_ref()
        .ok_or("native model management is unsupported on this platform")?
        .manage(command)
        .await
}
/// The timing log and the graphics report, for whoever helps from afar.
#[tauri::command]
pub async fn settings_copy_diagnostics(window: tauri::WebviewWindow) -> Result<(), String> {
    if window.label() != "settings" {
        return Err("unsupported window".into());
    }
    #[cfg(windows)]
    {
        let (sender, mut receiver) = tauri::async_runtime::channel(1);
        window
            .app_handle()
            .run_on_main_thread(move || {
                let report = madi_platform::windows_shell::diagnostics();
                let result = madi_platform::windows_shell::copy(&report);
                let _ = sender.try_send(result.map_err(|error| error.to_string()));
            })
            .map_err(|error| error.to_string())?;
        receiver.recv().await.ok_or("clipboard worker stopped")?
    }
    #[cfg(not(windows))]
    Err("diagnostics are collected on Windows only".into())
}

#[tauri::command]
pub async fn settings_reveal(
    window: tauri::WebviewWindow,
    destination: String,
) -> Result<(), String> {
    known_window(&window)?;
    #[cfg(any(target_os = "macos", windows))]
    {
        let app = window.app_handle();
        if !matches!(destination.as_str(), "transcription" | "translation") {
            return Err("unknown settings destination".into());
        }
        let locations = settings_model_locations(window.clone())
            .await?
            .ok_or("native models unavailable")?;
        let path = if destination == "translation" {
            locations.translation
        } else {
            locations.transcription
        };
        let (sender, mut receiver) = tauri::async_runtime::channel(1);
        app.run_on_main_thread(move || {
            #[cfg(target_os = "macos")]
            let result = madi_platform::settings_native::reveal(&path);
            #[cfg(windows)]
            let result = madi_platform::windows_shell::reveal(&path);
            let _ = sender.try_send(result.map_err(|error| error.to_string()));
        })
        .map_err(|error| error.to_string())?;
        receiver.recv().await.ok_or("file reveal worker stopped")?
    }
    #[cfg(not(any(target_os = "macos", windows)))]
    {
        let _ = destination;
        Err("native model reveal is unsupported on this platform".into())
    }
}
