//! Read-only input-device discovery; does not open a stream or request permission.
use serde::Serialize;

#[derive(Debug, Serialize, PartialEq, Eq)]
pub struct InputDevice {
    pub id: String,
    pub name: String,
}

#[derive(Debug, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct InputDevices {
    pub supported: bool,
    pub devices: Vec<InputDevice>,
    pub default_input_id: Option<String>,
}

#[cfg(target_os = "macos")]
mod macos;
#[cfg(windows)]
pub mod wasapi;

pub fn snapshot() -> InputDevices {
    #[cfg(target_os = "macos")]
    return macos::snapshot();

    #[cfg(windows)]
    return wasapi::snapshot();

    #[cfg(not(any(target_os = "macos", windows)))]
    InputDevices {
        supported: false,
        devices: Vec::new(),
        default_input_id: None,
    }
}

/// The identity that `capture_id` turns back into this number.
pub fn device_id(number: u32) -> Option<String> {
    #[cfg(windows)]
    return wasapi::resolve(number).map(|id| format!("{}{id}", wasapi::PREFIX));
    #[cfg(not(windows))]
    Some(format!("coreaudio:{number}"))
}

/// Resolve only IDs issued by the native device inventory. None requests
/// the current system default; malformed renderer/persisted IDs cannot do so.
pub fn capture_id(id: Option<&str>) -> std::io::Result<Option<u32>> {
    id.map(|id| {
        #[cfg(windows)]
        let number = id
            .strip_prefix(wasapi::PREFIX)
            .filter(|id| !id.is_empty())
            .map(wasapi::intern);
        #[cfg(not(windows))]
        let number = id
            .strip_prefix("coreaudio:")
            .and_then(|id| id.parse::<u32>().ok())
            .filter(|id| *id != 0);
        number.ok_or_else(|| {
            std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "invalid native audio device identity",
            )
        })
    })
    .transpose()
}
