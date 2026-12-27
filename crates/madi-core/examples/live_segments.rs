//! Cut a recording the way live capture does and print each piece as
//! `start<TAB>seconds`: `live_segments AUDIO.wav [window seconds]`.
//! Input is 16 kHz mono 16-bit with a 44-byte header.
use madi_core::segmenter::{Configuration, Segment, Segmenter};

fn main() {
    let mut args = std::env::args().skip(1);
    let audio = std::fs::read(args.next().expect("AUDIO.wav")).unwrap();
    let mut configuration = Configuration::default();
    if let Some(window) = args.next() {
        configuration.segment_seconds = window.parse().unwrap();
        configuration.overlap_seconds = (configuration.segment_seconds * 0.3).clamp(1.0, 3.0);
    }
    configuration.first_segment_seconds = configuration.segment_seconds.min(1.5);
    assert_eq!(&audio[36..40], b"data", "need a 44-byte WAV header");
    let pcm: Vec<_> = audio[44..]
        .as_chunks::<2>()
        .0
        .iter()
        .map(|b| i16::from_le_bytes(*b))
        .collect();
    let mut segmenter = Segmenter::new(configuration).unwrap();
    let show = |segment: Segment| {
        println!(
            "{:.4}\t{:.4}",
            segment.offset,
            segment.samples.len() as f64 / 16000.0
        );
    };
    // Capture delivers about 20 ms at a time.
    for frames in pcm.chunks(320) {
        segmenter.push(frames).into_iter().for_each(show);
    }
    segmenter.flush().into_iter().for_each(show);
}
