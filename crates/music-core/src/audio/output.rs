use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{FromSample, SampleFormat, SizedSample, Stream, StreamConfig};
use ringbuf::traits::Consumer;
use ringbuf::HeapCons;

use crate::audio::dsp::{TenBandEqProcessor, EQ_BAND_COUNT, MAX_DSP_CHANNELS};
use crate::audio::AudioError;
use crate::eq::{EqProfile, TEN_BAND_FREQUENCIES_HZ};

/// Number of interleaved `f32` samples per lock-free ring buffer chunk.
/// 512 samples = 256 stereo frames (~5.3 ms at 48 kHz).
pub const CHUNK_SAMPLES: usize = 512;

/// Number of chunks in the SPSC audio ring buffer (~170 ms at 48 kHz stereo).
pub const RING_CAPACITY_CHUNKS: usize = 32;

/// Fixed-size inline PCM chunk transferred lock-free from decoder thread to audio callback.
#[derive(Clone, Copy)]
pub struct AudioChunk {
    /// Generation counter; chunks older than `active_epoch` are discarded immediately on seek/stop.
    pub epoch: u64,
    /// Source track frame index at the start of this chunk.
    pub start_source_frame: u64,
    /// Source track frame index at the end of this chunk.
    pub end_source_frame: u64,
    /// Number of valid interleaved `f32` samples in `samples[..len]`.
    pub len: usize,
    /// Marks the final chunk of the track so the output callback can signal clean EOF.
    pub is_eof: bool,
    pub samples: [f32; CHUNK_SAMPLES],
}

impl AudioChunk {
    pub const fn empty(epoch: u64, source_frame: u64, is_eof: bool) -> Self {
        Self {
            epoch,
            start_source_frame: source_frame,
            end_source_frame: source_frame,
            len: 0,
            is_eof,
            samples: [0.0; CHUNK_SAMPLES],
        }
    }
}

/// Output hardware (or headless test sink) audio configuration.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct OutputSpec {
    pub sample_rate: u32,
    pub channels: usize,
}

/// Lock-free atomic EQ parameters shared between UI/control threads and the real-time audio callback.
pub struct SharedEqAtomics {
    pub generation: AtomicU64,
    pub bypassed: AtomicBool,
    pub preamp_db_bits: AtomicU32,
    pub band_freq_bits: [AtomicU32; EQ_BAND_COUNT],
    pub band_gain_bits: [AtomicU32; EQ_BAND_COUNT],
    pub band_q_bits: [AtomicU32; EQ_BAND_COUNT],
    pub limiter_gain_bits: AtomicU32,
}

impl SharedEqAtomics {
    pub fn new() -> Self {
        Self {
            generation: AtomicU64::new(1),
            bypassed: AtomicBool::new(false),
            preamp_db_bits: AtomicU32::new(0.0_f32.to_bits()),
            band_freq_bits: std::array::from_fn(|i| {
                AtomicU32::new(TEN_BAND_FREQUENCIES_HZ[i].to_bits())
            }),
            band_gain_bits: std::array::from_fn(|_| AtomicU32::new(0.0_f32.to_bits())),
            band_q_bits: std::array::from_fn(|_| AtomicU32::new(1.41_f32.to_bits())),
            limiter_gain_bits: AtomicU32::new(1.0_f32.to_bits()),
        }
    }

    pub fn apply_profile(&self, profile: &EqProfile) {
        let preamp = if profile.preamp_db.is_finite() {
            profile.preamp_db.clamp(-12.0, 12.0)
        } else {
            0.0
        };
        self.preamp_db_bits
            .store(preamp.to_bits(), Ordering::Relaxed);

        for i in 0..EQ_BAND_COUNT {
            let (freq, gain, q) = match profile.bands.get(i) {
                Some(b) => (
                    if b.frequency_hz.is_finite() && b.frequency_hz > 0.0 {
                        b.frequency_hz
                    } else {
                        TEN_BAND_FREQUENCIES_HZ[i]
                    },
                    if b.gain_db.is_finite() {
                        b.gain_db.clamp(-12.0, 12.0)
                    } else {
                        0.0
                    },
                    if b.q_factor.is_finite() && b.q_factor > 0.0 {
                        b.q_factor.clamp(0.1, 12.0)
                    } else {
                        1.41
                    },
                ),
                None => (TEN_BAND_FREQUENCIES_HZ[i], 0.0, 1.41),
            };
            self.band_freq_bits[i].store(freq.to_bits(), Ordering::Relaxed);
            self.band_gain_bits[i].store(gain.to_bits(), Ordering::Relaxed);
            self.band_q_bits[i].store(q.to_bits(), Ordering::Relaxed);
        }
        self.generation.fetch_add(1, Ordering::Release);
    }

    pub fn set_preamp_db(&self, preamp_db: f32) {
        let clamped = if preamp_db.is_finite() {
            preamp_db.clamp(-12.0, 12.0)
        } else {
            0.0
        };
        self.preamp_db_bits
            .store(clamped.to_bits(), Ordering::Relaxed);
        self.generation.fetch_add(1, Ordering::Release);
    }

    pub fn set_band_gain_db(&self, band_index: usize, gain_db: f32) {
        if band_index >= EQ_BAND_COUNT {
            return;
        }
        let clamped = if gain_db.is_finite() {
            gain_db.clamp(-12.0, 12.0)
        } else {
            0.0
        };
        self.band_gain_bits[band_index].store(clamped.to_bits(), Ordering::Relaxed);
        self.generation.fetch_add(1, Ordering::Release);
    }

    pub fn set_bypassed(&self, bypassed: bool) {
        self.bypassed.store(bypassed, Ordering::Relaxed);
        self.generation.fetch_add(1, Ordering::Release);
    }

    pub fn bypassed(&self) -> bool {
        self.bypassed.load(Ordering::Acquire)
    }

    pub fn limiter_gain(&self) -> f32 {
        f32::from_bits(self.limiter_gain_bits.load(Ordering::Relaxed)).clamp(0.0, 1.0)
    }

    pub fn read_targets(
        &self,
    ) -> (
        f32,
        [f32; EQ_BAND_COUNT],
        [f32; EQ_BAND_COUNT],
        [f32; EQ_BAND_COUNT],
        bool,
    ) {
        let preamp = f32::from_bits(self.preamp_db_bits.load(Ordering::Relaxed));
        let bypassed = self.bypassed.load(Ordering::Relaxed);
        let freqs = std::array::from_fn(|i| {
            f32::from_bits(self.band_freq_bits[i].load(Ordering::Relaxed))
        });
        let gains = std::array::from_fn(|i| {
            f32::from_bits(self.band_gain_bits[i].load(Ordering::Relaxed))
        });
        let qs = std::array::from_fn(|i| {
            f32::from_bits(self.band_q_bits[i].load(Ordering::Relaxed))
        });
        (preamp, freqs, gains, qs, bypassed)
    }
}

impl Default for SharedEqAtomics {
    fn default() -> Self {
        Self::new()
    }
}

/// Lock-free atomics shared between the transport worker, UI snapshot reader, and real-time audio callback.
pub struct SharedOutputAtomics {
    pub playing: AtomicBool,
    pub active_epoch: AtomicU64,
    pub volume_bits: AtomicU32,
    pub speed_bits: AtomicU64,
    pub played_source_frame: AtomicU64,
    pub eof_epoch: AtomicU64,
    pub eq: SharedEqAtomics,
}

impl SharedOutputAtomics {
    pub fn new() -> Self {
        Self {
            playing: AtomicBool::new(false),
            active_epoch: AtomicU64::new(1),
            volume_bits: AtomicU32::new(1.0_f32.to_bits()),
            speed_bits: AtomicU64::new(1.0_f64.to_bits()),
            played_source_frame: AtomicU64::new(0),
            eof_epoch: AtomicU64::new(0),
            eq: SharedEqAtomics::new(),
        }
    }

    pub fn volume(&self) -> f32 {
        f32::from_bits(self.volume_bits.load(Ordering::Relaxed)).clamp(0.0, 1.0)
    }

    pub fn set_volume(&self, volume: f32) {
        let clamped = if volume.is_finite() {
            volume.clamp(0.0, 1.0)
        } else {
            1.0
        };
        self.volume_bits.store(clamped.to_bits(), Ordering::Relaxed);
    }

    pub fn speed(&self) -> f64 {
        f64::from_bits(self.speed_bits.load(Ordering::Relaxed))
    }

    pub fn set_speed(&self, speed: f64) {
        let clamped = if speed.is_finite() {
            speed.clamp(
                crate::audio::MIN_PLAYBACK_SPEED,
                crate::audio::MAX_PLAYBACK_SPEED,
            )
        } else {
            1.0
        };
        self.speed_bits.store(clamped.to_bits(), Ordering::Relaxed);
    }
}

impl Default for SharedOutputAtomics {
    fn default() -> Self {
        Self::new()
    }
}

/// Real-time audio callback consumer.
///
/// **Real-time invariants:** zero locks, zero heap allocations, zero syscalls.
pub struct AudioOutputConsumer {
    cons: HeapCons<AudioChunk>,
    atomics: Arc<SharedOutputAtomics>,
    channels: usize,
    current_chunk: Option<AudioChunk>,
    chunk_offset: usize,
    current_gain: f32,
    eq: TenBandEqProcessor,
    applied_eq_generation: u64,
}

impl AudioOutputConsumer {
    pub fn new(
        cons: HeapCons<AudioChunk>,
        atomics: Arc<SharedOutputAtomics>,
        sample_rate: u32,
        channels: usize,
    ) -> Self {
        let ch = channels.max(1);
        let mut eq = TenBandEqProcessor::new(sample_rate, ch);
        let eq_gen = atomics.eq.generation.load(Ordering::Acquire);
        let (preamp, freqs, gains, qs, bypassed) = atomics.eq.read_targets();
        eq.set_targets(preamp, &freqs, &gains, &qs, bypassed);
        eq.snap_parameters();

        Self {
            cons,
            atomics,
            channels: ch,
            current_chunk: None,
            chunk_offset: 0,
            current_gain: 0.0,
            eq,
            applied_eq_generation: eq_gen,
        }
    }

    /// Fills `output` with interleaved `f32` samples processed through the real-time 10-band EQ
    /// and scaled by smoothly ramped master volume.
    pub fn render_into_f32(&mut self, output: &mut [f32]) {
        let target_epoch = self.atomics.active_epoch.load(Ordering::Acquire);
        let is_playing = self.atomics.playing.load(Ordering::Acquire);
        let target_vol = self.atomics.volume();

        // Sync lock-free EQ target parameters whenever the UI/engine bumps generation.
        let eq_gen = self.atomics.eq.generation.load(Ordering::Acquire);
        if eq_gen != self.applied_eq_generation {
            let (preamp, freqs, gains, qs, bypassed) = self.atomics.eq.read_targets();
            self.eq.set_targets(preamp, &freqs, &gains, &qs, bypassed);
            self.applied_eq_generation = eq_gen;
        }

        // Always discard stale chunks from previous seeks/stops/tracks immediately.
        self.discard_stale_chunks(target_epoch);

        if !is_playing {
            // Smoothly ramp gain to 0 to avoid clicks when pausing or stopping.
            self.fill_silence_ramped(output);
            return;
        }

        // Smooth gain step per frame (~4 ms full-scale ramp at 48 kHz) eliminates clicks/pops.
        const GAIN_STEP_PER_FRAME: f32 = 0.005;

        let ch_count = self.channels;
        let frames = output.len() / ch_count;
        let mut latest_source_frame: Option<u64> = None;

        for frame_idx in 0..frames {
            let base = frame_idx * ch_count;
            if let Some((chunk_frame_pos, mut sample_slice)) = self.next_frame_samples(target_epoch) {
                latest_source_frame = Some(chunk_frame_pos);
                self.eq.process_frame(&mut sample_slice);
                self.current_gain = approach(self.current_gain, target_vol, GAIN_STEP_PER_FRAME);
                let gain = self.current_gain;
                for ch in 0..ch_count {
                    output[base + ch] = (sample_slice[ch] * gain).clamp(-1.0, 1.0);
                }
            } else {
                // Buffer underrun or EOF reached: ramp smoothly to silence.
                self.current_gain = approach(self.current_gain, 0.0, GAIN_STEP_PER_FRAME);
                for ch in 0..ch_count {
                    output[base + ch] = 0.0;
                }
            }
        }

        // Zero any trailing partial frame (defensive).
        for sample in &mut output[frames * ch_count..] {
            *sample = 0.0;
        }

        self.atomics
            .eq
            .limiter_gain_bits
            .store(self.eq.limiter_gain().to_bits(), Ordering::Relaxed);

        if let Some(frame_pos) = latest_source_frame {
            self.atomics
                .played_source_frame
                .store(frame_pos, Ordering::Release);
        }
    }

    pub(crate) fn discard_stale_chunks(&mut self, target_epoch: u64) {
        let mut flushed_any = false;
        if let Some(ref chunk) = self.current_chunk {
            if chunk.epoch < target_epoch {
                self.current_chunk = None;
                self.chunk_offset = 0;
                self.current_gain = 0.0;
                flushed_any = true;
            }
        }

        while self.current_chunk.is_none() {
            match self.cons.try_pop() {
                Some(chunk) if chunk.epoch < target_epoch => {
                    flushed_any = true;
                    continue;
                }
                Some(chunk) => {
                    self.current_chunk = Some(chunk);
                    self.chunk_offset = 0;
                    break;
                }
                None => break,
            }
        }

        if flushed_any {
            self.eq.reset_state();
        }
    }

    fn next_frame_samples(&mut self, target_epoch: u64) -> Option<(u64, [f32; MAX_DSP_CHANNELS])> {
        let ch_count = self.channels.min(MAX_DSP_CHANNELS);

        loop {
            if self.current_chunk.is_none() {
                match self.cons.try_pop() {
                    Some(chunk) if chunk.epoch < target_epoch => continue,
                    Some(chunk) => {
                        self.current_chunk = Some(chunk);
                        self.chunk_offset = 0;
                    }
                    None => return None,
                }
            }

            let chunk = self.current_chunk.as_ref()?;
            if self.chunk_offset + self.channels <= chunk.len {
                let mut frame = [0.0_f32; 8];
                for ch in 0..ch_count {
                    frame[ch] = chunk.samples[self.chunk_offset + ch];
                }
                self.chunk_offset += self.channels;

                let progress_num = self.chunk_offset as u64;
                let progress_den = chunk.len.max(1) as u64;
                let span = chunk
                    .end_source_frame
                    .saturating_sub(chunk.start_source_frame);
                let interpolated_frame =
                    chunk.start_source_frame + (span * progress_num) / progress_den;

                let finished_chunk = self.chunk_offset + self.channels > chunk.len;
                let chunk_is_eof = chunk.is_eof;
                let chunk_epoch = chunk.epoch;

                if finished_chunk {
                    self.current_chunk = None;
                    self.chunk_offset = 0;
                    if chunk_is_eof {
                        self.atomics.eof_epoch.store(chunk_epoch, Ordering::Release);
                    }
                }

                return Some((interpolated_frame, frame));
            }

            // Empty or EOF-only chunk.
            let chunk_is_eof = chunk.is_eof;
            let chunk_epoch = chunk.epoch;
            let end_frame = chunk.end_source_frame;
            self.current_chunk = None;
            self.chunk_offset = 0;
            if chunk_is_eof {
                self.atomics
                    .played_source_frame
                    .store(end_frame, Ordering::Release);
                self.atomics.eof_epoch.store(chunk_epoch, Ordering::Release);
                return None;
            }
        }
    }

    fn fill_silence_ramped(&mut self, output: &mut [f32]) {
        self.current_gain = 0.0;
        output.fill(0.0);
    }
}

#[inline]
fn approach(current: f32, target: f32, max_delta: f32) -> f32 {
    if (target - current).abs() <= max_delta {
        target
    } else if target > current {
        current + max_delta
    } else {
        current - max_delta
    }
}

/// Abstract audio output sink implemented by `CpalSink` (real hardware) and `HeadlessSink` (tests).
pub trait AudioSink: Send {
    fn spec(&self) -> OutputSpec;
    fn play(&mut self) -> Result<(), AudioError>;
    fn pause(&mut self) -> Result<(), AudioError>;
    /// Optional hook to discard stale ring-buffer chunks synchronously when the sink is driven manually.
    fn flush_stale(&mut self, _target_epoch: u64) {}
}

/// Cross-platform low-latency audio output sink backed by `cpal`.
pub struct CpalSink {
    stream: Stream,
    spec: OutputSpec,
}

impl CpalSink {
    pub fn new(
        cons: HeapCons<AudioChunk>,
        atomics: Arc<SharedOutputAtomics>,
    ) -> Result<Self, AudioError> {
        let host = cpal::default_host();
        let device = host
            .default_output_device()
            .ok_or_else(|| AudioError::OutputDevice("no default audio output device found".into()))?;

        let default_config = device
            .default_output_config()
            .map_err(|err| AudioError::OutputDevice(err.to_string()))?;

        let sample_format = default_config.sample_format();
        let stream_config: StreamConfig = default_config.into();
        let spec = OutputSpec {
            sample_rate: stream_config.sample_rate,
            channels: stream_config.channels as usize,
        };

        let consumer = AudioOutputConsumer::new(cons, atomics, spec.sample_rate, spec.channels);

        let stream = match sample_format {
            SampleFormat::F32 => build_typed_stream::<f32>(&device, &stream_config, consumer)?,
            SampleFormat::I16 => build_typed_stream::<i16>(&device, &stream_config, consumer)?,
            SampleFormat::U16 => build_typed_stream::<u16>(&device, &stream_config, consumer)?,
            SampleFormat::I32 => build_typed_stream::<i32>(&device, &stream_config, consumer)?,
            SampleFormat::U32 => build_typed_stream::<u32>(&device, &stream_config, consumer)?,
            SampleFormat::F64 => build_typed_stream::<f64>(&device, &stream_config, consumer)?,
            other => {
                return Err(AudioError::OutputDevice(format!(
                    "unsupported output sample format: {other:?}"
                )));
            }
        };

        Ok(Self { stream, spec })
    }
}

fn build_typed_stream<T>(
    device: &cpal::Device,
    config: &StreamConfig,
    mut consumer: AudioOutputConsumer,
) -> Result<Stream, AudioError>
where
    T: SizedSample + FromSample<f32>,
{
    // Stack-allocated fixed scratch block (no heap allocations in real-time audio callback).
    const SCRATCH_LEN: usize = 2048;
    let err_fn = |err| {
        eprintln!("cpal audio stream error: {err}");
    };

    device
        .build_output_stream(
            config.clone(),
            move |data: &mut [T], _| {
                let mut scratch = [0.0_f32; SCRATCH_LEN];
                let mut offset = 0;
                while offset < data.len() {
                    let count = (data.len() - offset).min(SCRATCH_LEN);
                    // Ensure chunk boundary aligns to whole frames.
                    let channels = consumer.channels.max(1);
                    let aligned = (count / channels) * channels;
                    if aligned == 0 {
                        for out in &mut data[offset..] {
                            *out = T::EQUILIBRIUM;
                        }
                        break;
                    }
                    consumer.render_into_f32(&mut scratch[..aligned]);
                    for i in 0..aligned {
                        data[offset + i] = T::from_sample(scratch[i]);
                    }
                    offset += aligned;
                }
            },
            err_fn,
            None,
        )
        .map_err(|err| AudioError::OutputDevice(err.to_string()))
}

impl AudioSink for CpalSink {
    fn spec(&self) -> OutputSpec {
        self.spec
    }

    fn play(&mut self) -> Result<(), AudioError> {
        self.stream
            .play()
            .map_err(|err| AudioError::OutputDevice(err.to_string()))
    }

    fn pause(&mut self) -> Result<(), AudioError> {
        self.stream
            .pause()
            .map_err(|err| AudioError::OutputDevice(err.to_string()))
    }
}

/// Deterministic headless audio sink for automated tests (no audio hardware required).
pub struct HeadlessSink {
    spec: OutputSpec,
    running: Arc<AtomicBool>,
    consumer: Arc<Mutex<AudioOutputConsumer>>,
}

/// Test handle for pulling rendered audio samples from a [`HeadlessSink`].
#[derive(Clone)]
pub struct HeadlessSinkHandle {
    spec: OutputSpec,
    running: Arc<AtomicBool>,
    consumer: Arc<Mutex<AudioOutputConsumer>>,
}

impl HeadlessSink {
    pub fn new(
        spec: OutputSpec,
        cons: HeapCons<AudioChunk>,
        atomics: Arc<SharedOutputAtomics>,
    ) -> (Self, HeadlessSinkHandle) {
        let running = Arc::new(AtomicBool::new(false));
        let consumer = Arc::new(Mutex::new(AudioOutputConsumer::new(
            cons,
            atomics,
            spec.sample_rate,
            spec.channels,
        )));
        let handle = HeadlessSinkHandle {
            spec,
            running: Arc::clone(&running),
            consumer: Arc::clone(&consumer),
        };
        (
            Self {
                spec,
                running,
                consumer,
            },
            handle,
        )
    }
}

impl AudioSink for HeadlessSink {
    fn spec(&self) -> OutputSpec {
        self.spec
    }

    fn play(&mut self) -> Result<(), AudioError> {
        self.running.store(true, Ordering::Release);
        Ok(())
    }

    fn pause(&mut self) -> Result<(), AudioError> {
        self.running.store(false, Ordering::Release);
        Ok(())
    }

    fn flush_stale(&mut self, target_epoch: u64) {
        if let Ok(mut consumer) = self.consumer.lock() {
            consumer.discard_stale_chunks(target_epoch);
        }
    }
}

impl HeadlessSinkHandle {
    pub fn spec(&self) -> OutputSpec {
        self.spec
    }

    pub fn is_running(&self) -> bool {
        self.running.load(Ordering::Acquire)
    }

    /// Pulls `frame_count` interleaved audio frames through the exact same real-time consumer.
    pub fn pull_frames(&self, frame_count: usize) -> Vec<f32> {
        let mut buf = vec![0.0_f32; frame_count * self.spec.channels];
        if let Ok(mut consumer) = self.consumer.lock() {
            consumer.render_into_f32(&mut buf);
        }
        buf
    }
}
