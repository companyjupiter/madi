//! Native adapters. Unsupported platforms are explicit, never simulated.
#[cfg(target_os = "macos")]
pub mod app_termination;
#[cfg(target_os = "macos")]
pub mod app_updates;
pub mod asr_config;
#[cfg(any(target_os = "macos", windows))]
pub mod audio_capture;
pub mod audio_devices;
pub mod audio_permissions;
pub mod capture_pipeline;
pub mod diagnostics;
pub mod dna_broker;
pub mod engine_process;
pub mod file_session;
pub mod file_workflow;
pub mod glossary_service;
pub mod graphics_progress;
pub mod language_correction;
#[cfg(target_os = "macos")]
mod legacy_defaults;
#[cfg(target_os = "macos")]
pub mod line_playback;
#[cfg(any(target_os = "macos", windows))]
pub mod live_session;
pub mod media_file;
pub mod model_assets;
pub mod model_download;
#[cfg(target_os = "macos")]
pub mod model_presentation;
pub mod model_setup_service;
pub mod preferences;
pub mod preferences_service;
pub mod prepared_audio;
pub mod reconcile_client;
#[cfg(target_os = "macos")]
pub mod runtime_bundle;
pub mod session_archive;
#[cfg(target_os = "macos")]
pub mod settings_native;
pub mod standby;
pub mod transcript_export;
pub mod transcript_native;
pub mod translation_cache;
pub mod translation_client;
pub mod workspace_preferences;
pub mod workspace_scan;
pub mod workspace_service;

#[cfg(target_os = "macos")]
pub mod settings_toolbar;
pub mod title;
#[cfg(windows)]
pub mod windows_shell;
