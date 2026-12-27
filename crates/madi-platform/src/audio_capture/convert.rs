//! Device PCM -> 16 kHz mono, on one clock. Nothing here touches a device.
use std::collections::VecDeque;

pub const RATE: u32 = 16_000;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Encoding {
    Float32,
    Int16,
    Int24,
    Int32,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Format {
    pub encoding: Encoding,
    pub channels: usize,
    pub rate: u32,
}
impl Format {
    /// Averages the channels of each interleaved little-endian frame.
    pub fn mono(&self, bytes: &[u8], output: &mut Vec<f32>) {
        let (size, sample): (usize, fn(&[u8]) -> f32) = match self.encoding {
            Encoding::Float32 => (4, |b| f32::from_le_bytes([b[0], b[1], b[2], b[3]])),
            Encoding::Int16 => (2, |b| {
                f32::from(i16::from_le_bytes([b[0], b[1]])) / 32_768.0
            }),
            Encoding::Int24 => (3, |b| {
                (i32::from_le_bytes([0, b[0], b[1], b[2]]) >> 8) as f32 / 8_388_608.0
            }),
            Encoding::Int32 => (4, |b| {
                i32::from_le_bytes([b[0], b[1], b[2], b[3]]) as f32 / 2_147_483_648.0
            }),
        };
        let gain = 1.0 / self.channels as f32;
        output.extend(
            bytes
                .chunks_exact(size * self.channels)
                .map(|frame| frame.chunks_exact(size).map(sample).sum::<f32>() * gain),
        );
    }
}

/// Streaming windowed-sinc converter with an exact rational step.
pub struct Resampler {
    phases: usize,
    step: usize,
    taps: usize,
    table: Vec<f32>,
    phase: usize,
    input: Vec<f32>,
}
impl Resampler {
    pub fn new(rate: u32) -> Self {
        const CROSSINGS: f64 = 16.0;
        let divisor = gcd(rate, RATE);
        let (phases, step) = ((RATE / divisor) as usize, (rate / divisor) as usize);
        let ratio = f64::from(rate) / f64::from(RATE);
        // Leaves room for the transition band below the lower Nyquist limit.
        let cutoff = 0.92 / ratio.max(1.0);
        let half = (CROSSINGS * ratio.max(1.0)).ceil() as usize;
        let taps = half * 2;
        let mut table = Vec::with_capacity(phases * taps);
        for phase in 0..phases {
            let row = table.len();
            for tap in 0..taps {
                let x = tap as f64 - (half - 1) as f64 - phase as f64 / phases as f64;
                let angle = std::f64::consts::PI * x * cutoff;
                let sinc = if x == 0.0 { 1.0 } else { angle.sin() / angle };
                let edge = std::f64::consts::PI * (x / half as f64).clamp(-1.0, 1.0);
                table.push((sinc * (0.42 + 0.5 * edge.cos() + 0.08 * (2.0 * edge).cos())) as f32);
            }
            let sum: f32 = table[row..].iter().sum();
            table[row..].iter_mut().for_each(|value| *value /= sum);
        }
        Self {
            phases,
            step,
            taps,
            table,
            phase: 0,
            input: vec![0.0; half - 1],
        }
    }
    pub fn push(&mut self, samples: &[f32], output: &mut Vec<i16>) {
        self.input.extend(samples);
        let mut start = 0;
        while start + self.taps <= self.input.len() {
            let row = &self.table[self.phase * self.taps..][..self.taps];
            let value: f32 = self.input[start..start + self.taps]
                .iter()
                .zip(row)
                .map(|(sample, weight)| sample * weight)
                .sum();
            output.push((value * 32_768.0).round().clamp(-32_768.0, 32_767.0) as i16);
            self.phase += self.step;
            start += self.phase / self.phases;
            self.phase %= self.phases;
        }
        self.input.drain(..start.min(self.input.len()));
    }
}
fn gcd(a: u32, b: u32) -> u32 {
    if b == 0 { a } else { gcd(b, a % b) }
}

/// Samples of one endpoint that wait for the other endpoints of its source.
///
/// Loopback capture delivers nothing while its device is silent, and a device
/// that is being replaced delivers nothing either. Missing time becomes silence,
/// so the microphone and the system sound stay aligned.
pub struct Lane {
    pub pending: VecDeque<i16>,
    /// Samples since the capture began, including those already mixed.
    written: u64,
}
/// Above ordinary delivery latency, below what a listener would call late.
const LATE: u64 = RATE as u64 / 5;
const KEPT_LATENCY: u64 = RATE as u64 / 10;
/// The computer slept. Its sleeping time is not part of the meeting.
const SUSPENDED: u64 = RATE as u64 * 2;

impl Lane {
    pub fn starting_at(position: u64) -> Self {
        Self {
            pending: VecDeque::new(),
            written: position,
        }
    }
    pub fn push(&mut self, samples: &[i16]) {
        self.pending.extend(samples);
        self.written += samples.len() as u64;
    }
    /// `now` counts samples since the capture began. Returns the time to leave
    /// out of the clock when the gap is a suspended computer.
    pub fn fill(&mut self, now: u64) -> u64 {
        let late = now.saturating_sub(self.written);
        if late > SUSPENDED {
            return late - KEPT_LATENCY;
        }
        if late > LATE {
            let count = late - KEPT_LATENCY;
            self.pending.resize(self.pending.len() + count as usize, 0);
            self.written += count;
        }
        0
    }
}
/// Adds the endpoints of one source for as long as all of them have samples.
pub fn mix<'a>(lanes: impl Iterator<Item = &'a mut Lane>) -> Vec<i16> {
    let mut lanes: Vec<_> = lanes.collect();
    let count = lanes
        .iter()
        .map(|lane| lane.pending.len())
        .min()
        .unwrap_or(0);
    let mut sum = vec![0_i32; count];
    for lane in &mut lanes {
        for (total, sample) in sum.iter_mut().zip(lane.pending.drain(..count)) {
            *total += i32::from(sample);
        }
    }
    sum.into_iter()
        .map(|value| value.clamp(-32_768, 32_767) as i16)
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tone(rate: u32, hertz: f64, seconds: f64) -> Vec<f32> {
        (0..(f64::from(rate) * seconds) as usize)
            .map(|n| {
                (0.5 * (std::f64::consts::TAU * hertz * n as f64 / f64::from(rate)).sin()) as f32
            })
            .collect()
    }
    fn convert(rate: u32, input: &[f32], chunk: usize) -> Vec<i16> {
        let mut resampler = Resampler::new(rate);
        let mut output = Vec::new();
        for part in input.chunks(chunk) {
            resampler.push(part, &mut output);
        }
        output
    }
    #[test]
    fn speech_band_survives_every_common_rate_without_delay() {
        for rate in [
            8_000, 16_000, 22_050, 32_000, 44_100, 48_000, 96_000, 192_000,
        ] {
            let hertz = 1_000.0;
            let output = convert(rate, &tone(rate, hertz, 0.5), 479);
            assert!(
                (7_900..=8_000).contains(&output.len()),
                "{rate}: {}",
                output.len()
            );
            for (n, sample) in output.iter().enumerate().skip(200) {
                let expected =
                    16_384.0 * (std::f64::consts::TAU * hertz * n as f64 / f64::from(RATE)).sin();
                assert!(
                    (f64::from(*sample) - expected).abs() < 40.0,
                    "{rate} sample {n}: {sample} vs {expected}"
                );
            }
        }
    }
    #[test]
    fn sound_above_the_new_limit_does_not_fold_into_speech() {
        for rate in [44_100, 48_000] {
            let output = convert(rate, &tone(rate, 10_000.0, 0.5), 480);
            assert!(
                output[200..].iter().all(|sample| sample.abs() < 20),
                "{rate}"
            );
        }
    }
    #[test]
    fn packet_boundaries_do_not_change_the_result() {
        let input = tone(44_100, 440.0, 0.3);
        assert_eq!(convert(44_100, &input, 1), convert(44_100, &input, 5_000));
    }
    #[test]
    fn every_device_encoding_becomes_the_same_mono_sample() {
        let read = |encoding, bytes: &[u8]| {
            let mut output = Vec::new();
            Format {
                encoding,
                channels: 2,
                rate: 48_000,
            }
            .mono(bytes, &mut output);
            output
        };
        let float = [0.5_f32.to_le_bytes(), (-0.25_f32).to_le_bytes()].concat();
        assert_eq!(read(Encoding::Float32, &float), [0.125]);
        let short = [16_384_i16.to_le_bytes(), (-8_192_i16).to_le_bytes()].concat();
        assert_eq!(read(Encoding::Int16, &short), [0.125]);
        assert_eq!(read(Encoding::Int24, &[0, 0, 0x40, 0, 0, 0xe0]), [0.125]);
        let long = [(1_i32 << 30).to_le_bytes(), (-(1_i32 << 29)).to_le_bytes()].concat();
        assert_eq!(read(Encoding::Int32, &long), [0.125]);
    }
    #[test]
    fn a_silent_output_keeps_time_and_ordinary_latency_adds_nothing() {
        let mut lane = Lane::starting_at(0);
        lane.push(&[1; 1_600]);
        assert_eq!(lane.fill(1_600 + LATE), 0);
        assert_eq!(lane.pending.len(), 1_600);
        assert_eq!(lane.fill(16_000), 0);
        assert_eq!(lane.pending.len() as u64, 16_000 - KEPT_LATENCY);
        // Sleep is left out instead of becoming minutes of silence.
        assert_eq!(lane.fill(16_000 * 60), 16_000 * 59);
        assert_eq!(lane.pending.len() as u64, 16_000 - KEPT_LATENCY);
    }
    #[test]
    fn two_outputs_are_added_while_both_have_samples() {
        let mut lanes = [Lane::starting_at(0), Lane::starting_at(0)];
        lanes[0].push(&[30_000, 5, 7]);
        lanes[1].push(&[30_000, -2]);
        assert_eq!(mix(lanes.iter_mut()), [32_767, 3]);
        assert_eq!(lanes[0].pending, [7]);
        assert!(mix(std::iter::empty()).is_empty());
    }
}
