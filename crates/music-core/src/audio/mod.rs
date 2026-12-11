//! Native Rust audio decoding, resampling, and low-latency playback engine.
//!
//! Keeps decoding (`symphonia` + `symphonia-opus`), sample conversion/speed resampling,
//! and transport control completely independent of Qt so everything can be verified
//! headlessly via `cargo test`.

pub mod decoder;
pub mod dsp;
pub mod engine;
pub mod output;
pub mod resample;
pub mod waveform;

use std::path::PathBuf;
use thiserror::Error;

pub use decoder::{AudioDecoder, DecodedPacket, TrackAudioInfo};
pub use dsp::{
    db_to_linear, profile_frequency_response_db, BiquadCoeffs, TenBandEqProcessor, EQ_BAND_COUNT,
    MAX_DSP_CHANNELS,
};
pub use engine::{AudioEngine, PlaybackSnapshot, PlaybackState};
pub use output::{
    AudioSink, CpalSink, HeadlessSink, HeadlessSinkHandle, OutputSpec, SharedEqAtomics,
};
pub use resample::{
    remix_interleaved_to_channels, StreamingResampler, MAX_PLAYBACK_SPEED, MIN_PLAYBACK_SPEED,
};
pub use waveform::{
    extract_waveform_peaks, extract_waveform_peaks_cancellable,
    extract_waveform_peaks_from_decoder, WaveformPeaks,
    DEFAULT_WAVEFORM_BINS, MAX_WAVEFORM_BINS,
};

#[derive(Debug, Error)]
pub enum AudioError {
    #[error("failed to open audio file {path:?}: {source}")]
    Io {
        path: Option<PathBuf>,
        #[source]
        source: std::io::Error,
    },
    #[error("failed to probe audio format: {0}")]
    Probe(String),
    #[error("no decodable audio track found in media")]
    NoAudioTrack,
    #[error("unsupported audio codec: {0}")]
    UnsupportedCodec(String),
    #[error("audio decode error: {0}")]
    Decode(String),
    #[error("audio seek error: {0}")]
    Seek(String),
    #[error("audio output device error: {0}")]
    OutputDevice(String),
    #[error("no audio track is currently loaded")]
    NoTrackLoaded,
    #[error("audio engine worker thread has stopped")]
    EngineStopped,
    #[error("load was superseded by a newer request")]
    Superseded,
    #[error("operation was cancelled")]
    Cancelled,
}
