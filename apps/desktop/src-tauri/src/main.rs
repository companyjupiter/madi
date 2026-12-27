#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

// An optimized build of the harness would carry its identity and isolated data.
// Products are built only by apps/desktop/scripts/make_release_app.sh.
#[cfg(all(not(debug_assertions), not(windows), not(feature = "product")))]
compile_error!("macOS release builds require the product feature; use make_release_app.sh.");
#[cfg(all(not(target_os = "macos"), feature = "product"))]
compile_error!("The product build supports macOS only.");

use madi_core::setup::{SetupCommand, SetupState};
use tauri::{Emitter, Manager};
mod caption_host;
use caption_host::{
    CaptionHost, caption_close, caption_resize, caption_snapshot, caption_status, caption_toggle,
};
mod playback_host;
use playback_host::{PlaybackHost, playback_snapshot, playback_toggle, review_command};
mod files_host;
mod glossary_host;
mod models_host;
mod settings_host;
mod setup_host;
use settings_host::{
    settings_copy_diagnostics, settings_metadata, settings_model_locations,
    settings_models_command, settings_open, settings_reveal,
};
mod workspace_host;
use files_host::{
    FilesHost, file_artwork, file_copy_line, file_copy_summary, file_edit, file_leave,
    file_rename_speaker, file_reset, file_snapshot, file_start, live_control,
    live_permission_action, live_start,
};
use glossary_host::{GlossaryHost, glossary_command, glossary_snapshot};
use models_host::{models_artwork, models_command, models_snapshot};
use setup_host::{
    SetupHost, choose_file, preferences_command, preferences_snapshot, settings_command,
};
use workspace_host::{
    WorkspaceHost, workspace_choose_folder, workspace_command, workspace_export, workspace_open,
    workspace_snapshot,
};

#[cfg(target_os = "macos")]
fn configure_macos_window(window: &tauri::WebviewWindow, setup: bool) -> tauri::Result<()> {
    // SwiftUI's reference window measures 1150x710 points including its titlebar.
    // Tauri Transparent uses a separate content rectangle. Measure the native
    // chrome instead of baking in this Mac's observed 33-point titlebar.
    let scale = window.scale_factor()?;
    let outer = window.outer_size()?;
    let inner = window.inner_size()?;
    let chrome_height = outer.height.saturating_sub(inner.height) as f64 / scale;
    let (width, height) = window
        .current_monitor()?
        .map(|monitor| {
            let visible = monitor
                .work_area()
                .size
                .to_logical::<f64>(monitor.scale_factor());
            (
                1150.0_f64.min(visible.width - 60.0),
                710.0_f64.min(visible.height - 60.0),
            )
        })
        .unwrap_or((1150.0, 710.0));
    let (min_width, min_height) = if setup {
        (980.0, 640.0)
    } else {
        (760.0, 520.0)
    };
    window.set_min_size(Some(tauri::LogicalSize::new(
        min_width,
        min_height - chrome_height,
    )))?;
    window.set_size(tauri::LogicalSize::new(width, height - chrome_height))?;
    window.center()?;
    if let Err(error) = refresh_macos_background(window) {
        eprintln!("failed to update window background: {error}");
    }
    Ok(())
}

/// Repaint the titlebar for the window's own appearance. The user can pick
/// light or dark in Settings, so the system theme alone is the wrong source.
/// Must run on the main thread.
#[cfg(target_os = "macos")]
fn refresh_macos_background(window: &tauri::WebviewWindow) -> Result<(), String> {
    let dark = unsafe {
        madi_platform::preferences::window_is_dark(
            window.ns_window().map_err(|error| error.to_string())?,
        )
    }?;
    let theme = if dark {
        tauri::Theme::Dark
    } else {
        tauri::Theme::Light
    };
    set_macos_background(window, theme).map_err(|error| error.to_string())
}

#[cfg(target_os = "macos")]
fn set_macos_background(window: &tauri::WebviewWindow, theme: tauri::Theme) -> tauri::Result<()> {
    // AppKit controlBackgroundColor values captured by ThemeOracle.swift.
    let channel = if theme == tauri::Theme::Dark { 30 } else { 255 };
    window.set_background_color(Some(tauri::window::Color(channel, channel, channel, 255)))
}

#[tauri::command]
async fn setup_snapshot(window: tauri::WebviewWindow) -> Result<SetupState, String> {
    if window.label() != "main" {
        return Err("unsupported window".into());
    }
    Ok(setup_host::service(window.app_handle())
        .await?
        .snapshot()
        .setup)
}
#[tauri::command]
async fn setup_command(
    window: tauri::WebviewWindow,
    command: SetupCommand,
) -> Result<SetupState, String> {
    settings_host::known_window(&window)?;
    if window.label() == "settings"
        && !matches!(
            command,
            SetupCommand::AudioSource(_) | SetupCommand::Diarize(_)
        )
    {
        return Err("unsupported settings setup intent".into());
    }
    setup_host::service(window.app_handle())
        .await?
        .setup(command)
        .await
        .map(|value| value.setup)
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn audio_inputs(
    window: tauri::WebviewWindow,
) -> Result<madi_platform::audio_devices::InputDevices, String> {
    settings_host::known_window(&window)?;
    Ok(madi_platform::audio_devices::snapshot())
}

/// Percent of the speech engine's move to the graphics chip; Windows only.
#[tauri::command]
fn graphics_progress(window: tauri::WebviewWindow) -> Result<Option<u8>, String> {
    settings_host::known_window(&window)?;
    Ok(*madi_platform::graphics_progress::watch().borrow())
}
fn announce_graphics_progress(app: tauri::AppHandle) {
    tauri::async_runtime::spawn(async move {
        let mut progress = madi_platform::graphics_progress::watch();
        while progress.changed().await.is_ok() {
            let percent = *progress.borrow_and_update();
            let _ = app.emit_to("main", "graphics-progress-changed", percent);
        }
    });
}

fn main() {
    #[cfg(all(target_os = "macos", debug_assertions))]
    {
        let arguments: Vec<_> = std::env::args_os().skip(1).collect();
        if arguments
            .first()
            .is_some_and(|argument| argument == "--native-capture-replay")
        {
            let result = match arguments.as_slice() {
                [_, path] => {
                    madi_platform::audio_capture::verify_replay(std::path::Path::new(path))
                }
                _ => Err(std::io::Error::other(
                    "native capture replay requires one file",
                )),
            };
            match result {
                Ok(receipt) => println!("{receipt}"),
                Err(error) => {
                    eprintln!("{error}");
                    std::process::exit(1);
                }
            }
            return;
        }
    }
    #[cfg(target_os = "macos")]
    if std::env::args_os().skip(1).eq(["--runtime-layout"]) {
        match madi_platform::runtime_bundle::bundled() {
            Ok(layout) => println!(
                "{}",
                serde_json::to_string(&layout).expect("runtime path JSON")
            ),
            Err(error) => {
                eprintln!("{error}");
                std::process::exit(1);
            }
        }
        return;
    }
    // Headless package check: resolve exactly what the installed runtime will
    // launch, without creating an AppKit application or reading any user data.
    if std::env::args_os().skip(1).eq(["--native-helper-path"]) {
        match madi_platform::prepared_audio::bundled_helper() {
            Ok(path) => println!("{}", path.display()),
            Err(error) => {
                eprintln!("{error}");
                std::process::exit(1);
            }
        }
        return;
    }
    let builder = tauri::Builder::default();
    #[cfg(target_os = "macos")]
    let builder = builder.plugin(tauri_nspanel::init());
    builder
        .manage(CaptionHost::default())
        .manage(PlaybackHost::default())
        .manage(SetupHost::default())
        .manage(GlossaryHost::default())
        .manage(FilesHost::default())
        .manage(WorkspaceHost::default())
        .on_webview_event(setup_host::handle_drop)
        .setup(|app| {
            #[cfg(windows)]
            madi_platform::windows_shell::start_diagnostics(
                &app.package_info().version.to_string(),
            );
            models_host::install(app)?;
            // An installed Q8 model takes time to verify. Register its command
            // state before WebView2 loads the frontend and requests a snapshot.
            #[cfg(windows)]
            for config in &app.config().app.windows {
                tauri::WebviewWindowBuilder::from_config(app, config)?.build()?;
            }
            if cfg!(windows) {
                announce_graphics_progress(app.handle().clone());
            }
            settings_host::install(app)?;
            let window = app
                .get_webview_window("main")
                .ok_or("main window missing")?;
            // The shipping standalone app exits when its last window closes.
            // Keep the WebView/main loop alive until ExitRequested has joined
            // capture tail, ASR flush and the final archive write.
            let closing = window.clone();
            window.on_window_event(move |event| {
                if let tauri::WindowEvent::CloseRequested { api, .. } = event {
                    api.prevent_close();
                    settings_host::close_window(&closing);
                }
            });
            #[cfg(target_os = "macos")]
            {
                let quitting = app.handle().clone();
                madi_platform::app_termination::install(move || {
                    models_host::on_terminate(&quitting)
                })?;
                madi_platform::prepared_audio::bundled_helper()?;
                configure_macos_window(&window, true)?;
                let themed = window.clone();
                window.on_window_event(move |event| {
                    if let tauri::WindowEvent::ThemeChanged(_) = event {
                        // Window events run on the main thread.
                        if let Err(error) = refresh_macos_background(&themed) {
                            eprintln!("failed to update window background: {error}");
                        }
                    }
                });
            }
            let handle = app.handle().clone();
            tauri::async_runtime::spawn(async move {
                if let Err(error) = setup_host::service(&handle).await {
                    eprintln!("preferences: {error}");
                }
                // Initial native appearance was queued before this show. A bad
                // preference file still opens the window to expose the error.
                #[cfg(windows)]
                files_host::prepare_live(&handle);
                let _ = handle.run_on_main_thread(move || {
                    let _ = window.show();
                });
            });
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            review_command,
            playback_snapshot,
            playback_toggle,
            caption_status,
            caption_toggle,
            caption_snapshot,
            caption_close,
            caption_resize,
            settings_open,
            settings_metadata,
            settings_model_locations,
            settings_models_command,
            settings_reveal,
            settings_copy_diagnostics,
            glossary_snapshot,
            glossary_command,
            settings_command,
            preferences_snapshot,
            preferences_command,
            setup_snapshot,
            setup_command,
            audio_inputs,
            graphics_progress,
            choose_file,
            models_snapshot,
            models_command,
            models_artwork,
            file_snapshot,
            file_artwork,
            file_start,
            file_leave,
            live_start,
            live_control,
            live_permission_action,
            file_reset,
            file_edit,
            file_copy_line,
            file_copy_summary,
            file_rename_speaker,
            workspace_snapshot,
            workspace_command,
            workspace_choose_folder,
            workspace_open,
            workspace_export
        ])
        .build(tauri::generate_context!())
        .expect("failed to build Madi parity harness")
        .run(|app, event| {
            models_host::on_run_event(app, &event);
            if let tauri::RunEvent::WindowEvent {
                label,
                event: tauri::WindowEvent::Destroyed,
                ..
            } = &event
            {
                caption_host::window_destroyed(app, label);
            }
            #[cfg(target_os = "macos")]
            if matches!(event, tauri::RunEvent::Exit) {
                playback_host::shutdown(app);
                madi_platform::settings_toolbar::shutdown();
            }
        });
}
