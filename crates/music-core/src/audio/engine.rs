use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::Duration;

use ringbuf::traits::{Producer, Split};
use ringbuf::{HeapProd, HeapRb};
use symphonia::core::io::MediaSource;

use crate::audio::decoder::{AudioDecoder, TrackAudioInfo};
use crate::audio::output::{
    AudioChunk, AudioSink, CpalSink, HeadlessSink, HeadlessSinkHandle, OutputSpec,
    SharedOutputAtomics, CHUNK_SAMPLES, RING_CAPACITY_CHUNKS,
};
use crate::audio::resample::{remix_interleaved_to_channels, StreamingResampler};
use crate::audio::AudioError;
use crate::eq::EqProfile;

/// Transport state of the audio playback engine.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum PlaybackState {
    Stopped = 0,
    Playing = 1,
    Paused = 2,
}

impl PlaybackState {
    fn from_u8(val: u8) -> Self {
        match val {
            1 => Self::Playing,
            2 => Self::Paused,
            _ => Self::Stopped,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Stopped => "Stopped",
            Self::Playing => "Playing",
            Self::Paused => "Paused",
        }
    }
}

/// Non-blocking snapshot of engine state suitable for UI polling or status display.
#[derive(Debug, Clone, PartialEq)]
pub struct PlaybackSnapshot {
    pub state: PlaybackState,
    pub position_secs: f64,
    pub duration_secs: f64,
    pub volume: f32,
    pub playback_speed: f64,
    pub eq_bypassed: bool,
    pub limiter_gain: f32,
    pub track_info: Option<TrackAudioInfo>,
    pub last_error: Option<String>,
    pub eof_reached: bool,
}

enum EngineCommand {
    LoadPath {
        path: PathBuf,
        reply: mpsc::Sender<Result<TrackAudioInfo, AudioError>>,
    },
    LoadSource {
        source: Box<dyn MediaSource>,
        hint_ext: Option<String>,
        path: Option<PathBuf>,
        reply: mpsc::Sender<Result<TrackAudioInfo, AudioError>>,
    },
    Play {
        reply: mpsc::Sender<Result<(), AudioError>>,
    },
    Pause {
        reply: mpsc::Sender<Result<(), AudioError>>,
    },
    Stop {
        reply: mpsc::Sender<Result<(), AudioError>>,
    },
    Seek {
        position_secs: f64,
        reply: mpsc::Sender<Result<f64, AudioError>>,
    },
    Shutdown,
}

struct SharedEngineMetadata {
    track_info: Option<TrackAudioInfo>,
    last_error: Option<String>,
}

/// Dedicated audio playback engine owning a background decode/resample thread and audio output sink.
pub struct AudioEngine {
    cmd_tx: mpsc::Sender<EngineCommand>,
    atomics: Arc<SharedOutputAtomics>,
    state_atomic: Arc<AtomicU8>,
    eof_atomic: Arc<AtomicBool>,
    metadata: Arc<Mutex<SharedEngineMetadata>>,
    worker: Option<JoinHandle<()>>,
}

impl AudioEngine {
    /// Creates an audio engine attached to the system's default low-latency audio output (`cpal`).
    pub fn new() -> Result<Self, AudioError> {
        let rb = HeapRb::<AudioChunk>::new(RING_CAPACITY_CHUNKS);
        let (prod, cons) = rb.split();
        let atomics = Arc::new(SharedOutputAtomics::new());
        let sink = CpalSink::new(cons, Arc::clone(&atomics))?;
        Ok(Self::spawn_with_sink(Box::new(sink), prod, atomics))
    }

    /// Creates a headless audio engine backed by a deterministic [`HeadlessSink`] for tests.
    pub fn with_headless_sink(spec: OutputSpec) -> (Self, HeadlessSinkHandle) {
        let rb = HeapRb::<AudioChunk>::new(RING_CAPACITY_CHUNKS);
        let (prod, cons) = rb.split();
        let atomics = Arc::new(SharedOutputAtomics::new());
        let (sink, handle) = HeadlessSink::new(spec, cons, Arc::clone(&atomics));
        let engine = Self::spawn_with_sink(Box::new(sink), prod, atomics);
        (engine, handle)
    }

    fn spawn_with_sink(
        sink: Box<dyn AudioSink>,
        prod: HeapProd<AudioChunk>,
        atomics: Arc<SharedOutputAtomics>,
    ) -> Self {
        let (cmd_tx, cmd_rx) = mpsc::channel();
        let state_atomic = Arc::new(AtomicU8::new(PlaybackState::Stopped as u8));
        let eof_atomic = Arc::new(AtomicBool::new(false));
        let metadata = Arc::new(Mutex::new(SharedEngineMetadata {
            track_info: None,
            last_error: None,
        }));

        let worker_atomics = Arc::clone(&atomics);
        let worker_state = Arc::clone(&state_atomic);
        let worker_eof = Arc::clone(&eof_atomic);
        let worker_metadata = Arc::clone(&metadata);

        let worker = thread::Builder::new()
            .name("music-audio-worker".into())
            .spawn(move || {
                // On Apple platforms, the UI thread runs at User-Interactive QoS and waits
                // briefly on load/play replies. Raising this worker to User-Interactive QoS
                // avoids priority inversions and keeps track starts snappy.
                #[cfg(any(target_os = "macos", target_os = "ios"))]
                unsafe {
                    const QOS_CLASS_USER_INTERACTIVE: u32 = 0x21;
                    extern "C" {
                        fn pthread_set_qos_class_self_np(
                            qos_class: u32,
                            relative_priority: i32,
                        ) -> i32;
                    }
                    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
                }

                let mut runner = AudioWorker::new(
                    sink,
                    prod,
                    worker_atomics,
                    worker_state,
                    worker_eof,
                    worker_metadata,
                );
                runner.run(cmd_rx);
            })
            .expect("spawn audio worker thread");

        Self {
            cmd_tx,
            atomics,
            state_atomic,
            eof_atomic,
            metadata,
            worker: Some(worker),
        }
    }

    /// Loads and probes a local audio file on the worker thread.
    pub fn load_file(&self, path: impl AsRef<Path>) -> Result<TrackAudioInfo, AudioError> {
        let (tx, rx) = mpsc::channel();
        self.cmd_tx
            .send(EngineCommand::LoadPath {
                path: path.as_ref().to_path_buf(),
                reply: tx,
            })
            .map_err(|_| AudioError::EngineStopped)?;
        rx.recv().map_err(|_| AudioError::EngineStopped)?
    }

    /// Loads and probes an arbitrary `MediaSource` (used by tests and in-memory streams).
    pub fn load_media_source(
        &self,
        source: Box<dyn MediaSource>,
        hint_ext: Option<&str>,
        path: Option<PathBuf>,
    ) -> Result<TrackAudioInfo, AudioError> {
        let (tx, rx) = mpsc::channel();
        self.cmd_tx
            .send(EngineCommand::LoadSource {
                source,
                hint_ext: hint_ext.map(str::to_string),
                path,
                reply: tx,
            })
            .map_err(|_| AudioError::EngineStopped)?;
        rx.recv().map_err(|_| AudioError::EngineStopped)?
    }

    pub fn play(&self) -> Result<(), AudioError> {
        let (tx, rx) = mpsc::channel();
        self.cmd_tx
            .send(EngineCommand::Play { reply: tx })
            .map_err(|_| AudioError::EngineStopped)?;
        rx.recv().map_err(|_| AudioError::EngineStopped)?
    }

    pub fn pause(&self) -> Result<(), AudioError> {
        let (tx, rx) = mpsc::channel();
        self.cmd_tx
            .send(EngineCommand::Pause { reply: tx })
            .map_err(|_| AudioError::EngineStopped)?;
        rx.recv().map_err(|_| AudioError::EngineStopped)?
    }

    pub fn toggle_play_pause(&self) -> Result<PlaybackState, AudioError> {
        match self.state() {
            PlaybackState::Playing => {
                self.pause()?;
                Ok(PlaybackState::Paused)
            }
            PlaybackState::Paused | PlaybackState::Stopped => {
                self.play()?;
                Ok(PlaybackState::Playing)
            }
        }
    }

    pub fn stop(&self) -> Result<(), AudioError> {
        let (tx, rx) = mpsc::channel();
        self.cmd_tx
            .send(EngineCommand::Stop { reply: tx })
            .map_err(|_| AudioError::EngineStopped)?;
        rx.recv().map_err(|_| AudioError::EngineStopped)?
    }

    pub fn seek(&self, position_secs: f64) -> Result<f64, AudioError> {
        let (tx, rx) = mpsc::channel();
        self.cmd_tx
            .send(EngineCommand::Seek {
                position_secs,
                reply: tx,
            })
            .map_err(|_| AudioError::EngineStopped)?;
        rx.recv().map_err(|_| AudioError::EngineStopped)?
    }

    pub fn set_volume(&self, volume: f32) {
        self.atomics.set_volume(volume);
    }

    pub fn volume(&self) -> f32 {
        self.atomics.volume()
    }

    pub fn set_playback_speed(&self, speed: f64) {
        self.atomics.set_speed(speed);
    }

    pub fn playback_speed(&self) -> f64 {
        self.atomics.speed()
    }

    /// Applies a full 10-band EQ profile (preamp + band frequencies/gains/Q) lock-free to live audio.
    pub fn set_eq_profile(&self, profile: &EqProfile) {
        self.atomics.eq.apply_profile(profile);
    }

    /// Updates a single EQ band's gain (dB) lock-free with parameter smoothing in the audio callback.
    pub fn set_eq_band_gain_db(&self, band_index: usize, gain_db: f32) {
        self.atomics.eq.set_band_gain_db(band_index, gain_db);
    }

    /// Updates the EQ preamp gain (dB) lock-free with parameter smoothing in the audio callback.
    pub fn set_eq_preamp_db(&self, preamp_db: f32) {
        self.atomics.eq.set_preamp_db(preamp_db);
    }

    /// Enables or disables real-time EQ bypass (smoothly crossfaded with zero clicks).
    pub fn set_eq_bypass(&self, bypassed: bool) {
        self.atomics.eq.set_bypassed(bypassed);
    }

    pub fn eq_bypass(&self) -> bool {
        self.atomics.eq.bypassed()
    }

    pub fn eq_limiter_gain(&self) -> f32 {
        self.atomics.eq.limiter_gain()
    }

    pub fn state(&self) -> PlaybackState {
        PlaybackState::from_u8(self.state_atomic.load(Ordering::Acquire))
    }

    /// Returns a fast, non-blocking snapshot of playback state and position.
    pub fn snapshot(&self) -> PlaybackSnapshot {
        let state = self.state();
        let volume = self.atomics.volume();
        let playback_speed = self.atomics.speed();
        let played_frames = self.atomics.played_source_frame.load(Ordering::Acquire);

        let (track_info, last_error) = match self.metadata.lock() {
            Ok(guard) => (guard.track_info.clone(), guard.last_error.clone()),
            Err(_) => (None, None),
        };

        let duration_secs = track_info
            .as_ref()
            .and_then(|info| info.duration_secs)
            .unwrap_or(0.0);

        let sample_rate = track_info
            .as_ref()
            .map(|info| info.sample_rate)
            .unwrap_or(0);

        let mut position_secs = if sample_rate > 0 {
            played_frames as f64 / sample_rate as f64
        } else {
            0.0
        };
        if duration_secs > 0.0 {
            position_secs = position_secs.clamp(0.0, duration_secs);
        }

        let eof_reached = self.eof_atomic.load(Ordering::Acquire);
        let eq_bypassed = self.atomics.eq.bypassed();
        let limiter_gain = self.atomics.eq.limiter_gain();

        PlaybackSnapshot {
            state,
            position_secs,
            duration_secs,
            volume,
            playback_speed,
            eq_bypassed,
            limiter_gain,
            track_info,
            last_error,
            eof_reached,
        }
    }
}

impl Drop for AudioEngine {
    fn drop(&mut self) {
        let _ = self.cmd_tx.send(EngineCommand::Shutdown);
        if let Some(handle) = self.worker.take() {
            let _ = handle.join();
        }
    }
}

struct AudioWorker {
    sink: Box<dyn AudioSink>,
    prod: HeapProd<AudioChunk>,
    atomics: Arc<SharedOutputAtomics>,
    state_atomic: Arc<AtomicU8>,
    eof_atomic: Arc<AtomicBool>,
    metadata: Arc<Mutex<SharedEngineMetadata>>,
    state: PlaybackState,
    decoder: Option<AudioDecoder>,
    resampler: StreamingResampler,
    pending_chunks: VecDeque<AudioChunk>,
    remix_scratch: Vec<f32>,
    resample_scratch: Vec<f32>,
    epoch: u64,
    decoder_eof: bool,
    eof_reached: bool,
}

impl AudioWorker {
    fn new(
        sink: Box<dyn AudioSink>,
        prod: HeapProd<AudioChunk>,
        atomics: Arc<SharedOutputAtomics>,
        state_atomic: Arc<AtomicU8>,
        eof_atomic: Arc<AtomicBool>,
        metadata: Arc<Mutex<SharedEngineMetadata>>,
    ) -> Self {
        let out_channels = sink.spec().channels.max(1);
        Self {
            sink,
            prod,
            atomics,
            state_atomic,
            eof_atomic,
            metadata,
            state: PlaybackState::Stopped,
            decoder: None,
            resampler: StreamingResampler::new(out_channels),
            pending_chunks: VecDeque::new(),
            remix_scratch: Vec::new(),
            resample_scratch: Vec::new(),
            epoch: 1,
            decoder_eof: false,
            eof_reached: false,
        }
    }

    fn run(&mut self, cmd_rx: mpsc::Receiver<EngineCommand>) {
        loop {
            if self.state == PlaybackState::Playing {
                // Drain any pending commands without blocking the decode pipeline.
                while let Ok(cmd) = cmd_rx.try_recv() {
                    if !self.handle_command(cmd) {
                        return;
                    }
                }

                if self.state == PlaybackState::Playing {
                    let pushed_any = self.pump_audio();
                    self.check_eof();
                    if !pushed_any {
                        // Ring buffer is full or waiting for EOF playback; wake quickly if staged chunks are waiting.
                        let wait = if self.pending_chunks.is_empty() {
                            Duration::from_millis(4)
                        } else {
                            Duration::from_millis(1)
                        };
                        match cmd_rx.recv_timeout(wait) {
                            Ok(cmd) => {
                                if !self.handle_command(cmd) {
                                    return;
                                }
                            }
                            Err(mpsc::RecvTimeoutError::Timeout) => {}
                            Err(mpsc::RecvTimeoutError::Disconnected) => return,
                        }
                    }
                }
            } else {
                // Idle (Paused or Stopped): sleep completely with zero CPU usage until next command.
                match cmd_rx.recv() {
                    Ok(cmd) => {
                        if !self.handle_command(cmd) {
                            return;
                        }
                    }
                    Err(_) => return,
                }
            }
        }
    }

    fn handle_command(&mut self, cmd: EngineCommand) -> bool {
        match cmd {
            EngineCommand::LoadPath { path, reply } => {
                let res = self.load_decoder(AudioDecoder::open_path(&path));
                let _ = reply.send(res);
            }
            EngineCommand::LoadSource {
                source,
                hint_ext,
                path,
                reply,
            } => {
                let res = self.load_decoder(AudioDecoder::open_media_source(
                    source,
                    hint_ext.as_deref(),
                    path,
                ));
                let _ = reply.send(res);
            }
            EngineCommand::Play { reply } => {
                let res = self.start_playback();
                let _ = reply.send(res);
            }
            EngineCommand::Pause { reply } => {
                let res = self.pause_playback();
                let _ = reply.send(res);
            }
            EngineCommand::Stop { reply } => {
                let res = self.stop_playback();
                let _ = reply.send(res);
            }
            EngineCommand::Seek {
                position_secs,
                reply,
            } => {
                let res = self.seek_to(position_secs);
                let _ = reply.send(res);
            }
            EngineCommand::Shutdown => {
                self.atomics.playing.store(false, Ordering::Release);
                let _ = self.sink.pause();
                return false;
            }
        }
        true
    }

    fn set_eof_reached(&mut self, value: bool) {
        self.eof_reached = value;
        self.eof_atomic.store(value, Ordering::Release);
    }

    fn set_state(&mut self, next: PlaybackState) {
        self.state = next;
        self.state_atomic.store(next as u8, Ordering::Release);
    }

    fn set_error(&self, err: Option<String>) {
        if let Ok(mut guard) = self.metadata.lock() {
            guard.last_error = err;
        }
    }

    fn bump_epoch(&mut self) {
        self.epoch = self.epoch.wrapping_add(1).max(1);
        self.atomics.active_epoch.store(self.epoch, Ordering::Release);
        self.pending_chunks.clear();
        self.sink.flush_stale(self.epoch);
    }

    fn load_decoder(
        &mut self,
        result: Result<AudioDecoder, AudioError>,
    ) -> Result<TrackAudioInfo, AudioError> {
        self.atomics.playing.store(false, Ordering::Release);
        let _ = self.sink.pause();
        self.bump_epoch();
        self.set_state(PlaybackState::Stopped);

        match result {
            Ok(decoder) => {
                let info = decoder.info().clone();
                self.decoder = Some(decoder);
                self.resampler.reset(0);
                self.decoder_eof = false;
                self.set_eof_reached(false);
                self.atomics
                    .played_source_frame
                    .store(0, Ordering::Release);

                if let Ok(mut guard) = self.metadata.lock() {
                    guard.track_info = Some(info.clone());
                    guard.last_error = None;
                }
                Ok(info)
            }
            Err(err) => {
                self.set_error(Some(err.to_string()));
                Err(err)
            }
        }
    }

    fn start_playback(&mut self) -> Result<(), AudioError> {
        if self.decoder.is_none() {
            return Err(AudioError::NoTrackLoaded);
        }
        if self.state == PlaybackState::Playing {
            return Ok(());
        }

        // If the previous run reached EOF, rewind cleanly to the start on Play.
        if self.eof_reached {
            if let Some(decoder) = self.decoder.as_mut() {
                let _ = decoder.seek(0.0);
            }
            self.bump_epoch();
            self.resampler.reset(0);
            self.decoder_eof = false;
            self.set_eof_reached(false);
            self.atomics.played_source_frame.store(0, Ordering::Release);
        }

        // Pre-fill ring buffer before enabling output playback for glitch-free start.
        self.pump_audio();
        self.atomics.playing.store(true, Ordering::Release);
        self.sink.play()?;
        self.set_state(PlaybackState::Playing);
        self.set_error(None);
        Ok(())
    }

    fn pause_playback(&mut self) -> Result<(), AudioError> {
        if self.state != PlaybackState::Playing {
            return Ok(());
        }
        self.atomics.playing.store(false, Ordering::Release);
        self.sink.pause()?;
        self.set_state(PlaybackState::Paused);
        Ok(())
    }

    fn stop_playback(&mut self) -> Result<(), AudioError> {
        self.atomics.playing.store(false, Ordering::Release);
        let _ = self.sink.pause();
        self.bump_epoch();
        self.resampler.reset(0);
        self.decoder_eof = false;
        self.set_eof_reached(false);
        self.atomics.played_source_frame.store(0, Ordering::Release);

        if let Some(decoder) = self.decoder.as_mut() {
            let _ = decoder.seek(0.0);
        }
        self.set_state(PlaybackState::Stopped);
        Ok(())
    }

    fn seek_to(&mut self, position_secs: f64) -> Result<f64, AudioError> {
        let Some(decoder) = self.decoder.as_mut() else {
            return Err(AudioError::NoTrackLoaded);
        };

        let resolved = decoder.seek(position_secs)?;
        let sample_rate = decoder.info().sample_rate;
        let target_frame = (resolved * sample_rate as f64).round() as u64;

        self.bump_epoch();
        self.resampler.reset(target_frame);
        self.decoder_eof = false;
        self.set_eof_reached(false);
        self.atomics
            .played_source_frame
            .store(target_frame, Ordering::Release);

        if self.state == PlaybackState::Playing {
            // Immediately stage post-seek chunks so the next callback seamlessly picks up the new epoch.
            self.pump_audio();
        }

        Ok(resolved)
    }

    /// Decodes, remixes, resamples, and pushes chunks into the lock-free ring buffer.
    /// Returns `true` if progress was made (ring buffer accepted at least one chunk).
    fn pump_audio(&mut self) -> bool {
        let mut pushed_any = false;

        // First flush any locally staged chunks into the ring buffer.
        while let Some(front) = self.pending_chunks.front().copied() {
            if self.prod.try_push(front).is_ok() {
                self.pending_chunks.pop_front();
                pushed_any = true;
            } else {
                return pushed_any;
            }
        }

        let out_spec = self.sink.spec();
        let speed = self.atomics.speed();

        // Keep decoding packets until the ring buffer is full or EOF is reached.
        while !self.decoder_eof && self.pending_chunks.is_empty() {
            let Some(decoder) = self.decoder.as_mut() else {
                break;
            };

            let source_rate = decoder.info().sample_rate;

            match decoder.next_packet() {
                Ok(Some(packet)) => {
                    remix_interleaved_to_channels(
                        &packet.samples,
                        packet.channels,
                        out_spec.channels,
                        &mut self.remix_scratch,
                    );

                    let start_source_frame = self.resampler.current_source_frame().round() as u64;
                    self.resample_scratch.clear();
                    self.resampler.process(
                        &self.remix_scratch,
                        packet.sample_rate,
                        out_spec.sample_rate,
                        speed,
                        &mut self.resample_scratch,
                    );
                    let end_source_frame = self.resampler.current_source_frame().round() as u64;

                    self.enqueue_samples(
                        &self.resample_scratch.clone(),
                        out_spec.channels,
                        start_source_frame,
                        end_source_frame,
                        false,
                    );
                }
                Ok(None) => {
                    let start_source_frame = self.resampler.current_source_frame().round() as u64;
                    self.resample_scratch.clear();
                    self.resampler.flush(
                        source_rate,
                        out_spec.sample_rate,
                        speed,
                        &mut self.resample_scratch,
                    );
                    let end_source_frame = decoder
                        .info()
                        .total_frames
                        .unwrap_or_else(|| self.resampler.current_source_frame().round() as u64);

                    if self.resample_scratch.is_empty() {
                        self.pending_chunks.push_back(AudioChunk::empty(
                            self.epoch,
                            end_source_frame,
                            true,
                        ));
                    } else {
                        self.enqueue_samples(
                            &self.resample_scratch.clone(),
                            out_spec.channels,
                            start_source_frame,
                            end_source_frame,
                            true,
                        );
                    }
                    self.decoder_eof = true;
                }
                Err(err) => {
                    self.set_error(Some(err.to_string()));
                    self.decoder_eof = true;
                    let cur = self.atomics.played_source_frame.load(Ordering::Acquire);
                    self.pending_chunks
                        .push_back(AudioChunk::empty(self.epoch, cur, true));
                }
            }

            while let Some(front) = self.pending_chunks.front().copied() {
                if self.prod.try_push(front).is_ok() {
                    self.pending_chunks.pop_front();
                    pushed_any = true;
                } else {
                    return pushed_any;
                }
            }
        }

        pushed_any
    }

    fn enqueue_samples(
        &mut self,
        samples: &[f32],
        channels: usize,
        start_source_frame: u64,
        end_source_frame: u64,
        mark_last_eof: bool,
    ) {
        if samples.is_empty() || channels == 0 {
            return;
        }
        let max_samples = (CHUNK_SAMPLES / channels) * channels;
        if max_samples == 0 {
            return;
        }

        let total_samples = samples.len();
        let total_chunks = total_samples.div_ceil(max_samples);
        let frame_span = end_source_frame.saturating_sub(start_source_frame);

        for (idx, slice) in samples.chunks(max_samples).enumerate() {
            let chunk_start = start_source_frame + (frame_span * idx as u64) / total_chunks as u64;
            let chunk_end =
                start_source_frame + (frame_span * (idx as u64 + 1)) / total_chunks as u64;

            let mut chunk = AudioChunk::empty(
                self.epoch,
                chunk_start,
                mark_last_eof && idx + 1 == total_chunks,
            );
            chunk.end_source_frame = chunk_end;
            chunk.len = slice.len();
            chunk.samples[..slice.len()].copy_from_slice(slice);
            self.pending_chunks.push_back(chunk);
        }
    }

    fn check_eof(&mut self) {
        if self.decoder_eof
            && self.pending_chunks.is_empty()
            && self.atomics.eof_epoch.load(Ordering::Acquire) == self.epoch
        {
            self.atomics.playing.store(false, Ordering::Release);
            let _ = self.sink.pause();
            if let Some(total_frames) = self.decoder.as_ref().and_then(|d| d.info().total_frames) {
                self.atomics
                    .played_source_frame
                    .store(total_frames, Ordering::Release);
            }
            self.set_eof_reached(true);
            self.set_state(PlaybackState::Stopped);
        }
    }
}
