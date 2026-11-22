use std::{ffi::OsString, os::windows::ffi::OsStringExt, path::PathBuf};
use windows_sys::Win32::UI::{
    Controls::Dialogs::{
        CommDlgExtendedError, GetOpenFileNameW, OFN_EXPLORER, OFN_FILEMUSTEXIST, OFN_NOCHANGEDIR,
        OFN_PATHMUSTEXIST, OPENFILENAMEW,
    },
    Input::KeyboardAndMouse::GetActiveWindow,
};

pub(super) fn choose() -> Result<Option<PathBuf>, &'static str> {
    let filter: Vec<u16> = "WAV (*.wav)\0*.wav\0\0".encode_utf16().collect();
    let mut path = vec![0u16; 32_768];
    // The caller dispatches this operation on the main window's UI thread.
    let mut dialog = OPENFILENAMEW {
        lStructSize: size_of::<OPENFILENAMEW>() as u32,
        hwndOwner: unsafe { GetActiveWindow() },
        lpstrFilter: filter.as_ptr(),
        lpstrFile: path.as_mut_ptr(),
        nMaxFile: path.len() as u32,
        Flags: OFN_EXPLORER | OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR,
        ..Default::default()
    };
    if unsafe { GetOpenFileNameW(&mut dialog) } == 0 {
        return if unsafe { CommDlgExtendedError() } == 0 {
            Ok(None)
        } else {
            Err("Could not open the WAV file picker")
        };
    }
    let len = path
        .iter()
        .position(|&c| c == 0)
        .ok_or("Invalid WAV path")?;
    Ok(Some(OsString::from_wide(&path[..len]).into()))
}
