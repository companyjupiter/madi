//! Windows dialogs, clipboard, Explorer and system facts. Call the dialogs and the
//! clipboard on the main window's UI thread, where the window toolkit has
//! already initialised OLE.
use std::{
    io,
    path::{Path, PathBuf},
};
use windows::{
    Win32::{
        Foundation::{ERROR_CANCELLED, GlobalFree, HANDLE},
        System::{
            Com::{CLSCTX_INPROC_SERVER, CoCreateInstance, CoTaskMemFree},
            DataExchange::{CloseClipboard, EmptyClipboard, OpenClipboard, SetClipboardData},
            Memory::{GMEM_MOVEABLE, GlobalAlloc, GlobalLock, GlobalUnlock},
        },
        UI::{
            Input::KeyboardAndMouse::GetActiveWindow,
            Shell::{
                Common::COMDLG_FILTERSPEC, FOS_FORCEFILESYSTEM, FOS_PICKFOLDERS, FileOpenDialog,
                FileSaveDialog, IFileDialog, IFileOpenDialog, IFileSaveDialog, IShellItem,
                SHCreateItemFromParsingName, SIGDN_FILESYSPATH,
            },
        },
    },
    core::{HSTRING, PCWSTR},
};

pub fn choose_folder(current: &Path) -> io::Result<Option<PathBuf>> {
    unsafe {
        let dialog: IFileOpenDialog =
            CoCreateInstance(&FileOpenDialog, None, CLSCTX_INPROC_SERVER)?;
        dialog.SetOptions(dialog.GetOptions()? | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM)?;
        show(&dialog, current)
    }
}
/// `name` has no extension. The dialog adds it and confirms overwriting.
pub fn choose_export(folder: &Path, name: &str, extension: &str) -> io::Result<Option<PathBuf>> {
    let label = HSTRING::from(format!("{} (*.{extension})", extension.to_uppercase()));
    let pattern = HSTRING::from(format!("*.{extension}"));
    unsafe {
        let dialog: IFileSaveDialog =
            CoCreateInstance(&FileSaveDialog, None, CLSCTX_INPROC_SERVER)?;
        dialog.SetOptions(dialog.GetOptions()? | FOS_FORCEFILESYSTEM)?;
        dialog.SetFileTypes(&[COMDLG_FILTERSPEC {
            pszName: PCWSTR(label.as_ptr()),
            pszSpec: PCWSTR(pattern.as_ptr()),
        }])?;
        dialog.SetDefaultExtension(&HSTRING::from(extension))?;
        dialog.SetFileName(&HSTRING::from(name))?;
        show(&dialog, folder)
    }
}
unsafe fn show(dialog: &IFileDialog, folder: &Path) -> io::Result<Option<PathBuf>> {
    unsafe {
        // A folder that was moved or deleted opens the dialog at its default place.
        if let Ok(item) =
            SHCreateItemFromParsingName::<_, _, IShellItem>(&HSTRING::from(folder), None)
        {
            dialog.SetFolder(&item)?;
        }
        if let Err(error) = dialog.Show(Some(GetActiveWindow())) {
            return if error.code() == ERROR_CANCELLED.to_hresult() {
                Ok(None)
            } else {
                Err(error.into())
            };
        }
        let value = dialog.GetResult()?.GetDisplayName(SIGDN_FILESYSPATH)?;
        let path = PathBuf::from(HSTRING::from_wide(value.as_wide()).to_os_string());
        CoTaskMemFree(Some(value.0.cast()));
        Ok(Some(path))
    }
}
pub fn copy(text: &str) -> io::Result<()> {
    const UNICODE_TEXT: u32 = 13;
    let text = text.replace("\r\n", "\n").replace('\n', "\r\n");
    let units: Vec<u16> = text.encode_utf16().chain([0]).collect();
    unsafe {
        // Another program can hold the clipboard for a moment.
        let mut attempt = 0;
        while let Err(error) = OpenClipboard(Some(GetActiveWindow())) {
            attempt += 1;
            if attempt == 10 {
                return Err(error.into());
            }
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        let result = (|| {
            EmptyClipboard()?;
            let memory = GlobalAlloc(GMEM_MOVEABLE, units.len() * size_of::<u16>())?;
            let target = GlobalLock(memory).cast::<u16>();
            if target.is_null() {
                let error = windows::core::Error::from_thread();
                let _ = GlobalFree(Some(memory));
                return Err(error);
            }
            target.copy_from_nonoverlapping(units.as_ptr(), units.len());
            let _ = GlobalUnlock(memory);
            // The clipboard owns the memory once this succeeds.
            if let Err(error) = SetClipboardData(UNICODE_TEXT, Some(HANDLE(memory.0))) {
                let _ = GlobalFree(Some(memory));
                return Err(error);
            }
            Ok(())
        })();
        let _ = CloseClipboard();
        result.map_err(Into::into)
    }
}
/// Opens Explorer with the file selected.
pub fn reveal(path: &Path) -> io::Result<()> {
    use std::os::windows::process::CommandExt;
    // Explorer parses its own command line: the comma is part of the switch and
    // a path can contain spaces. Windows file names cannot contain quotes.
    std::process::Command::new("explorer.exe")
        .raw_arg(format!("/select,\"{}\"", path.display()))
        .spawn()
        .map(drop)
}
/// A yes/no question owned by the active window. Escape and the default mean no.
pub fn confirm(title: &str, message: &str, accept: &str) -> bool {
    use windows::Win32::UI::WindowsAndMessaging::{
        IDOK, MB_DEFBUTTON2, MB_ICONWARNING, MB_OKCANCEL, MessageBoxW,
    };
    unsafe {
        MessageBoxW(
            Some(GetActiveWindow()),
            &HSTRING::from(format!("{message}\n\n{accept}?")),
            &HSTRING::from(title),
            MB_OKCANCEL | MB_ICONWARNING | MB_DEFBUTTON2,
        ) == IDOK
    }
}
pub fn open_microphone_settings() -> io::Result<()> {
    std::process::Command::new("explorer.exe")
        .arg("ms-settings:privacy-microphone")
        .spawn()
        .map(drop)
}
pub fn physical_memory() -> u64 {
    use windows::Win32::System::SystemInformation::{GlobalMemoryStatusEx, MEMORYSTATUSEX};
    let mut status = MEMORYSTATUSEX {
        dwLength: size_of::<MEMORYSTATUSEX>() as u32,
        ..Default::default()
    };
    match unsafe { GlobalMemoryStatusEx(&mut status) } {
        Ok(()) => status.ullTotalPhys,
        Err(_) => 0,
    }
}
pub struct Engine {
    pub transcribe: std::path::PathBuf,
    pub decoder: std::path::PathBuf,
    /// Live meetings and speaker separation.
    pub live: bool,
}
/// What the speech and translation engines are compiled for.
pub fn modern_processor() -> bool {
    std::arch::is_x86_feature_detected!("avx2")
        && std::arch::is_x86_feature_detected!("fma")
        && std::arch::is_x86_feature_detected!("f16c")
        && std::arch::is_x86_feature_detected!("bmi2")
}
/// The full engine needs instructions every PC since about 2013 has. Older
/// processors keep the previous engine, which only transcribes files.
pub fn engine(folder: &std::path::Path) -> Engine {
    let decoder = folder.join("madi-cpu.exe");
    let full = folder.join("madi-engine.exe");
    let live = modern_processor() && full.is_file();
    Engine {
        transcribe: if live { full } else { decoder.clone() },
        decoder,
        live,
    }
}
/// CREATE_NO_WINDOW keeps a console from flashing. BELOW_NORMAL_PRIORITY_CLASS
/// lets the meeting app and this window go first while an engine uses every core.
pub const ENGINE_FLAGS: u32 = 0x0800_0000 | 0x0000_4000;
/// Windows may move a program without a window to its efficiency cores at a low
/// clock. The engines are what the user waits for, so they opt out.
pub(crate) fn full_speed(child: &tokio::process::Child) {
    use windows::Win32::{Foundation::HANDLE, System::Threading::*};
    let Some(handle) = child.raw_handle() else {
        return;
    };
    let state = PROCESS_POWER_THROTTLING_STATE {
        Version: PROCESS_POWER_THROTTLING_CURRENT_VERSION,
        ControlMask: PROCESS_POWER_THROTTLING_EXECUTION_SPEED,
        StateMask: 0,
    };
    let result = unsafe {
        SetProcessInformation(
            HANDLE(handle),
            ProcessPowerThrottling,
            (&raw const state).cast(),
            size_of_val(&state) as u32,
        )
    };
    if let Err(error) = result {
        crate::diagnostics::note(format_args!("full speed not granted: {error}"));
    }
}
/// The translation reads more memory than it computes, so a third of the cores
/// serves it nearly as well as all of them. Two engines that both claim every
/// core make the transcription wait three times as long.
pub(crate) fn translation_threads() -> usize {
    (std::thread::available_parallelism().map_or(4, |n| n.get()) / 4).clamp(2, 6)
}
fn diagnostics_folder() -> Option<std::path::PathBuf> {
    Some(std::path::Path::new(&std::env::var_os("LOCALAPPDATA")?).join("Madi"))
}
fn processor_name() -> String {
    use std::arch::x86_64::__cpuid;
    // Every x64 processor answers these three leaves with its name.
    let bytes: Vec<u8> = (0x8000_0002..=0x8000_0004)
        .map(__cpuid)
        .flat_map(|r| [r.eax, r.ebx, r.ecx, r.edx])
        .flat_map(u32::to_le_bytes)
        .take_while(|b| *b != 0)
        .collect();
    String::from_utf8_lossy(&bytes).trim().to_owned()
}
pub fn start_diagnostics(version: &str) {
    let Some(folder) = diagnostics_folder() else {
        return;
    };
    let now = unsafe { windows::Win32::System::SystemInformation::GetLocalTime() };
    crate::diagnostics::start(
        &folder.join("diagnostics.txt"),
        &format!(
            "Madi {version}, {}, {} threads, {:.1} GB, AVX2 {}, {:04}-{:02}-{:02} {:02}:{:02}",
            processor_name(),
            std::thread::available_parallelism().map_or(0, |n| n.get()),
            physical_memory() as f64 / f64::from(1 << 30),
            modern_processor(),
            now.wYear,
            now.wMonth,
            now.wDay,
            now.wHour,
            now.wMinute,
        ),
    );
}
/// The end of the timing log, followed by what was found out about graphics.
pub fn diagnostics() -> String {
    let Some(folder) = diagnostics_folder() else {
        return String::new();
    };
    let read = |name: &str| {
        let bytes = std::fs::read(folder.join(name)).unwrap_or_default();
        String::from_utf8_lossy(&bytes[bytes.len().saturating_sub(60_000)..]).into_owned()
    };
    format!(
        "{}\n== graphics\n{}\nunfinished attempts: {}\n== graphics, translation\n{}\nunfinished attempts: {}\n",
        read("diagnostics.txt").trim(),
        read("graphics.txt").trim(),
        read("graphics.attempts").trim(),
        read("translation-graphics.txt").trim(),
        read("translation-graphics.attempts").trim(),
    )
}
