use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use serde::Serialize;
use uuid::Uuid;

use crate::artwork_colors::extract_artwork_accents;
use crate::audio::{
    extract_waveform_peaks_cancellable, profile_frequency_response_db, AudioEngine, AudioError,
    PlaybackSnapshot, PlaybackState, TrackAudioInfo, DEFAULT_WAVEFORM_BINS, MAX_PLAYBACK_SPEED,
    MIN_PLAYBACK_SPEED,
};
use crate::background::{CancelToken, Job, LatestJobWorker};
use crate::eq::{
    EqProfile, EqProfileBank, EQ_MAX_GAIN_DB, EQ_MIN_GAIN_DB, TEN_BAND_FREQUENCIES_HZ,
};
use crate::library::storage::{
    DEFAULT_BLUR_STRENGTH, DEFAULT_GLOW_HOVER_STRENGTH, DEFAULT_GLOW_STRENGTH,
};
use crate::library::{
    extract_track_metadata, AppSettings, ArtworkCache, IndexedTrack, LibraryService, StoragePaths,
};
use crate::media_controls::{
    MediaCapabilities, MediaControlEvent, MediaControlsBackend, MediaMetadata, MediaPlaybackState,
    MediaPlaybackStatus, MediaSessionCoordinator, NoopMediaControlsBackend,
};
use crate::playlist::Playlist;
use crate::queue::{PlaybackQueue, QueueSection, RepeatMode, ShuffleMode};
use crate::search::{SearchFilter, SearchIndex};
use crate::theme::ThemeMode;
use crate::track::Track;

pub const SEARCH_MAX_SONGS_PAYLOAD: usize = 250;
pub const QUEUE_UPCOMING_PREVIEW_LIMIT: usize = 30;
const EQ_CURVE_POINTS: usize = 64;
const EQ_CURVE_SAMPLE_RATE: f64 = 48_000.0;
/// How long the output may go without rendering while playing before it is rebuilt.
const OUTPUT_STALL_TIMEOUT: Duration = Duration::from_millis(1500);
/// Rebuilds of a stalled output tried in a row before playback is paused with an error.
const MAX_STALL_RECOVERIES: u32 = 2;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SongDto {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_secs: u64,
    pub format: String,
    pub lossless: bool,
    pub absolute_path: String,
    pub artwork_url: String,
    #[serde(skip)]
    pub artwork_path: Option<PathBuf>,
    pub track_number: Option<u32>,
    pub year: Option<u32>,
}

impl SongDto {
    pub fn from_indexed(entry: &IndexedTrack) -> Self {
        Self {
            id: entry.track.id.to_string(),
            title: entry.track.title.clone(),
            artist: entry.track.artist.clone(),
            album: entry.track.album.clone(),
            duration_secs: entry.track.duration_secs,
            format: format!("{:?}", entry.track.format).to_uppercase(),
            lossless: entry.track.format.is_lossless(),
            absolute_path: entry.absolute_path.to_string_lossy().into_owned(),
            artwork_url: entry
                .artwork_path
                .as_deref()
                .map(path_to_file_url)
                .unwrap_or_default(),
            artwork_path: entry.artwork_path.clone(),
            track_number: entry.track.track_number,
            year: entry.track.year,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AlbumDto {
    pub album: String,
    pub artist: String,
    pub track_count: usize,
    pub total_duration_secs: u64,
    pub year: Option<u32>,
    pub artwork_url: String,
    #[serde(skip)]
    pub artwork_path: Option<PathBuf>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ArtistDto {
    pub artist: String,
    pub album_count: usize,
    pub track_count: usize,
    pub total_duration_secs: u64,
    pub artwork_url: String,
    #[serde(skip)]
    pub artwork_path: Option<PathBuf>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PlaylistSummaryDto {
    pub id: String,
    pub name: String,
    pub track_count: usize,
    pub total_duration_secs: u64,
    pub missing_count: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PlaylistTrackDto {
    pub index: usize,
    pub id: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_secs: u64,
    pub format: String,
    pub lossless: bool,
    pub absolute_path: String,
    pub relative_path: String,
    pub artwork_url: String,
    #[serde(skip)]
    pub artwork_path: Option<PathBuf>,
    pub missing: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct QueueStateDto {
    pub current: Option<SongDto>,
    pub previous: Option<SongDto>,
    pub up_next: Vec<SongDto>,
    pub upcoming: Vec<SongDto>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchResponseDto {
    pub elapsed_ms: f64,
    pub total_songs: usize,
    pub songs: Vec<SongDto>,
    pub playlists: Vec<PlaylistSummaryDto>,
    pub artists: Vec<ArtistDto>,
    pub albums: Vec<AlbumDto>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EqProfileDto {
    pub name: String,
    pub built_in: bool,
    pub preamp_db: f32,
    pub gains: [f32; 10],
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EqStateDto {
    pub active_name: String,
    pub built_in: bool,
    pub modified: bool,
    pub bypassed: bool,
    pub preamp_db: f32,
    pub frequencies: [f32; 10],
    pub gains: [f32; 10],
    pub curve_db: Vec<f32>,
}

/// Complete observable UI state owned by [`AppController`].
#[derive(Debug, Clone, PartialEq)]
pub struct AppState {
    pub playing: bool,
    pub playback_state: PlaybackState,
    pub has_track: bool,
    pub current_track_id: String,
    pub current_title: String,
    pub current_artist: String,
    pub current_album: String,
    pub current_file_path: String,
    pub current_format: String,
    pub current_artwork_path: Option<PathBuf>,
    pub current_artwork_url: String,
    pub artwork_accent: String,
    pub artwork_accent_alt: String,
    pub sample_rate: u32,
    pub channels: u16,
    pub position_secs: f64,
    pub duration_secs: f64,
    pub volume: f64,
    pub playback_speed: f64,
    pub active_eq_preset: String,
    pub eq_bypassed: bool,
    pub eq_preamp_db: f64,
    pub eq_active_built_in: bool,
    pub eq_modified: bool,
    pub eq_limiter_reduction_db: f64,
    pub eq_revision: u64,
    pub shuffle_mode: ShuffleMode,
    pub repeat_mode: RepeatMode,
    pub can_go_previous: bool,
    pub can_go_next: bool,
    pub queue_count: usize,
    pub queue_revision: u64,
    pub playlists_revision: u64,
    pub error_message: String,
    pub library_scanning: bool,
    pub library_scan_processed: usize,
    pub library_scan_total: usize,
    pub library_track_count: usize,
    pub library_album_count: usize,
    pub library_artist_count: usize,
    pub library_revision: u64,
    pub theme_mode: ThemeMode,
    pub blur_strength: f64,
    pub glow_strength: f64,
    pub glow_hover_strength: f64,
    pub waveform_revision: u64,
    pub waveform_loading: bool,
    /// `true` while the current track's file is still being opened (e.g. downloaded from iCloud).
    pub track_loading: bool,
    pub media_backend_name: String,
}

/// Side-effect signals reported by [`AppController::sync_state`].
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct SyncOutcome {
    pub raise_window_requested: bool,
}

struct PendingWaveform {
    generation: u64,
    peaks: Option<Vec<f32>>,
}

/// High-resolution cover art finished off-thread for the track that requested it.
struct PendingArtwork {
    generation: u64,
    path: PathBuf,
    url: String,
}

/// A track whose file the audio engine is still opening.
///
/// Opening can take seconds (an iCloud Drive file that is not downloaded is fetched in full),
/// so the UI switches to the track immediately and the rest is filled in by `sync_state`.
struct PendingLoad {
    request_id: u64,
    path: PathBuf,
    /// The track is in the library, so title/artist/album already came from its index entry.
    from_library: bool,
    artwork_url: String,
    /// Library thumbnail whose high-res version still has to be extracted from the file.
    large_artwork_source: Option<PathBuf>,
    /// Set when the same track is reopened on a rebuilt audio output: where to continue.
    restore: Option<RestorePoint>,
}

#[derive(Clone, Copy)]
struct RestorePoint {
    position_secs: f64,
    resume: bool,
}

type OutputOpener = Box<dyn Fn() -> Result<AudioEngine, AudioError> + Send>;

/// Watches the output callback while playing, to notice a device that stopped pulling audio.
struct OutputWatch {
    render_count: u64,
    since: Instant,
    recoveries: u32,
}

/// Toolkit-independent application controller coordinating audio playback, library indexing,
/// playlists, queue/shuffle/repeat, instant search, 10-band EQ, theme settings, off-thread
/// waveform & high-res artwork jobs, and OS media controls.
pub struct AppController {
    state: AppState,
    waveform_generation: u64,
    waveform_peaks: Vec<f32>,
    pending_waveform: Arc<Mutex<Option<PendingWaveform>>>,
    artwork_generation: u64,
    pending_artwork: Arc<Mutex<Option<PendingArtwork>>>,
    /// Thumbnail hashes whose high-res cover could not be extracted, so they are not retried.
    neighbor_artwork_failed: Arc<Mutex<HashSet<String>>>,
    /// Set by a finished neighbour prefetch so the next tick republishes the queue.
    neighbor_artwork_ready: Arc<AtomicBool>,
    waveform_worker: LatestJobWorker,
    artwork_worker: LatestJobWorker,
    neighbor_artwork_worker: LatestJobWorker,
    pending_load: Option<PendingLoad>,
    media_session: MediaSessionCoordinator,
    eq_bank: EqProfileBank,
    current_eq_preamp: f32,
    current_eq_gains: [f32; 10],
    queue: PlaybackQueue,
    search_index: Mutex<SearchIndex>,
    engine: Option<AudioEngine>,
    /// Opens a new engine on the system output (`AudioEngine::new`), used to retry a failed
    /// open and to rebuild a dead output. `None` for injected engines such as headless sinks.
    open_output: Option<OutputOpener>,
    output_watch: OutputWatch,
    library: Option<LibraryService>,
    last_library_revision: u64,
    last_playlists_revision: u64,
    eof_handled: bool,
}

// Compile-time guarantee that `AppController` can be wrapped in `Mutex` for UniFFI/mobile bindings.
const _: fn() = || {
    fn assert_send<T: Send>() {}
    assert_send::<AppController>();
};

impl AppController {
    /// Creates a new controller backed by the system's default audio output (`cpal`) and the
    /// supplied storage paths and OS media controls backend.
    pub fn new(
        storage_paths: Option<StoragePaths>,
        media_backend: Box<dyn MediaControlsBackend>,
    ) -> Self {
        let mut engine_err = None;
        let engine = match AudioEngine::new() {
            Ok(eng) => Some(eng),
            Err(err) => {
                engine_err = Some(format!("Audio output unavailable: {err}"));
                None
            }
        };
        let opener: OutputOpener = Box::new(AudioEngine::new);
        Self::build(storage_paths, engine, engine_err, Some(opener), media_backend)
    }

    /// Creates a controller with a custom audio engine (such as a headless sink for tests)
    /// and a no-op or custom OS media backend.
    pub fn with_components(
        storage_paths: Option<StoragePaths>,
        engine: Option<AudioEngine>,
        media_backend: Box<dyn MediaControlsBackend>,
    ) -> Self {
        Self::build(storage_paths, engine, None, None, media_backend)
    }

    /// Creates a controller using default system storage paths and a no-op OS media backend.
    pub fn new_default() -> Self {
        Self::new(
            StoragePaths::default_system().ok(),
            Box::new(NoopMediaControlsBackend),
        )
    }

    /// Creates a controller storing its SQLite database, playlists, settings, and artwork cache
    /// inside `data_dir` (ideal for iOS Application Support and Android `filesDir`).
    pub fn new_in_dir(
        data_dir: impl AsRef<Path>,
        media_backend: Box<dyn MediaControlsBackend>,
    ) -> Self {
        Self::new(Some(StoragePaths::in_dir(data_dir)), media_backend)
    }

    fn build(
        storage_paths: Option<StoragePaths>,
        engine: Option<AudioEngine>,
        engine_err: Option<String>,
        open_output: Option<OutputOpener>,
        media_backend: Box<dyn MediaControlsBackend>,
    ) -> Self {
        let mut errors = Vec::new();

        let library = match storage_paths {
            Some(paths) => match LibraryService::open(paths) {
                Ok(svc) => Some(svc),
                Err(err) => {
                    errors.push(format!("Library storage unavailable: {err}"));
                    None
                }
            },
            None => None,
        };

        if let Some(err) = engine_err {
            errors.push(err);
        }

        let restored: AppSettings = library
            .as_ref()
            .map(|svc| svc.settings())
            .unwrap_or_default();

        let eq_bank = EqProfileBank::from_custom(restored.custom_eq_profiles.clone());
        let active_profile = eq_bank
            .get(&restored.active_eq_preset)
            .unwrap_or_else(|| EqProfile::built_in_by_name("Flat").expect("Flat preset"));
        let active_eq_name = active_profile.name.clone();
        let eq_active_built_in = active_profile.built_in;
        let current_eq_preamp = active_profile.preamp_db;
        let current_eq_gains = active_profile.ten_band_gains();
        let eq_bypassed = restored.eq_bypassed;

        let initial_volume = if restored.volume.is_finite() {
            f64::from(restored.volume).clamp(0.0, 1.0)
        } else {
            1.0
        };
        let initial_speed = if restored.playback_speed.is_finite() {
            restored
                .playback_speed
                .clamp(MIN_PLAYBACK_SPEED, MAX_PLAYBACK_SPEED)
        } else {
            1.0
        };
        let shuffle_mode = restored.shuffle_mode;
        let repeat_mode = restored.repeat_mode;
        let theme_mode = restored.theme_mode;
        let blur_strength = if restored.blur_strength.is_finite() {
            restored.blur_strength.clamp(0.0, 1.0)
        } else {
            DEFAULT_BLUR_STRENGTH
        };
        let glow_strength = if restored.glow_strength.is_finite() {
            restored.glow_strength.clamp(0.0, 1.0)
        } else {
            DEFAULT_GLOW_STRENGTH
        };
        let glow_hover_strength = if restored.glow_hover_strength.is_finite() {
            restored.glow_hover_strength.clamp(0.0, 1.0)
        } else {
            DEFAULT_GLOW_HOVER_STRENGTH
        };

        let mut queue = PlaybackQueue::new();
        queue.set_shuffle(shuffle_mode);
        queue.set_repeat(repeat_mode);

        let media_session = MediaSessionCoordinator::new(media_backend);
        let media_backend_name = media_session.backend_name().to_string();

        if let Some(eng) = engine.as_ref() {
            eng.set_volume(initial_volume as f32);
            eng.set_playback_speed(initial_speed);
            eng.set_eq_profile(&active_profile);
            eng.set_eq_bypass(eq_bypassed);
        }

        let (scanning, track_count, album_count, artist_count, rev, pl_rev, initial_index) =
            library
                .as_ref()
                .map(|svc| {
                    let snap = svc.snapshot();
                    let idx = SearchIndex::build(snap.revision, &snap.tracks);
                    (
                        snap.scanning,
                        snap.tracks.len(),
                        snap.albums.len(),
                        snap.artists.len(),
                        snap.revision,
                        svc.playlists_revision(),
                        idx,
                    )
                })
                .unwrap_or_else(|| (false, 0, 0, 0, 0, 0, SearchIndex::default()));

        let state = AppState {
            playing: false,
            playback_state: PlaybackState::Stopped,
            has_track: false,
            current_track_id: String::new(),
            current_title: "No Track Selected".to_string(),
            current_artist: "Add a music folder or open a file to begin".to_string(),
            current_album: String::new(),
            current_file_path: String::new(),
            current_format: String::new(),
            current_artwork_path: None,
            current_artwork_url: String::new(),
            artwork_accent: String::new(),
            artwork_accent_alt: String::new(),
            sample_rate: 0,
            channels: 0,
            position_secs: 0.0,
            duration_secs: 0.0,
            volume: initial_volume,
            playback_speed: initial_speed,
            active_eq_preset: active_eq_name,
            eq_bypassed,
            eq_preamp_db: f64::from(current_eq_preamp),
            eq_active_built_in,
            eq_modified: false,
            eq_limiter_reduction_db: 0.0,
            eq_revision: 1,
            shuffle_mode,
            repeat_mode,
            can_go_previous: false,
            can_go_next: false,
            queue_count: 0,
            queue_revision: 1,
            playlists_revision: pl_rev,
            error_message: errors.join(" | "),
            library_scanning: scanning,
            library_scan_processed: 0,
            library_scan_total: 0,
            library_track_count: track_count,
            library_album_count: album_count,
            library_artist_count: artist_count,
            library_revision: rev,
            theme_mode,
            blur_strength,
            glow_strength,
            glow_hover_strength,
            waveform_revision: 1,
            waveform_loading: false,
            track_loading: false,
            media_backend_name,
        };

        Self {
            state,
            waveform_generation: 0,
            waveform_peaks: Vec::new(),
            pending_waveform: Arc::new(Mutex::new(None)),
            artwork_generation: 0,
            pending_artwork: Arc::new(Mutex::new(None)),
            neighbor_artwork_failed: Arc::new(Mutex::new(HashSet::new())),
            neighbor_artwork_ready: Arc::new(AtomicBool::new(false)),
            waveform_worker: LatestJobWorker::new("music-waveform-worker"),
            artwork_worker: LatestJobWorker::new("music-artwork-worker"),
            neighbor_artwork_worker: LatestJobWorker::new("music-artwork-prefetch"),
            pending_load: None,
            media_session,
            eq_bank,
            current_eq_preamp,
            current_eq_gains,
            queue,
            search_index: Mutex::new(initial_index),
            engine,
            open_output,
            output_watch: OutputWatch {
                render_count: 0,
                since: Instant::now(),
                recoveries: 0,
            },
            library,
            last_library_revision: rev,
            last_playlists_revision: pl_rev,
            eof_handled: false,
        }
    }

    pub fn state(&self) -> &AppState {
        &self.state
    }

    pub fn state_snapshot(&self) -> AppState {
        self.state.clone()
    }

    pub fn has_library(&self) -> bool {
        self.library.is_some()
    }

    pub fn eq_bank(&self) -> &EqProfileBank {
        &self.eq_bank
    }

    pub fn waveform_peaks(&self) -> &[f32] {
        &self.waveform_peaks
    }

    // -------------------------------------------------------------------------
    // Playback & Transport
    // -------------------------------------------------------------------------

    pub fn open_file(&mut self, path_or_url: &str) -> bool {
        let path = normalize_local_path(path_or_url);
        if path.as_os_str().is_empty() {
            self.state.error_message = "No audio file path provided.".to_string();
            return false;
        }

        let matched_id = self.library.as_ref().and_then(|svc| {
            let snap = svc.snapshot();
            let canonical = std::fs::canonicalize(&path).unwrap_or_else(|_| path.clone());
            snap.tracks
                .iter()
                .find(|t| t.absolute_path == path || t.absolute_path == canonical)
                .map(|t| t.track.id)
        });

        let ok = self.load_and_play_path(&path, matched_id);
        if ok {
            if let Some(id) = matched_id {
                self.queue.set_current_track(id);
            }
            self.notify_queue_changed();
        }
        ok
    }

    pub fn play_library_track(&mut self, absolute_path: &str) -> bool {
        let path = normalize_local_path(absolute_path);
        let Some(tracks) = self.library.as_ref().map(|svc| svc.snapshot().tracks) else {
            return self.open_file(absolute_path);
        };
        let canonical = std::fs::canonicalize(&path).unwrap_or_else(|_| path.clone());
        if let Some(idx) = tracks
            .iter()
            .position(|t| t.absolute_path == path || t.absolute_path == canonical)
        {
            let ids: Vec<Uuid> = tracks.iter().map(|t| t.track.id).collect();
            let target = &tracks[idx];
            self.queue.set_source_tracks_at(ids, idx);
            let ok = self.load_and_play_path(&target.absolute_path, Some(target.track.id));
            self.notify_queue_changed();
            return ok;
        }
        self.open_file(absolute_path)
    }

    pub fn play_track_list(&mut self, track_ids: &[Uuid], start_index: usize) -> bool {
        if track_ids.is_empty() {
            return false;
        }
        let start = start_index.min(track_ids.len() - 1);
        self.queue.set_source_tracks_at(track_ids.to_vec(), start);
        let ok = match self.queue.current() {
            Some(id) => self.play_track_by_id(id),
            None => false,
        };
        self.notify_queue_changed();
        ok
    }

    pub fn play_playlist(
        &mut self,
        playlist_id: Uuid,
        start_index: Option<usize>,
        shuffled: bool,
    ) -> bool {
        let Some(svc) = self.library.as_ref() else {
            return false;
        };
        let playlists = svc.playlists();
        let Some(playlist) = playlists.iter().find(|p| p.id == playlist_id) else {
            return false;
        };
        let snap = svc.snapshot();
        let resolved = playlist.resolve_tracks(&snap.tracks);

        // Map original playlist index to compacted resolved-track index.
        let mut resolved_ids = Vec::new();
        let mut mapped_start = 0usize;
        let requested_idx = start_index.unwrap_or(0);
        for (orig_idx, maybe_track) in resolved.into_iter().enumerate() {
            if let Some(entry) = maybe_track {
                if orig_idx == requested_idx {
                    mapped_start = resolved_ids.len();
                }
                resolved_ids.push(entry.track.id);
            }
        }
        if resolved_ids.is_empty() {
            self.state.error_message =
                "This playlist has no playable tracks in the library.".to_string();
            return false;
        }

        if shuffled && self.queue.shuffle() == ShuffleMode::Off {
            self.queue.set_shuffle(ShuffleMode::Smart);
            self.state.shuffle_mode = ShuffleMode::Smart;
            self.persist_current_settings();
        }

        self.queue
            .set_source_tracks_at(resolved_ids, mapped_start);

        let domain_tracks: Vec<Track> = snap.tracks.into_iter().map(|t| t.track).collect();
        let target_id = if shuffled && start_index.is_none() {
            self.queue
                .skip_next(&domain_tracks)
                .or_else(|| self.queue.current())
        } else {
            self.queue.current()
        };

        let ok = match target_id {
            Some(id) => self.play_track_by_id(id),
            None => false,
        };
        self.notify_queue_changed();
        ok
    }

    pub fn play(&mut self) {
        self.eof_handled = false;
        if let Some(restore) = self.pending_restore_mut() {
            restore.resume = true;
            self.sync_state();
            return;
        }
        match self.prepare_output(true) {
            Ok(false) => {}
            // The track is being reopened on the new output and resumes once it is ready.
            Ok(true) => {
                self.sync_state();
                return;
            }
            Err(msg) => {
                self.state.error_message = msg;
                self.sync_state();
                return;
            }
        }
        let result = match self.engine.as_ref() {
            Some(engine) => engine.play_nonblocking().map_err(|e| e.to_string()),
            None => Err("Audio output engine is not initialized.".to_string()),
        };
        match result {
            Ok(()) => self.state.error_message.clear(),
            Err(msg) => self.state.error_message = msg,
        }
        self.sync_state();
    }

    // Transport calls don't wait for the audio device to start or stop (tens of milliseconds
    // in CoreAudio); the engine reports the new state at once and any error via `sync_state`.
    pub fn pause(&mut self) {
        if let Some(restore) = self.pending_restore_mut() {
            restore.resume = false;
        }
        if let Some(engine) = self.engine.as_ref() {
            if let Err(err) = engine.pause_nonblocking() {
                self.state.error_message = err.to_string();
            }
        }
        self.sync_state();
    }

    pub fn stop(&mut self) {
        self.eof_handled = false;
        if let Some(engine) = self.engine.as_ref() {
            if let Err(err) = engine.stop_nonblocking() {
                self.state.error_message = err.to_string();
            }
        }
        self.sync_state();
    }

    pub fn toggle_playback(&mut self) {
        if !self.state.has_track {
            return;
        }
        if let Some(restore) = self.pending_restore_mut() {
            restore.resume = !restore.resume;
            self.sync_state();
            return;
        }
        let is_playing = self
            .engine
            .as_ref()
            .is_some_and(|engine| engine.state() == PlaybackState::Playing);
        if !is_playing {
            self.play();
            return;
        }
        self.eof_handled = false;
        let result = match self.engine.as_ref() {
            Some(engine) => engine
                .toggle_play_pause_nonblocking()
                .map(|_| ())
                .map_err(|e| e.to_string()),
            None => Err("Audio output engine is not initialized.".to_string()),
        };
        match result {
            Ok(()) => self.state.error_message.clear(),
            Err(msg) => self.state.error_message = msg,
        }
        self.sync_state();
    }

    pub fn next_track(&mut self) -> bool {
        let domain_tracks = self.domain_tracks();
        let next_id = self.queue.skip_next(&domain_tracks);
        let ok = match next_id {
            Some(id) => self.play_track_by_id(id),
            None => {
                self.stop();
                false
            }
        };
        self.notify_queue_changed();
        ok
    }

    pub fn previous_track(&mut self) -> bool {
        // Standard player UX: if more than 3 seconds into the track, restart from 0:00.
        if self.state.has_track && self.state.position_secs > 3.0 {
            self.seek_to(0.0);
            return true;
        }

        if self.queue.peek_previous().is_some() {
            return self.skip_to_previous_track();
        }
        if self.state.has_track {
            self.seek_to(0.0);
            return true;
        }
        false
    }

    /// Goes to the previous track in history, never restarting the current one.
    pub fn skip_to_previous_track(&mut self) -> bool {
        let prev_id = self.queue.previous();
        let ok = match prev_id {
            Some(id) => self.play_track_by_id(id),
            None => false,
        };
        self.notify_queue_changed();
        ok
    }

    pub fn seek_to(&mut self, position_secs: f64) {
        // Nothing to seek in until the engine has opened the track's file.
        if !self.state.has_track || self.pending_load.is_some() {
            return;
        }
        self.eof_handled = false;
        let result = match self.engine.as_ref() {
            Some(engine) => engine.seek(position_secs).map_err(|e| e.to_string()),
            None => Err("Audio output engine is not initialized.".to_string()),
        };
        match result {
            Ok(resolved) => {
                self.state.position_secs = resolved;
                self.state.error_message.clear();
            }
            Err(msg) => {
                self.state.error_message = msg;
            }
        }
        self.sync_state();
        self.sync_os_media_controls(true);
    }

    pub fn seek_relative(&mut self, delta_secs: f64) {
        if !self.state.has_track || !delta_secs.is_finite() {
            return;
        }
        let duration = self.state.duration_secs;
        let target = if duration > 0.0 {
            (self.state.position_secs + delta_secs).clamp(0.0, duration)
        } else {
            (self.state.position_secs + delta_secs).max(0.0)
        };
        self.seek_to(target);
    }

    pub fn apply_volume(&mut self, volume: f64) {
        let clamped = if volume.is_finite() {
            volume.clamp(0.0, 1.0)
        } else {
            1.0
        };
        if let Some(engine) = self.engine.as_ref() {
            engine.set_volume(clamped as f32);
        }
        if (self.state.volume - clamped).abs() > 1e-4 {
            self.state.volume = clamped;
            self.persist_current_settings();
        }
    }

    pub fn adjust_volume(&mut self, delta: f64) {
        if !delta.is_finite() {
            return;
        }
        let target = (self.state.volume + delta).clamp(0.0, 1.0);
        self.apply_volume(target);
    }

    pub fn apply_playback_speed(&mut self, speed: f64) {
        let clamped = if speed.is_finite() {
            speed.clamp(MIN_PLAYBACK_SPEED, MAX_PLAYBACK_SPEED)
        } else {
            1.0
        };
        if let Some(engine) = self.engine.as_ref() {
            engine.set_playback_speed(clamped);
        }
        if (self.state.playback_speed - clamped).abs() > 1e-4 {
            self.state.playback_speed = clamped;
            self.persist_current_settings();
        }
    }

    pub fn clear_error(&mut self) {
        self.state.error_message.clear();
    }

    pub fn set_error_message(&mut self, msg: impl Into<String>) {
        self.state.error_message = msg.into();
    }

    /// Dispatches a single OS/remote media-control event into the controller.
    /// Returns `true` if the host UI should raise/focus its window.
    pub fn dispatch_media_event(&mut self, event: MediaControlEvent) -> bool {
        match event {
            MediaControlEvent::Play => self.play(),
            MediaControlEvent::Pause => self.pause(),
            MediaControlEvent::TogglePlayPause => self.toggle_playback(),
            MediaControlEvent::Stop => self.stop(),
            MediaControlEvent::Next => {
                let _ = self.next_track();
            }
            MediaControlEvent::Previous => {
                let _ = self.previous_track();
            }
            MediaControlEvent::SeekRelative(delta) => self.seek_relative(delta),
            MediaControlEvent::SetPosition(pos) => self.seek_to(pos),
            MediaControlEvent::SetVolume(vol) => self.apply_volume(vol),
            MediaControlEvent::RaiseWindow => return true,
            MediaControlEvent::Quit => self.stop(),
        }
        false
    }

    /// Polls audio playback state, off-thread waveform/artwork jobs, library scan progress,
    /// and OS media control events. Safe to invoke at UI frame/timer cadence (~50–100 ms).
    pub fn sync_state(&mut self) -> SyncOutcome {
        let mut should_auto_advance = false;

        self.watch_output();

        if let Some(mut snapshot) = self.engine.as_ref().map(|e| e.snapshot()) {
            let load_finished = self
                .pending_load
                .as_ref()
                .is_some_and(|load| load.request_id == snapshot.completed_load_id);
            if load_finished {
                if let Some(load) = self.pending_load.take() {
                    self.finish_track_load(load, &snapshot);
                    // Finishing a restore seeks and may resume, which changes the transport.
                    if let Some(fresh) = self.engine.as_ref().map(|e| e.snapshot()) {
                        snapshot = fresh;
                    }
                }
            }
            let loading = self.pending_load.is_some();
            self.state.track_loading = loading;

            // A track reopened on a rebuilt output loads paused; show what it will do.
            let state = match self.pending_load.as_ref().and_then(|load| load.restore) {
                Some(restore) if restore.resume => PlaybackState::Playing,
                Some(_) => PlaybackState::Paused,
                None => snapshot.state,
            };
            self.state.playing = state == PlaybackState::Playing;
            self.state.playback_state = state;

            // While loading, keep the provisional position and library duration on screen.
            if !loading {
                if (self.state.position_secs - snapshot.position_secs).abs() > 1e-3 {
                    self.state.position_secs = snapshot.position_secs;
                }

                if (self.state.duration_secs - snapshot.duration_secs).abs() > 1e-3 {
                    self.state.duration_secs = snapshot.duration_secs;
                }
            }

            let reduction_db = if snapshot.limiter_gain < 0.999 {
                20.0 * f64::from(snapshot.limiter_gain.max(1e-4)).log10()
            } else {
                0.0
            };
            if (self.state.eq_limiter_reduction_db - reduction_db).abs() > 0.05 {
                self.state.eq_limiter_reduction_db = reduction_db;
            }

            if let Some(err) = snapshot.last_error {
                if self.state.error_message != err {
                    self.state.error_message = err;
                }
            }

            if snapshot.eof_reached && !self.eof_handled && !loading {
                should_auto_advance = true;
            }
        }

        if should_auto_advance {
            self.eof_handled = true;
            self.handle_track_finished();
        }

        // Apply completed off-thread waveform peaks if they match the active track.
        let ready_waveform = self
            .pending_waveform
            .lock()
            .ok()
            .and_then(|mut slot| slot.take());
        if let Some(done) = ready_waveform {
            if done.generation == self.waveform_generation {
                self.waveform_peaks = done.peaks.unwrap_or_default();
                self.state.waveform_loading = false;
                self.state.waveform_revision = self.state.waveform_revision.wrapping_add(1);
            }
        }

        // Swap in the high-resolution cover once it is ready, if that track is still playing.
        let ready_artwork = self
            .pending_artwork
            .lock()
            .ok()
            .and_then(|mut slot| slot.take());
        if let Some(done) = ready_artwork {
            if done.generation == self.artwork_generation {
                self.state.current_artwork_path = Some(done.path);
                self.state.current_artwork_url = done.url;
            }
        }

        // A queue neighbour's high-res cover landed: republish the queue so it gets the sharp URL.
        if self.neighbor_artwork_ready.swap(false, Ordering::AcqRel) {
            self.notify_queue_changed();
        }

        // Poll library worker atomics lock-free; only fetch snapshots when revisions change.
        let lib_poll = self.library.as_ref().map(|svc| {
            let (processed, total) = svc.scan_progress();
            (
                svc.is_scanning(),
                processed,
                total,
                svc.revision(),
                svc.playlists_revision(),
            )
        });
        if let Some((scanning, scan_processed, scan_total, rev, pl_rev)) = lib_poll {
            self.state.library_scanning = scanning;
            self.state.library_scan_processed = scan_processed;
            self.state.library_scan_total = scan_total;

            if rev != self.last_library_revision {
                let maybe_snap = self.library.as_ref().map(|svc| svc.snapshot());
                if let Some(snap) = maybe_snap {
                    if let Ok(mut idx) = self.search_index.lock() {
                        *idx = SearchIndex::build(snap.revision, &snap.tracks);
                    }
                    self.last_library_revision = snap.revision;
                    self.state.library_track_count = snap.tracks.len();
                    self.state.library_album_count = snap.albums.len();
                    self.state.library_artist_count = snap.artists.len();
                    self.state.library_revision = snap.revision;
                    if let Some(err) = snap.last_error {
                        self.state.error_message = err;
                    }
                }
            }
            if pl_rev != self.last_playlists_revision {
                self.last_playlists_revision = pl_rev;
                self.state.playlists_revision = pl_rev;
            }
        }

        // Drain inbound OS media-control commands and publish any metadata/state changes.
        let raise_window_requested = self.drain_os_media_events();
        self.sync_os_media_controls(false);

        SyncOutcome {
            raise_window_requested,
        }
    }

    fn handle_track_finished(&mut self) {
        if self.queue.repeat() == RepeatMode::One && self.state.has_track {
            self.eof_handled = false;
            if let Some(engine) = self.engine.as_ref() {
                let _ = engine.seek(0.0);
                let _ = engine.play();
            }
            self.state.position_secs = 0.0;
            return;
        }

        let domain_tracks = self.domain_tracks();
        let next_id = self.queue.advance(&domain_tracks);
        if let Some(id) = next_id {
            let _ = self.play_track_by_id(id);
        }
        self.notify_queue_changed();
    }

    // -------------------------------------------------------------------------
    // Library & Folders
    // -------------------------------------------------------------------------

    pub fn add_music_folder(&mut self, path_or_url: &str) -> bool {
        let path = normalize_local_path(path_or_url);
        if !path.is_dir() {
            self.state.error_message = "Selected folder does not exist.".to_string();
            return false;
        }
        let result = match self.library.as_ref() {
            Some(svc) => svc.add_folder_async(path).map_err(|e| e.to_string()),
            None => Err("Library service is not initialized.".to_string()),
        };
        match result {
            Ok(()) => {
                self.state.library_scanning = true;
                self.state.error_message.clear();
                true
            }
            Err(msg) => {
                self.state.error_message = msg;
                false
            }
        }
    }

    pub fn remove_music_folder(&mut self, path_or_url: &str) {
        let local = normalize_local_path(path_or_url);
        if let Some(svc) = self.library.as_ref() {
            if let Err(err) = svc.remove_folder_async(local) {
                self.state.error_message = err.to_string();
            }
        }
    }

    pub fn rescan_library(&mut self) {
        if let Some(svc) = self.library.as_ref() {
            match svc.rescan_async() {
                Ok(()) => self.state.library_scanning = true,
                Err(err) => self.state.error_message = err.to_string(),
            }
        }
    }

    pub fn watched_folders(&self) -> Vec<String> {
        self.library
            .as_ref()
            .map(|svc| {
                svc.snapshot()
                    .watched_folders
                    .into_iter()
                    .map(|p| p.to_string_lossy().into_owned())
                    .collect()
            })
            .unwrap_or_default()
    }

    pub fn library_songs(&self, artist_filter: &str, album_filter: &str) -> Vec<SongDto> {
        let artist_q = artist_filter.trim().to_lowercase();
        let album_q = album_filter.trim().to_lowercase();

        self.library
            .as_ref()
            .map(|svc| {
                svc.snapshot()
                    .tracks
                    .iter()
                    .filter(|entry| {
                        let artist_ok = artist_q.is_empty()
                            || entry.track.artist.trim().to_lowercase() == artist_q
                            || entry.track.display_album_artist().trim().to_lowercase() == artist_q;
                        let album_ok = album_q.is_empty()
                            || entry.track.album.trim().to_lowercase() == album_q;
                        artist_ok && album_ok
                    })
                    .map(SongDto::from_indexed)
                    .collect()
            })
            .unwrap_or_default()
    }

    pub fn library_albums(&self, artist_filter: &str) -> Vec<AlbumDto> {
        let artist_q = artist_filter.trim().to_lowercase();
        self.library
            .as_ref()
            .map(|svc| {
                svc.snapshot()
                    .albums
                    .into_iter()
                    .filter(|a| artist_q.is_empty() || a.artist.trim().to_lowercase() == artist_q)
                    .map(|a| {
                        let artwork_url = a
                            .artwork_path
                            .as_deref()
                            .map(path_to_file_url)
                            .unwrap_or_default();
                        AlbumDto {
                            album: a.album,
                            artist: a.artist,
                            track_count: a.track_count,
                            total_duration_secs: a.total_duration_secs,
                            year: a.year,
                            artwork_url,
                            artwork_path: a.artwork_path,
                        }
                    })
                    .collect()
            })
            .unwrap_or_default()
    }

    pub fn library_artists(&self) -> Vec<ArtistDto> {
        self.library
            .as_ref()
            .map(|svc| {
                svc.snapshot()
                    .artists
                    .into_iter()
                    .map(|a| {
                        let artwork_url = a
                            .artwork_path
                            .as_deref()
                            .map(path_to_file_url)
                            .unwrap_or_default();
                        ArtistDto {
                            artist: a.artist,
                            album_count: a.album_count,
                            track_count: a.track_count,
                            total_duration_secs: a.total_duration_secs,
                            artwork_url,
                            artwork_path: a.artwork_path,
                        }
                    })
                    .collect()
            })
            .unwrap_or_default()
    }

    // -------------------------------------------------------------------------
    // Virtual Playlists + M3U/M3U8 Import & Export
    // -------------------------------------------------------------------------

    pub fn playlists(&self) -> Vec<PlaylistSummaryDto> {
        let Some(svc) = self.library.as_ref() else {
            return Vec::new();
        };
        let snap = svc.snapshot();
        svc.playlists()
            .iter()
            .map(|pl| summarize_playlist_dto(pl, &snap.tracks))
            .collect()
    }

    pub fn playlist_tracks(&self, playlist_id: Uuid) -> Vec<PlaylistTrackDto> {
        let Some(svc) = self.library.as_ref() else {
            return Vec::new();
        };
        let playlists = svc.playlists();
        let Some(playlist) = playlists.iter().find(|p| p.id == playlist_id) else {
            return Vec::new();
        };
        let snap = svc.snapshot();
        let resolved = playlist.resolve_tracks(&snap.tracks);

        playlist
            .tracks
            .iter()
            .zip(resolved.into_iter())
            .enumerate()
            .map(|(index, (track_ref, maybe_indexed))| match maybe_indexed {
                Some(entry) => PlaylistTrackDto {
                    index,
                    id: entry.track.id.to_string(),
                    title: entry.track.title.clone(),
                    artist: entry.track.artist.clone(),
                    album: entry.track.album.clone(),
                    duration_secs: entry.track.duration_secs,
                    format: format!("{:?}", entry.track.format).to_uppercase(),
                    lossless: entry.track.format.is_lossless(),
                    absolute_path: entry.absolute_path.to_string_lossy().into_owned(),
                    relative_path: track_ref.relative_path.clone(),
                    artwork_url: entry
                        .artwork_path
                        .as_deref()
                        .map(path_to_file_url)
                        .unwrap_or_default(),
                    artwork_path: entry.artwork_path.clone(),
                    missing: false,
                },
                None => PlaylistTrackDto {
                    index,
                    id: String::new(),
                    title: if track_ref.fingerprint.normalized_title.is_empty() {
                        track_ref.relative_path.clone()
                    } else {
                        track_ref.fingerprint.normalized_title.clone()
                    },
                    artist: if track_ref.fingerprint.normalized_artist.is_empty() {
                        "Missing Track".to_string()
                    } else {
                        track_ref.fingerprint.normalized_artist.clone()
                    },
                    album: String::new(),
                    duration_secs: track_ref.fingerprint.duration_secs,
                    format: "MISSING".to_string(),
                    lossless: false,
                    absolute_path: String::new(),
                    relative_path: track_ref.relative_path.clone(),
                    artwork_url: String::new(),
                    artwork_path: None,
                    missing: true,
                },
            })
            .collect()
    }

    pub fn playlist_track_counts(&self, track_id: Uuid) -> HashMap<String, usize> {
        let Some(svc) = self.library.as_ref() else {
            return HashMap::new();
        };
        let snap = svc.snapshot();
        let mut counts = HashMap::new();
        for playlist in svc.playlists().iter() {
            let count = playlist
                .resolve_tracks(&snap.tracks)
                .into_iter()
                .flatten()
                .filter(|entry| entry.track.id == track_id)
                .count();
            if count > 0 {
                counts.insert(playlist.id.to_string(), count);
            }
        }
        counts
    }

    pub fn create_playlist(&mut self, name: &str) -> Option<Uuid> {
        let Some(svc) = self.library.as_ref() else {
            self.state.error_message = "Library service is not initialized.".to_string();
            return None;
        };
        match svc.create_playlist(name.to_string()) {
            Ok(pl) => {
                let id = pl.id;
                self.sync_playlists_revision();
                self.state.error_message.clear();
                Some(id)
            }
            Err(err) => {
                self.state.error_message = err.to_string();
                None
            }
        }
    }

    pub fn rename_playlist(&mut self, playlist_id: Uuid, new_name: &str) -> bool {
        let Some(svc) = self.library.as_ref() else {
            return false;
        };
        match svc.rename_playlist(playlist_id, new_name.to_string()) {
            Ok(changed) => {
                if changed {
                    self.sync_playlists_revision();
                }
                changed
            }
            Err(err) => {
                self.state.error_message = err.to_string();
                false
            }
        }
    }

    pub fn delete_playlist(&mut self, playlist_id: Uuid) -> bool {
        let Some(svc) = self.library.as_ref() else {
            return false;
        };
        match svc.delete_playlist(playlist_id) {
            Ok(deleted) => {
                if deleted {
                    self.sync_playlists_revision();
                }
                deleted
            }
            Err(err) => {
                self.state.error_message = err.to_string();
                false
            }
        }
    }

    pub fn add_track_to_playlist(&mut self, playlist_id: Uuid, track_id: Uuid) -> bool {
        let Some(svc) = self.library.as_ref() else {
            return false;
        };
        match svc.add_track_to_playlist(playlist_id, track_id) {
            Ok(added) => {
                if added {
                    self.sync_playlists_revision();
                }
                added
            }
            Err(err) => {
                self.state.error_message = err.to_string();
                false
            }
        }
    }

    pub fn remove_track_from_playlist(&mut self, playlist_id: Uuid, index: usize) -> bool {
        let Some(svc) = self.library.as_ref() else {
            return false;
        };
        match svc.remove_track_from_playlist(playlist_id, index) {
            Ok(removed) => {
                if removed {
                    self.sync_playlists_revision();
                }
                removed
            }
            Err(err) => {
                self.state.error_message = err.to_string();
                false
            }
        }
    }

    pub fn reorder_playlist_track(
        &mut self,
        playlist_id: Uuid,
        from_index: usize,
        to_index: usize,
    ) -> bool {
        let Some(svc) = self.library.as_ref() else {
            return false;
        };
        match svc.reorder_playlist_track(playlist_id, from_index, to_index) {
            Ok(ok) => {
                if ok {
                    self.sync_playlists_revision();
                }
                ok
            }
            Err(err) => {
                self.state.error_message = err.to_string();
                false
            }
        }
    }

    pub fn import_playlist_m3u(&mut self, path_or_url: &str) -> Option<Uuid> {
        let path = normalize_local_path(path_or_url);
        let Some(svc) = self.library.as_ref() else {
            return None;
        };
        match svc.import_playlist_m3u8(&path) {
            Ok(pl) => {
                let id = pl.id;
                self.sync_playlists_revision();
                self.state.error_message.clear();
                Some(id)
            }
            Err(err) => {
                self.state.error_message = format!("Failed to import playlist: {err}");
                None
            }
        }
    }

    pub fn export_playlist_m3u(&mut self, playlist_id: Uuid, dest_path_or_url: &str) -> bool {
        let mut dest = normalize_local_path(dest_path_or_url);
        if dest.extension().is_none() {
            dest.set_extension("m3u8");
        }
        let Some(svc) = self.library.as_ref() else {
            return false;
        };
        match svc.export_playlist_m3u8(playlist_id, &dest) {
            Ok(()) => {
                self.state.error_message.clear();
                true
            }
            Err(err) => {
                self.state.error_message = format!("Failed to export playlist: {err}");
                false
            }
        }
    }

    // -------------------------------------------------------------------------
    // Interactive Up Next Queue, Shuffle & Repeat
    // -------------------------------------------------------------------------

    pub fn play_next(&mut self, track_id: Uuid) -> bool {
        self.queue.play_next(track_id);
        self.notify_queue_changed();
        true
    }

    pub fn add_to_queue(&mut self, track_id: Uuid) -> bool {
        self.queue.add_to_queue(track_id);
        self.notify_queue_changed();
        true
    }

    pub fn remove_from_queue(&mut self, index: usize) -> bool {
        let removed = self.queue.remove_from_queue(index).is_some();
        if removed {
            self.notify_queue_changed();
        }
        removed
    }

    pub fn reorder_queue(&mut self, from_index: usize, to_index: usize) -> bool {
        let ok = self.queue.reorder_queue(from_index, to_index);
        if ok {
            self.notify_queue_changed();
        }
        ok
    }

    pub fn move_queue_item(
        &mut self,
        from_section: QueueSection,
        from_index: usize,
        to_section: QueueSection,
        to_index: usize,
    ) -> bool {
        let domain_tracks = self.domain_tracks();
        let moved = self
            .queue
            .move_item(&domain_tracks, from_section, from_index, to_section, to_index);
        if moved {
            self.notify_queue_changed();
        }
        moved
    }

    pub fn clear_queue(&mut self) {
        self.queue.clear_queue();
        self.notify_queue_changed();
    }

    pub fn play_queue_index(&mut self, index: usize) -> bool {
        let jumped = self.queue.jump_to_queue_index(index);
        let ok = match jumped {
            Some(id) => self.play_track_by_id(id),
            None => false,
        };
        self.notify_queue_changed();
        ok
    }

    pub fn queue_state(&mut self) -> QueueStateDto {
        let tracks = self
            .library
            .as_ref()
            .map(|svc| svc.snapshot().tracks)
            .unwrap_or_default();
        let by_id: HashMap<Uuid, &IndexedTrack> =
            tracks.iter().map(|entry| (entry.track.id, entry)).collect();
        let domain_tracks: Vec<Track> = tracks.iter().map(|t| t.track.clone()).collect();

        let current = self
            .queue
            .current()
            .and_then(|id| by_id.get(&id))
            .map(|entry| SongDto::from_indexed(entry));

        let up_next: Vec<SongDto> = self
            .queue
            .up_next()
            .iter()
            .filter_map(|id| by_id.get(id))
            .map(|entry| SongDto::from_indexed(entry))
            .collect();

        let upcoming_ids = self
            .queue
            .preview_upcoming(&domain_tracks, QUEUE_UPCOMING_PREVIEW_LIMIT);
        let upcoming: Vec<SongDto> = upcoming_ids
            .iter()
            .filter_map(|id| by_id.get(id))
            .map(|entry| SongDto::from_indexed(entry))
            .collect();

        let mut previous = self
            .queue
            .peek_previous()
            .and_then(|id| by_id.get(&id))
            .map(|entry| SongDto::from_indexed(entry));

        // The covers either side of the current one slide in full size in the full-screen
        // player's carousel, so they get the high-res artwork rather than the 256 px thumbnail.
        let mut up_next = up_next;
        let mut upcoming = upcoming;
        let next = if up_next.is_empty() {
            upcoming.first_mut()
        } else {
            up_next.first_mut()
        };
        let mut prefetch_jobs = Vec::new();
        for dto in [previous.as_mut(), next].into_iter().flatten() {
            prefetch_jobs.extend(self.upgrade_to_large_artwork(dto));
        }
        // Reading a neighbour's cover reads its audio file, which for iCloud Drive files means
        // downloading it. Wait until the current track has loaded so that download goes first;
        // `finish_track_load` republishes the queue, which brings the UI back here.
        if self.pending_load.is_none() {
            self.neighbor_artwork_worker.replace(prefetch_jobs);
        }

        QueueStateDto {
            current,
            previous,
            up_next,
            upcoming,
        }
    }

    pub fn cycle_shuffle_mode(&mut self) {
        let next_mode = match self.queue.shuffle() {
            ShuffleMode::Off => ShuffleMode::Random,
            ShuffleMode::Random => ShuffleMode::Smart,
            ShuffleMode::Smart => ShuffleMode::Off,
        };
        self.set_shuffle_mode(next_mode);
    }

    pub fn set_shuffle_mode(&mut self, mode: ShuffleMode) {
        self.queue.set_shuffle(mode);
        self.state.shuffle_mode = mode;
        self.notify_queue_changed();
        self.persist_current_settings();
    }

    pub fn cycle_repeat_mode(&mut self) {
        let next_mode = match self.queue.repeat() {
            RepeatMode::Off => RepeatMode::All,
            RepeatMode::All => RepeatMode::One,
            RepeatMode::One => RepeatMode::Off,
        };
        self.set_repeat_mode(next_mode);
    }

    pub fn set_repeat_mode(&mut self, mode: RepeatMode) {
        self.queue.set_repeat(mode);
        self.state.repeat_mode = mode;
        self.notify_queue_changed();
        self.persist_current_settings();
    }

    // -------------------------------------------------------------------------
    // Instant Search
    // -------------------------------------------------------------------------

    pub fn search_library(
        &self,
        query: &str,
        lossless_only: bool,
        min_duration_secs: Option<u64>,
        max_duration_secs: Option<u64>,
    ) -> SearchResponseDto {
        let Some(svc) = self.library.as_ref() else {
            return SearchResponseDto {
                elapsed_ms: 0.0,
                total_songs: 0,
                songs: Vec::new(),
                playlists: Vec::new(),
                artists: Vec::new(),
                albums: Vec::new(),
            };
        };

        let snap = svc.snapshot();
        let playlists = svc.playlists();
        let filter = SearchFilter {
            lossless_only,
            min_duration_secs,
            max_duration_secs,
        };

        let (indexed_res, elapsed_ms) = {
            let mut idx = self.search_index.lock().expect("search index lock");
            if idx.revision() != snap.revision || idx.len() != snap.tracks.len() {
                *idx = SearchIndex::build(snap.revision, &snap.tracks);
            }
            let started = Instant::now();
            let res = idx.search(query, &snap.tracks, &playlists, &filter);
            (res, started.elapsed().as_secs_f64() * 1000.0)
        };

        let total_songs = indexed_res.song_indices.len();
        let songs: Vec<SongDto> = indexed_res
            .song_indices
            .into_iter()
            .take(SEARCH_MAX_SONGS_PAYLOAD)
            .filter_map(|i| snap.tracks.get(i))
            .map(SongDto::from_indexed)
            .collect();

        let playlist_dtos: Vec<PlaylistSummaryDto> = indexed_res
            .playlists
            .iter()
            .map(|pl| summarize_playlist_dto(pl, &snap.tracks))
            .collect();

        let artist_dtos: Vec<ArtistDto> = indexed_res
            .artists
            .into_iter()
            .map(|a| {
                let artwork_url = a
                    .artwork_path
                    .as_deref()
                    .map(path_to_file_url)
                    .unwrap_or_default();
                ArtistDto {
                    artist: a.artist,
                    album_count: a.album_count,
                    track_count: a.track_count,
                    total_duration_secs: a.total_duration_secs,
                    artwork_url,
                    artwork_path: a.artwork_path,
                }
            })
            .collect();

        let album_dtos: Vec<AlbumDto> = indexed_res
            .albums
            .into_iter()
            .map(|a| {
                let artwork_url = a
                    .artwork_path
                    .as_deref()
                    .map(path_to_file_url)
                    .unwrap_or_default();
                AlbumDto {
                    album: a.album,
                    artist: a.artist,
                    track_count: a.track_count,
                    total_duration_secs: a.total_duration_secs,
                    year: a.year,
                    artwork_url,
                    artwork_path: a.artwork_path,
                }
            })
            .collect();

        SearchResponseDto {
            elapsed_ms,
            total_songs,
            songs,
            playlists: playlist_dtos,
            artists: artist_dtos,
            albums: album_dtos,
        }
    }

    // -------------------------------------------------------------------------
    // EQ (10-Band Real-Time DSP, Built-In Presets, Custom Profiles & Bypass)
    // -------------------------------------------------------------------------

    pub fn eq_preset_names(&self) -> Vec<String> {
        self.eq_bank
            .all_profiles()
            .into_iter()
            .map(|p| p.name)
            .collect()
    }

    pub fn eq_profiles(&self) -> Vec<EqProfileDto> {
        self.eq_bank
            .all_profiles()
            .into_iter()
            .map(|p| EqProfileDto {
                gains: p.ten_band_gains(),
                name: p.name,
                built_in: p.built_in,
                preamp_db: p.preamp_db,
            })
            .collect()
    }

    pub fn eq_state(&self) -> EqStateDto {
        let active_profile = EqProfile::from_ten_band_gains(
            self.state.active_eq_preset.clone(),
            self.current_eq_preamp,
            self.current_eq_gains,
            self.state.eq_active_built_in,
        );
        let curve_db =
            sample_eq_response_curve(&active_profile, EQ_CURVE_POINTS, EQ_CURVE_SAMPLE_RATE);
        EqStateDto {
            active_name: self.state.active_eq_preset.clone(),
            built_in: self.state.eq_active_built_in,
            modified: self.state.eq_modified,
            bypassed: self.state.eq_bypassed,
            preamp_db: self.current_eq_preamp,
            frequencies: TEN_BAND_FREQUENCIES_HZ,
            gains: self.current_eq_gains,
            curve_db,
        }
    }

    pub fn select_eq_preset(&mut self, name: &str) {
        let Some(profile) = self.eq_bank.get(name) else {
            return;
        };
        self.apply_eq_profile_live(&profile, false);
        self.persist_current_settings();
    }

    pub fn set_eq_bypass(&mut self, bypassed: bool) {
        if let Some(engine) = self.engine.as_ref() {
            engine.set_eq_bypass(bypassed);
        }
        if self.state.eq_bypassed != bypassed {
            self.state.eq_bypassed = bypassed;
            self.bump_eq_revision();
            self.persist_current_settings();
        }
    }

    pub fn set_eq_preamp(&mut self, preamp_db: f64) {
        let clamped = if preamp_db.is_finite() {
            (preamp_db as f32).clamp(EQ_MIN_GAIN_DB, EQ_MAX_GAIN_DB)
        } else {
            0.0
        };
        if let Some(engine) = self.engine.as_ref() {
            engine.set_eq_preamp_db(clamped);
        }
        self.current_eq_preamp = clamped;
        self.state.eq_preamp_db = f64::from(clamped);
        self.handle_live_eq_edit();
    }

    pub fn set_eq_band_gain(&mut self, band_index: usize, gain_db: f64) {
        if band_index >= 10 {
            return;
        }
        let clamped = if gain_db.is_finite() {
            (gain_db as f32).clamp(EQ_MIN_GAIN_DB, EQ_MAX_GAIN_DB)
        } else {
            0.0
        };
        if let Some(engine) = self.engine.as_ref() {
            engine.set_eq_band_gain_db(band_index, clamped);
        }
        self.current_eq_gains[band_index] = clamped;
        self.handle_live_eq_edit();
    }

    pub fn reset_eq_to_active(&mut self) {
        let active_name = self.state.active_eq_preset.clone();
        if self.state.eq_active_built_in {
            if let Some(profile) = self.eq_bank.get(&active_name) {
                self.apply_eq_profile_live(&profile, false);
            }
        } else {
            // For custom profiles, reset sliders to 0 dB flat and persist.
            self.current_eq_preamp = 0.0;
            self.current_eq_gains = [0.0; 10];
            self.state.eq_preamp_db = 0.0;
            let flat_copy = EqProfile::from_ten_band_gains(&active_name, 0.0, [0.0; 10], false);
            if let Some(engine) = self.engine.as_ref() {
                engine.set_eq_profile(&flat_copy);
            }
            self.handle_live_eq_edit();
        }
    }

    pub fn create_custom_eq_profile(&mut self, name: &str) -> bool {
        let preamp = self.current_eq_preamp;
        let gains = self.current_eq_gains;

        let created = match self.library.as_ref() {
            Some(svc) => svc
                .create_custom_eq_profile(name, preamp, gains)
                .map_err(|e| e.to_string()),
            None => self
                .eq_bank
                .create_custom(name, preamp, gains)
                .map_err(|e| e.to_string()),
        };

        match created {
            Ok(profile) => {
                if let Some(svc) = self.library.as_ref() {
                    let custom = svc.settings().custom_eq_profiles;
                    self.eq_bank = EqProfileBank::from_custom(custom);
                }
                self.apply_eq_profile_live(&profile, false);
                self.state.error_message.clear();
                true
            }
            Err(msg) => {
                self.state.error_message = msg;
                false
            }
        }
    }

    pub fn rename_custom_eq_profile(&mut self, old_name: &str, new_name: &str) -> bool {
        let renamed = match self.library.as_ref() {
            Some(svc) => svc
                .rename_custom_eq_profile(old_name, new_name)
                .map_err(|e| e.to_string()),
            None => self
                .eq_bank
                .rename_custom(old_name, new_name)
                .map_err(|e| e.to_string()),
        };

        match renamed {
            Ok(profile) => {
                if let Some(svc) = self.library.as_ref() {
                    let custom = svc.settings().custom_eq_profiles;
                    self.eq_bank = EqProfileBank::from_custom(custom);
                }
                if self
                    .state
                    .active_eq_preset
                    .eq_ignore_ascii_case(old_name.trim())
                {
                    self.state.active_eq_preset = profile.name;
                }
                self.bump_eq_revision();
                self.state.error_message.clear();
                true
            }
            Err(msg) => {
                self.state.error_message = msg;
                false
            }
        }
    }

    pub fn delete_custom_eq_profile(&mut self, name: &str) -> bool {
        let deleted = match self.library.as_ref() {
            Some(svc) => svc
                .delete_custom_eq_profile(name)
                .map_err(|e| e.to_string()),
            None => self.eq_bank.delete_custom(name).map_err(|e| e.to_string()),
        };

        match deleted {
            Ok(()) => {
                if let Some(svc) = self.library.as_ref() {
                    let custom = svc.settings().custom_eq_profiles;
                    self.eq_bank = EqProfileBank::from_custom(custom);
                }
                if self
                    .state
                    .active_eq_preset
                    .eq_ignore_ascii_case(name.trim())
                {
                    if let Some(flat) = EqProfile::built_in_by_name("Flat") {
                        self.apply_eq_profile_live(&flat, false);
                    }
                } else {
                    self.bump_eq_revision();
                }
                self.state.error_message.clear();
                true
            }
            Err(msg) => {
                self.state.error_message = msg;
                false
            }
        }
    }

    fn apply_eq_profile_live(&mut self, profile: &EqProfile, modified: bool) {
        if let Some(engine) = self.engine.as_ref() {
            engine.set_eq_profile(profile);
        }
        let gains = profile.ten_band_gains();
        self.current_eq_preamp = profile.preamp_db;
        self.current_eq_gains = gains;
        self.state.active_eq_preset = profile.name.clone();
        self.state.eq_preamp_db = f64::from(profile.preamp_db);
        self.state.eq_active_built_in = profile.built_in;
        self.state.eq_modified = modified;
        self.bump_eq_revision();
    }

    fn handle_live_eq_edit(&mut self) {
        if self.state.eq_active_built_in {
            // Never mutate built-in presets; mark live tweaks as unsaved until saved as custom.
            self.state.eq_modified = true;
            self.bump_eq_revision();
        } else {
            let active_name = self.state.active_eq_preset.clone();
            let preamp = self.current_eq_preamp;
            let gains = self.current_eq_gains;
            let _ = self.eq_bank.update_custom(&active_name, preamp, gains);
            self.bump_eq_revision();
            self.persist_current_settings();
        }
    }

    fn bump_eq_revision(&mut self) {
        self.state.eq_revision = self.state.eq_revision.wrapping_add(1);
    }

    // -------------------------------------------------------------------------
    // Theme & Appearance
    // -------------------------------------------------------------------------

    pub fn apply_theme_mode(&mut self, mode: ThemeMode) {
        if self.state.theme_mode == mode {
            return;
        }
        self.state.theme_mode = mode;
        self.persist_current_settings();
    }

    pub fn apply_theme_mode_key(&mut self, mode_key: &str) {
        if let Some(parsed) = ThemeMode::parse(mode_key) {
            self.apply_theme_mode(parsed);
        }
    }

    pub fn cycle_theme_mode(&mut self) {
        let next = self.state.theme_mode.cycle();
        self.apply_theme_mode(next);
    }

    pub fn apply_blur_strength(&mut self, strength: f64) {
        if !strength.is_finite() {
            return;
        }
        let clamped = strength.clamp(0.0, 1.0);
        if (clamped - self.state.blur_strength).abs() < 1e-6 {
            return;
        }
        self.state.blur_strength = clamped;
        self.persist_current_settings();
    }

    pub fn apply_glow_strength(&mut self, strength: f64) {
        if !strength.is_finite() {
            return;
        }
        let clamped = strength.clamp(0.0, 1.0);
        if (clamped - self.state.glow_strength).abs() < 1e-6 {
            return;
        }
        self.state.glow_strength = clamped;
        self.persist_current_settings();
    }

    pub fn apply_glow_hover_strength(&mut self, strength: f64) {
        if !strength.is_finite() {
            return;
        }
        let clamped = strength.clamp(0.0, 1.0);
        if (clamped - self.state.glow_hover_strength).abs() < 1e-6 {
            return;
        }
        self.state.glow_hover_strength = clamped;
        self.persist_current_settings();
    }

    // -------------------------------------------------------------------------
    // Internal Helpers: Waveform, Artwork, OS Media Controls, Persistence
    // -------------------------------------------------------------------------

    /// Clears the current waveform and stops any extraction still running for an older track.
    fn reset_waveform(&mut self) {
        self.waveform_generation = self.waveform_generation.wrapping_add(1);
        self.waveform_peaks.clear();
        if let Ok(mut slot) = self.pending_waveform.lock() {
            *slot = None;
        }
        self.waveform_worker.cancel();
        self.state.waveform_loading = true;
        self.state.waveform_revision = self.state.waveform_revision.wrapping_add(1);
    }

    fn start_waveform_extraction(&mut self, path: PathBuf) {
        self.reset_waveform();
        let generation = self.waveform_generation;
        let slot = Arc::clone(&self.pending_waveform);
        self.waveform_worker.replace(vec![Box::new(move |token: &CancelToken| {
            let peaks = match extract_waveform_peaks_cancellable(
                &path,
                DEFAULT_WAVEFORM_BINS,
                &|| token.is_cancelled(),
            ) {
                Ok(wf) => Some(wf.peaks),
                Err(AudioError::Cancelled) => return,
                Err(_) => None,
            };
            if token.is_cancelled() {
                return;
            }
            if let Ok(mut guard) = slot.lock() {
                *guard = Some(PendingWaveform { generation, peaks });
            }
        })]);
    }

    /// Library thumbnails are only 256 px, far too small for full-screen players or Lock Screen
    /// artwork on high-DPI displays. Returns the cached high-res cover for `thumbnail`, if any.
    fn cached_large_artwork(thumbnail: &Path) -> Option<PathBuf> {
        let hash = thumbnail.file_stem()?.to_str()?;
        let cache = ArtworkCache::new(thumbnail.parent()?.to_path_buf()).ok()?;
        cache.resolve_large(hash)
    }

    /// Drops any high-res cover still being extracted for a previous track.
    fn reset_large_artwork(&mut self) {
        self.artwork_generation = self.artwork_generation.wrapping_add(1);
        if let Ok(mut slot) = self.pending_artwork.lock() {
            *slot = None;
        }
        self.artwork_worker.cancel();
    }

    /// Extracts the high-res cover off-thread; `sync_state()` swaps it in once it is ready.
    fn start_large_artwork_extraction(&mut self, track_path: PathBuf, thumbnail: &Path) {
        let Some(cache) = thumbnail
            .parent()
            .and_then(|dir| ArtworkCache::new(dir.to_path_buf()).ok())
        else {
            return;
        };
        let generation = self.artwork_generation;
        let slot = Arc::clone(&self.pending_artwork);
        self.artwork_worker.replace(vec![Box::new(move |token: &CancelToken| {
            let large = extract_track_metadata(&track_path)
                .ok()
                .and_then(|meta| meta.artwork)
                .and_then(|art| cache.store_large(&art.data).ok());
            if token.is_cancelled() {
                return;
            }
            if let (Some(done), Ok(mut guard)) = (large, slot.lock()) {
                let url = path_to_file_url(&done.path);
                *guard = Some(PendingArtwork {
                    generation,
                    path: done.path,
                    url,
                });
            }
        })]);
    }

    /// Points `dto` at its cached high-res cover, or returns a job that extracts that cover
    /// off-thread and flags the queue for republishing once it is ready (see `sync_state`).
    fn upgrade_to_large_artwork(&self, dto: &mut SongDto) -> Option<Job> {
        let thumbnail = dto.artwork_path.as_deref()?;
        let hash = thumbnail.file_stem().and_then(|s| s.to_str())?.to_string();
        let cache = thumbnail
            .parent()
            .and_then(|dir| ArtworkCache::new(dir.to_path_buf()).ok())?;
        if let Some(large) = cache.resolve_large(&hash) {
            dto.artwork_url = path_to_file_url(&large);
            return None;
        }
        if self
            .neighbor_artwork_failed
            .lock()
            .map_or(true, |failed| failed.contains(&hash))
        {
            return None;
        }

        let failed = Arc::clone(&self.neighbor_artwork_failed);
        let ready = Arc::clone(&self.neighbor_artwork_ready);
        let track_path = PathBuf::from(&dto.absolute_path);
        Some(Box::new(move |_: &CancelToken| {
            if cache.resolve_large(&hash).is_some() {
                return;
            }
            let stored = extract_track_metadata(&track_path)
                .ok()
                .and_then(|meta| meta.artwork)
                .and_then(|art| cache.store_large(&art.data).ok())
                .is_some();
            if stored {
                ready.store(true, Ordering::Release);
            } else if let Ok(mut set) = failed.lock() {
                set.insert(hash);
            }
        }))
    }

    fn drain_os_media_events(&mut self) -> bool {
        let events = self.media_session.drain_events();
        let mut raise_window = false;
        for event in events {
            if self.dispatch_media_event(event) {
                raise_window = true;
            }
        }
        raise_window
    }

    fn sync_os_media_controls(&mut self, force_position_sync: bool) {
        let has_track = self.state.has_track;
        let metadata = if has_track {
            let duration = self.state.duration_secs;
            Some(MediaMetadata {
                track_id: (!self.state.current_track_id.is_empty())
                    .then(|| self.state.current_track_id.clone()),
                title: self.state.current_title.clone(),
                artist: self.state.current_artist.clone(),
                album: self.state.current_album.clone(),
                duration_secs: (duration > 0.0).then_some(duration),
                artwork_path: self.state.current_artwork_path.clone(),
                artwork_url: (!self.state.current_artwork_url.is_empty())
                    .then(|| self.state.current_artwork_url.clone()),
            })
        } else {
            None
        };

        let capabilities = MediaCapabilities {
            can_play: has_track,
            can_pause: has_track,
            can_stop: has_track,
            can_next: self.state.can_go_next,
            can_previous: self.state.can_go_previous || has_track,
            can_seek: has_track && self.state.duration_secs > 0.0,
        };

        let state = match self.state.playback_state {
            PlaybackState::Playing => MediaPlaybackState::Playing,
            PlaybackState::Paused => MediaPlaybackState::Paused,
            PlaybackState::Stopped => MediaPlaybackState::Stopped,
        };
        let status = MediaPlaybackStatus {
            state,
            position_secs: self.state.position_secs,
            playback_rate: self.state.playback_speed,
        };

        self.media_session.sync_metadata(metadata);
        self.media_session.sync_capabilities(capabilities);
        self.media_session
            .sync_playback(status, force_position_sync);
    }

    fn play_track_by_id(&mut self, track_id: Uuid) -> bool {
        let found = self.library.as_ref().and_then(|svc| {
            svc.snapshot()
                .tracks
                .into_iter()
                .find(|entry| entry.track.id == track_id)
        });
        match found {
            Some(entry) => self.load_and_play_path(&entry.absolute_path, Some(entry.track.id)),
            None => {
                self.state.error_message = "Queued track is no longer in the library.".to_string();
                false
            }
        }
    }

    /// Switches to the track at `path` and starts loading it without blocking the caller.
    ///
    /// The engine opens the file on its loader thread; until then the UI shows the library's
    /// metadata for it. `sync_state` picks up the result (see [`Self::finish_track_load`]).
    fn load_and_play_path(&mut self, path: &Path, track_id: Option<Uuid>) -> bool {
        self.eof_handled = false;

        // Only reads file metadata, which never triggers an iCloud Drive download.
        if let Err(err) = std::fs::metadata(path) {
            self.state.error_message = AudioError::Io {
                path: Some(path.to_path_buf()),
                source: err,
            }
            .to_string();
            self.sync_state();
            return false;
        }

        // A new track replaces whatever was playing, so a rebuilt output has nothing to restore.
        let request = self.prepare_output_for_new_track().and_then(|()| {
            match self.engine.as_ref() {
                Some(engine) => engine
                    .load_file_async(path, true)
                    .map_err(|err| err.to_string()),
                None => Err("Audio output engine is not initialized.".to_string()),
            }
        });
        let request_id = match request {
            Ok(id) => id,
            Err(msg) => {
                self.state.error_message = msg;
                self.sync_state();
                return false;
            }
        };

        // Stop work for the previous track before anything else reads files.
        self.neighbor_artwork_worker.cancel();
        self.reset_large_artwork();
        self.reset_waveform();

        let entry = self
            .library
            .as_ref()
            .and_then(|svc| svc.track_for_file(path));
        let thumbnail = entry.as_ref().and_then(|e| e.artwork_path.clone());
        let cached_large = thumbnail.as_deref().and_then(Self::cached_large_artwork);
        let large_artwork_source = match cached_large {
            Some(_) => None,
            None => thumbnail.clone(),
        };
        let effective_artwork_path = cached_large.or_else(|| thumbnail.clone());
        let artwork_url = effective_artwork_path
            .as_deref()
            .map(path_to_file_url)
            .unwrap_or_default();
        let accents = thumbnail.as_deref().and_then(extract_artwork_accents);
        let (accent, accent_alt) = accents
            .map(|a| (a.primary.to_hex(), a.secondary.to_hex()))
            .unwrap_or_default();
        self.state.artwork_accent = accent;
        self.state.artwork_accent_alt = accent_alt;
        self.state.current_artwork_path = effective_artwork_path;
        self.state.current_track_id = track_id.map(|u| u.to_string()).unwrap_or_default();

        let fallback_title = path
            .file_stem()
            .and_then(|s| s.to_str())
            .filter(|s| !s.is_empty())
            .unwrap_or("Untitled Track")
            .to_string();
        let (title, artist, album, duration_secs) = match entry.as_ref() {
            Some(e) => (
                Some(e.track.title.clone()).filter(|s| !s.is_empty()),
                Some(e.track.artist.clone()).filter(|s| !s.is_empty()),
                e.track.album.clone(),
                e.track.duration_secs as f64,
            ),
            None => (None, None, String::new(), 0.0),
        };
        self.state.has_track = true;
        self.state.current_title = title.unwrap_or(fallback_title);
        self.state.current_artist = artist.unwrap_or_else(|| "Unknown Artist".to_string());
        self.state.current_album = album;
        self.state.current_file_path = path.to_string_lossy().into_owned();
        self.state.current_format = String::new();
        self.state.current_artwork_url = artwork_url.clone();
        self.state.sample_rate = 0;
        self.state.channels = 0;
        self.state.duration_secs = duration_secs;
        self.state.position_secs = 0.0;
        self.state.error_message.clear();

        self.pending_load = Some(PendingLoad {
            request_id,
            path: path.to_path_buf(),
            from_library: entry.is_some(),
            artwork_url,
            large_artwork_source,
            restore: None,
        });

        self.sync_state();
        self.sync_os_media_controls(true);
        true
    }

    // -------------------------------------------------------------------------
    // Audio output lifecycle
    // -------------------------------------------------------------------------

    /// Makes sure a usable audio output exists before playback starts, opening or rebuilding
    /// it when needed. Opening fails while the OS has no usable route (for example when iOS
    /// launches the app in the background as a car's Bluetooth connects), and a stream can be
    /// torn down later by a route change or media-services reset, so this is retried on every
    /// play request instead of only at startup.
    ///
    /// With `resume`, the current track is reopened on a rebuilt output at its position and
    /// resumes once ready. Returns `true` when that happened.
    fn prepare_output(&mut self, resume: bool) -> Result<bool, String> {
        if !self.output_needs_rebuild() {
            return Ok(false);
        }
        self.rebuild_output(Some(resume))
    }

    /// Like [`Self::prepare_output`] for when a different track is about to be loaded.
    fn prepare_output_for_new_track(&mut self) -> Result<(), String> {
        if self.output_needs_rebuild() {
            self.rebuild_output(None)?;
        }
        Ok(())
    }

    fn output_needs_rebuild(&self) -> bool {
        if self.open_output.is_none() {
            return false;
        }
        match self.engine.as_ref() {
            None => true,
            Some(engine) => engine.output_invalidated(),
        }
    }

    /// Replaces the audio engine with one opened on the current system output, carrying over
    /// volume, speed and EQ. With `restore`, the current track is reopened on it at the same
    /// position (resuming if `Some(true)`); returns `true` when a track is being restored.
    fn rebuild_output(&mut self, restore: Option<bool>) -> Result<bool, String> {
        // Drop the old engine first: the OS may not hand out a second output unit while the
        // dead one still holds the device.
        self.engine = None;
        let Some(open) = self.open_output.as_ref() else {
            return Err("Audio output engine is not initialized.".to_string());
        };
        let engine = open().map_err(|err| format!("Audio output unavailable: {err}"))?;
        engine.set_volume(self.state.volume as f32);
        engine.set_playback_speed(self.state.playback_speed);
        engine.set_eq_profile(&self.current_eq_profile());
        engine.set_eq_bypass(self.state.eq_bypassed);
        self.engine = Some(engine);
        self.output_watch.since = Instant::now();
        self.output_watch.render_count = 0;

        let Some(resume) = restore else {
            return Ok(false);
        };
        let pending = self.pending_load.take();
        let (path, restore_point) = match pending.as_ref() {
            // A track that was still being opened is simply opened again.
            Some(load) => (load.path.clone(), load.restore),
            None if self.state.has_track && !self.state.current_file_path.is_empty() => (
                PathBuf::from(&self.state.current_file_path),
                Some(RestorePoint {
                    position_secs: self.state.position_secs,
                    resume,
                }),
            ),
            None => return Ok(false),
        };
        // A track opened fresh autoplays; a restored one is seeked first, then resumed.
        let autoplay = restore_point.is_none();
        let request_id = match self.engine.as_ref() {
            Some(engine) => engine
                .load_file_async(&path, autoplay)
                .map_err(|err| err.to_string())?,
            None => return Ok(false),
        };
        self.pending_load = Some(match pending {
            Some(load) => PendingLoad { request_id, ..load },
            None => PendingLoad {
                request_id,
                path,
                // Keeps the title/artist on screen; only the technical details are refreshed.
                from_library: true,
                artwork_url: self.state.current_artwork_url.clone(),
                large_artwork_source: None,
                restore: restore_point,
            },
        });
        self.state.track_loading = true;
        Ok(true)
    }

    /// Continues a track reopened by [`Self::rebuild_output`] where it left off.
    fn continue_restored_track(&mut self, restore: RestorePoint) {
        let Some(engine) = self.engine.as_ref() else {
            return;
        };
        if restore.position_secs > 0.0 {
            if let Ok(resolved) = engine.seek(restore.position_secs) {
                self.state.position_secs = resolved;
            }
        }
        if restore.resume {
            if let Err(err) = engine.play_nonblocking() {
                self.state.error_message = err.to_string();
            }
        }
        self.sync_os_media_controls(true);
    }

    fn pending_restore_mut(&mut self) -> Option<&mut RestorePoint> {
        self.pending_load.as_mut()?.restore.as_mut()
    }

    /// The active EQ profile including unsaved slider edits.
    fn current_eq_profile(&self) -> EqProfile {
        let mut profile = self
            .eq_bank
            .get(&self.state.active_eq_preset)
            .unwrap_or_else(|| {
                EqProfile::from_ten_band_gains(
                    &self.state.active_eq_preset,
                    self.current_eq_preamp,
                    self.current_eq_gains,
                    self.state.eq_active_built_in,
                )
            });
        profile.preamp_db = self.current_eq_preamp;
        for (band, gain) in profile.bands.iter_mut().zip(self.current_eq_gains) {
            band.gain_db = gain;
        }
        profile
    }

    /// Rebuilds the output when it stops rendering while a track is playing: the OS can
    /// stop the audio unit underneath the engine (an interruption that never resumes it, a
    /// route change), leaving the transport "playing" in silence.
    fn watch_output(&mut self) {
        if self.open_output.is_none() {
            return;
        }
        let Some(engine) = self.engine.as_ref() else {
            return;
        };
        let now = Instant::now();
        let count = engine.render_count();
        let snapshot_state = engine.state();
        let audible = snapshot_state == PlaybackState::Playing
            && self.pending_load.is_none()
            && !engine.is_loading()
            && !self.eof_handled;

        if count != self.output_watch.render_count {
            if audible {
                self.output_watch.recoveries = 0;
            }
            self.output_watch.render_count = count;
            self.output_watch.since = now;
            return;
        }
        if !audible {
            self.output_watch.since = now;
            return;
        }
        if now.duration_since(self.output_watch.since) < OUTPUT_STALL_TIMEOUT {
            return;
        }

        if self.output_watch.recoveries >= MAX_STALL_RECOVERIES {
            self.output_watch.recoveries = 0;
            self.output_watch.since = now;
            if let Some(engine) = self.engine.as_ref() {
                let _ = engine.pause_nonblocking();
            }
            self.state.error_message =
                "Audio output stopped responding. Press play to try again.".to_string();
            return;
        }
        self.output_watch.recoveries += 1;
        if let Err(msg) = self.rebuild_output(Some(true)) {
            self.state.error_message = msg;
        }
    }

    /// Applies the result of an asynchronous track load reported by the engine snapshot.
    fn finish_track_load(&mut self, load: PendingLoad, snapshot: &PlaybackSnapshot) {
        if let Some(err) = snapshot.completed_load_error.as_ref() {
            self.state.error_message = err.clone();
            self.state.waveform_loading = false;
            self.state.waveform_revision = self.state.waveform_revision.wrapping_add(1);
            return;
        }

        if let Some(restore) = load.restore {
            // Same track reopened on a rebuilt output: its metadata, artwork and waveform
            // are already on screen, so only continue where it left off.
            if let Some(info) = snapshot.track_info.as_ref() {
                self.apply_audio_info(info);
            }
            self.continue_restored_track(restore);
            return;
        }

        if let Some(info) = snapshot.track_info.as_ref() {
            if load.from_library {
                self.apply_audio_info(info);
            } else {
                self.apply_track_info(&load.path, info, &load.artwork_url);
            }
        }

        // The file is local now, so these reads no longer compete with the load.
        if let Some(thumbnail) = load.large_artwork_source.as_deref() {
            self.start_large_artwork_extraction(load.path.clone(), thumbnail);
        }
        self.start_waveform_extraction(load.path);
        // Republish the queue so the UI asks for it again and neighbour covers get prefetched.
        self.notify_queue_changed();
        self.sync_os_media_controls(true);
    }

    /// Applies the decoder's technical details without touching title/artist/album.
    fn apply_audio_info(&mut self, info: &TrackAudioInfo) {
        self.state.current_format = info.codec_name.clone();
        self.state.sample_rate = info.sample_rate;
        self.state.channels = info.channels as u16;
        if let Some(duration) = info.duration_secs {
            self.state.duration_secs = duration;
        }
    }

    fn apply_track_info(&mut self, path: &Path, info: &TrackAudioInfo, artwork_url: &str) {
        let fallback_title = path
            .file_stem()
            .and_then(|s| s.to_str())
            .filter(|s| !s.is_empty())
            .unwrap_or("Untitled Track");

        let title = info
            .title
            .as_deref()
            .filter(|s| !s.is_empty())
            .unwrap_or(fallback_title);
        let artist = info
            .artist
            .as_deref()
            .filter(|s| !s.is_empty())
            .unwrap_or("Unknown Artist");
        let album = info.album.as_deref().unwrap_or("");

        self.state.has_track = true;
        self.state.current_title = title.to_string();
        self.state.current_artist = artist.to_string();
        self.state.current_album = album.to_string();
        self.state.current_file_path = path.to_string_lossy().into_owned();
        self.state.current_artwork_url = artwork_url.to_string();
        self.state.duration_secs = 0.0;
        self.apply_audio_info(info);
    }

    fn domain_tracks(&self) -> Vec<Track> {
        self.library
            .as_ref()
            .map(|svc| {
                svc.snapshot()
                    .tracks
                    .into_iter()
                    .map(|entry| entry.track)
                    .collect()
            })
            .unwrap_or_default()
    }

    fn notify_queue_changed(&mut self) {
        self.state.queue_count = self.queue.up_next().len();
        self.state.can_go_previous = self.queue.can_go_previous() || self.state.has_track;
        self.state.can_go_next = self.queue.can_go_next();
        self.state.queue_revision = self.state.queue_revision.wrapping_add(1);
    }

    fn sync_playlists_revision(&mut self) {
        if let Some(rev) = self.library.as_ref().map(|svc| svc.playlists_revision()) {
            self.last_playlists_revision = rev;
            self.state.playlists_revision = rev;
        }
    }

    fn persist_current_settings(&self) {
        let Some(svc) = self.library.as_ref() else {
            return;
        };
        let mut settings = svc.settings();
        settings.volume = self.state.volume as f32;
        settings.playback_speed = self.state.playback_speed;
        settings.active_eq_preset = self.state.active_eq_preset.clone();
        settings.eq_bypassed = self.state.eq_bypassed;
        settings.custom_eq_profiles = self.eq_bank.custom_profiles().to_vec();
        settings.shuffle_mode = self.queue.shuffle();
        settings.repeat_mode = self.queue.repeat();
        settings.theme_mode = self.state.theme_mode;
        settings.blur_strength = self.state.blur_strength;
        settings.glow_strength = self.state.glow_strength;
        settings.glow_hover_strength = self.state.glow_hover_strength;
        let _ = svc.update_settings_async(settings);
    }
}

pub fn sample_eq_response_curve(profile: &EqProfile, points: usize, sample_rate: f64) -> Vec<f32> {
    let min_log = 20.0_f64.ln();
    let max_log = 20_000.0_f64.ln();
    let denom = (points.saturating_sub(1)).max(1) as f64;
    (0..points)
        .map(|i| {
            let t = i as f64 / denom;
            let freq = (min_log + t * (max_log - min_log)).exp();
            profile_frequency_response_db(profile, freq, sample_rate) as f32
        })
        .collect()
}

pub fn summarize_playlist_dto(playlist: &Playlist, tracks: &[IndexedTrack]) -> PlaylistSummaryDto {
    let resolved = playlist.resolve_tracks(tracks);
    let mut total_duration_secs = 0u64;
    let mut missing_count = 0usize;
    for (track_ref, maybe) in playlist.tracks.iter().zip(resolved.into_iter()) {
        match maybe {
            Some(entry) => total_duration_secs += entry.track.duration_secs,
            None => {
                missing_count += 1;
                total_duration_secs += track_ref.fingerprint.duration_secs;
            }
        }
    }
    PlaylistSummaryDto {
        id: playlist.id.to_string(),
        name: playlist.name.clone(),
        track_count: playlist.tracks.len(),
        total_duration_secs,
        missing_count,
    }
}

pub fn shuffle_label(mode: ShuffleMode) -> &'static str {
    match mode {
        ShuffleMode::Off => "Off",
        ShuffleMode::Random => "Random",
        ShuffleMode::Smart => "Smart",
    }
}

pub fn repeat_label(mode: RepeatMode) -> &'static str {
    match mode {
        RepeatMode::Off => "Off",
        RepeatMode::All => "All",
        RepeatMode::One => "One",
    }
}

/// Converts a `file://` URL or filesystem path into a normalized local `PathBuf`.
pub fn normalize_local_path(raw: &str) -> PathBuf {
    let trimmed = raw.trim();
    if let Some(rest) = trimmed.strip_prefix("file://") {
        let decoded = percent_decode(rest);
        let stripped = decoded.strip_prefix("localhost").unwrap_or(&decoded);
        let bytes = stripped.as_bytes();
        if bytes.len() >= 3
            && bytes[0] == b'/'
            && bytes[1].is_ascii_alphabetic()
            && bytes[2] == b':'
        {
            PathBuf::from(&stripped[1..])
        } else {
            PathBuf::from(stripped)
        }
    } else {
        PathBuf::from(trimmed)
    }
}

/// Converts a local filesystem path into a properly escaped `file://` URL.
pub fn path_to_file_url(path: &Path) -> String {
    let raw = path.to_string_lossy().replace('\\', "/");
    let mut encoded = String::with_capacity(raw.len() + 8);
    if raw.starts_with('/') {
        encoded.push_str("file://");
    } else {
        encoded.push_str("file:///");
    }
    for byte in raw.as_bytes() {
        match *byte {
            b'A'..=b'Z'
            | b'a'..=b'z'
            | b'0'..=b'9'
            | b'/'
            | b'-'
            | b'_'
            | b'.'
            | b'~'
            | b':' => encoded.push(*byte as char),
            other => {
                encoded.push_str(&format!("%{:02X}", other));
            }
        }
    }
    encoded
}

fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let (Some(hi), Some(lo)) = (hex_val(bytes[i + 1]), hex_val(bytes[i + 2])) {
                out.push((hi << 4) | lo);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn hex_val(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::audio::OutputSpec;
    use tempfile::TempDir;

    fn make_headless_controller(dir: &Path) -> AppController {
        let (engine, _sink) = AudioEngine::with_headless_sink(OutputSpec {
            sample_rate: 48_000,
            channels: 2,
        });
        AppController::with_components(
            Some(StoragePaths::in_dir(dir)),
            Some(engine),
            Box::new(NoopMediaControlsBackend),
        )
    }

    #[test]
    fn default_controller_loads_builtin_eq_presets_and_queue_defaults() {
        let tmp = TempDir::new().unwrap();
        let ctrl = make_headless_controller(tmp.path());
        let state = ctrl.state();

        assert!(!state.playing);
        assert!(!state.has_track);
        assert_eq!(state.playback_state, PlaybackState::Stopped);
        assert_eq!(state.volume, 1.0);
        assert_eq!(state.playback_speed, 1.0);
        assert_eq!(state.active_eq_preset, "Flat");
        assert!(!state.eq_bypassed);
        assert!(state.eq_active_built_in);
        assert!(!state.eq_modified);
        assert_eq!(state.repeat_mode, RepeatMode::Off);
        assert_eq!(state.shuffle_mode, ShuffleMode::Off);
        assert_eq!(state.queue_count, 0);
        assert_eq!(ctrl.eq_profiles().len(), 7);
        assert_eq!(state.theme_mode, ThemeMode::Dark);
        assert!(!state.waveform_loading);
        assert!(ctrl.waveform_peaks().is_empty());
        assert_eq!(state.media_backend_name, "noop");
        assert!(ctrl.has_library());
    }

    #[test]
    fn controller_manages_playlists_eq_theme_and_media_events() {
        let tmp = TempDir::new().unwrap();
        let mut ctrl = make_headless_controller(tmp.path());

        let pl_id = ctrl.create_playlist("Road Trip").expect("create playlist");
        assert_eq!(ctrl.playlists().len(), 1);
        assert!(ctrl.rename_playlist(pl_id, "Late Night"));
        assert_eq!(ctrl.playlists()[0].name, "Late Night");

        ctrl.set_eq_band_gain(0, 4.5);
        assert!(ctrl.state().eq_modified);
        assert!(ctrl.create_custom_eq_profile("My Warmth"));
        assert_eq!(ctrl.state().active_eq_preset, "My Warmth");
        assert!(!ctrl.state().eq_active_built_in);
        assert!(!ctrl.state().eq_modified);

        ctrl.cycle_theme_mode();
        assert_eq!(ctrl.state().theme_mode, ThemeMode::Light);
        ctrl.cycle_shuffle_mode();
        assert_eq!(ctrl.state().shuffle_mode, ShuffleMode::Random);
        ctrl.cycle_repeat_mode();
        assert_eq!(ctrl.state().repeat_mode, RepeatMode::All);

        assert!(ctrl.dispatch_media_event(MediaControlEvent::RaiseWindow));
        ctrl.dispatch_media_event(MediaControlEvent::SetVolume(0.5));
        assert!((ctrl.state().volume - 0.5).abs() < 1e-4);

        assert!(ctrl.delete_playlist(pl_id));
        assert!(ctrl.playlists().is_empty());
    }

    type SinkHandles = Arc<Mutex<Vec<crate::audio::HeadlessSinkHandle>>>;

    /// A controller whose output fails to open at startup (as on an iOS background launch)
    /// and whose later opens produce headless engines, collected in the returned handles.
    fn make_recoverable_controller(dir: &Path) -> (AppController, SinkHandles) {
        let handles: SinkHandles = Arc::new(Mutex::new(Vec::new()));
        let sink_handles = Arc::clone(&handles);
        let opener: OutputOpener = Box::new(move || {
            let (engine, handle) = AudioEngine::with_headless_sink(OutputSpec {
                sample_rate: 48_000,
                channels: 2,
            });
            sink_handles.lock().unwrap().push(handle);
            Ok(engine)
        });
        let ctrl = AppController::build(
            Some(StoragePaths::in_dir(dir)),
            None,
            Some("Audio output unavailable: no route".to_string()),
            Some(opener),
            Box::new(NoopMediaControlsBackend),
        );
        (ctrl, handles)
    }

    fn fixture(name: &str) -> String {
        Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("tests/fixtures")
            .join(name)
            .to_string_lossy()
            .into_owned()
    }

    fn wait_until_loaded(ctrl: &mut AppController) {
        let deadline = Instant::now() + Duration::from_secs(5);
        loop {
            ctrl.sync_state();
            if !ctrl.state().track_loading {
                return;
            }
            assert!(Instant::now() < deadline, "track never finished loading");
            std::thread::sleep(Duration::from_millis(5));
        }
    }

    fn latest_sink(handles: &SinkHandles) -> crate::audio::HeadlessSinkHandle {
        handles.lock().unwrap().last().cloned().expect("an output was opened")
    }

    #[test]
    fn opens_output_on_demand_when_it_failed_at_startup() {
        let tmp = TempDir::new().unwrap();
        let (mut ctrl, handles) = make_recoverable_controller(tmp.path());
        assert!(handles.lock().unwrap().is_empty());

        assert!(ctrl.open_file(&fixture("tone.wav")));
        wait_until_loaded(&mut ctrl);

        assert_eq!(handles.lock().unwrap().len(), 1);
        assert!(ctrl.state().playing);
        assert!(ctrl.state().error_message.is_empty(), "{}", ctrl.state().error_message);
    }

    #[test]
    fn rebuilds_invalidated_output_and_resumes_at_same_position() {
        let tmp = TempDir::new().unwrap();
        let (mut ctrl, handles) = make_recoverable_controller(tmp.path());
        ctrl.apply_volume(0.4);
        assert!(ctrl.open_file(&fixture("tone.wav")));
        wait_until_loaded(&mut ctrl);
        ctrl.seek_to(0.8);
        ctrl.pause();
        latest_sink(&handles).pull_frames(4_096);
        ctrl.sync_state();
        assert!(!ctrl.state().playing);

        // The OS reports the stream dead (e.g. media services reset after a route change).
        ctrl.engine.as_ref().unwrap().mark_output_invalidated();
        ctrl.play();
        assert_eq!(handles.lock().unwrap().len(), 2, "output rebuilt on play");
        assert!(ctrl.state().playing, "shows the intended state while reopening");
        wait_until_loaded(&mut ctrl);

        let state = ctrl.state();
        assert!(state.playing);
        assert!((state.position_secs - 0.8).abs() < 0.05, "{}", state.position_secs);
        assert_eq!(state.current_title, "tone");
        let engine = ctrl.engine.as_ref().unwrap();
        assert!(!engine.output_invalidated());
        assert!((engine.volume() - 0.4).abs() < 1e-4, "volume carried over");
    }

    #[test]
    fn rebuilds_output_that_stops_rendering_while_playing() {
        let tmp = TempDir::new().unwrap();
        let (mut ctrl, handles) = make_recoverable_controller(tmp.path());
        assert!(ctrl.open_file(&fixture("tone.wav")));
        wait_until_loaded(&mut ctrl);
        latest_sink(&handles).pull_frames(1_024);
        ctrl.sync_state();

        // Nothing pulls audio any more, as when iOS stops the audio unit underneath us.
        std::thread::sleep(OUTPUT_STALL_TIMEOUT + Duration::from_millis(100));
        ctrl.sync_state();
        assert_eq!(handles.lock().unwrap().len(), 2, "stalled output rebuilt");
        wait_until_loaded(&mut ctrl);
        assert!(ctrl.state().playing);
    }

    #[test]
    fn normalizes_file_urls_and_percent_encoding() {
        assert_eq!(
            normalize_local_path("file:///Users/test/My%20Music/01%20Caf%C3%A9.flac"),
            PathBuf::from("/Users/test/My Music/01 Café.flac")
        );
        assert_eq!(
            normalize_local_path("file:///C:/Music/Track%201.mp3"),
            PathBuf::from("C:/Music/Track 1.mp3")
        );
        assert_eq!(
            normalize_local_path("/tmp/direct.opus"),
            PathBuf::from("/tmp/direct.opus")
        );
    }

    #[test]
    fn encodes_local_paths_to_file_urls() {
        assert_eq!(
            path_to_file_url(Path::new("/Users/test/My Art/cover #1.jpg")),
            "file:///Users/test/My%20Art/cover%20%231.jpg"
        );
    }
}
