use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, AtomicU8, Ordering};
use std::sync::{mpsc, Arc, Condvar, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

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

/// Longest the worker waits for the output callback to report the fade-out finished before
/// stopping the device anyway (the callback may not be running, e.g. after a device error).
const OUTPUT_STOP_TIMEOUT: Duration = Duration::from_millis(500);
/// How often the idle worker checks whether the fade-out has finished.
const OUTPUT_STOP_POLL: Duration = Duration::from_millis(5);
/// Longest shutdown waits for a fade-out, so quitting stays quick.
const SHUTDOWN_FADE_TIMEOUT: Duration = Duration::from_millis(150);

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
    /// `true` while a track requested via [`AudioEngine::load_file_async`] is still being opened.
    pub loading: bool,
    /// Id of the most recent asynchronous load that finished (successfully or not), `0` if none.
    pub completed_load_id: u64,
    /// Error of the load named by `completed_load_id`, if opening that file failed.
    pub completed_load_error: Option<String>,
}

type LoadReply = mpsc::Sender<Result<TrackAudioInfo, AudioError>>;
type TransportReply = mpsc::Sender<Result<(), AudioError>>;

/// Lets [`AudioEngine::snapshot`] report a non-blocking play/pause/stop right away, before the
/// worker has finished the (slow) CoreAudio start/stop for it.
struct TransportIntent {
    /// Non-blocking transport commands sent but not yet handled by the worker.
    pending: AtomicU32,
    /// State the most recent of them asked for.
    state: AtomicU8,
}

enum EngineCommand {
    /// Stops output for a new track whose file is being opened on the loader thread.
    BeginLoad {
        id: u64,
        autoplay: bool,
    },
    /// The loader thread finished opening the file for load request `id`.
    InstallDecoder {
        id: u64,
        result: Result<Box<AudioDecoder>, AudioError>,
        reply: Option<LoadReply>,
    },
    LoadSource {
        source: Box<dyn MediaSource>,
        hint_ext: Option<String>,
        path: Option<PathBuf>,
        reply: mpsc::Sender<Result<TrackAudioInfo, AudioError>>,
    },
    // `reply: None` marks a non-blocking command (see `AudioEngine::play_nonblocking`).
    Play {
        reply: Option<TransportReply>,
    },
    Pause {
        reply: Option<TransportReply>,
    },
    Stop {
        reply: Option<TransportReply>,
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
    completed_load_id: u64,
    completed_load_error: Option<String>,
}

/// A file waiting to be opened by the loader thread.
struct LoadJob {
    id: u64,
    path: PathBuf,
    reply: Option<LoadReply>,
}

/// Most loader threads that may be opening files at once (see [`LoaderShared`]).
const MAX_LOADER_THREADS: usize = 3;

/// Latest-wins mailbox between [`AudioEngine`] and its loader threads.
///
/// Opening a file can block for a long time (an iCloud Drive file that is not downloaded is
/// fetched in full by the first `read`), so it happens off the audio worker. Only the newest
/// request is kept: skipping through ten tracks quickly opens a few files, not ten.
///
/// A blocked `read` cannot be interrupted, so when every loader is still busy opening a file
/// the user already skipped past, another loader thread is started for the new request
/// instead of making it wait (up to [`MAX_LOADER_THREADS`]). The stale open finishes in the
/// background and its result is discarded.
struct LoaderShared {
    state: Mutex<LoaderState>,
    wake: Condvar,
    shutdown: AtomicBool,
}

struct LoaderState {
    job: Option<LoadJob>,
    /// Loader threads alive.
    threads: usize,
    /// Loader threads waiting for a job, i.e. not opening a file.
    idle: usize,
}

/// Dedicated audio playback engine owning a background decode/resample thread and audio output sink.
pub struct AudioEngine {
    cmd_tx: mpsc::Sender<EngineCommand>,
    atomics: Arc<SharedOutputAtomics>,
    state_atomic: Arc<AtomicU8>,
    eof_atomic: Arc<AtomicBool>,
    metadata: Arc<Mutex<SharedEngineMetadata>>,
    loading_atomic: Arc<AtomicBool>,
    latest_load_id: Arc<AtomicU64>,
    loader: Arc<LoaderShared>,
    intent: Arc<TransportIntent>,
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
            completed_load_id: 0,
            completed_load_error: None,
        }));
        let loading_atomic = Arc::new(AtomicBool::new(false));
        let latest_load_id = Arc::new(AtomicU64::new(0));
        let loader = Arc::new(LoaderShared {
            state: Mutex::new(LoaderState {
                job: None,
                threads: 0,
                idle: 0,
            }),
            wake: Condvar::new(),
            shutdown: AtomicBool::new(false),
        });

        let worker_atomics = Arc::clone(&atomics);
        let worker_state = Arc::clone(&state_atomic);
        let worker_eof = Arc::clone(&eof_atomic);
        let worker_metadata = Arc::clone(&metadata);
        let worker_loading = Arc::clone(&loading_atomic);
        let intent = Arc::new(TransportIntent {
            pending: AtomicU32::new(0),
            state: AtomicU8::new(PlaybackState::Stopped as u8),
        });
        let worker_intent = Arc::clone(&intent);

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
                    worker_loading,
                    worker_intent,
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
            loading_atomic,
            latest_load_id,
            loader,
            intent,
            worker: Some(worker),
        }
    }

    /// Starts loading a local audio file without waiting for it to be opened.
    ///
    /// Output stops immediately. The file is opened on a background loader thread and, if no
    /// newer load was requested in the meantime, installed on the audio worker; with
    /// `autoplay` it then starts playing. Returns the request id, which
    /// [`PlaybackSnapshot::completed_load_id`] reports once the load has finished.
    pub fn load_file_async(
        &self,
        path: impl AsRef<Path>,
        autoplay: bool,
    ) -> Result<u64, AudioError> {
        self.submit_load(path.as_ref().to_path_buf(), autoplay, None)
    }

    /// Loads and probes a local audio file, blocking until it is opened. Playback stays stopped.
    pub fn load_file(&self, path: impl AsRef<Path>) -> Result<TrackAudioInfo, AudioError> {
        let (tx, rx) = mpsc::channel();
        self.submit_load(path.as_ref().to_path_buf(), false, Some(tx))?;
        rx.recv().map_err(|_| AudioError::EngineStopped)?
    }

    fn submit_load(
        &self,
        path: PathBuf,
        autoplay: bool,
        reply: Option<LoadReply>,
    ) -> Result<u64, AudioError> {
        let id = self.latest_load_id.fetch_add(1, Ordering::AcqRel) + 1;
        // Sent before the job is posted, so the worker always sees `BeginLoad` for an id before
        // the loader's `InstallDecoder` for it.
        self.cmd_tx
            .send(EngineCommand::BeginLoad { id, autoplay })
            .map_err(|_| AudioError::EngineStopped)?;
        let superseded = {
            let mut state = self
                .loader
                .state
                .lock()
                .map_err(|_| AudioError::EngineStopped)?;
            let superseded = state.job.replace(LoadJob { id, path, reply });
            if state.idle == 0 && state.threads < MAX_LOADER_THREADS && self.spawn_loader() {
                state.threads += 1;
            }
            superseded
        };
        self.loader.wake.notify_one();
        if let Some(old) = superseded {
            if let Some(reply) = old.reply {
                let _ = reply.send(Err(AudioError::Superseded));
            }
        }
        Ok(id)
    }

    /// Starts a loader thread. It is deliberately detached: it may be stuck in a slow `read`
    /// when the engine is dropped, and app shutdown must not wait for that.
    fn spawn_loader(&self) -> bool {
        let shared = Arc::clone(&self.loader);
        let latest = Arc::clone(&self.latest_load_id);
        let tx = self.cmd_tx.clone();
        thread::Builder::new()
            .name("music-audio-loader".into())
            .spawn(move || run_loader(shared, latest, tx))
            .is_ok()
    }

    /// `true` while a file requested via [`Self::load_file_async`] is still being opened.
    pub fn is_loading(&self) -> bool {
        self.loading_atomic.load(Ordering::Acquire)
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
            .send(EngineCommand::Play { reply: Some(tx) })
            .map_err(|_| AudioError::EngineStopped)?;
        rx.recv().map_err(|_| AudioError::EngineStopped)?
    }

    pub fn pause(&self) -> Result<(), AudioError> {
        let (tx, rx) = mpsc::channel();
        self.cmd_tx
            .send(EngineCommand::Pause { reply: Some(tx) })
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
            .send(EngineCommand::Stop { reply: Some(tx) })
            .map_err(|_| AudioError::EngineStopped)?;
        rx.recv().map_err(|_| AudioError::EngineStopped)?
    }

    /// Starts playback without waiting for the audio device to start (CoreAudio takes tens of
    /// milliseconds). [`Self::state`] reports `Playing` immediately; a failure is reported
    /// through [`PlaybackSnapshot::last_error`].
    pub fn play_nonblocking(&self) -> Result<(), AudioError> {
        self.send_transport(PlaybackState::Playing, EngineCommand::Play { reply: None })
    }

    /// Non-blocking [`Self::pause`]; see [`Self::play_nonblocking`].
    pub fn pause_nonblocking(&self) -> Result<(), AudioError> {
        self.send_transport(PlaybackState::Paused, EngineCommand::Pause { reply: None })
    }

    /// Non-blocking [`Self::stop`]; see [`Self::play_nonblocking`].
    pub fn stop_nonblocking(&self) -> Result<(), AudioError> {
        self.send_transport(PlaybackState::Stopped, EngineCommand::Stop { reply: None })
    }

    /// Non-blocking [`Self::toggle_play_pause`]. Rapid repeated toggles alternate correctly
    /// because the state they read already includes the previous toggle.
    pub fn toggle_play_pause_nonblocking(&self) -> Result<PlaybackState, AudioError> {
        match self.state() {
            PlaybackState::Playing => {
                self.pause_nonblocking()?;
                Ok(PlaybackState::Paused)
            }
            PlaybackState::Paused | PlaybackState::Stopped => {
                self.play_nonblocking()?;
                Ok(PlaybackState::Playing)
            }
        }
    }

    fn send_transport(&self, wanted: PlaybackState, cmd: EngineCommand) -> Result<(), AudioError> {
        self.intent.state.store(wanted as u8, Ordering::Release);
        self.intent.pending.fetch_add(1, Ordering::AcqRel);
        if self.cmd_tx.send(cmd).is_err() {
            self.intent.pending.fetch_sub(1, Ordering::AcqRel);
            return Err(AudioError::EngineStopped);
        }
        Ok(())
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

    /// Number of output callbacks rendered so far. It stops advancing when the device stops
    /// pulling audio.
    pub fn render_count(&self) -> u64 {
        self.atomics.render_count.load(Ordering::Relaxed)
    }

    /// `true` once the OS has reported that the output stream must be rebuilt.
    pub fn output_invalidated(&self) -> bool {
        self.atomics.output_invalidated.load(Ordering::Acquire)
    }

    #[cfg(test)]
    pub(crate) fn mark_output_invalidated(&self) {
        self.atomics.output_invalidated.store(true, Ordering::Release);
    }

    pub fn state(&self) -> PlaybackState {
        if self.intent.pending.load(Ordering::Acquire) > 0 {
            return PlaybackState::from_u8(self.intent.state.load(Ordering::Acquire));
        }
        PlaybackState::from_u8(self.state_atomic.load(Ordering::Acquire))
    }

    /// Returns a fast, non-blocking snapshot of playback state and position.
    pub fn snapshot(&self) -> PlaybackSnapshot {
        // Metadata is read before the state atomics: the worker publishes a finished load's id
        // after its state, so a snapshot that reports the id also reports that state.
        let (track_info, last_error, completed_load_id, completed_load_error) =
            match self.metadata.lock() {
                Ok(guard) => (
                    guard.track_info.clone(),
                    guard.last_error.clone(),
                    guard.completed_load_id,
                    guard.completed_load_error.clone(),
                ),
                Err(_) => (None, None, 0, None),
            };
        let loading = self.loading_atomic.load(Ordering::Acquire);
        let state = self.state();
        let volume = self.atomics.volume();
        let playback_speed = self.atomics.speed();
        let played_frames = self.atomics.played_source_frame.load(Ordering::Acquire);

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
            loading,
            completed_load_id,
            completed_load_error,
        }
    }
}

fn run_loader(
    shared: Arc<LoaderShared>,
    latest_load_id: Arc<AtomicU64>,
    cmd_tx: mpsc::Sender<EngineCommand>,
) {
    loop {
        let job = {
            let Ok(mut state) = shared.state.lock() else {
                return;
            };
            state.idle += 1;
            loop {
                if shared.shutdown.load(Ordering::Acquire) {
                    state.idle -= 1;
                    state.threads -= 1;
                    return;
                }
                if let Some(job) = state.job.take() {
                    state.idle -= 1;
                    break job;
                }
                state = match shared.wake.wait(state) {
                    Ok(guard) => guard,
                    Err(_) => return,
                };
            }
        };

        // A newer request may have been posted while this one waited; skip the file I/O then.
        if job.id != latest_load_id.load(Ordering::Acquire) {
            if let Some(reply) = job.reply {
                let _ = reply.send(Err(AudioError::Superseded));
            }
            continue;
        }

        let result = AudioDecoder::open_path(&job.path).map(Box::new);
        if cmd_tx
            .send(EngineCommand::InstallDecoder {
                id: job.id,
                result,
                reply: job.reply,
            })
            .is_err()
        {
            return;
        }
    }
}

impl Drop for AudioEngine {
    fn drop(&mut self) {
        self.loader.shutdown.store(true, Ordering::Release);
        if let Ok(mut state) = self.loader.state.lock() {
            state.job.take();
        }
        self.loader.wake.notify_all();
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
    loading_atomic: Arc<AtomicBool>,
    intent: Arc<TransportIntent>,
    state: PlaybackState,
    /// Id of the asynchronous load in progress, `0` when none.
    loading_id: u64,
    /// Whether the track being loaded should start playing once it is opened.
    autoplay: bool,
    decoder: Option<AudioDecoder>,
    resampler: StreamingResampler,
    pending_chunks: VecDeque<AudioChunk>,
    remix_scratch: Vec<f32>,
    resample_scratch: Vec<f32>,
    epoch: u64,
    decoder_eof: bool,
    eof_reached: bool,
    /// Whether the output device is started (it keeps running while a fade-out plays).
    sink_running: bool,
    /// Pending device stop: the `idle_request` the callback must acknowledge, and a deadline.
    pending_sink_stop: Option<(u64, Instant)>,
}

impl AudioWorker {
    #[allow(clippy::too_many_arguments)]
    fn new(
        sink: Box<dyn AudioSink>,
        prod: HeapProd<AudioChunk>,
        atomics: Arc<SharedOutputAtomics>,
        state_atomic: Arc<AtomicU8>,
        eof_atomic: Arc<AtomicBool>,
        metadata: Arc<Mutex<SharedEngineMetadata>>,
        loading_atomic: Arc<AtomicBool>,
        intent: Arc<TransportIntent>,
    ) -> Self {
        let out_channels = sink.spec().channels.max(1);
        Self {
            sink,
            prod,
            atomics,
            state_atomic,
            eof_atomic,
            metadata,
            loading_atomic,
            intent,
            state: PlaybackState::Stopped,
            loading_id: 0,
            autoplay: false,
            decoder: None,
            resampler: StreamingResampler::new(out_channels),
            pending_chunks: VecDeque::new(),
            remix_scratch: Vec::new(),
            resample_scratch: Vec::new(),
            epoch: 1,
            decoder_eof: false,
            eof_reached: false,
            sink_running: false,
            pending_sink_stop: None,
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
            } else if self.pending_sink_stop.is_some() {
                // Paused or Stopped while the fade-out plays: stop the device once it is silent.
                self.poll_sink_stop();
                if self.pending_sink_stop.is_some() {
                    match cmd_rx.recv_timeout(OUTPUT_STOP_POLL) {
                        Ok(cmd) => {
                            if !self.handle_command(cmd) {
                                return;
                            }
                        }
                        Err(mpsc::RecvTimeoutError::Timeout) => {}
                        Err(mpsc::RecvTimeoutError::Disconnected) => return,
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
            EngineCommand::BeginLoad { id, autoplay } => {
                self.begin_load(id, autoplay);
            }
            EngineCommand::InstallDecoder { id, result, reply } => {
                let res = self.finish_load(id, result);
                if let Some(reply) = reply {
                    let _ = reply.send(res);
                }
            }
            EngineCommand::LoadSource {
                source,
                hint_ext,
                path,
                reply,
            } => {
                self.cancel_pending_load();
                let res = self.load_decoder(AudioDecoder::open_media_source(
                    source,
                    hint_ext.as_deref(),
                    path,
                ));
                let _ = reply.send(res);
            }
            // While a track is loading, transport commands only change whether it will start
            // playing once it is opened.
            EngineCommand::Play { reply } if self.loading_id != 0 => {
                self.autoplay = true;
                self.publish_state();
                self.finish_transport(reply, Ok(()));
            }
            EngineCommand::Pause { reply } | EngineCommand::Stop { reply }
                if self.loading_id != 0 =>
            {
                self.autoplay = false;
                self.publish_state();
                self.finish_transport(reply, Ok(()));
            }
            EngineCommand::Play { reply } => {
                let res = self.start_playback();
                self.finish_transport(reply, res);
            }
            EngineCommand::Pause { reply } => {
                let res = self.pause_playback();
                self.finish_transport(reply, res);
            }
            EngineCommand::Stop { reply } => {
                let res = self.stop_playback();
                self.finish_transport(reply, res);
            }
            EngineCommand::Seek {
                position_secs,
                reply,
            } => {
                let res = self.seek_to(position_secs);
                let _ = reply.send(res);
            }
            EngineCommand::Shutdown => {
                // Let a playing track fade out briefly instead of cutting it off.
                self.release_output();
                let deadline = Instant::now() + SHUTDOWN_FADE_TIMEOUT;
                while self.pending_sink_stop.is_some() && Instant::now() < deadline {
                    thread::sleep(Duration::from_millis(2));
                    self.poll_sink_stop();
                }
                let _ = self.sink.pause();
                self.sink_running = false;
                return false;
            }
        }
        true
    }

    /// Replies to a blocking transport command, or settles a non-blocking one: its error goes
    /// to `last_error`, and the snapshot stops reporting its intended state.
    fn finish_transport(&mut self, reply: Option<TransportReply>, res: Result<(), AudioError>) {
        match reply {
            Some(reply) => {
                let _ = reply.send(res);
            }
            None => {
                if let Err(err) = res {
                    self.set_error(Some(err.to_string()));
                }
                // After the real state is published, so readers never see a stale one.
                self.intent.pending.fetch_sub(1, Ordering::AcqRel);
            }
        }
    }

    fn set_eof_reached(&mut self, value: bool) {
        self.eof_reached = value;
        self.eof_atomic.store(value, Ordering::Release);
    }

    fn set_state(&mut self, next: PlaybackState) {
        self.state = next;
        self.publish_state();
    }

    /// Publishes the transport state seen by [`AudioEngine::snapshot`]. While a track is
    /// loading that is the intended state, so a play/pause button reflects what will happen.
    fn publish_state(&self) {
        let visible = if self.loading_id != 0 {
            if self.autoplay {
                PlaybackState::Playing
            } else {
                PlaybackState::Paused
            }
        } else {
            self.state
        };
        self.state_atomic.store(visible as u8, Ordering::Release);
    }

    /// Stops output and unloads the current track while the next one is opened off-thread.
    fn begin_load(&mut self, id: u64, autoplay: bool) {
        self.release_output();
        self.bump_epoch();
        self.decoder = None;
        self.resampler.reset(0);
        self.decoder_eof = false;
        self.set_eof_reached(false);
        self.atomics.played_source_frame.store(0, Ordering::Release);
        if let Ok(mut guard) = self.metadata.lock() {
            guard.track_info = None;
            guard.last_error = None;
        }
        self.loading_id = id;
        self.autoplay = autoplay;
        self.loading_atomic.store(true, Ordering::Release);
        self.set_state(PlaybackState::Stopped);
    }

    /// Installs the decoder opened for load `id`, unless a newer load has superseded it.
    fn finish_load(
        &mut self,
        id: u64,
        result: Result<Box<AudioDecoder>, AudioError>,
    ) -> Result<TrackAudioInfo, AudioError> {
        if id != self.loading_id {
            return Err(AudioError::Superseded);
        }

        // `loading_id` stays set until the end so the published state keeps showing the
        // intended one instead of flickering through `Stopped` before playback starts.
        let error = result.as_ref().err().map(|err| err.to_string());
        let res = self.load_decoder(result.map(|decoder| *decoder));
        if res.is_ok() && self.autoplay {
            if let Err(err) = self.start_playback() {
                self.set_error(Some(err.to_string()));
            }
        }
        self.cancel_pending_load();

        // Written last: a snapshot that sees this id also sees the final state and track info.
        if let Ok(mut guard) = self.metadata.lock() {
            guard.completed_load_id = id;
            guard.completed_load_error = error;
        }
        res
    }

    fn cancel_pending_load(&mut self) {
        self.loading_id = 0;
        self.autoplay = false;
        self.loading_atomic.store(false, Ordering::Release);
        self.publish_state();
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
    }

    /// Stops feeding the output. The callback fades out whatever is playing, and the device
    /// is stopped once it reports silence (see [`Self::poll_sink_stop`]): stopping it right
    /// away would cut the waveform off mid-cycle, which is heard as a click.
    fn release_output(&mut self) {
        self.atomics.playing.store(false, Ordering::Release);
        if self.sink_running {
            let request = self.atomics.idle_request.fetch_add(1, Ordering::AcqRel) + 1;
            self.pending_sink_stop = Some((request, Instant::now() + OUTPUT_STOP_TIMEOUT));
        }
    }

    /// Starts the output device if needed and cancels a pending stop.
    fn ensure_output_running(&mut self) -> Result<(), AudioError> {
        self.pending_sink_stop = None;
        if !self.sink_running {
            self.sink.play()?;
            self.sink_running = true;
        }
        Ok(())
    }

    /// Stops the device once the callback has rendered enough silence after a fade-out.
    fn poll_sink_stop(&mut self) {
        let Some((request, deadline)) = self.pending_sink_stop else {
            return;
        };
        if self.atomics.silent_ack.load(Ordering::Acquire) >= request || Instant::now() >= deadline
        {
            let _ = self.sink.pause();
            self.sink_running = false;
            self.pending_sink_stop = None;
        }
    }

    fn load_decoder(
        &mut self,
        result: Result<AudioDecoder, AudioError>,
    ) -> Result<TrackAudioInfo, AudioError> {
        self.release_output();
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
        self.ensure_output_running()?;
        // The callback fades in from silence.
        self.atomics.playing.store(true, Ordering::Release);
        self.set_state(PlaybackState::Playing);
        self.set_error(None);
        Ok(())
    }

    fn pause_playback(&mut self) -> Result<(), AudioError> {
        if self.state != PlaybackState::Playing {
            return Ok(());
        }
        self.release_output();
        self.set_state(PlaybackState::Paused);
        Ok(())
    }

    fn stop_playback(&mut self) -> Result<(), AudioError> {
        self.release_output();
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
            self.release_output();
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
