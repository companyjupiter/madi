//! Windows Core Audio endpoints. Listing them opens no stream and asks nothing.
use super::{InputDevice, InputDevices};
use std::sync::{Mutex, OnceLock};
use windows::{
    Win32::{
        Devices::FunctionDiscovery::PKEY_Device_FriendlyName,
        Foundation::E_ACCESSDENIED,
        Media::Audio::{
            AUDCLNT_SHAREMODE_SHARED, DEVICE_STATE_ACTIVE, EDataFlow, ERole, IAudioClient,
            IMMDevice, IMMDeviceEnumerator, MMDeviceEnumerator, eCapture, eConsole,
        },
        System::Com::{
            CLSCTX_ALL, COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx, CoTaskMemFree,
            CoUninitialize, STGM_READ,
        },
    },
    core::{HSTRING, Result},
};

pub const PREFIX: &str = "wasapi:";

/// Balances a successful CoInitializeEx on this thread.
pub struct Com(bool);
impl Com {
    pub fn multithreaded() -> Self {
        Self(unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) }.is_ok())
    }
}
impl Drop for Com {
    fn drop(&mut self) {
        if self.0 {
            unsafe { CoUninitialize() };
        }
    }
}

pub fn enumerator() -> Result<IMMDeviceEnumerator> {
    unsafe { CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL) }
}
fn endpoint_id(device: &IMMDevice) -> Result<String> {
    unsafe {
        let value = device.GetId()?;
        let id = HSTRING::from_wide(value.as_wide()).to_string_lossy();
        CoTaskMemFree(Some(value.0.cast()));
        Ok(id)
    }
}
pub fn default_id(flow: EDataFlow, role: ERole) -> Result<String> {
    endpoint_id(&unsafe { enumerator()?.GetDefaultAudioEndpoint(flow, role) }?)
}
pub fn is_active(id: &str) -> bool {
    (|| unsafe { enumerator()?.GetDevice(&HSTRING::from(id))?.GetState() })()
        .is_ok_and(|state| state == DEVICE_STATE_ACTIVE)
}

fn devices() -> Result<Vec<InputDevice>> {
    unsafe {
        let list = enumerator()?.EnumAudioEndpoints(eCapture, DEVICE_STATE_ACTIVE)?;
        (0..list.GetCount()?)
            .map(|index| {
                let device = list.Item(index)?;
                let name = device
                    .OpenPropertyStore(STGM_READ)?
                    .GetValue(&PKEY_Device_FriendlyName)?
                    .to_string();
                Ok(InputDevice {
                    id: format!("{PREFIX}{}", endpoint_id(&device)?),
                    name,
                })
            })
            .collect()
    }
}
pub fn snapshot() -> InputDevices {
    // The caller's thread may already use COM in another mode, which is fine.
    std::thread::spawn(|| {
        let _com = Com::multithreaded();
        InputDevices {
            supported: true,
            devices: devices().unwrap_or_default(),
            default_input_id: default_id(eCapture, eConsole)
                .ok()
                .map(|id| format!("{PREFIX}{id}")),
        }
    })
    .join()
    .unwrap_or(InputDevices {
        supported: true,
        devices: Vec::new(),
        default_input_id: None,
    })
}

/// Windows names endpoints with text. The capture commands carry small numbers.
static KNOWN: OnceLock<Mutex<Vec<String>>> = OnceLock::new();
fn known() -> std::sync::MutexGuard<'static, Vec<String>> {
    KNOWN
        .get_or_init(Mutex::default)
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}
pub fn intern(id: &str) -> u32 {
    let mut known = known();
    let index = known
        .iter()
        .position(|other| other == id)
        .unwrap_or_else(|| {
            known.push(id.to_owned());
            known.len() - 1
        });
    index as u32 + 1
}
pub fn resolve(number: u32) -> Option<String> {
    known().get((number as usize).checked_sub(1)?).cloned()
}

/// Windows has no prompt for desktop apps. A blocked microphone only shows when
/// a stream is opened, so this opens one and closes it without starting it.
pub fn microphone_denied() -> bool {
    std::thread::spawn(|| {
        let _com = Com::multithreaded();
        let open = || -> Result<()> {
            unsafe {
                let device = enumerator()?.GetDefaultAudioEndpoint(eCapture, eConsole)?;
                let client: IAudioClient = device.Activate(CLSCTX_ALL, None)?;
                let format = client.GetMixFormat()?;
                let result =
                    client.Initialize(AUDCLNT_SHAREMODE_SHARED, 0, 1_000_000, 0, format, None);
                CoTaskMemFree(Some(format.cast()));
                result
            }
        };
        open().is_err_and(|error| error.code() == E_ACCESSDENIED)
    })
    .join()
    .unwrap_or(false)
}
