use std::path::Path;

use crate::audio::decoder::AudioDecoder;
use crate::audio::AudioError;

/// Default number of vertical bars rendered in the waveform progress scrubber.
pub const DEFAULT_WAVEFORM_BINS: usize = 96;

/// Upper bound on waveform bins to prevent excessive allocations from invalid requests.
pub const MAX_WAVEFORM_BINS: usize = 512;

/// Normalized visual waveform envelope for a single audio track.
#[derive(Debug, Clone, PartialEq)]
pub struct WaveformPeaks {
    /// Normalized amplitude values in `[0.0, 1.0]` spanning the track timeline.
    pub peaks: Vec<f32>,
    /// Resolved track duration in seconds (from headers or decoded frame count).
    pub duration_secs: f64,
}

/// Decodes a local audio file and extracts a normalized visual waveform peak envelope.
///
/// Designed to run off the UI thread so scrubbing shows the real audio contour without
/// stalling playback or the Qt event loop.
pub fn extract_waveform_peaks(
    path: impl AsRef<Path>,
    bins: usize,
) -> Result<WaveformPeaks, AudioError> {
    extract_waveform_peaks_cancellable(path, bins, &|| false)
}

/// Like [`extract_waveform_peaks`], but polls `is_cancelled` between decoded packets and
/// returns [`AudioError::Cancelled`] as soon as it reports `true`.
pub fn extract_waveform_peaks_cancellable(
    path: impl AsRef<Path>,
    bins: usize,
    is_cancelled: &dyn Fn() -> bool,
) -> Result<WaveformPeaks, AudioError> {
    if is_cancelled() {
        return Err(AudioError::Cancelled);
    }
    let mut decoder = AudioDecoder::open_path(path)?;
    extract_peaks(&mut decoder, bins, is_cancelled)
}

/// Extracts normalized waveform peaks from an already-opened [`AudioDecoder`].
pub fn extract_waveform_peaks_from_decoder(
    decoder: &mut AudioDecoder,
    bins: usize,
) -> Result<WaveformPeaks, AudioError> {
    extract_peaks(decoder, bins, &|| false)
}

fn extract_peaks(
    decoder: &mut AudioDecoder,
    bins: usize,
    is_cancelled: &dyn Fn() -> bool,
) -> Result<WaveformPeaks, AudioError> {
    let bin_count = bins.clamp(1, MAX_WAVEFORM_BINS);
    let info = decoder.info().clone();
    let sample_rate = info.sample_rate.max(1);
    let known_total_frames = info.total_frames.filter(|&f| f > 0);

    if let Some(total_frames) = known_total_frames {
        extract_with_known_length(decoder, bin_count, total_frames, sample_rate, is_cancelled)
    } else {
        extract_with_unknown_length(decoder, bin_count, sample_rate, is_cancelled)
    }
}

fn extract_with_known_length(
    decoder: &mut AudioDecoder,
    bins: usize,
    total_frames: u64,
    sample_rate: u32,
    is_cancelled: &dyn Fn() -> bool,
) -> Result<WaveformPeaks, AudioError> {
    let mut bin_peak = vec![0.0_f32; bins];
    let mut bin_sq_sum = vec![0.0_f64; bins];
    let mut bin_count = vec![0_u64; bins];

    // Subsample intra-packet frames for very long tracks (> 20 minutes) so waveform
    // extraction stays fast while preserving visual accuracy.
    let frame_stride = ((total_frames / (bins as u64 * 4096)).max(1)) as usize;
    let mut decoded_frames = 0_u64;

    while let Some(packet) = decoder.next_packet()? {
        if is_cancelled() {
            return Err(AudioError::Cancelled);
        }
        let channels = packet.channels.max(1);
        let frames = packet.frames();
        if frames == 0 {
            continue;
        }

        let mut f = 0usize;
        while f < frames {
            let global_frame = decoded_frames + f as u64;
            let bin = (((global_frame as u128) * (bins as u128)) / (total_frames as u128))
                .min((bins - 1) as u128) as usize;

            let base = f * channels;
            let mut frame_abs = 0.0_f32;
            for ch in 0..channels {
                let s = packet.samples[base + ch].abs();
                if s > frame_abs {
                    frame_abs = s;
                }
            }

            if frame_abs > bin_peak[bin] {
                bin_peak[bin] = frame_abs;
            }
            bin_sq_sum[bin] += f64::from(frame_abs) * f64::from(frame_abs);
            bin_count[bin] += 1;

            f += frame_stride;
        }

        decoded_frames += frames as u64;
    }

    let raw: Vec<f32> = (0..bins)
        .map(|i| {
            if bin_count[i] == 0 {
                0.0
            } else {
                let rms = (bin_sq_sum[i] / bin_count[i] as f64).sqrt() as f32;
                0.65 * rms + 0.35 * bin_peak[i]
            }
        })
        .collect();

    let duration_secs = decoder
        .info()
        .duration_secs
        .unwrap_or_else(|| decoded_frames as f64 / sample_rate as f64);

    Ok(WaveformPeaks {
        peaks: normalize_peaks(raw),
        duration_secs,
    })
}

fn extract_with_unknown_length(
    decoder: &mut AudioDecoder,
    bins: usize,
    sample_rate: u32,
    is_cancelled: &dyn Fn() -> bool,
) -> Result<WaveformPeaks, AudioError> {
    const BLOCK_FRAMES: usize = 1024;
    let mut blocks: Vec<f32> = Vec::with_capacity(bins * 4);
    let mut block_peak = 0.0_f32;
    let mut block_sq = 0.0_f64;
    let mut block_n = 0usize;
    let mut decoded_frames = 0_u64;

    while let Some(packet) = decoder.next_packet()? {
        if is_cancelled() {
            return Err(AudioError::Cancelled);
        }
        let channels = packet.channels.max(1);
        let frames = packet.frames();
        for f in 0..frames {
            let base = f * channels;
            let mut frame_abs = 0.0_f32;
            for ch in 0..channels {
                let s = packet.samples[base + ch].abs();
                if s > frame_abs {
                    frame_abs = s;
                }
            }
            if frame_abs > block_peak {
                block_peak = frame_abs;
            }
            block_sq += f64::from(frame_abs) * f64::from(frame_abs);
            block_n += 1;

            if block_n >= BLOCK_FRAMES {
                let rms = (block_sq / block_n as f64).sqrt() as f32;
                blocks.push(0.65 * rms + 0.35 * block_peak);
                block_peak = 0.0;
                block_sq = 0.0;
                block_n = 0;
            }
        }
        decoded_frames += frames as u64;
    }

    if block_n > 0 {
        let rms = (block_sq / block_n as f64).sqrt() as f32;
        blocks.push(0.65 * rms + 0.35 * block_peak);
    }

    let raw = resample_blocks_to_bins(&blocks, bins);
    let duration_secs = decoded_frames as f64 / sample_rate as f64;

    Ok(WaveformPeaks {
        peaks: normalize_peaks(raw),
        duration_secs,
    })
}

fn resample_blocks_to_bins(blocks: &[f32], bins: usize) -> Vec<f32> {
    if blocks.is_empty() {
        return vec![0.0; bins];
    }
    if blocks.len() == bins {
        return blocks.to_vec();
    }

    let mut out = vec![0.0_f32; bins];
    for (i, slot) in out.iter_mut().enumerate() {
        let start = (i * blocks.len()) / bins;
        let end = (((i + 1) * blocks.len()) / bins).max(start + 1).min(blocks.len());
        let mut max_val = 0.0_f32;
        for &v in &blocks[start..end] {
            if v > max_val {
                max_val = v;
            }
        }
        *slot = max_val;
    }
    out
}

fn normalize_peaks(mut raw: Vec<f32>) -> Vec<f32> {
    let max_val = raw
        .iter()
        .copied()
        .filter(|v| v.is_finite())
        .fold(0.0_f32, f32::max);

    if max_val <= 1e-6 {
        return vec![0.0; raw.len()];
    }

    for v in &mut raw {
        if v.is_finite() {
            *v = (*v / max_val).clamp(0.0, 1.0);
        } else {
            *v = 0.0;
        }
    }
    raw
}
