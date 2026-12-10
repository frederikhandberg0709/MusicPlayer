use std::f64::consts::PI;

use crate::eq::{EqProfile, TEN_BAND_FREQUENCIES_HZ};

/// Number of fixed graphic/parametric bands processed by [`TenBandEqProcessor`].
pub const EQ_BAND_COUNT: usize = 10;

/// Maximum channel count supported inline without heap allocation in the real-time callback.
pub const MAX_DSP_CHANNELS: usize = 8;

/// Control sub-block size (frames) between smoothed biquad coefficient refreshes (~0.17 ms at 48 kHz).
const CONTROL_SUBBLOCK_FRAMES: usize = 8;

/// Parameter smoothing time constant (seconds) to eliminate clicks/pops when dragging sliders or switching presets.
const SMOOTH_TIME_SECS: f64 = 0.015;

/// Limiter envelope threshold (linear amplitude, ~-0.45 dBFS). Signals below this pass with bit-exact unity gain.
const LIMITER_THRESHOLD: f64 = 0.95;
const LIMITER_ATTACK_SECS: f64 = 0.0005;
const LIMITER_RELEASE_SECS: f64 = 0.060;

/// Normalized Transposed Direct Form II biquad coefficients (`a0 = 1.0`).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct BiquadCoeffs {
    pub b0: f64,
    pub b1: f64,
    pub b2: f64,
    pub a1: f64,
    pub a2: f64,
}

impl BiquadCoeffs {
    pub const IDENTITY: Self = Self {
        b0: 1.0,
        b1: 0.0,
        b2: 0.0,
        a1: 0.0,
        a2: 0.0,
    };

    /// Computes Robert Bristow-Johnson Audio EQ Cookbook peaking EQ biquad coefficients.
    ///
    /// Returns exact [`Self::IDENTITY`] when `gain_db` is effectively zero or when `freq_hz`
    /// is outside the stable Nyquist range `(0, 0.49 * sample_rate)`.
    pub fn peaking_eq(freq_hz: f64, gain_db: f64, q_factor: f64, sample_rate: f64) -> Self {
        if !freq_hz.is_finite()
            || !gain_db.is_finite()
            || !q_factor.is_finite()
            || !sample_rate.is_finite()
            || sample_rate <= 0.0
            || freq_hz <= 0.0
            || freq_hz >= sample_rate * 0.49
            || gain_db.abs() < 1e-4
        {
            return Self::IDENTITY;
        }

        let q = q_factor.clamp(0.1, 12.0);
        let a = 10.0_f64.powf(gain_db / 40.0);
        let w0 = 2.0 * PI * (freq_hz / sample_rate);
        let cos_w0 = w0.cos();
        let sin_w0 = w0.sin();
        let alpha = sin_w0 / (2.0 * q);

        let b0 = 1.0 + alpha * a;
        let b1 = -2.0 * cos_w0;
        let b2 = 1.0 - alpha * a;
        let a0 = 1.0 + alpha / a;
        let a1 = -2.0 * cos_w0;
        let a2 = 1.0 - alpha / a;
        let inv_a0 = 1.0 / a0;

        Self {
            b0: b0 * inv_a0,
            b1: b1 * inv_a0,
            b2: b2 * inv_a0,
            a1: a1 * inv_a0,
            a2: a2 * inv_a0,
        }
    }

    #[inline]
    pub fn is_identity(&self) -> bool {
        self.b0 == 1.0 && self.b1 == 0.0 && self.b2 == 0.0 && self.a1 == 0.0 && self.a2 == 0.0
    }

    /// Evaluates squared magnitude response `|H(e^{jω})|^2` at `freq_hz` for a given `sample_rate`.
    pub fn magnitude_squared(&self, freq_hz: f64, sample_rate: f64) -> f64 {
        if sample_rate <= 0.0 || freq_hz < 0.0 {
            return 1.0;
        }
        let w = 2.0 * PI * (freq_hz / sample_rate);
        let cos_w = w.cos();
        let sin_w = w.sin();
        let cos_2w = (2.0 * w).cos();
        let sin_2w = (2.0 * w).sin();

        let num_re = self.b0 + self.b1 * cos_w + self.b2 * cos_2w;
        let num_im = -(self.b1 * sin_w + self.b2 * sin_2w);
        let den_re = 1.0 + self.a1 * cos_w + self.a2 * cos_2w;
        let den_im = -(self.a1 * sin_w + self.a2 * sin_2w);

        let num_sq = num_re * num_re + num_im * num_im;
        let den_sq = (den_re * den_re + den_im * den_im).max(1e-30);
        num_sq / den_sq
    }

    /// Evaluates magnitude response in dB (`20 * log10(|H(e^{jω})|)`) at `freq_hz`.
    pub fn magnitude_db(&self, freq_hz: f64, sample_rate: f64) -> f64 {
        10.0 * self.magnitude_squared(freq_hz, sample_rate).max(1e-30).log10()
    }
}

#[derive(Debug, Clone, Copy, Default)]
struct BiquadChannelState {
    z1: f64,
    z2: f64,
}

impl BiquadChannelState {
    #[inline]
    fn process(&mut self, x: f64, c: &BiquadCoeffs) -> f64 {
        let y = c.b0 * x + self.z1;
        let mut next_z1 = c.b1 * x - c.a1 * y + self.z2;
        let mut next_z2 = c.b2 * x - c.a2 * y;
        // Flush subnormals to prevent denormal CPU stalls on quiet tails.
        if next_z1.abs() < 1e-25 {
            next_z1 = 0.0;
        }
        if next_z2.abs() < 1e-25 {
            next_z2 = 0.0;
        }
        self.z1 = next_z1;
        self.z2 = next_z2;
        y
    }

    fn reset(&mut self) {
        self.z1 = 0.0;
        self.z2 = 0.0;
    }
}

#[derive(Debug, Clone, Copy)]
struct BandFilter {
    current_freq_hz: f64,
    target_freq_hz: f64,
    current_gain_db: f64,
    target_gain_db: f64,
    current_q: f64,
    target_q: f64,
    coeffs: BiquadCoeffs,
    channels: [BiquadChannelState; MAX_DSP_CHANNELS],
}

impl BandFilter {
    fn new(freq_hz: f64) -> Self {
        Self {
            current_freq_hz: freq_hz,
            target_freq_hz: freq_hz,
            current_gain_db: 0.0,
            target_gain_db: 0.0,
            current_q: 1.41,
            target_q: 1.41,
            coeffs: BiquadCoeffs::IDENTITY,
            channels: [BiquadChannelState::default(); MAX_DSP_CHANNELS],
        }
    }

    fn snap_to_target(&mut self, sample_rate: f64) {
        self.current_freq_hz = self.target_freq_hz;
        self.current_gain_db = self.target_gain_db;
        self.current_q = self.target_q;
        self.coeffs = BiquadCoeffs::peaking_eq(
            self.current_freq_hz,
            self.current_gain_db,
            self.current_q,
            sample_rate,
        );
    }

    fn advance_smoothing(&mut self, alpha: f64, sample_rate: f64) {
        let mut dirty = false;

        if (self.current_gain_db - self.target_gain_db).abs() > 1e-4 {
            self.current_gain_db += (self.target_gain_db - self.current_gain_db) * alpha;
            if (self.current_gain_db - self.target_gain_db).abs() <= 1e-4 {
                self.current_gain_db = self.target_gain_db;
            }
            dirty = true;
        } else if self.current_gain_db != self.target_gain_db {
            self.current_gain_db = self.target_gain_db;
            dirty = true;
        }

        if (self.current_freq_hz - self.target_freq_hz).abs() > 1e-2 {
            self.current_freq_hz += (self.target_freq_hz - self.current_freq_hz) * alpha;
            if (self.current_freq_hz - self.target_freq_hz).abs() <= 1e-2 {
                self.current_freq_hz = self.target_freq_hz;
            }
            dirty = true;
        } else if self.current_freq_hz != self.target_freq_hz {
            self.current_freq_hz = self.target_freq_hz;
            dirty = true;
        }

        if (self.current_q - self.target_q).abs() > 1e-4 {
            self.current_q += (self.target_q - self.current_q) * alpha;
            if (self.current_q - self.target_q).abs() <= 1e-4 {
                self.current_q = self.target_q;
            }
            dirty = true;
        } else if self.current_q != self.target_q {
            self.current_q = self.target_q;
            dirty = true;
        }

        if dirty {
            self.coeffs = BiquadCoeffs::peaking_eq(
                self.current_freq_hz,
                self.current_gain_db,
                self.current_q,
                sample_rate,
            );
        }
    }

    fn reset_state(&mut self) {
        for ch in &mut self.channels {
            ch.reset();
        }
    }
}

/// Real-time lock-free, allocation-free 10-band parametric/graphic biquad equalizer
/// with smoothed preamp gain, click-free bypass crossfading, and transparent clipping protection.
pub struct TenBandEqProcessor {
    sample_rate: f64,
    channels: usize,
    bands: [BandFilter; EQ_BAND_COUNT],
    current_preamp_lin: f64,
    target_preamp_lin: f64,
    current_wet_mix: f64,
    target_wet_mix: f64,
    sample_smooth_alpha: f64,
    subblock_smooth_alpha: f64,
    limiter_gain: f64,
    limiter_attack_alpha: f64,
    limiter_release_alpha: f64,
    subblock_counter: usize,
}

impl TenBandEqProcessor {
    pub fn new(sample_rate: u32, channels: usize) -> Self {
        let sr = (sample_rate.max(8000)) as f64;
        let ch = channels.clamp(1, MAX_DSP_CHANNELS);
        let bands = std::array::from_fn(|i| BandFilter::new(f64::from(TEN_BAND_FREQUENCIES_HZ[i])));

        Self {
            sample_rate: sr,
            channels: ch,
            bands,
            current_preamp_lin: 1.0,
            target_preamp_lin: 1.0,
            current_wet_mix: 1.0,
            target_wet_mix: 1.0,
            sample_smooth_alpha: one_pole_alpha(SMOOTH_TIME_SECS, sr, 1.0),
            subblock_smooth_alpha: one_pole_alpha(
                SMOOTH_TIME_SECS,
                sr,
                CONTROL_SUBBLOCK_FRAMES as f64,
            ),
            limiter_gain: 1.0,
            limiter_attack_alpha: one_pole_alpha(LIMITER_ATTACK_SECS, sr, 1.0),
            limiter_release_alpha: one_pole_alpha(LIMITER_RELEASE_SECS, sr, 1.0),
            subblock_counter: 0,
        }
    }

    pub fn sample_rate(&self) -> f64 {
        self.sample_rate
    }

    /// Updates target parameters smoothly (for live real-time playback without clicks).
    pub fn set_targets(
        &mut self,
        preamp_db: f32,
        band_freqs: &[f32; EQ_BAND_COUNT],
        band_gains_db: &[f32; EQ_BAND_COUNT],
        band_qs: &[f32; EQ_BAND_COUNT],
        bypassed: bool,
    ) {
        let clamped_preamp = if preamp_db.is_finite() {
            f64::from(preamp_db.clamp(-12.0, 12.0))
        } else {
            0.0
        };
        self.target_preamp_lin = if clamped_preamp.abs() < 1e-4 {
            1.0
        } else {
            db_to_linear(clamped_preamp)
        };
        self.target_wet_mix = if bypassed { 0.0 } else { 1.0 };

        for i in 0..EQ_BAND_COUNT {
            let f = if band_freqs[i].is_finite() && band_freqs[i] > 0.0 {
                f64::from(band_freqs[i])
            } else {
                f64::from(TEN_BAND_FREQUENCIES_HZ[i])
            };
            let g = if band_gains_db[i].is_finite() {
                f64::from(band_gains_db[i].clamp(-12.0, 12.0))
            } else {
                0.0
            };
            let q = if band_qs[i].is_finite() && band_qs[i] > 0.0 {
                f64::from(band_qs[i].clamp(0.1, 12.0))
            } else {
                1.41
            };

            self.bands[i].target_freq_hz = f;
            self.bands[i].target_gain_db = g;
            self.bands[i].target_q = q;
        }
    }

    /// Applies an [`EqProfile`] as smoothed targets.
    pub fn apply_profile(&mut self, profile: &EqProfile, bypassed: bool) {
        let mut freqs = TEN_BAND_FREQUENCIES_HZ;
        let mut gains = [0.0_f32; EQ_BAND_COUNT];
        let mut qs = [1.41_f32; EQ_BAND_COUNT];
        for (i, band) in profile.bands.iter().take(EQ_BAND_COUNT).enumerate() {
            freqs[i] = band.frequency_hz;
            gains[i] = band.gain_db;
            qs[i] = band.q_factor;
        }
        self.set_targets(profile.preamp_db, &freqs, &gains, &qs, bypassed);
    }

    /// Snaps all smoothers immediately to their target values (useful at initialization or in steady-state tests).
    pub fn snap_parameters(&mut self) {
        self.current_preamp_lin = self.target_preamp_lin;
        self.current_wet_mix = self.target_wet_mix;
        for band in &mut self.bands {
            band.snap_to_target(self.sample_rate);
        }
    }

    /// Clears internal biquad delay lines and limiter envelope (call on seek/stop/track change).
    pub fn reset_state(&mut self) {
        for band in &mut self.bands {
            band.reset_state();
        }
        self.limiter_gain = 1.0;
        self.subblock_counter = 0;
    }

    /// Current linear limiter gain (`1.0` = no gain reduction, `< 1.0` = active clipping protection).
    pub fn limiter_gain(&self) -> f32 {
        self.limiter_gain as f32
    }

    /// Processes a single multi-channel audio frame in place (`frame[0..self.channels]`).
    ///
    /// **Real-time invariants:** zero locks, zero heap allocations, zero syscalls.
    #[inline]
    pub fn process_frame(&mut self, frame: &mut [f32; MAX_DSP_CHANNELS]) {
        // Refresh smoothed band biquad coefficients every CONTROL_SUBBLOCK_FRAMES frames.
        if self.subblock_counter == 0 {
            let alpha = self.subblock_smooth_alpha;
            let sr = self.sample_rate;
            for band in &mut self.bands {
                band.advance_smoothing(alpha, sr);
            }
        }
        self.subblock_counter += 1;
        if self.subblock_counter >= CONTROL_SUBBLOCK_FRAMES {
            self.subblock_counter = 0;
        }

        // Smooth preamp gain and wet/dry bypass mix per sample.
        self.current_preamp_lin = smooth_step(
            self.current_preamp_lin,
            self.target_preamp_lin,
            self.sample_smooth_alpha,
            1e-6,
        );
        self.current_wet_mix = smooth_step(
            self.current_wet_mix,
            self.target_wet_mix,
            self.sample_smooth_alpha,
            1e-6,
        );

        let wet_mix = self.current_wet_mix;
        let ch_count = self.channels;

        // Fast transparent passthrough when fully bypassed.
        if wet_mix == 0.0 {
            self.limiter_gain = 1.0;
            return;
        }

        // Fast transparent passthrough when settled at Flat (0 dB preamp + all identity bands).
        let is_flat = self.current_preamp_lin == 1.0
            && self.bands.iter().all(|b| b.coeffs.is_identity());
        if is_flat && self.limiter_gain == 1.0 {
            // Still guard extreme out-of-range inputs (> 0.96) while staying bit-exact below 0.96.
            let mut peak = 0.0_f64;
            for ch in 0..ch_count {
                peak = peak.max(f64::from(frame[ch]).abs());
            }
            if peak <= LIMITER_THRESHOLD {
                return;
            }
        }

        let preamp = self.current_preamp_lin;
        let mut dry = [0.0_f64; MAX_DSP_CHANNELS];
        let mut wet = [0.0_f64; MAX_DSP_CHANNELS];

        for ch in 0..ch_count {
            let x = f64::from(frame[ch]);
            dry[ch] = x;
            let mut y = x * preamp;
            for band in &mut self.bands {
                if !band.coeffs.is_identity() {
                    y = band.channels[ch].process(y, &band.coeffs);
                }
            }
            wet[ch] = y;
        }

        // Mix dry/wet (smooth crossfade when toggling bypass) and measure stereo-linked peak.
        let mut mixed = [0.0_f64; MAX_DSP_CHANNELS];
        let mut frame_peak = 0.0_f64;
        for ch in 0..ch_count {
            let m = if wet_mix >= 1.0 {
                wet[ch]
            } else {
                dry[ch] * (1.0 - wet_mix) + wet[ch] * wet_mix
            };
            mixed[ch] = m;
            frame_peak = frame_peak.max(m.abs());
        }

        // Stereo-linked transparent peak limiter + C1 soft ceiling guard.
        let target_lim = if frame_peak > LIMITER_THRESHOLD {
            LIMITER_THRESHOLD / frame_peak
        } else {
            1.0
        };
        if target_lim < self.limiter_gain {
            self.limiter_gain += (target_lim - self.limiter_gain) * self.limiter_attack_alpha;
        } else if self.limiter_gain < 1.0 {
            self.limiter_gain += (target_lim - self.limiter_gain) * self.limiter_release_alpha;
            if (1.0 - self.limiter_gain).abs() < 1e-6 && target_lim >= 1.0 {
                self.limiter_gain = 1.0;
            }
        }

        let lim = self.limiter_gain;
        for ch in 0..ch_count {
            let guarded = soft_ceiling(mixed[ch] * lim);
            frame[ch] = guarded as f32;
        }
    }

    /// Processes an interleaved `f32` audio buffer in place.
    pub fn process_interleaved(&mut self, samples: &mut [f32]) {
        let ch = self.channels;
        let frames = samples.len() / ch;
        for f in 0..frames {
            let base = f * ch;
            let mut frame = [0.0_f32; MAX_DSP_CHANNELS];
            frame[..ch].copy_from_slice(&samples[base..base + ch]);
            self.process_frame(&mut frame);
            samples[base..base + ch].copy_from_slice(&frame[..ch]);
        }
    }
}

/// Evaluates the combined steady-state magnitude response (in dB) of an [`EqProfile`] at `freq_hz`.
pub fn profile_frequency_response_db(profile: &EqProfile, freq_hz: f64, sample_rate: f64) -> f64 {
    let mut mag_sq = 1.0_f64;
    for band in profile.bands.iter().take(EQ_BAND_COUNT) {
        let coeffs = BiquadCoeffs::peaking_eq(
            f64::from(band.frequency_hz),
            f64::from(band.gain_db),
            f64::from(band.q_factor),
            sample_rate,
        );
        mag_sq *= coeffs.magnitude_squared(freq_hz, sample_rate);
    }
    f64::from(profile.preamp_db) + 10.0 * mag_sq.max(1e-30).log10()
}

#[inline]
pub fn db_to_linear(db: f64) -> f64 {
    10.0_f64.powf(db / 20.0)
}

#[inline]
fn one_pole_alpha(time_secs: f64, sample_rate: f64, step_frames: f64) -> f64 {
    let denom = (time_secs * sample_rate).max(1.0);
    1.0 - (-step_frames / denom).exp()
}

#[inline]
fn smooth_step(current: f64, target: f64, alpha: f64, snap_eps: f64) -> f64 {
    if (target - current).abs() <= snap_eps {
        target
    } else {
        let next = current + (target - current) * alpha;
        if (target - next).abs() <= snap_eps {
            target
        } else {
            next
        }
    }
}

/// C1-continuous soft-knee ceiling guard: bit-exact linear passthrough for `|x| <= 0.96`,
/// smoothly asymptotic to `0.999` above `0.96` so boosted peaks never hard-clip.
#[inline]
fn soft_ceiling(x: f64) -> f64 {
    const KNEE: f64 = 0.96;
    const CEIL: f64 = 0.999;
    const HEADROOM: f64 = CEIL - KNEE;
    let ax = x.abs();
    if ax <= KNEE {
        x
    } else {
        let excess = ax - KNEE;
        let limited = KNEE + HEADROOM * (excess / (excess + HEADROOM));
        limited.copysign(x)
    }
}
