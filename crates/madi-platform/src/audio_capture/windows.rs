//! Shared-mode WASAPI: microphone capture and loopback of what the speakers play.
//! One thread per capture owns every COM object, delivers PCM and answers
//! commands, so markers and samples reach Rust in the order they happened.
use super::{
    Event,
    convert::{Encoding, Format, Lane, RATE, Resampler, mix},
    emit,
};
use crate::audio_devices::wasapi::{Com, default_id, enumerator};
use madi_core::setup::AudioSource;
use std::{
    collections::BTreeMap,
    sync::{Mutex, OnceLock, mpsc},
    time::{Duration, Instant},
};
use windows::{
    Win32::{
        Foundation::E_ACCESSDENIED,
        Media::Audio::{
            AUDCLNT_BUFFERFLAGS_SILENT, AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_LOOPBACK,
            EDataFlow, IAudioCaptureClient, IAudioClient, WAVEFORMATEX, WAVEFORMATEXTENSIBLE,
            eCapture, eCommunications, eConsole, eRender,
        },
        System::{
            Com::{CLSCTX_ALL, CoTaskMemFree},
            Threading::{GetCurrentThread, SetThreadPriority, THREAD_PRIORITY_HIGHEST},
        },
    },
    core::{Error, HSTRING, Result},
};

const POLL: Duration = Duration::from_millis(50);
/// Default devices change when a headset is plugged in or a dock is removed.
const DEVICE_CHECK: Duration = Duration::from_secs(1);
/// A device that is being replaced may be missing for a moment.
const REOPEN_LIMIT: Duration = Duration::from_secs(5);
/// One second in 100 ns units. The engines may use every core for a while.
const BUFFER: i64 = 10_000_000;

enum Command {
    Switch(Option<String>),
    Pause(bool),
    Stop,
}
static OWNERS: OnceLock<Mutex<BTreeMap<u64, mpsc::Sender<Command>>>> = OnceLock::new();
fn owners() -> std::sync::MutexGuard<'static, BTreeMap<u64, mpsc::Sender<Command>>> {
    OWNERS
        .get_or_init(Mutex::default)
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}
fn command(id: u64, command: Command) {
    if let Some(owner) = owners().get(&id) {
        let _ = owner.send(command);
    }
}

pub fn start(id: u64, source: AudioSource, device: Option<u32>) -> std::io::Result<()> {
    let (sender, commands) = mpsc::channel();
    owners().insert(id, sender);
    let device = device.and_then(crate::audio_devices::wasapi::resolve);
    let spawned = std::thread::Builder::new()
        .name("madi-capture".into())
        .spawn(move || {
            if let Err(error) = run(id, source, device, &commands) {
                emit(id, Event::Fault(describe(&error)));
            }
            owners().remove(&id);
            emit(id, Event::Stopped);
        });
    if spawned.is_err() {
        owners().remove(&id);
    }
    spawned.map(|_| ())
}
pub fn switch_input(id: u64, device: Option<u32>) {
    let device = device.and_then(crate::audio_devices::wasapi::resolve);
    command(id, Command::Switch(device));
}
pub fn pause(id: u64, paused: bool) {
    command(id, Command::Pause(paused));
}
pub fn stop(id: u64) {
    command(id, Command::Stop);
}

fn describe(error: &Error) -> String {
    if error.code() == E_ACCESSDENIED {
        return "microphone access is turned off in Windows Settings".into();
    }
    let message = error.message();
    if message.is_empty() {
        format!("audio device error {:#010x}", error.code().0)
    } else {
        message
    }
}

/// One open endpoint.
struct Stream {
    client: IAudioClient,
    capture: IAudioCaptureClient,
    format: Format,
    frame_bytes: usize,
    resampler: Resampler,
    mono: Vec<f32>,
    samples: Vec<i16>,
}
impl Stream {
    fn open(flow: EDataFlow, id: &str) -> Result<Self> {
        unsafe {
            let device = enumerator()?.GetDevice(&HSTRING::from(id))?;
            let client: IAudioClient = device.Activate(CLSCTX_ALL, None)?;
            let native = client.GetMixFormat()?;
            let parsed = parse(native);
            let flags = if flow == eRender {
                AUDCLNT_STREAMFLAGS_LOOPBACK
            } else {
                0
            };
            let opened =
                client.Initialize(AUDCLNT_SHAREMODE_SHARED, flags, BUFFER, 0, native, None);
            CoTaskMemFree(Some(native.cast()));
            opened?;
            let (format, frame_bytes) = parsed.ok_or_else(|| {
                Error::new(
                    windows::Win32::Media::Audio::AUDCLNT_E_UNSUPPORTED_FORMAT,
                    "unsupported audio device format",
                )
            })?;
            let capture = client.GetService()?;
            client.Start()?;
            Ok(Self {
                client,
                capture,
                format,
                frame_bytes,
                resampler: Resampler::new(format.rate),
                mono: Vec::new(),
                samples: Vec::new(),
            })
        }
    }
    /// Everything the device has delivered since the last call.
    fn read(&mut self) -> Result<&[i16]> {
        self.mono.clear();
        self.samples.clear();
        unsafe {
            while self.capture.GetNextPacketSize()? > 0 {
                let (mut data, mut frames, mut flags) = (std::ptr::null_mut(), 0, 0);
                self.capture
                    .GetBuffer(&mut data, &mut frames, &mut flags, None, None)?;
                let count = frames as usize;
                if flags & AUDCLNT_BUFFERFLAGS_SILENT.0 as u32 != 0 || data.is_null() {
                    self.mono.resize(self.mono.len() + count, 0.0);
                } else {
                    // SAFETY: WASAPI lends `frames` whole frames until ReleaseBuffer.
                    let bytes = std::slice::from_raw_parts(data, count * self.frame_bytes);
                    self.format.mono(bytes, &mut self.mono);
                }
                self.capture.ReleaseBuffer(frames)?;
            }
        }
        self.resampler.push(&self.mono, &mut self.samples);
        Ok(&self.samples)
    }
}
impl Drop for Stream {
    fn drop(&mut self) {
        let _ = unsafe { self.client.Stop() };
    }
}

/// SAFETY: `native` comes from GetMixFormat and is still allocated.
unsafe fn parse(native: *const WAVEFORMATEX) -> Option<(Format, usize)> {
    const EXTENSIBLE: u16 = 0xfffe;
    let base = unsafe { native.read_unaligned() };
    // The first field of the KSDATAFORMAT_SUBTYPE GUIDs is the classic format tag.
    let tag = if base.wFormatTag == EXTENSIBLE && base.cbSize >= 22 {
        let subtype = unsafe { native.cast::<WAVEFORMATEXTENSIBLE>().read_unaligned() }.SubFormat;
        subtype.data1
    } else {
        u32::from(base.wFormatTag)
    };
    let encoding = match (tag, base.wBitsPerSample) {
        (3, 32) => Encoding::Float32,
        (1, 16) => Encoding::Int16,
        (1, 24) => Encoding::Int24,
        (1, 32) => Encoding::Int32,
        _ => return None,
    };
    let channels = usize::from(base.nChannels);
    let bytes = usize::from(base.wBitsPerSample / 8) * channels;
    if channels == 0 || base.nSamplesPerSec < 8_000 || usize::from(base.nBlockAlign) != bytes {
        return None;
    }
    let format = Format {
        encoding,
        channels,
        rate: base.nSamplesPerSec,
    };
    Some((format, bytes))
}

struct Endpoint {
    id: String,
    stream: Stream,
    lane: Lane,
}
/// The microphone, or everything the computer plays.
struct Source {
    microphone: bool,
    /// The microphone the user picked; `None` follows the Windows default.
    device: Option<String>,
    endpoints: Vec<Endpoint>,
    /// Samples already delivered.
    position: u64,
    failing: Option<Instant>,
}
impl Source {
    fn open(microphone: bool, device: Option<String>) -> Result<Self> {
        let mut source = Self {
            microphone,
            device,
            endpoints: Vec::new(),
            position: 0,
            failing: None,
        };
        source.connect()?;
        Ok(source)
    }
    fn wanted(&self) -> Result<Vec<String>> {
        if !self.microphone {
            // Meeting apps play calls through the communications device, which is
            // often a headset while everything else stays on the speakers.
            let mut ids = vec![default_id(eRender, eConsole)?];
            if let Ok(id) = default_id(eRender, eCommunications)
                && !ids.contains(&id)
            {
                ids.push(id);
            }
            return Ok(ids);
        }
        match &self.device {
            Some(id) if crate::audio_devices::wasapi::is_active(id) => Ok(vec![id.clone()]),
            // An unplugged microphone falls back instead of ending the meeting.
            _ => Ok(vec![default_id(eCapture, eConsole)?]),
        }
    }
    /// Opens what is missing and closes what is no longer wanted.
    fn connect(&mut self) -> Result<()> {
        let wanted = self.wanted()?;
        self.endpoints
            .retain(|endpoint| wanted.contains(&endpoint.id));
        let flow = if self.microphone { eCapture } else { eRender };
        for (index, id) in wanted.into_iter().enumerate() {
            if self.endpoints.iter().any(|endpoint| endpoint.id == id) {
                continue;
            }
            match Stream::open(flow, &id) {
                Ok(stream) => self.endpoints.push(Endpoint {
                    id,
                    stream,
                    lane: Lane::starting_at(self.position),
                }),
                // The second output is a bonus; the first one is required.
                Err(_) if index > 0 => {}
                Err(error) => return Err(error),
            }
        }
        Ok(())
    }
    fn reconnect(&mut self) -> Result<()> {
        match self.connect() {
            Ok(()) => self.failing = None,
            Err(error) => {
                let since = *self.failing.get_or_insert_with(Instant::now);
                if since.elapsed() > REOPEN_LIMIT {
                    return Err(error);
                }
            }
        }
        Ok(())
    }
    /// Reads the devices and returns this source's next samples. The second value
    /// is time to leave out of the clock after the computer slept.
    fn poll(&mut self, now: u64) -> (Vec<i16>, u64) {
        let mut asleep = 0;
        self.endpoints
            .retain_mut(|endpoint| match endpoint.stream.read() {
                Ok(samples) => {
                    endpoint.lane.push(samples);
                    asleep = asleep.max(endpoint.lane.fill(now));
                    true
                }
                Err(_) => false,
            });
        let samples = if self.endpoints.is_empty() {
            // Keeps time while a device is being replaced.
            let mut gap = Lane::starting_at(self.position);
            asleep = gap.fill(now);
            mix([&mut gap].into_iter())
        } else {
            mix(self.endpoints.iter_mut().map(|endpoint| &mut endpoint.lane))
        };
        self.position += samples.len() as u64;
        (samples, asleep)
    }
}

fn run(
    id: u64,
    source: AudioSource,
    device: Option<String>,
    commands: &mpsc::Receiver<Command>,
) -> Result<()> {
    let _com = Com::multithreaded();
    let _ = unsafe { SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST) };
    let mut sources = Vec::new();
    if source != AudioSource::System {
        sources.push(Source::open(true, device)?);
    }
    if source != AudioSource::Mic {
        sources.push(Source::open(false, None)?);
    }
    if !emit(id, Event::Started) {
        return Ok(());
    }
    let mut origin = Instant::now();
    let mut checked = origin;
    loop {
        let command = commands.recv_timeout(POLL);
        let now = (origin.elapsed().as_secs_f64() * f64::from(RATE)) as u64;
        let mut asleep = 0;
        for source in &mut sources {
            let (pcm, skipped) = source.poll(now);
            asleep = asleep.max(skipped);
            if !pcm.is_empty()
                && !emit(
                    id,
                    Event::Samples {
                        microphone: source.microphone,
                        pcm,
                    },
                )
            {
                return Ok(());
            }
        }
        origin += Duration::from_secs_f64(asleep as f64 / f64::from(RATE));
        match command {
            Ok(Command::Pause(paused)) => {
                if !emit(
                    id,
                    if paused {
                        Event::Paused
                    } else {
                        Event::Resumed
                    },
                ) {
                    return Ok(());
                }
            }
            Ok(Command::Switch(device)) => {
                if let Some(source) = sources.iter_mut().find(|source| source.microphone) {
                    source.device = device;
                    source.reconnect()?;
                }
            }
            Ok(Command::Stop) | Err(mpsc::RecvTimeoutError::Disconnected) => return Ok(()),
            Err(mpsc::RecvTimeoutError::Timeout) => {}
        }
        let missing = sources.iter().any(|source| source.endpoints.is_empty());
        if missing || checked.elapsed() > DEVICE_CHECK {
            checked = Instant::now();
            for source in &mut sources {
                source.reconnect()?;
            }
        }
    }
}
