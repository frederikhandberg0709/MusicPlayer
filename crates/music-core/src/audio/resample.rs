/// Minimum supported playback speed multiplier.
pub const MIN_PLAYBACK_SPEED: f64 = 0.25;
/// Maximum supported playback speed multiplier.
pub const MAX_PLAYBACK_SPEED: f64 = 2.0;

/// Remixes interleaved `f32` PCM samples from `in_channels` to `out_channels`.
pub fn remix_interleaved_to_channels(
    input: &[f32],
    in_channels: usize,
    out_channels: usize,
    output: &mut Vec<f32>,
) {
    output.clear();
    if in_channels == 0 || out_channels == 0 || input.is_empty() {
        return;
    }

    let frames = input.len() / in_channels;
    output.reserve(frames * out_channels);

    if in_channels == out_channels {
        output.extend_from_slice(&input[..frames * in_channels]);
        return;
    }

    match (in_channels, out_channels) {
        // Mono -> stereo or multichannel (place mono on front L/R).
        (1, out_ch) => {
            for &sample in &input[..frames] {
                output.push(sample);
                output.push(sample);
                for _ in 2..out_ch {
                    output.push(0.0);
                }
            }
        }
        // Stereo -> mono average.
        (2, 1) => {
            for frame in input[..frames * 2].chunks_exact(2) {
                output.push(0.5 * (frame[0] + frame[1]));
            }
        }
        // Stereo -> multichannel (L/R to first two channels, rest silence).
        (2, out_ch) => {
            for frame in input[..frames * 2].chunks_exact(2) {
                output.push(frame[0]);
                output.push(frame[1]);
                for _ in 2..out_ch {
                    output.push(0.0);
                }
            }
        }
        // Multichannel -> mono average.
        (in_ch, 1) => {
            let inv = 1.0 / in_ch as f32;
            for frame in input[..frames * in_ch].chunks_exact(in_ch) {
                let sum: f32 = frame.iter().copied().sum();
                output.push(sum * inv);
            }
        }
        // 5.1 surround -> stereo standard ITU-R BS.775 downmix.
        (6, 2) => {
            const C_GAIN: f32 = 0.707_106_77;
            const S_GAIN: f32 = 0.707_106_77;
            const NORM: f32 = 1.0 / (1.0 + C_GAIN + S_GAIN);
            for frame in input[..frames * 6].chunks_exact(6) {
                // FL, FR, FC, LFE, SL, SR
                let left = (frame[0] + C_GAIN * frame[2] + S_GAIN * frame[4]) * NORM;
                let right = (frame[1] + C_GAIN * frame[2] + S_GAIN * frame[5]) * NORM;
                output.push(left);
                output.push(right);
            }
        }
        // General multichannel -> stereo/N-channel folddown or truncation.
        (in_ch, 2) => {
            let left_count = in_ch.div_ceil(2) as f32;
            let right_count = (in_ch / 2).max(1) as f32;
            for frame in input[..frames * in_ch].chunks_exact(in_ch) {
                let mut left = 0.0_f32;
                let mut right = 0.0_f32;
                for (idx, &sample) in frame.iter().enumerate() {
                    if idx % 2 == 0 {
                        left += sample;
                    } else {
                        right += sample;
                    }
                }
                output.push(left / left_count);
                output.push(right / right_count);
            }
        }
        (in_ch, out_ch) => {
            for frame in input[..frames * in_ch].chunks_exact(in_ch) {
                for ch in 0..out_ch {
                    output.push(*frame.get(ch).unwrap_or(&0.0));
                }
            }
        }
    }
}

/// Streaming sample-rate converter and playback-speed resampler using
/// 4-point Catmull-Rom cubic Hermite interpolation.
///
/// Operates on interleaved `f32` audio already remixed to `channels`.
#[derive(Debug, Clone)]
pub struct StreamingResampler {
    channels: usize,
    /// Interleaved input frames buffered for cubic lookahead.
    history: Vec<f32>,
    /// Current fractional read cursor (in frames) within `history`.
    cursor: f64,
    /// Number of input frames previously discarded from the front of `history`.
    base_frame_index: f64,
    /// Whether the first packet has seeded initial history padding.
    initialized: bool,
}

impl StreamingResampler {
    pub fn new(channels: usize) -> Self {
        Self {
            channels: channels.max(1),
            history: Vec::new(),
            cursor: 0.0,
            base_frame_index: 0.0,
            initialized: false,
        }
    }

    pub fn channels(&self) -> usize {
        self.channels
    }

    /// Resets interpolation state and aligns the source frame counter to `start_source_frame`.
    pub fn reset(&mut self, start_source_frame: u64) {
        self.history.clear();
        self.cursor = 0.0;
        self.base_frame_index = start_source_frame as f64;
        self.initialized = false;
    }

    /// Current source track position (in fractional source frames).
    pub fn current_source_frame(&self) -> f64 {
        (self.base_frame_index + self.cursor).max(0.0)
    }

    /// Pushes interleaved input samples (already remixed to `self.channels`) and writes
    /// resampled interleaved output samples to `out`. Returns the number of output frames written.
    pub fn process(
        &mut self,
        input: &[f32],
        source_rate: u32,
        output_rate: u32,
        playback_speed: f64,
        out: &mut Vec<f32>,
    ) -> usize {
        if input.is_empty() || source_rate == 0 || output_rate == 0 {
            return 0;
        }

        let speed = playback_speed.clamp(MIN_PLAYBACK_SPEED, MAX_PLAYBACK_SPEED);
        let step = (source_rate as f64 / output_rate as f64) * speed;
        let in_frames = input.len() / self.channels;
        if in_frames == 0 {
            return 0;
        }

        // Unity pass-through fast path when no resampling or phase offset is active.
        if (step - 1.0).abs() < 1e-6 && self.history.is_empty() && self.cursor.abs() < 1e-6 {
            out.extend_from_slice(&input[..in_frames * self.channels]);
            self.base_frame_index += in_frames as f64;
            return in_frames;
        }

        if !self.initialized {
            // Seed one repeated leading frame for index `i - 1` at the start of the stream.
            self.history.extend_from_slice(&input[..self.channels]);
            self.cursor = 1.0;
            self.base_frame_index -= 1.0;
            self.initialized = true;
        }

        self.history
            .extend_from_slice(&input[..in_frames * self.channels]);

        self.emit_available(step, false, out)
    }

    /// Flushes remaining lookahead frames at end-of-stream.
    pub fn flush(
        &mut self,
        source_rate: u32,
        output_rate: u32,
        playback_speed: f64,
        out: &mut Vec<f32>,
    ) -> usize {
        if self.history.is_empty() || source_rate == 0 || output_rate == 0 {
            return 0;
        }
        let speed = playback_speed.clamp(MIN_PLAYBACK_SPEED, MAX_PLAYBACK_SPEED);
        let step = (source_rate as f64 / output_rate as f64) * speed;
        self.emit_available(step, true, out)
    }

    fn emit_available(&mut self, step: f64, drain_to_end: bool, out: &mut Vec<f32>) -> usize {
        let total_frames = self.history.len() / self.channels;
        if total_frames == 0 {
            return 0;
        }

        // Cubic Catmull-Rom needs frames [idx-1, idx, idx+1, idx+2].
        // During normal streaming we keep 2 lookahead frames; at EOF we clamp indices to the end.
        let limit = if drain_to_end {
            total_frames as f64
        } else if total_frames > 2 {
            (total_frames - 2) as f64
        } else {
            return 0;
        };

        let mut produced_frames = 0usize;
        while self.cursor < limit {
            let idx = self.cursor.floor() as isize;
            let t = (self.cursor - idx as f64) as f32;

            let i0 = (idx - 1).clamp(0, total_frames as isize - 1) as usize;
            let i1 = idx.clamp(0, total_frames as isize - 1) as usize;
            let i2 = (idx + 1).clamp(0, total_frames as isize - 1) as usize;
            let i3 = (idx + 2).clamp(0, total_frames as isize - 1) as usize;

            for ch in 0..self.channels {
                let y0 = self.history[i0 * self.channels + ch];
                let y1 = self.history[i1 * self.channels + ch];
                let y2 = self.history[i2 * self.channels + ch];
                let y3 = self.history[i3 * self.channels + ch];
                out.push(catmull_rom(y0, y1, y2, y3, t));
            }

            self.cursor += step;
            produced_frames += 1;
        }

        if drain_to_end {
            let consumed = total_frames as f64;
            self.base_frame_index += consumed;
            self.cursor = (self.cursor - consumed).max(0.0);
            self.history.clear();
        } else {
            // Retain 1 frame behind `floor(cursor)` for cubic interpolation on the next chunk.
            let discard_frames = (self.cursor.floor() as usize).saturating_sub(1);
            if discard_frames > 0 && discard_frames < total_frames {
                self.history.drain(..discard_frames * self.channels);
                self.cursor -= discard_frames as f64;
                self.base_frame_index += discard_frames as f64;
            }
        }

        produced_frames
    }
}

#[inline]
fn catmull_rom(y0: f32, y1: f32, y2: f32, y3: f32, t: f32) -> f32 {
    let t2 = t * t;
    let t3 = t2 * t;
    0.5 * ((2.0 * y1)
        + (-y0 + y2) * t
        + (2.0 * y0 - 5.0 * y1 + 4.0 * y2 - y3) * t2
        + (-y0 + 3.0 * y1 - 3.0 * y2 + y3) * t3)
}
