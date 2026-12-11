use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::{Arc, Mutex, OnceLock};
use std::thread;
use std::time::Instant;

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QList, QString, QVariant};
use music_core::library::extract_track_metadata;
use music_core::{
    extract_artwork_accents, ArtworkCache, extract_waveform_peaks, profile_frequency_response_db, AppSettings, AudioEngine, EqProfile,
    EqProfileBank, IndexedTrack, LibraryService, MediaCapabilities, MediaControlEvent,
    MediaMetadata, MediaPlaybackState, MediaPlaybackStatus, MediaSessionCoordinator, PlaybackQueue, QueueSection,
    PlaybackState, Playlist, RepeatMode, SearchFilter, SearchIndex, ShuffleMode, StoragePaths,
    ThemeMode, Track, TrackAudioInfo, DEFAULT_WAVEFORM_BINS, EQ_MAX_GAIN_DB, EQ_MIN_GAIN_DB,
    TEN_BAND_FREQUENCIES_HZ,
};
use serde::Serialize;
use uuid::Uuid;

use crate::platform::create_platform_media_backend;

static INITIAL_FILE_ARG: OnceLock<String> = OnceLock::new();
static PENDING_IOS_PICKS: OnceLock<Mutex<Vec<(String, bool)>>> = OnceLock::new();

#[cfg(target_os = "ios")]
type IosDocumentPickedCallback =
    extern "C" fn(path: *const std::ffi::c_char, is_folder: i32, user_data: *mut std::ffi::c_void);

#[cfg(target_os = "ios")]
extern "C" {
    fn ios_present_folder_picker(
        callback: IosDocumentPickedCallback,
        user_data: *mut std::ffi::c_void,
    );
    fn ios_present_audio_file_picker(
        callback: IosDocumentPickedCallback,
        user_data: *mut std::ffi::c_void,
    );
    fn ios_trigger_haptic_impact();
}

#[cfg(target_os = "ios")]
extern "C" fn on_ios_document_picked(
    path: *const std::ffi::c_char,
    is_folder: i32,
    _user_data: *mut std::ffi::c_void,
) {
    if path.is_null() {
        return;
    }
    if let Ok(path_str) = unsafe { std::ffi::CStr::from_ptr(path) }.to_str() {
        let queue = PENDING_IOS_PICKS.get_or_init(|| Mutex::new(Vec::new()));
        if let Ok(mut guard) = queue.lock() {
            guard.push((path_str.to_string(), is_folder != 0));
        }
    }
}

fn drain_pending_ios_picks() -> Vec<(String, bool)> {
    let Some(queue) = PENDING_IOS_PICKS.get() else {
        return Vec::new();
    };
    match queue.lock() {
        Ok(mut guard) if !guard.is_empty() => std::mem::take(&mut *guard),
        _ => Vec::new(),
    }
}

const SEARCH_MAX_SONGS_PAYLOAD: usize = 250;
const QUEUE_UPCOMING_PREVIEW_LIMIT: usize = 30;

pub fn set_initial_file_arg(path: String) {
    let _ = INITIAL_FILE_ARG.set(path);
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct SongDto {
    id: String,
    title: String,
    artist: String,
    album: String,
    duration_secs: u64,
    format: String,
    lossless: bool,
    absolute_path: String,
    artwork_url: String,
    track_number: Option<u32>,
    year: Option<u32>,
}

impl SongDto {
    fn from_indexed(entry: &IndexedTrack) -> Self {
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
            track_number: entry.track.track_number,
            year: entry.track.year,
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct AlbumDto {
    album: String,
    artist: String,
    track_count: usize,
    total_duration_secs: u64,
    year: Option<u32>,
    artwork_url: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ArtistDto {
    artist: String,
    album_count: usize,
    track_count: usize,
    total_duration_secs: u64,
    artwork_url: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PlaylistSummaryDto {
    id: String,
    name: String,
    track_count: usize,
    total_duration_secs: u64,
    missing_count: usize,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PlaylistTrackDto {
    index: usize,
    id: String,
    title: String,
    artist: String,
    album: String,
    duration_secs: u64,
    format: String,
    lossless: bool,
    absolute_path: String,
    relative_path: String,
    artwork_url: String,
    missing: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct QueueStateDto {
    current: Option<SongDto>,
    previous: Option<SongDto>,
    up_next: Vec<SongDto>,
    upcoming: Vec<SongDto>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct SearchResponseDto {
    elapsed_ms: f64,
    total_songs: usize,
    songs: Vec<SongDto>,
    playlists: Vec<PlaylistSummaryDto>,
    artists: Vec<ArtistDto>,
    albums: Vec<AlbumDto>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct EqProfileDto {
    name: String,
    built_in: bool,
    preamp_db: f32,
    gains: [f32; 10],
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct EqStateDto {
    active_name: String,
    built_in: bool,
    modified: bool,
    bypassed: bool,
    preamp_db: f32,
    frequencies: [f32; 10],
    gains: [f32; 10],
    curve_db: Vec<f32>,
}

#[cxx_qt::bridge]
mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qproperty(bool, playing)]
        #[qproperty(QString, playback_state, cxx_name = "playbackState")]
        #[qproperty(bool, has_track, cxx_name = "hasTrack")]
        #[qproperty(QString, current_track_id, cxx_name = "currentTrackId")]
        #[qproperty(QString, current_title, cxx_name = "currentTitle")]
        #[qproperty(QString, current_artist, cxx_name = "currentArtist")]
        #[qproperty(QString, current_album, cxx_name = "currentAlbum")]
        #[qproperty(QString, current_file_path, cxx_name = "currentFilePath")]
        #[qproperty(QString, current_format, cxx_name = "currentFormat")]
        #[qproperty(QString, current_artwork_url, cxx_name = "currentArtworkUrl")]
        #[qproperty(QString, artwork_accent, cxx_name = "artworkAccent")]
        #[qproperty(QString, artwork_accent_alt, cxx_name = "artworkAccentAlt")]
        #[qproperty(i32, sample_rate, cxx_name = "sampleRate")]
        #[qproperty(i32, channels)]
        #[qproperty(f64, position_secs, cxx_name = "positionSecs")]
        #[qproperty(f64, duration_secs, cxx_name = "durationSecs")]
        #[qproperty(f64, volume)]
        #[qproperty(f64, playback_speed, cxx_name = "playbackSpeed")]
        #[qproperty(QString, active_eq_preset, cxx_name = "activeEqPreset")]
        #[qproperty(bool, eq_bypassed, cxx_name = "eqBypassed")]
        #[qproperty(f64, eq_preamp_db, cxx_name = "eqPreampDb")]
        #[qproperty(bool, eq_active_built_in, cxx_name = "eqActiveBuiltIn")]
        #[qproperty(bool, eq_modified, cxx_name = "eqModified")]
        #[qproperty(f64, eq_limiter_reduction_db, cxx_name = "eqLimiterReductionDb")]
        #[qproperty(i32, eq_revision, cxx_name = "eqRevision")]
        #[qproperty(QString, shuffle_mode, cxx_name = "shuffleMode")]
        #[qproperty(QString, repeat_mode, cxx_name = "repeatMode")]
        #[qproperty(bool, can_go_previous, cxx_name = "canGoPrevious")]
        #[qproperty(bool, can_go_next, cxx_name = "canGoNext")]
        #[qproperty(i32, queue_count, cxx_name = "queueCount")]
        #[qproperty(i32, queue_revision, cxx_name = "queueRevision")]
        #[qproperty(i32, playlists_revision, cxx_name = "playlistsRevision")]
        #[qproperty(QString, error_message, cxx_name = "errorMessage")]
        #[qproperty(bool, library_scanning, cxx_name = "libraryScanning")]
        #[qproperty(i32, library_scan_processed, cxx_name = "libraryScanProcessed")]
        #[qproperty(i32, library_scan_total, cxx_name = "libraryScanTotal")]
        #[qproperty(i32, library_track_count, cxx_name = "libraryTrackCount")]
        #[qproperty(i32, library_album_count, cxx_name = "libraryAlbumCount")]
        #[qproperty(i32, library_artist_count, cxx_name = "libraryArtistCount")]
        #[qproperty(i32, library_revision, cxx_name = "libraryRevision")]
        #[qproperty(QString, theme_mode, cxx_name = "themeMode")]
        #[qproperty(QString, theme_display_name, cxx_name = "themeDisplayName")]
        #[qproperty(f64, blur_strength, cxx_name = "blurStrength")]
        #[qproperty(f64, glow_strength, cxx_name = "glowStrength")]
        #[qproperty(f64, glow_hover_strength, cxx_name = "glowHoverStrength")]
        #[qproperty(i32, waveform_revision, cxx_name = "waveformRevision")]
        #[qproperty(bool, waveform_loading, cxx_name = "waveformLoading")]
        #[qproperty(QString, media_backend_name, cxx_name = "mediaBackendName")]
        type PlayerController = super::PlayerControllerRust;

        #[qsignal]
        #[cxx_name = "raiseWindowRequested"]
        fn raise_window_requested(self: Pin<&mut PlayerController>);

        #[qinvokable]
        #[cxx_name = "openFile"]
        fn open_file(self: Pin<&mut PlayerController>, path_or_url: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "playLibraryTrack"]
        fn play_library_track(self: Pin<&mut PlayerController>, absolute_path: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "playTrackList"]
        fn play_track_list(
            self: Pin<&mut PlayerController>,
            track_ids_json: &QString,
            start_index: i32,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "playPlaylist"]
        fn play_playlist(
            self: Pin<&mut PlayerController>,
            playlist_id: &QString,
            start_index: i32,
            shuffled: bool,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "play"]
        fn play(self: Pin<&mut PlayerController>);

        #[qinvokable]
        #[cxx_name = "pause"]
        fn pause(self: Pin<&mut PlayerController>);

        #[qinvokable]
        #[cxx_name = "stop"]
        fn stop(self: Pin<&mut PlayerController>);

        #[qinvokable]
        #[cxx_name = "togglePlayback"]
        fn toggle_playback(self: Pin<&mut PlayerController>);

        #[qinvokable]
        #[cxx_name = "nextTrack"]
        fn next_track(self: Pin<&mut PlayerController>) -> bool;

        #[qinvokable]
        #[cxx_name = "previousTrack"]
        fn previous_track(self: Pin<&mut PlayerController>) -> bool;

        /// Goes to the previous track in history, never restarting the current one.
        #[qinvokable]
        #[cxx_name = "skipToPreviousTrack"]
        fn skip_to_previous_track(self: Pin<&mut PlayerController>) -> bool;

        #[qinvokable]
        #[cxx_name = "seekTo"]
        fn seek_to(self: Pin<&mut PlayerController>, position_secs: f64);

        #[qinvokable]
        #[cxx_name = "seekRelative"]
        fn seek_relative(self: Pin<&mut PlayerController>, delta_secs: f64);

        #[qinvokable]
        #[cxx_name = "applyVolume"]
        fn apply_volume(self: Pin<&mut PlayerController>, volume: f64);

        #[qinvokable]
        #[cxx_name = "adjustVolume"]
        fn adjust_volume(self: Pin<&mut PlayerController>, delta: f64);

        #[qinvokable]
        #[cxx_name = "applyPlaybackSpeed"]
        fn apply_playback_speed(self: Pin<&mut PlayerController>, speed: f64);

        #[qinvokable]
        #[cxx_name = "syncState"]
        fn sync_state(self: Pin<&mut PlayerController>);

        #[qinvokable]
        #[cxx_name = "clearError"]
        fn clear_error(self: Pin<&mut PlayerController>);

        #[qinvokable]
        #[cxx_name = "initialFileArg"]
        fn initial_file_arg(self: &PlayerController) -> QString;

        #[qinvokable]
        #[cxx_name = "addMusicFolder"]
        fn add_music_folder(self: Pin<&mut PlayerController>, path_or_url: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "pickMusicFolderIos"]
        fn pick_music_folder_ios(self: &PlayerController);

        #[qinvokable]
        #[cxx_name = "pickAudioFileIos"]
        fn pick_audio_file_ios(self: &PlayerController);

        #[qinvokable]
        #[cxx_name = "triggerHapticIos"]
        fn trigger_haptic_ios(self: &PlayerController);

        #[qinvokable]
        #[cxx_name = "removeMusicFolder"]
        fn remove_music_folder(self: Pin<&mut PlayerController>, path: &QString);

        #[qinvokable]
        #[cxx_name = "rescanLibrary"]
        fn rescan_library(self: Pin<&mut PlayerController>);

        #[qinvokable]
        #[cxx_name = "watchedFoldersJson"]
        fn watched_folders_json(self: &PlayerController) -> QString;

        #[qinvokable]
        #[cxx_name = "librarySongsJson"]
        fn library_songs_json(
            self: &PlayerController,
            artist_filter: &QString,
            album_filter: &QString,
        ) -> QString;

        #[qinvokable]
        #[cxx_name = "libraryAlbumsJson"]
        fn library_albums_json(self: &PlayerController, artist_filter: &QString) -> QString;

        #[qinvokable]
        #[cxx_name = "libraryArtistsJson"]
        fn library_artists_json(self: &PlayerController) -> QString;

        // Playlists (virtual references + M3U/M3U8 import/export)
        #[qinvokable]
        #[cxx_name = "playlistsJson"]
        fn playlists_json(self: &PlayerController) -> QString;

        #[qinvokable]
        #[cxx_name = "playlistTracksJson"]
        fn playlist_tracks_json(self: &PlayerController, playlist_id: &QString) -> QString;

        /// `{ "<playlist id>": <times the track appears> }` for every playlist that already
        /// holds the library track `track_id` (resolved the same way playback resolves it).
        #[qinvokable]
        #[cxx_name = "playlistTrackCountsJson"]
        fn playlist_track_counts_json(self: &PlayerController, track_id: &QString) -> QString;

        #[qinvokable]
        #[cxx_name = "createPlaylist"]
        fn create_playlist(self: Pin<&mut PlayerController>, name: &QString) -> QString;

        #[qinvokable]
        #[cxx_name = "renamePlaylist"]
        fn rename_playlist(
            self: Pin<&mut PlayerController>,
            playlist_id: &QString,
            new_name: &QString,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "deletePlaylist"]
        fn delete_playlist(self: Pin<&mut PlayerController>, playlist_id: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "addTrackToPlaylist"]
        fn add_track_to_playlist(
            self: Pin<&mut PlayerController>,
            playlist_id: &QString,
            track_id: &QString,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "removeTrackFromPlaylist"]
        fn remove_track_from_playlist(
            self: Pin<&mut PlayerController>,
            playlist_id: &QString,
            index: i32,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "reorderPlaylistTrack"]
        fn reorder_playlist_track(
            self: Pin<&mut PlayerController>,
            playlist_id: &QString,
            from_index: i32,
            to_index: i32,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "importPlaylistM3u"]
        fn import_playlist_m3u(self: Pin<&mut PlayerController>, path_or_url: &QString) -> QString;

        #[qinvokable]
        #[cxx_name = "exportPlaylistM3u"]
        fn export_playlist_m3u(
            self: Pin<&mut PlayerController>,
            playlist_id: &QString,
            dest_path_or_url: &QString,
        ) -> bool;

        // Interactive Up Next queue & repeat/shuffle
        #[qinvokable]
        #[cxx_name = "playNext"]
        fn play_next(self: Pin<&mut PlayerController>, track_id: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "addToQueue"]
        fn add_to_queue(self: Pin<&mut PlayerController>, track_id: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "removeFromQueue"]
        fn remove_from_queue(self: Pin<&mut PlayerController>, index: i32) -> bool;

        #[qinvokable]
        #[cxx_name = "reorderQueue"]
        fn reorder_queue(
            self: Pin<&mut PlayerController>,
            from_index: i32,
            to_index: i32,
        ) -> bool;

        /// Moves a track within or between Up Next (section 0) and the upcoming source
        /// tracks (section 1); `to_index` is its position after removal from `from`.
        #[qinvokable]
        #[cxx_name = "moveQueueItem"]
        fn move_queue_item(
            self: Pin<&mut PlayerController>,
            from_section: i32,
            from_index: i32,
            to_section: i32,
            to_index: i32,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "clearQueue"]
        fn clear_queue(self: Pin<&mut PlayerController>);

        #[qinvokable]
        #[cxx_name = "playQueueIndex"]
        fn play_queue_index(self: Pin<&mut PlayerController>, index: i32) -> bool;

        #[qinvokable]
        #[cxx_name = "queueStateJson"]
        fn queue_state_json(self: Pin<&mut PlayerController>) -> QString;

        #[qinvokable]
        #[cxx_name = "cycleShuffleMode"]
        fn cycle_shuffle_mode(self: Pin<&mut PlayerController>);

        #[qinvokable]
        #[cxx_name = "cycleRepeatMode"]
        fn cycle_repeat_mode(self: Pin<&mut PlayerController>);

        // Instant Search
        #[qinvokable]
        #[cxx_name = "searchLibraryJson"]
        fn search_library_json(
            self: &PlayerController,
            query: &QString,
            lossless_only: bool,
            min_duration_secs: i32,
            max_duration_secs: i32,
        ) -> QString;

        // EQ (10-band biquad DSP, presets, custom profiles & bypass)
        #[qinvokable]
        #[cxx_name = "eqPresetNames"]
        fn eq_preset_names(self: &PlayerController) -> QVariant;

        #[qinvokable]
        #[cxx_name = "eqProfilesJson"]
        fn eq_profiles_json(self: &PlayerController) -> QString;

        #[qinvokable]
        #[cxx_name = "eqStateJson"]
        fn eq_state_json(self: &PlayerController) -> QString;

        #[qinvokable]
        #[cxx_name = "selectEqPreset"]
        fn select_eq_preset(self: Pin<&mut PlayerController>, name: &QString);

        #[qinvokable]
        #[cxx_name = "setEqBypass"]
        fn set_eq_bypass(self: Pin<&mut PlayerController>, bypassed: bool);

        #[qinvokable]
        #[cxx_name = "setEqPreamp"]
        fn set_eq_preamp(self: Pin<&mut PlayerController>, preamp_db: f64);

        #[qinvokable]
        #[cxx_name = "setEqBandGain"]
        fn set_eq_band_gain(self: Pin<&mut PlayerController>, band_index: i32, gain_db: f64);

        #[qinvokable]
        #[cxx_name = "resetEqToActive"]
        fn reset_eq_to_active(self: Pin<&mut PlayerController>);

        #[qinvokable]
        #[cxx_name = "createCustomEqProfile"]
        fn create_custom_eq_profile(self: Pin<&mut PlayerController>, name: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "renameCustomEqProfile"]
        fn rename_custom_eq_profile(
            self: Pin<&mut PlayerController>,
            old_name: &QString,
            new_name: &QString,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "deleteCustomEqProfile"]
        fn delete_custom_eq_profile(self: Pin<&mut PlayerController>, name: &QString) -> bool;

        // Theme & Waveform (Milestone 5)
        #[qinvokable]
        #[cxx_name = "applyThemeMode"]
        fn apply_theme_mode(self: Pin<&mut PlayerController>, mode: &QString);

        #[qinvokable]
        #[cxx_name = "cycleThemeMode"]
        fn cycle_theme_mode(self: Pin<&mut PlayerController>);

        #[qinvokable]
        #[cxx_name = "applyBlurStrength"]
        fn apply_blur_strength(self: Pin<&mut PlayerController>, strength: f64);

        #[qinvokable]
        #[cxx_name = "applyGlowStrength"]
        fn apply_glow_strength(self: Pin<&mut PlayerController>, strength: f64);

        #[qinvokable]
        #[cxx_name = "applyGlowHoverStrength"]
        fn apply_glow_hover_strength(self: Pin<&mut PlayerController>, strength: f64);

        #[qinvokable]
        #[cxx_name = "waveformPeaksJson"]
        fn waveform_peaks_json(self: &PlayerController) -> QString;
    }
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

pub struct PlayerControllerRust {
    playing: bool,
    playback_state: QString,
    has_track: bool,
    current_track_id: QString,
    current_title: QString,
    current_artist: QString,
    current_album: QString,
    current_file_path: QString,
    current_format: QString,
    current_artwork_url: QString,
    artwork_accent: QString,
    artwork_accent_alt: QString,
    sample_rate: i32,
    channels: i32,
    position_secs: f64,
    duration_secs: f64,
    volume: f64,
    playback_speed: f64,
    active_eq_preset: QString,
    eq_bypassed: bool,
    eq_preamp_db: f64,
    eq_active_built_in: bool,
    eq_modified: bool,
    eq_limiter_reduction_db: f64,
    eq_revision: i32,
    shuffle_mode: QString,
    repeat_mode: QString,
    can_go_previous: bool,
    can_go_next: bool,
    queue_count: i32,
    queue_revision: i32,
    playlists_revision: i32,
    error_message: QString,
    library_scanning: bool,
    library_scan_processed: i32,
    library_scan_total: i32,
    library_track_count: i32,
    library_album_count: i32,
    library_artist_count: i32,
    library_revision: i32,
    theme_mode: QString,
    theme_display_name: QString,
    blur_strength: f64,
    glow_strength: f64,
    glow_hover_strength: f64,
    waveform_revision: i32,
    waveform_loading: bool,
    media_backend_name: QString,
    active_theme: ThemeMode,
    current_artwork_path: Option<PathBuf>,
    waveform_generation: u64,
    waveform_peaks: Vec<f32>,
    pending_waveform: Arc<Mutex<Option<PendingWaveform>>>,
    artwork_generation: u64,
    pending_artwork: Arc<Mutex<Option<PendingArtwork>>>,
    media_session: MediaSessionCoordinator,
    eq_bank: EqProfileBank,
    current_eq_preamp: f32,
    current_eq_gains: [f32; 10],
    queue: PlaybackQueue,
    search_index: Mutex<SearchIndex>,
    engine: Option<AudioEngine>,
    library: Option<LibraryService>,
    last_library_revision: u64,
    last_playlists_revision: u64,
    eof_handled: bool,
}

impl Default for PlayerControllerRust {
    fn default() -> Self {
        let storage_paths = default_storage_paths();
        Self::with_storage_paths(storage_paths)
    }
}

impl PlayerControllerRust {
    fn with_storage_paths(storage_paths: Option<StoragePaths>) -> Self {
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
                .clamp(music_core::MIN_PLAYBACK_SPEED, music_core::MAX_PLAYBACK_SPEED)
        } else {
            1.0
        };
        let shuffle = restored.shuffle_mode;
        let repeat = restored.repeat_mode;
        let active_theme = restored.theme_mode;
        let initial_blur = if restored.blur_strength.is_finite() {
            restored.blur_strength.clamp(0.0, 1.0)
        } else {
            music_core::library::storage::DEFAULT_BLUR_STRENGTH
        };
        let initial_glow = if restored.glow_strength.is_finite() {
            restored.glow_strength.clamp(0.0, 1.0)
        } else {
            music_core::library::storage::DEFAULT_GLOW_STRENGTH
        };

        let mut queue = PlaybackQueue::new();
        queue.set_shuffle(shuffle);
        queue.set_repeat(repeat);

        let media_session = MediaSessionCoordinator::new(create_platform_media_backend());
        let media_backend_name = media_session.backend_name();

        let engine = match AudioEngine::new() {
            Ok(eng) => {
                eng.set_volume(initial_volume as f32);
                eng.set_playback_speed(initial_speed);
                eng.set_eq_profile(&active_profile);
                eng.set_eq_bypass(eq_bypassed);
                Some(eng)
            }
            Err(err) => {
                errors.push(format!("Audio output unavailable: {err}"));
                None
            }
        };

        let (scanning, track_count, album_count, artist_count, rev, pl_rev, initial_index) =
            library
                .as_ref()
                .map(|svc| {
                    let snap = svc.snapshot();
                    let idx = SearchIndex::build(snap.revision, &snap.tracks);
                    (
                        snap.scanning,
                        snap.tracks.len() as i32,
                        snap.albums.len() as i32,
                        snap.artists.len() as i32,
                        snap.revision,
                        svc.playlists_revision(),
                        idx,
                    )
                })
                .unwrap_or_else(|| (false, 0, 0, 0, 0, 0, SearchIndex::default()));

        let startup_error = errors.join(" | ");

        Self {
            playing: false,
            playback_state: QString::from(PlaybackState::Stopped.as_str()),
            has_track: false,
            current_track_id: QString::from(""),
            current_title: QString::from("No Track Selected"),
            current_artist: QString::from("Add a music folder or open a file to begin"),
            current_album: QString::from(""),
            current_file_path: QString::from(""),
            current_format: QString::from(""),
            current_artwork_url: QString::from(""),
            artwork_accent: QString::from(""),
            artwork_accent_alt: QString::from(""),
            sample_rate: 0,
            channels: 0,
            position_secs: 0.0,
            duration_secs: 0.0,
            volume: initial_volume,
            playback_speed: initial_speed,
            active_eq_preset: QString::from(active_eq_name.as_str()),
            eq_bypassed,
            eq_preamp_db: f64::from(current_eq_preamp),
            eq_active_built_in,
            eq_modified: false,
            eq_limiter_reduction_db: 0.0,
            eq_revision: 1,
            shuffle_mode: QString::from(shuffle_label(shuffle)),
            repeat_mode: QString::from(repeat_label(repeat)),
            can_go_previous: false,
            can_go_next: false,
            queue_count: 0,
            queue_revision: 1,
            playlists_revision: pl_rev as i32,
            error_message: QString::from(startup_error.as_str()),
            library_scanning: scanning,
            library_scan_processed: 0,
            library_scan_total: 0,
            library_track_count: track_count,
            library_album_count: album_count,
            library_artist_count: artist_count,
            library_revision: rev as i32,
            theme_mode: QString::from(active_theme.as_key()),
            theme_display_name: QString::from(active_theme.display_name()),
            blur_strength: initial_blur,
            glow_strength: initial_glow,
            glow_hover_strength: if restored.glow_hover_strength.is_finite() {
                restored.glow_hover_strength.clamp(0.0, 1.0)
            } else {
                music_core::library::storage::DEFAULT_GLOW_HOVER_STRENGTH
            },
            waveform_revision: 1,
            waveform_loading: false,
            media_backend_name: QString::from(media_backend_name),
            active_theme,
            current_artwork_path: None,
            waveform_generation: 0,
            waveform_peaks: Vec::new(),
            pending_waveform: Arc::new(Mutex::new(None)),
            artwork_generation: 0,
            pending_artwork: Arc::new(Mutex::new(None)),
            media_session,
            eq_bank,
            current_eq_preamp,
            current_eq_gains,
            queue,
            search_index: Mutex::new(initial_index),
            engine,
            library,
            last_library_revision: rev,
            last_playlists_revision: pl_rev,
            eof_handled: false,
        }
    }
}

fn default_storage_paths() -> Option<StoragePaths> {
    #[cfg(test)]
    {
        let dir = std::env::temp_dir().join(format!(
            "musicplayer-qt-unit-test-{}",
            std::process::id()
        ));
        Some(StoragePaths::in_dir(dir))
    }
    #[cfg(not(test))]
    {
        StoragePaths::default_system().ok()
    }
}

impl ffi::PlayerController {
    fn open_file(mut self: Pin<&mut Self>, path_or_url: &QString) -> bool {
        let raw = path_or_url.to_string();
        let path = normalize_local_path(&raw);

        if path.as_os_str().is_empty() {
            self.as_mut()
                .set_error_message(QString::from("No audio file path provided."));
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

        let ok = self.as_mut().load_and_play_path(&path, matched_id);
        if ok {
            if let Some(id) = matched_id {
                self.as_mut().rust_mut().queue.set_current_track(id);
            }
            self.as_mut().notify_queue_changed();
        }
        ok
    }

    fn play_library_track(mut self: Pin<&mut Self>, absolute_path: &QString) -> bool {
        let path = normalize_local_path(&absolute_path.to_string());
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
            self.as_mut()
                .rust_mut()
                .queue
                .set_source_tracks_at(ids, idx);
            let ok = self
                .as_mut()
                .load_and_play_path(&target.absolute_path, Some(target.track.id));
            self.as_mut().notify_queue_changed();
            return ok;
        }
        self.open_file(absolute_path)
    }

    fn play_track_list(
        mut self: Pin<&mut Self>,
        track_ids_json: &QString,
        start_index: i32,
    ) -> bool {
        let Ok(raw_ids) = serde_json::from_str::<Vec<String>>(&track_ids_json.to_string()) else {
            return false;
        };
        let ids: Vec<Uuid> = raw_ids
            .iter()
            .filter_map(|s| Uuid::parse_str(s).ok())
            .collect();
        if ids.is_empty() {
            return false;
        }
        let start = if start_index < 0 {
            0
        } else {
            (start_index as usize).min(ids.len() - 1)
        };
        self.as_mut()
            .rust_mut()
            .queue
            .set_source_tracks_at(ids, start);
        let current_id = self.queue.current();
        let ok = match current_id {
            Some(id) => self.as_mut().play_track_by_id(id),
            None => false,
        };
        self.as_mut().notify_queue_changed();
        ok
    }

    fn play_playlist(
        mut self: Pin<&mut Self>,
        playlist_id: &QString,
        start_index: i32,
        shuffled: bool,
    ) -> bool {
        let Ok(pl_uuid) = Uuid::parse_str(playlist_id.to_string().trim()) else {
            return false;
        };
        let Some(svc) = self.library.as_ref() else {
            return false;
        };
        let playlists = svc.playlists();
        let Some(playlist) = playlists.iter().find(|p| p.id == pl_uuid) else {
            return false;
        };
        let snap = svc.snapshot();
        let resolved = playlist.resolve_tracks(&snap.tracks);

        // Map original playlist index to compacted resolved-track index.
        let mut resolved_ids = Vec::new();
        let mut mapped_start = 0usize;
        let requested_idx = start_index.max(0) as usize;
        for (orig_idx, maybe_track) in resolved.into_iter().enumerate() {
            if let Some(entry) = maybe_track {
                if orig_idx == requested_idx {
                    mapped_start = resolved_ids.len();
                }
                resolved_ids.push(entry.track.id);
            }
        }
        if resolved_ids.is_empty() {
            self.as_mut().set_error_message(QString::from(
                "This playlist has no playable tracks in the library.",
            ));
            return false;
        }

        if shuffled && self.queue.shuffle() == ShuffleMode::Off {
            self.as_mut().rust_mut().queue.set_shuffle(ShuffleMode::Smart);
            self.as_mut()
                .set_shuffle_mode(QString::from(shuffle_label(ShuffleMode::Smart)));
            self.persist_current_settings();
        }

        self.as_mut()
            .rust_mut()
            .queue
            .set_source_tracks_at(resolved_ids, mapped_start);

        let domain_tracks: Vec<Track> = snap.tracks.into_iter().map(|t| t.track).collect();
        let target_id = if shuffled && start_index < 0 {
            self.as_mut().rust_mut().queue.skip_next(&domain_tracks)
                .or_else(|| self.queue.current())
        } else {
            self.queue.current()
        };

        let ok = match target_id {
            Some(id) => self.as_mut().play_track_by_id(id),
            None => false,
        };
        self.as_mut().notify_queue_changed();
        ok
    }

    fn play(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().eof_handled = false;
        let result = match self.engine.as_ref() {
            Some(engine) => engine.play().map_err(|e| e.to_string()),
            None => Err("Audio output engine is not initialized.".to_string()),
        };
        if let Err(msg) = result {
            self.as_mut().set_error_message(QString::from(msg.as_str()));
        } else {
            self.as_mut().set_error_message(QString::from(""));
        }
        self.as_mut().sync_state();
    }

    fn pause(mut self: Pin<&mut Self>) {
        if let Some(engine) = self.engine.as_ref() {
            if let Err(err) = engine.pause() {
                let msg = err.to_string();
                self.as_mut().set_error_message(QString::from(msg.as_str()));
            }
        }
        self.as_mut().sync_state();
    }

    fn stop(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().eof_handled = false;
        if let Some(engine) = self.engine.as_ref() {
            if let Err(err) = engine.stop() {
                let msg = err.to_string();
                self.as_mut().set_error_message(QString::from(msg.as_str()));
            }
        }
        self.as_mut().sync_state();
    }

    fn toggle_playback(mut self: Pin<&mut Self>) {
        if !*self.has_track() {
            return;
        }
        self.as_mut().rust_mut().eof_handled = false;
        let result = match self.engine.as_ref() {
            Some(engine) => engine
                .toggle_play_pause()
                .map(|_| ())
                .map_err(|e| e.to_string()),
            None => Err("Audio output engine is not initialized.".to_string()),
        };
        if let Err(msg) = result {
            self.as_mut().set_error_message(QString::from(msg.as_str()));
        } else {
            self.as_mut().set_error_message(QString::from(""));
        }
        self.as_mut().sync_state();
    }

    fn next_track(mut self: Pin<&mut Self>) -> bool {
        let domain_tracks = self.domain_tracks();
        let next_id = self.as_mut().rust_mut().queue.skip_next(&domain_tracks);
        let ok = match next_id {
            Some(id) => self.as_mut().play_track_by_id(id),
            None => {
                self.as_mut().stop();
                false
            }
        };
        self.as_mut().notify_queue_changed();
        ok
    }

    fn previous_track(mut self: Pin<&mut Self>) -> bool {
        // Standard player UX: if more than 3 seconds into the track, restart from 0:00.
        if *self.has_track() && *self.position_secs() > 3.0 {
            self.as_mut().seek_to(0.0);
            return true;
        }

        if self.queue.peek_previous().is_some() {
            return self.skip_to_previous_track();
        }
        if *self.has_track() {
            self.as_mut().seek_to(0.0);
            return true;
        }
        false
    }

    fn skip_to_previous_track(mut self: Pin<&mut Self>) -> bool {
        let prev_id = self.as_mut().rust_mut().queue.previous();
        let ok = match prev_id {
            Some(id) => self.as_mut().play_track_by_id(id),
            None => false,
        };
        self.as_mut().notify_queue_changed();
        ok
    }

    fn seek_to(mut self: Pin<&mut Self>, position_secs: f64) {
        if !*self.has_track() {
            return;
        }
        self.as_mut().rust_mut().eof_handled = false;
        let result = match self.engine.as_ref() {
            Some(engine) => engine.seek(position_secs).map_err(|e| e.to_string()),
            None => Err("Audio output engine is not initialized.".to_string()),
        };
        match result {
            Ok(resolved) => {
                self.as_mut().set_position_secs(resolved);
                self.as_mut().set_error_message(QString::from(""));
            }
            Err(msg) => {
                self.as_mut().set_error_message(QString::from(msg.as_str()));
            }
        }
        self.as_mut().sync_state();
        self.as_mut().sync_os_media_controls(true);
    }

    fn seek_relative(mut self: Pin<&mut Self>, delta_secs: f64) {
        if !*self.has_track() || !delta_secs.is_finite() {
            return;
        }
        let duration = *self.duration_secs();
        let target = if duration > 0.0 {
            (*self.position_secs() + delta_secs).clamp(0.0, duration)
        } else {
            (*self.position_secs() + delta_secs).max(0.0)
        };
        self.as_mut().seek_to(target);
    }

    fn apply_volume(mut self: Pin<&mut Self>, volume: f64) {
        let clamped = if volume.is_finite() {
            volume.clamp(0.0, 1.0)
        } else {
            1.0
        };
        if let Some(engine) = self.engine.as_ref() {
            engine.set_volume(clamped as f32);
        }
        if (*self.volume() - clamped).abs() > 1e-4 {
            self.as_mut().set_volume(clamped);
            self.persist_current_settings();
        }
    }

    fn adjust_volume(mut self: Pin<&mut Self>, delta: f64) {
        if !delta.is_finite() {
            return;
        }
        let target = (*self.volume() + delta).clamp(0.0, 1.0);
        self.as_mut().apply_volume(target);
    }

    fn apply_playback_speed(mut self: Pin<&mut Self>, speed: f64) {
        let clamped = if speed.is_finite() {
            speed.clamp(
                music_core::MIN_PLAYBACK_SPEED,
                music_core::MAX_PLAYBACK_SPEED,
            )
        } else {
            1.0
        };
        if let Some(engine) = self.engine.as_ref() {
            engine.set_playback_speed(clamped);
        }
        if (*self.playback_speed() - clamped).abs() > 1e-4 {
            self.as_mut().set_playback_speed(clamped);
            self.persist_current_settings();
        }
    }

    fn sync_state(mut self: Pin<&mut Self>) {
        for (picked_path, is_folder) in drain_pending_ios_picks() {
            let q = QString::from(picked_path.as_str());
            if is_folder {
                self.as_mut().add_music_folder(&q);
            } else {
                self.as_mut().open_file(&q);
            }
        }

        let mut should_auto_advance = false;

        if let Some(snapshot) = self.engine.as_ref().map(|e| e.snapshot()) {
            let is_playing = snapshot.state == PlaybackState::Playing;
            if *self.playing() != is_playing {
                self.as_mut().set_playing(is_playing);
            }

            let state_label = snapshot.state.as_str();
            if self.playback_state().to_string() != state_label {
                self.as_mut().set_playback_state(QString::from(state_label));
            }

            if (*self.position_secs() - snapshot.position_secs).abs() > 1e-3 {
                self.as_mut().set_position_secs(snapshot.position_secs);
            }

            if (*self.duration_secs() - snapshot.duration_secs).abs() > 1e-3 {
                self.as_mut().set_duration_secs(snapshot.duration_secs);
            }

            let reduction_db = if snapshot.limiter_gain < 0.999 {
                20.0 * f64::from(snapshot.limiter_gain.max(1e-4)).log10()
            } else {
                0.0
            };
            if (*self.eq_limiter_reduction_db() - reduction_db).abs() > 0.05 {
                self.as_mut().set_eq_limiter_reduction_db(reduction_db);
            }

            if let Some(err) = snapshot.last_error {
                if self.error_message().to_string() != err {
                    self.as_mut().set_error_message(QString::from(err.as_str()));
                }
            }

            if snapshot.eof_reached && !self.eof_handled {
                should_auto_advance = true;
            }
        }

        if should_auto_advance {
            self.as_mut().rust_mut().eof_handled = true;
            self.as_mut().handle_track_finished();
        }

        // Apply completed off-thread waveform peaks if they match the active track.
        let ready_waveform = self
            .pending_waveform
            .lock()
            .ok()
            .and_then(|mut slot| slot.take());
        if let Some(done) = ready_waveform {
            if done.generation == self.waveform_generation {
                self.as_mut().rust_mut().waveform_peaks = done.peaks.unwrap_or_default();
                if *self.waveform_loading() {
                    self.as_mut().set_waveform_loading(false);
                }
                let next_rev = self.waveform_revision.wrapping_add(1);
                self.as_mut().set_waveform_revision(next_rev);
            }
        }

        // Swap in the high-resolution cover once it is ready, if that track is still playing.
        // Also update `current_artwork_path` so the OS Lock Screen / Now Playing widget
        // upgrades from the 256px thumbnail to the full-resolution cover.
        let ready_artwork = self
            .pending_artwork
            .lock()
            .ok()
            .and_then(|mut slot| slot.take());
        if let Some(done) = ready_artwork {
            if done.generation == self.artwork_generation {
                self.as_mut().rust_mut().current_artwork_path = Some(done.path);
                self.as_mut()
                    .set_current_artwork_url(QString::from(done.url.as_str()));
            }
        }

        // Poll library worker atomics lock-free; only fetch snapshots when revisions change.
        let lib_poll = self.library.as_ref().map(|svc| {
            let (processed, total) = svc.scan_progress();
            (
                svc.is_scanning(),
                processed as i32,
                total as i32,
                svc.revision(),
                svc.playlists_revision(),
            )
        });
        if let Some((scanning, scan_processed, scan_total, rev, pl_rev)) = lib_poll {
            if *self.library_scanning() != scanning {
                self.as_mut().set_library_scanning(scanning);
            }
            if *self.library_scan_processed() != scan_processed {
                self.as_mut().set_library_scan_processed(scan_processed);
            }
            if *self.library_scan_total() != scan_total {
                self.as_mut().set_library_scan_total(scan_total);
            }
            if rev != self.last_library_revision {
                let maybe_snap = self.library.as_ref().map(|svc| svc.snapshot());
                if let Some(snap) = maybe_snap {
                    if let Ok(mut idx) = self.search_index.lock() {
                        *idx = SearchIndex::build(snap.revision, &snap.tracks);
                    }
                    self.as_mut().rust_mut().last_library_revision = snap.revision;
                    self.as_mut().set_library_track_count(snap.tracks.len() as i32);
                    self.as_mut().set_library_album_count(snap.albums.len() as i32);
                    self.as_mut()
                        .set_library_artist_count(snap.artists.len() as i32);
                    self.as_mut().set_library_revision(snap.revision as i32);
                    if let Some(err) = snap.last_error {
                        self.as_mut().set_error_message(QString::from(err.as_str()));
                    }
                }
            }
            if pl_rev != self.last_playlists_revision {
                self.as_mut().rust_mut().last_playlists_revision = pl_rev;
                self.as_mut().set_playlists_revision(pl_rev as i32);
            }
        }

        // Drain inbound OS media-control commands and publish any metadata/state changes.
        self.as_mut().drain_os_media_events();
        self.as_mut().sync_os_media_controls(false);
    }

    fn handle_track_finished(mut self: Pin<&mut Self>) {
        if self.queue.repeat() == RepeatMode::One && *self.has_track() {
            self.as_mut().rust_mut().eof_handled = false;
            if let Some(engine) = self.engine.as_ref() {
                let _ = engine.seek(0.0);
                let _ = engine.play();
            }
            self.as_mut().set_position_secs(0.0);
            return;
        }

        let domain_tracks = self.domain_tracks();
        let next_id = self.as_mut().rust_mut().queue.advance(&domain_tracks);
        if let Some(id) = next_id {
            let _ = self.as_mut().play_track_by_id(id);
        }
        self.as_mut().notify_queue_changed();
    }

    fn clear_error(mut self: Pin<&mut Self>) {
        self.as_mut().set_error_message(QString::from(""));
    }

    fn initial_file_arg(&self) -> QString {
        INITIAL_FILE_ARG
            .get()
            .map(|s| QString::from(s.as_str()))
            .unwrap_or_else(|| QString::from(""))
    }

    fn add_music_folder(mut self: Pin<&mut Self>, path_or_url: &QString) -> bool {
        let path = normalize_local_path(&path_or_url.to_string());
        if !path.is_dir() {
            self.as_mut()
                .set_error_message(QString::from("Selected folder does not exist."));
            return false;
        }
        let result = match self.library.as_ref() {
            Some(svc) => svc.add_folder_async(path).map_err(|e| e.to_string()),
            None => Err("Library service is not initialized.".to_string()),
        };
        match result {
            Ok(()) => {
                self.as_mut().set_library_scanning(true);
                self.as_mut().set_error_message(QString::from(""));
                true
            }
            Err(msg) => {
                self.as_mut().set_error_message(QString::from(msg.as_str()));
                false
            }
        }
    }

    fn pick_music_folder_ios(&self) {
        #[cfg(target_os = "ios")]
        unsafe {
            ios_present_folder_picker(on_ios_document_picked, std::ptr::null_mut());
        }
    }

    fn pick_audio_file_ios(&self) {
        #[cfg(target_os = "ios")]
        unsafe {
            ios_present_audio_file_picker(on_ios_document_picked, std::ptr::null_mut());
        }
    }

    fn trigger_haptic_ios(&self) {
        #[cfg(target_os = "ios")]
        unsafe {
            ios_trigger_haptic_impact();
        }
    }

    fn remove_music_folder(mut self: Pin<&mut Self>, path: &QString) {
        let local = normalize_local_path(&path.to_string());
        if let Some(svc) = self.library.as_ref() {
            if let Err(err) = svc.remove_folder_async(local) {
                let msg = err.to_string();
                self.as_mut().set_error_message(QString::from(msg.as_str()));
            }
        }
    }

    fn rescan_library(mut self: Pin<&mut Self>) {
        if let Some(svc) = self.library.as_ref() {
            match svc.rescan_async() {
                Ok(()) => self.as_mut().set_library_scanning(true),
                Err(err) => {
                    let msg = err.to_string();
                    self.as_mut().set_error_message(QString::from(msg.as_str()));
                }
            }
        }
    }

    fn watched_folders_json(&self) -> QString {
        let folders: Vec<String> = self
            .library
            .as_ref()
            .map(|svc| {
                svc.snapshot()
                    .watched_folders
                    .into_iter()
                    .map(|p| p.to_string_lossy().into_owned())
                    .collect()
            })
            .unwrap_or_default();
        let json = serde_json::to_string(&folders).unwrap_or_else(|_| "[]".to_string());
        QString::from(json.as_str())
    }

    fn library_songs_json(&self, artist_filter: &QString, album_filter: &QString) -> QString {
        let artist_q = artist_filter.to_string().trim().to_lowercase();
        let album_q = album_filter.to_string().trim().to_lowercase();

        let songs: Vec<SongDto> = self
            .library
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
            .unwrap_or_default();

        let json = serde_json::to_string(&songs).unwrap_or_else(|_| "[]".to_string());
        QString::from(json.as_str())
    }

    fn library_albums_json(&self, artist_filter: &QString) -> QString {
        let artist_q = artist_filter.to_string().trim().to_lowercase();
        let albums: Vec<AlbumDto> = self
            .library
            .as_ref()
            .map(|svc| {
                svc.snapshot()
                    .albums
                    .into_iter()
                    .filter(|a| artist_q.is_empty() || a.artist.trim().to_lowercase() == artist_q)
                    .map(|a| AlbumDto {
                        album: a.album,
                        artist: a.artist,
                        track_count: a.track_count,
                        total_duration_secs: a.total_duration_secs,
                        year: a.year,
                        artwork_url: a
                            .artwork_path
                            .as_deref()
                            .map(path_to_file_url)
                            .unwrap_or_default(),
                    })
                    .collect()
            })
            .unwrap_or_default();

        let json = serde_json::to_string(&albums).unwrap_or_else(|_| "[]".to_string());
        QString::from(json.as_str())
    }

    fn library_artists_json(&self) -> QString {
        let artists: Vec<ArtistDto> = self
            .library
            .as_ref()
            .map(|svc| {
                svc.snapshot()
                    .artists
                    .into_iter()
                    .map(|a| ArtistDto {
                        artist: a.artist,
                        album_count: a.album_count,
                        track_count: a.track_count,
                        total_duration_secs: a.total_duration_secs,
                        artwork_url: a
                            .artwork_path
                            .as_deref()
                            .map(path_to_file_url)
                            .unwrap_or_default(),
                    })
                    .collect()
            })
            .unwrap_or_default();

        let json = serde_json::to_string(&artists).unwrap_or_else(|_| "[]".to_string());
        QString::from(json.as_str())
    }

    // -------------------------------------------------------------------------
    // Virtual Playlists + M3U/M3U8 Import & Export
    // -------------------------------------------------------------------------

    fn playlists_json(&self) -> QString {
        let Some(svc) = self.library.as_ref() else {
            return QString::from("[]");
        };
        let snap = svc.snapshot();
        let playlists = svc.playlists();
        let summaries: Vec<PlaylistSummaryDto> = playlists
            .iter()
            .map(|pl| summarize_playlist_dto(pl, &snap.tracks))
            .collect();
        let json = serde_json::to_string(&summaries).unwrap_or_else(|_| "[]".to_string());
        QString::from(json.as_str())
    }

    fn playlist_tracks_json(&self, playlist_id: &QString) -> QString {
        let Ok(pl_uuid) = Uuid::parse_str(playlist_id.to_string().trim()) else {
            return QString::from("[]");
        };
        let Some(svc) = self.library.as_ref() else {
            return QString::from("[]");
        };
        let playlists = svc.playlists();
        let Some(playlist) = playlists.iter().find(|p| p.id == pl_uuid) else {
            return QString::from("[]");
        };
        let snap = svc.snapshot();
        let resolved = playlist.resolve_tracks(&snap.tracks);

        let dtos: Vec<PlaylistTrackDto> = playlist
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
                    missing: true,
                },
            })
            .collect();

        let json = serde_json::to_string(&dtos).unwrap_or_else(|_| "[]".to_string());
        QString::from(json.as_str())
    }

    fn playlist_track_counts_json(&self, track_id: &QString) -> QString {
        let Ok(track_uuid) = Uuid::parse_str(track_id.to_string().trim()) else {
            return QString::from("{}");
        };
        let Some(svc) = self.library.as_ref() else {
            return QString::from("{}");
        };
        let snap = svc.snapshot();
        let mut counts = serde_json::Map::new();
        for playlist in svc.playlists().iter() {
            let count = playlist
                .resolve_tracks(&snap.tracks)
                .into_iter()
                .flatten()
                .filter(|entry| entry.track.id == track_uuid)
                .count();
            if count > 0 {
                counts.insert(playlist.id.to_string(), serde_json::Value::from(count));
            }
        }
        let json = serde_json::Value::Object(counts).to_string();
        QString::from(json.as_str())
    }

    fn create_playlist(mut self: Pin<&mut Self>, name: &QString) -> QString {
        let Some(svc) = self.library.as_ref() else {
            self.as_mut()
                .set_error_message(QString::from("Library service is not initialized."));
            return QString::from("");
        };
        match svc.create_playlist(name.to_string()) {
            Ok(pl) => {
                let id_str = pl.id.to_string();
                self.as_mut().sync_playlists_revision();
                self.as_mut().set_error_message(QString::from(""));
                QString::from(id_str.as_str())
            }
            Err(err) => {
                let msg = err.to_string();
                self.as_mut().set_error_message(QString::from(msg.as_str()));
                QString::from("")
            }
        }
    }

    fn rename_playlist(
        mut self: Pin<&mut Self>,
        playlist_id: &QString,
        new_name: &QString,
    ) -> bool {
        let Ok(pl_uuid) = Uuid::parse_str(playlist_id.to_string().trim()) else {
            return false;
        };
        let Some(svc) = self.library.as_ref() else {
            return false;
        };
        match svc.rename_playlist(pl_uuid, new_name.to_string()) {
            Ok(changed) => {
                if changed {
                    self.as_mut().sync_playlists_revision();
                }
                changed
            }
            Err(err) => {
                let msg = err.to_string();
                self.as_mut().set_error_message(QString::from(msg.as_str()));
                false
            }
        }
    }

    fn delete_playlist(mut self: Pin<&mut Self>, playlist_id: &QString) -> bool {
        let Ok(pl_uuid) = Uuid::parse_str(playlist_id.to_string().trim()) else {
            return false;
        };
        let Some(svc) = self.library.as_ref() else {
            return false;
        };
        match svc.delete_playlist(pl_uuid) {
            Ok(deleted) => {
                if deleted {
                    self.as_mut().sync_playlists_revision();
                }
                deleted
            }
            Err(err) => {
                let msg = err.to_string();
                self.as_mut().set_error_message(QString::from(msg.as_str()));
                false
            }
        }
    }

    fn add_track_to_playlist(
        mut self: Pin<&mut Self>,
        playlist_id: &QString,
        track_id: &QString,
    ) -> bool {
        let Ok(pl_uuid) = Uuid::parse_str(playlist_id.to_string().trim()) else {
            return false;
        };
        let Ok(track_uuid) = Uuid::parse_str(track_id.to_string().trim()) else {
            return false;
        };
        let Some(svc) = self.library.as_ref() else {
            return false;
        };
        match svc.add_track_to_playlist(pl_uuid, track_uuid) {
            Ok(added) => {
                if added {
                    self.as_mut().sync_playlists_revision();
                }
                added
            }
            Err(err) => {
                let msg = err.to_string();
                self.as_mut().set_error_message(QString::from(msg.as_str()));
                false
            }
        }
    }

    fn remove_track_from_playlist(
        mut self: Pin<&mut Self>,
        playlist_id: &QString,
        index: i32,
    ) -> bool {
        if index < 0 {
            return false;
        }
        let Ok(pl_uuid) = Uuid::parse_str(playlist_id.to_string().trim()) else {
            return false;
        };
        let Some(svc) = self.library.as_ref() else {
            return false;
        };
        match svc.remove_track_from_playlist(pl_uuid, index as usize) {
            Ok(removed) => {
                if removed {
                    self.as_mut().sync_playlists_revision();
                }
                removed
            }
            Err(err) => {
                let msg = err.to_string();
                self.as_mut().set_error_message(QString::from(msg.as_str()));
                false
            }
        }
    }

    fn reorder_playlist_track(
        mut self: Pin<&mut Self>,
        playlist_id: &QString,
        from_index: i32,
        to_index: i32,
    ) -> bool {
        if from_index < 0 || to_index < 0 {
            return false;
        }
        let Ok(pl_uuid) = Uuid::parse_str(playlist_id.to_string().trim()) else {
            return false;
        };
        let Some(svc) = self.library.as_ref() else {
            return false;
        };
        match svc.reorder_playlist_track(pl_uuid, from_index as usize, to_index as usize) {
            Ok(ok) => {
                if ok {
                    self.as_mut().sync_playlists_revision();
                }
                ok
            }
            Err(err) => {
                let msg = err.to_string();
                self.as_mut().set_error_message(QString::from(msg.as_str()));
                false
            }
        }
    }

    fn import_playlist_m3u(mut self: Pin<&mut Self>, path_or_url: &QString) -> QString {
        let path = normalize_local_path(&path_or_url.to_string());
        let Some(svc) = self.library.as_ref() else {
            return QString::from("");
        };
        match svc.import_playlist_m3u8(&path) {
            Ok(pl) => {
                let id_str = pl.id.to_string();
                self.as_mut().sync_playlists_revision();
                self.as_mut().set_error_message(QString::from(""));
                QString::from(id_str.as_str())
            }
            Err(err) => {
                let msg = format!("Failed to import playlist: {err}");
                self.as_mut().set_error_message(QString::from(msg.as_str()));
                QString::from("")
            }
        }
    }

    fn export_playlist_m3u(
        mut self: Pin<&mut Self>,
        playlist_id: &QString,
        dest_path_or_url: &QString,
    ) -> bool {
        let Ok(pl_uuid) = Uuid::parse_str(playlist_id.to_string().trim()) else {
            return false;
        };
        let mut dest = normalize_local_path(&dest_path_or_url.to_string());
        if dest.extension().is_none() {
            dest.set_extension("m3u8");
        }
        let Some(svc) = self.library.as_ref() else {
            return false;
        };
        match svc.export_playlist_m3u8(pl_uuid, &dest) {
            Ok(()) => {
                self.as_mut().set_error_message(QString::from(""));
                true
            }
            Err(err) => {
                let msg = format!("Failed to export playlist: {err}");
                self.as_mut().set_error_message(QString::from(msg.as_str()));
                false
            }
        }
    }

    // -------------------------------------------------------------------------
    // Interactive Up Next Queue, Shuffle & Repeat
    // -------------------------------------------------------------------------

    fn play_next(mut self: Pin<&mut Self>, track_id: &QString) -> bool {
        let Ok(uuid) = Uuid::parse_str(track_id.to_string().trim()) else {
            return false;
        };
        self.as_mut().rust_mut().queue.play_next(uuid);
        self.as_mut().notify_queue_changed();
        true
    }

    fn add_to_queue(mut self: Pin<&mut Self>, track_id: &QString) -> bool {
        let Ok(uuid) = Uuid::parse_str(track_id.to_string().trim()) else {
            return false;
        };
        self.as_mut().rust_mut().queue.add_to_queue(uuid);
        self.as_mut().notify_queue_changed();
        true
    }

    fn remove_from_queue(mut self: Pin<&mut Self>, index: i32) -> bool {
        if index < 0 {
            return false;
        }
        let removed = self
            .as_mut()
            .rust_mut()
            .queue
            .remove_from_queue(index as usize)
            .is_some();
        if removed {
            self.as_mut().notify_queue_changed();
        }
        removed
    }

    fn reorder_queue(mut self: Pin<&mut Self>, from_index: i32, to_index: i32) -> bool {
        if from_index < 0 || to_index < 0 {
            return false;
        }
        let ok = self
            .as_mut()
            .rust_mut()
            .queue
            .reorder_queue(from_index as usize, to_index as usize);
        if ok {
            self.as_mut().notify_queue_changed();
        }
        ok
    }

    fn move_queue_item(
        mut self: Pin<&mut Self>,
        from_section: i32,
        from_index: i32,
        to_section: i32,
        to_index: i32,
    ) -> bool {
        let section = |value: i32| match value {
            0 => Some(QueueSection::UpNext),
            1 => Some(QueueSection::Upcoming),
            _ => None,
        };
        let (Some(from), Some(to)) = (section(from_section), section(to_section)) else {
            return false;
        };
        if from_index < 0 || to_index < 0 {
            return false;
        }
        let domain_tracks = self.domain_tracks();
        let moved = self.as_mut().rust_mut().queue.move_item(
            &domain_tracks,
            from,
            from_index as usize,
            to,
            to_index as usize,
        );
        if moved {
            self.as_mut().notify_queue_changed();
        }
        moved
    }

    fn clear_queue(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().queue.clear_queue();
        self.as_mut().notify_queue_changed();
    }

    fn play_queue_index(mut self: Pin<&mut Self>, index: i32) -> bool {
        if index < 0 {
            return false;
        }
        let jumped = self
            .as_mut()
            .rust_mut()
            .queue
            .jump_to_queue_index(index as usize);
        let ok = match jumped {
            Some(id) => self.as_mut().play_track_by_id(id),
            None => false,
        };
        self.as_mut().notify_queue_changed();
        ok
    }

    fn queue_state_json(mut self: Pin<&mut Self>) -> QString {
        let tracks = self
            .library
            .as_ref()
            .map(|svc| svc.snapshot().tracks)
            .unwrap_or_default();
        let by_id: HashMap<Uuid, &IndexedTrack> =
            tracks.iter().map(|entry| (entry.track.id, entry)).collect();
        let domain_tracks: Vec<Track> = tracks.iter().map(|t| t.track.clone()).collect();

        let current_dto = self
            .queue
            .current()
            .and_then(|id| by_id.get(&id))
            .map(|entry| SongDto::from_indexed(entry));

        let up_next_dtos: Vec<SongDto> = self
            .queue
            .up_next()
            .iter()
            .filter_map(|id| by_id.get(id))
            .map(|entry| SongDto::from_indexed(entry))
            .collect();

        let upcoming_ids = self
            .as_mut()
            .rust_mut()
            .queue
            .preview_upcoming(&domain_tracks, QUEUE_UPCOMING_PREVIEW_LIMIT);
        let upcoming_dtos: Vec<SongDto> = upcoming_ids
            .iter()
            .filter_map(|id| by_id.get(id))
            .map(|entry| SongDto::from_indexed(entry))
            .collect();

        let previous_dto = self
            .queue
            .peek_previous()
            .and_then(|id| by_id.get(&id))
            .map(|entry| SongDto::from_indexed(entry));

        let payload = QueueStateDto {
            current: current_dto,
            previous: previous_dto,
            up_next: up_next_dtos,
            upcoming: upcoming_dtos,
        };
        let json = serde_json::to_string(&payload).unwrap_or_else(|_| {
            r#"{"current":null,"previous":null,"upNext":[],"upcoming":[]}"#.to_string()
        });
        QString::from(json.as_str())
    }

    fn cycle_shuffle_mode(mut self: Pin<&mut Self>) {
        let next_mode = match self.queue.shuffle() {
            ShuffleMode::Off => ShuffleMode::Random,
            ShuffleMode::Random => ShuffleMode::Smart,
            ShuffleMode::Smart => ShuffleMode::Off,
        };
        self.as_mut().rust_mut().queue.set_shuffle(next_mode);
        self.as_mut()
            .set_shuffle_mode(QString::from(shuffle_label(next_mode)));
        self.as_mut().notify_queue_changed();
        self.persist_current_settings();
    }

    fn cycle_repeat_mode(mut self: Pin<&mut Self>) {
        let next_mode = match self.queue.repeat() {
            RepeatMode::Off => RepeatMode::All,
            RepeatMode::All => RepeatMode::One,
            RepeatMode::One => RepeatMode::Off,
        };
        self.as_mut().rust_mut().queue.set_repeat(next_mode);
        self.as_mut()
            .set_repeat_mode(QString::from(repeat_label(next_mode)));
        self.as_mut().notify_queue_changed();
        self.persist_current_settings();
    }

    // -------------------------------------------------------------------------
    // Instant Search
    // -------------------------------------------------------------------------

    fn search_library_json(
        &self,
        query: &QString,
        lossless_only: bool,
        min_duration_secs: i32,
        max_duration_secs: i32,
    ) -> QString {
        let Some(svc) = self.library.as_ref() else {
            return QString::from(
                r#"{"elapsedMs":0,"totalSongs":0,"songs":[],"playlists":[],"artists":[],"albums":[]}"#,
            );
        };

        let snap = svc.snapshot();
        let playlists = svc.playlists();
        let filter = SearchFilter {
            lossless_only,
            min_duration_secs: (min_duration_secs >= 0).then_some(min_duration_secs as u64),
            max_duration_secs: (max_duration_secs >= 0).then_some(max_duration_secs as u64),
        };

        let query_str = query.to_string();
        let results = {
            let mut idx = self.search_index.lock().expect("search index lock");
            if idx.revision() != snap.revision || idx.len() != snap.tracks.len() {
                *idx = SearchIndex::build(snap.revision, &snap.tracks);
            }
            let started = Instant::now();
            let res = idx.search(&query_str, &snap.tracks, &playlists, &filter);
            (res, started.elapsed().as_secs_f64() * 1000.0)
        };

        let (indexed_res, elapsed_ms) = results;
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
            .map(|a| ArtistDto {
                artist: a.artist,
                album_count: a.album_count,
                track_count: a.track_count,
                total_duration_secs: a.total_duration_secs,
                artwork_url: a
                    .artwork_path
                    .as_deref()
                    .map(path_to_file_url)
                    .unwrap_or_default(),
            })
            .collect();

        let album_dtos: Vec<AlbumDto> = indexed_res
            .albums
            .into_iter()
            .map(|a| AlbumDto {
                album: a.album,
                artist: a.artist,
                track_count: a.track_count,
                total_duration_secs: a.total_duration_secs,
                year: a.year,
                artwork_url: a
                    .artwork_path
                    .as_deref()
                    .map(path_to_file_url)
                    .unwrap_or_default(),
            })
            .collect();

        let response = SearchResponseDto {
            elapsed_ms,
            total_songs,
            songs,
            playlists: playlist_dtos,
            artists: artist_dtos,
            albums: album_dtos,
        };
        let json = serde_json::to_string(&response).unwrap_or_else(|_| {
            r#"{"elapsedMs":0,"totalSongs":0,"songs":[],"playlists":[],"artists":[],"albums":[]}"#
                .to_string()
        });
        QString::from(json.as_str())
    }

    // -------------------------------------------------------------------------
    // EQ (10-Band Real-Time DSP, Built-In Presets, Custom Profiles & Bypass)
    // -------------------------------------------------------------------------

    fn eq_preset_names(&self) -> QVariant {
        let all = self.eq_bank.all_profiles();
        let list: QList<QVariant> = all
            .iter()
            .map(|preset| QVariant::from(&QString::from(preset.name.as_str())))
            .collect();
        QVariant::from(&list)
    }

    fn eq_profiles_json(&self) -> QString {
        let dtos: Vec<EqProfileDto> = self
            .eq_bank
            .all_profiles()
            .into_iter()
            .map(|p| EqProfileDto {
                gains: p.ten_band_gains(),
                name: p.name,
                built_in: p.built_in,
                preamp_db: p.preamp_db,
            })
            .collect();
        let json = serde_json::to_string(&dtos).unwrap_or_else(|_| "[]".to_string());
        QString::from(json.as_str())
    }

    fn eq_state_json(&self) -> QString {
        let active_profile = EqProfile::from_ten_band_gains(
            self.active_eq_preset().to_string(),
            self.current_eq_preamp,
            self.current_eq_gains,
            *self.eq_active_built_in(),
        );
        let curve_db = sample_eq_response_curve(&active_profile, 64, 48_000.0);
        let dto = EqStateDto {
            active_name: self.active_eq_preset().to_string(),
            built_in: *self.eq_active_built_in(),
            modified: *self.eq_modified(),
            bypassed: *self.eq_bypassed(),
            preamp_db: self.current_eq_preamp,
            frequencies: TEN_BAND_FREQUENCIES_HZ,
            gains: self.current_eq_gains,
            curve_db,
        };
        let json = serde_json::to_string(&dto).unwrap_or_else(|_| "{}".to_string());
        QString::from(json.as_str())
    }

    fn select_eq_preset(mut self: Pin<&mut Self>, name: &QString) {
        let requested = name.to_string();
        let Some(profile) = self.eq_bank.get(&requested) else {
            return;
        };
        self.as_mut().apply_eq_profile_live(&profile, false);
        self.persist_current_settings();
    }

    fn set_eq_bypass(mut self: Pin<&mut Self>, bypassed: bool) {
        if let Some(engine) = self.engine.as_ref() {
            engine.set_eq_bypass(bypassed);
        }
        if *self.eq_bypassed() != bypassed {
            self.as_mut().set_eq_bypassed(bypassed);
            self.as_mut().bump_eq_revision();
            self.persist_current_settings();
        }
    }

    fn set_eq_preamp(mut self: Pin<&mut Self>, preamp_db: f64) {
        let clamped = if preamp_db.is_finite() {
            (preamp_db as f32).clamp(EQ_MIN_GAIN_DB, EQ_MAX_GAIN_DB)
        } else {
            0.0
        };
        if let Some(engine) = self.engine.as_ref() {
            engine.set_eq_preamp_db(clamped);
        }
        self.as_mut().rust_mut().current_eq_preamp = clamped;
        self.as_mut().set_eq_preamp_db(f64::from(clamped));
        self.as_mut().handle_live_eq_edit();
    }

    fn set_eq_band_gain(mut self: Pin<&mut Self>, band_index: i32, gain_db: f64) {
        if !(0..10).contains(&band_index) {
            return;
        }
        let idx = band_index as usize;
        let clamped = if gain_db.is_finite() {
            (gain_db as f32).clamp(EQ_MIN_GAIN_DB, EQ_MAX_GAIN_DB)
        } else {
            0.0
        };
        if let Some(engine) = self.engine.as_ref() {
            engine.set_eq_band_gain_db(idx, clamped);
        }
        self.as_mut().rust_mut().current_eq_gains[idx] = clamped;
        self.as_mut().handle_live_eq_edit();
    }

    fn reset_eq_to_active(mut self: Pin<&mut Self>) {
        let active_name = self.active_eq_preset().to_string();
        if *self.eq_active_built_in() {
            if let Some(profile) = self.eq_bank.get(&active_name) {
                self.as_mut().apply_eq_profile_live(&profile, false);
            }
        } else {
            // For custom profiles, reset sliders to 0 dB flat and persist.
            self.as_mut().rust_mut().current_eq_preamp = 0.0;
            self.as_mut().rust_mut().current_eq_gains = [0.0; 10];
            self.as_mut().set_eq_preamp_db(0.0);
            let flat_copy = EqProfile::from_ten_band_gains(&active_name, 0.0, [0.0; 10], false);
            if let Some(engine) = self.engine.as_ref() {
                engine.set_eq_profile(&flat_copy);
            }
            self.as_mut().handle_live_eq_edit();
        }
    }

    fn create_custom_eq_profile(mut self: Pin<&mut Self>, name: &QString) -> bool {
        let requested = name.to_string();
        let preamp = self.current_eq_preamp;
        let gains = self.current_eq_gains;

        let created = match self.library.as_ref() {
            Some(svc) => svc
                .create_custom_eq_profile(&requested, preamp, gains)
                .map_err(|e| e.to_string()),
            None => self
                .as_mut()
                .rust_mut()
                .eq_bank
                .create_custom(&requested, preamp, gains)
                .map_err(|e| e.to_string()),
        };

        match created {
            Ok(profile) => {
                if let Some(svc) = self.library.as_ref() {
                    let custom = svc.settings().custom_eq_profiles;
                    self.as_mut().rust_mut().eq_bank = EqProfileBank::from_custom(custom);
                }
                self.as_mut().apply_eq_profile_live(&profile, false);
                self.as_mut().set_error_message(QString::from(""));
                true
            }
            Err(msg) => {
                self.as_mut().set_error_message(QString::from(msg.as_str()));
                false
            }
        }
    }

    fn rename_custom_eq_profile(
        mut self: Pin<&mut Self>,
        old_name: &QString,
        new_name: &QString,
    ) -> bool {
        let old_str = old_name.to_string();
        let new_str = new_name.to_string();

        let renamed = match self.library.as_ref() {
            Some(svc) => svc
                .rename_custom_eq_profile(&old_str, &new_str)
                .map_err(|e| e.to_string()),
            None => self
                .as_mut()
                .rust_mut()
                .eq_bank
                .rename_custom(&old_str, &new_str)
                .map_err(|e| e.to_string()),
        };

        match renamed {
            Ok(profile) => {
                if let Some(svc) = self.library.as_ref() {
                    let custom = svc.settings().custom_eq_profiles;
                    self.as_mut().rust_mut().eq_bank = EqProfileBank::from_custom(custom);
                }
                if self
                    .active_eq_preset()
                    .to_string()
                    .eq_ignore_ascii_case(old_str.trim())
                {
                    self.as_mut()
                        .set_active_eq_preset(QString::from(profile.name.as_str()));
                }
                self.as_mut().bump_eq_revision();
                self.as_mut().set_error_message(QString::from(""));
                true
            }
            Err(msg) => {
                self.as_mut().set_error_message(QString::from(msg.as_str()));
                false
            }
        }
    }

    fn delete_custom_eq_profile(mut self: Pin<&mut Self>, name: &QString) -> bool {
        let target = name.to_string();

        let deleted = match self.library.as_ref() {
            Some(svc) => svc
                .delete_custom_eq_profile(&target)
                .map_err(|e| e.to_string()),
            None => self
                .as_mut()
                .rust_mut()
                .eq_bank
                .delete_custom(&target)
                .map_err(|e| e.to_string()),
        };

        match deleted {
            Ok(()) => {
                if let Some(svc) = self.library.as_ref() {
                    let custom = svc.settings().custom_eq_profiles;
                    self.as_mut().rust_mut().eq_bank = EqProfileBank::from_custom(custom);
                }
                if self
                    .active_eq_preset()
                    .to_string()
                    .eq_ignore_ascii_case(target.trim())
                {
                    if let Some(flat) = EqProfile::built_in_by_name("Flat") {
                        self.as_mut().apply_eq_profile_live(&flat, false);
                    }
                } else {
                    self.as_mut().bump_eq_revision();
                }
                self.as_mut().set_error_message(QString::from(""));
                true
            }
            Err(msg) => {
                self.as_mut().set_error_message(QString::from(msg.as_str()));
                false
            }
        }
    }

    fn apply_eq_profile_live(mut self: Pin<&mut Self>, profile: &EqProfile, modified: bool) {
        if let Some(engine) = self.engine.as_ref() {
            engine.set_eq_profile(profile);
        }
        let gains = profile.ten_band_gains();
        self.as_mut().rust_mut().current_eq_preamp = profile.preamp_db;
        self.as_mut().rust_mut().current_eq_gains = gains;
        self.as_mut()
            .set_active_eq_preset(QString::from(profile.name.as_str()));
        self.as_mut().set_eq_preamp_db(f64::from(profile.preamp_db));
        self.as_mut().set_eq_active_built_in(profile.built_in);
        self.as_mut().set_eq_modified(modified);
        self.as_mut().bump_eq_revision();
    }

    fn handle_live_eq_edit(mut self: Pin<&mut Self>) {
        if *self.eq_active_built_in() {
            // Never mutate built-in presets; mark live tweaks as unsaved until saved as custom.
            if !*self.eq_modified() {
                self.as_mut().set_eq_modified(true);
            }
            self.as_mut().bump_eq_revision();
        } else {
            let active_name = self.active_eq_preset().to_string();
            let preamp = self.current_eq_preamp;
            let gains = self.current_eq_gains;
            let _ = self
                .as_mut()
                .rust_mut()
                .eq_bank
                .update_custom(&active_name, preamp, gains);
            self.as_mut().bump_eq_revision();
            self.persist_current_settings();
        }
    }

    fn bump_eq_revision(mut self: Pin<&mut Self>) {
        let next = self.eq_revision.wrapping_add(1);
        self.as_mut().set_eq_revision(next);
    }

    // -------------------------------------------------------------------------
    // Theme Mode, Waveform Peaks & OS Media Controls (Milestone 5)
    // -------------------------------------------------------------------------

    fn apply_theme_mode(mut self: Pin<&mut Self>, mode: &QString) {
        let Some(parsed) = ThemeMode::parse(&mode.to_string()) else {
            return;
        };
        if self.active_theme == parsed {
            return;
        }
        self.as_mut().rust_mut().active_theme = parsed;
        self.as_mut()
            .set_theme_mode(QString::from(parsed.as_key()));
        self.as_mut()
            .set_theme_display_name(QString::from(parsed.display_name()));
        self.persist_current_settings();
    }

    fn cycle_theme_mode(mut self: Pin<&mut Self>) {
        let next = self.active_theme.cycle();
        let key = QString::from(next.as_key());
        self.as_mut().apply_theme_mode(&key);
    }

    fn apply_blur_strength(mut self: Pin<&mut Self>, strength: f64) {
        if !strength.is_finite() {
            return;
        }
        let clamped = strength.clamp(0.0, 1.0);
        if (clamped - *self.blur_strength()).abs() < 1e-6 {
            return;
        }
        self.as_mut().set_blur_strength(clamped);
        self.persist_current_settings();
    }

    fn apply_glow_strength(mut self: Pin<&mut Self>, strength: f64) {
        if !strength.is_finite() {
            return;
        }
        let clamped = strength.clamp(0.0, 1.0);
        if (clamped - *self.glow_strength()).abs() < 1e-6 {
            return;
        }
        self.as_mut().set_glow_strength(clamped);
        self.persist_current_settings();
    }

    fn apply_glow_hover_strength(mut self: Pin<&mut Self>, strength: f64) {
        if !strength.is_finite() {
            return;
        }
        let clamped = strength.clamp(0.0, 1.0);
        if (clamped - *self.glow_hover_strength()).abs() < 1e-6 {
            return;
        }
        self.as_mut().set_glow_hover_strength(clamped);
        self.persist_current_settings();
    }

    fn waveform_peaks_json(&self) -> QString {
        let json = serde_json::to_string(&self.waveform_peaks).unwrap_or_else(|_| "[]".to_string());
        QString::from(json.as_str())
    }

    fn start_waveform_extraction(mut self: Pin<&mut Self>, path: PathBuf) {
        let next_gen = self.waveform_generation.wrapping_add(1);
        self.as_mut().rust_mut().waveform_generation = next_gen;
        self.as_mut().rust_mut().waveform_peaks.clear();
        if let Ok(mut slot) = self.pending_waveform.lock() {
            *slot = None;
        }
        self.as_mut().set_waveform_loading(true);
        let next_rev = self.waveform_revision.wrapping_add(1);
        self.as_mut().set_waveform_revision(next_rev);

        let slot = Arc::clone(&self.pending_waveform);
        let _ = thread::Builder::new()
            .name("music-waveform-worker".into())
            .spawn(move || {
                let peaks = extract_waveform_peaks(&path, DEFAULT_WAVEFORM_BINS)
                    .ok()
                    .map(|wf| wf.peaks);
                if let Ok(mut guard) = slot.lock() {
                    let is_newer = guard
                        .as_ref()
                        .map_or(true, |prev| next_gen >= prev.generation);
                    if is_newer {
                        *guard = Some(PendingWaveform {
                            generation: next_gen,
                            peaks,
                        });
                    }
                }
            });
    }

    /// Library thumbnails are only 256 px, far too small for the full-screen player or the
    /// iOS Lock Screen on a high-DPI screen. The playing track gets a high-resolution copy
    /// cached next to them: returns its path when it already exists, otherwise generates it
    /// off-thread and the UI tick swaps it in for both QML and OS media controls once ready.
    fn request_large_artwork(
        mut self: Pin<&mut Self>,
        track_path: &Path,
        thumbnail: Option<&Path>,
    ) -> Option<PathBuf> {
        let next_gen = self.artwork_generation.wrapping_add(1);
        self.as_mut().rust_mut().artwork_generation = next_gen;
        if let Ok(mut slot) = self.pending_artwork.lock() {
            *slot = None;
        }

        let thumbnail = thumbnail?;
        let hash = thumbnail.file_stem()?.to_str()?;
        let cache = ArtworkCache::new(thumbnail.parent()?.to_path_buf()).ok()?;
        if let Some(large) = cache.resolve_large(hash) {
            return Some(large);
        }

        let slot = Arc::clone(&self.pending_artwork);
        let track_path = track_path.to_path_buf();
        let _ = thread::Builder::new()
            .name("music-artwork-worker".into())
            .spawn(move || {
                let large = extract_track_metadata(&track_path)
                    .ok()
                    .and_then(|meta| meta.artwork)
                    .and_then(|art| cache.store_large(&art.data).ok());
                if let (Some(done), Ok(mut guard)) = (large, slot.lock()) {
                    let url = path_to_file_url(&done.path);
                    *guard = Some(PendingArtwork {
                        generation: next_gen,
                        path: done.path,
                        url,
                    });
                }
            });
        None
    }

    fn drain_os_media_events(mut self: Pin<&mut Self>) {
        let events = self.as_mut().rust_mut().media_session.drain_events();
        for event in events {
            match event {
                MediaControlEvent::Play => self.as_mut().play(),
                MediaControlEvent::Pause => self.as_mut().pause(),
                MediaControlEvent::TogglePlayPause => self.as_mut().toggle_playback(),
                MediaControlEvent::Stop => self.as_mut().stop(),
                MediaControlEvent::Next => {
                    let _ = self.as_mut().next_track();
                }
                MediaControlEvent::Previous => {
                    let _ = self.as_mut().previous_track();
                }
                MediaControlEvent::SeekRelative(delta) => self.as_mut().seek_relative(delta),
                MediaControlEvent::SetPosition(pos) => self.as_mut().seek_to(pos),
                MediaControlEvent::SetVolume(vol) => self.as_mut().apply_volume(vol),
                MediaControlEvent::RaiseWindow => self.as_mut().raise_window_requested(),
                MediaControlEvent::Quit => self.as_mut().stop(),
            }
        }
    }

    fn sync_os_media_controls(mut self: Pin<&mut Self>, force_position_sync: bool) {
        let has_track = *self.has_track();
        let metadata = if has_track {
            let track_id_str = self.current_track_id().to_string();
            let art_url = self.current_artwork_url().to_string();
            let duration = *self.duration_secs();
            Some(MediaMetadata {
                track_id: (!track_id_str.is_empty()).then_some(track_id_str),
                title: self.current_title().to_string(),
                artist: self.current_artist().to_string(),
                album: self.current_album().to_string(),
                duration_secs: (duration > 0.0).then_some(duration),
                artwork_path: self.current_artwork_path.clone(),
                artwork_url: (!art_url.is_empty()).then_some(art_url),
            })
        } else {
            None
        };

        let capabilities = MediaCapabilities {
            can_play: has_track,
            can_pause: has_track,
            can_stop: has_track,
            can_next: *self.can_go_next(),
            can_previous: *self.can_go_previous() || has_track,
            can_seek: has_track && *self.duration_secs() > 0.0,
        };

        let state = match self.playback_state().to_string().as_str() {
            "Playing" => MediaPlaybackState::Playing,
            "Paused" => MediaPlaybackState::Paused,
            _ => MediaPlaybackState::Stopped,
        };
        let status = MediaPlaybackStatus {
            state,
            position_secs: *self.position_secs(),
            playback_rate: *self.playback_speed(),
        };

        let media = &mut self.as_mut().rust_mut().media_session;
        media.sync_metadata(metadata);
        media.sync_capabilities(capabilities);
        media.sync_playback(status, force_position_sync);
    }

    fn play_track_by_id(mut self: Pin<&mut Self>, track_id: Uuid) -> bool {
        let found = self.library.as_ref().and_then(|svc| {
            svc.snapshot()
                .tracks
                .into_iter()
                .find(|entry| entry.track.id == track_id)
        });
        match found {
            Some(entry) => self
                .as_mut()
                .load_and_play_path(&entry.absolute_path, Some(entry.track.id)),
            None => {
                self.as_mut()
                    .set_error_message(QString::from("Queued track is no longer in the library."));
                false
            }
        }
    }

    fn load_and_play_path(
        mut self: Pin<&mut Self>,
        path: &Path,
        track_id: Option<Uuid>,
    ) -> bool {
        self.as_mut().rust_mut().eof_handled = false;

        let load_and_play = match self.engine.as_ref() {
            Some(engine) => match engine.load_file(path) {
                Ok(info) => match engine.play() {
                    Ok(()) => Ok(info),
                    Err(err) => Err(err.to_string()),
                },
                Err(err) => Err(err.to_string()),
            },
            None => Err("Audio output engine is not initialized.".to_string()),
        };

        match load_and_play {
            Ok(info) => {
                let artwork_path = self
                    .library
                    .as_ref()
                    .and_then(|svc| svc.artwork_for_file(path));
                // Shows the high-resolution cover right away when it is cached, else the
                // thumbnail until the large copy has been generated.
                let effective_artwork_path = self
                    .as_mut()
                    .request_large_artwork(path, artwork_path.as_deref())
                    .or_else(|| artwork_path.clone());
                let artwork_url = effective_artwork_path
                    .as_deref()
                    .map(path_to_file_url)
                    .unwrap_or_default();
                // Cached thumbnails are at most 256px, so this is cheap enough to do inline.
                let accents = artwork_path.as_deref().and_then(extract_artwork_accents);
                let (accent, accent_alt) = accents
                    .map(|a| (a.primary.to_hex(), a.secondary.to_hex()))
                    .unwrap_or_default();
                self.as_mut().set_artwork_accent(QString::from(accent.as_str()));
                self.as_mut()
                    .set_artwork_accent_alt(QString::from(accent_alt.as_str()));
                self.as_mut().rust_mut().current_artwork_path = effective_artwork_path;
                let id_str = track_id.map(|u| u.to_string()).unwrap_or_default();
                self.as_mut()
                    .set_current_track_id(QString::from(id_str.as_str()));
                self.as_mut().apply_track_info(path, &info, &artwork_url);
                self.as_mut().start_waveform_extraction(path.to_path_buf());
                self.as_mut().set_error_message(QString::from(""));
                self.as_mut().sync_state();
                self.as_mut().sync_os_media_controls(true);
                true
            }
            Err(msg) => {
                self.as_mut().set_error_message(QString::from(msg.as_str()));
                self.as_mut().sync_state();
                false
            }
        }
    }

    fn apply_track_info(
        mut self: Pin<&mut Self>,
        path: &Path,
        info: &TrackAudioInfo,
        artwork_url: &str,
    ) {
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
        let path_str = path.to_string_lossy();

        self.as_mut().set_has_track(true);
        self.as_mut().set_current_title(QString::from(title));
        self.as_mut().set_current_artist(QString::from(artist));
        self.as_mut().set_current_album(QString::from(album));
        self.as_mut()
            .set_current_file_path(QString::from(path_str.as_ref()));
        self.as_mut()
            .set_current_format(QString::from(info.codec_name.as_str()));
        self.as_mut()
            .set_current_artwork_url(QString::from(artwork_url));
        self.as_mut().set_sample_rate(info.sample_rate as i32);
        self.as_mut().set_channels(info.channels as i32);
        self.as_mut()
            .set_duration_secs(info.duration_secs.unwrap_or(0.0));
        self.as_mut().set_position_secs(0.0);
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

    fn notify_queue_changed(mut self: Pin<&mut Self>) {
        let q_len = self.queue.up_next().len() as i32;
        let can_prev = self.queue.can_go_previous() || *self.has_track();
        let can_next = self.queue.can_go_next();
        let next_rev = self.queue_revision.wrapping_add(1);

        if *self.queue_count() != q_len {
            self.as_mut().set_queue_count(q_len);
        }
        if *self.can_go_previous() != can_prev {
            self.as_mut().set_can_go_previous(can_prev);
        }
        if *self.can_go_next() != can_next {
            self.as_mut().set_can_go_next(can_next);
        }
        self.as_mut().set_queue_revision(next_rev);
    }

    fn sync_playlists_revision(mut self: Pin<&mut Self>) {
        if let Some(rev) = self.library.as_ref().map(|svc| svc.playlists_revision()) {
            self.as_mut().rust_mut().last_playlists_revision = rev;
            self.as_mut().set_playlists_revision(rev as i32);
        }
    }

    fn persist_current_settings(&self) {
        let Some(svc) = self.library.as_ref() else {
            return;
        };
        let mut settings = svc.settings();
        settings.volume = *self.volume() as f32;
        settings.playback_speed = *self.playback_speed();
        settings.active_eq_preset = self.active_eq_preset().to_string();
        settings.eq_bypassed = *self.eq_bypassed();
        settings.custom_eq_profiles = self.eq_bank.custom_profiles().to_vec();
        settings.shuffle_mode = self.queue.shuffle();
        settings.repeat_mode = self.queue.repeat();
        settings.theme_mode = self.active_theme;
        settings.blur_strength = *self.blur_strength();
        settings.glow_strength = *self.glow_strength();
        settings.glow_hover_strength = *self.glow_hover_strength();
        let _ = svc.update_settings_async(settings);
    }
}

fn sample_eq_response_curve(profile: &EqProfile, points: usize, sample_rate: f64) -> Vec<f32> {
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

fn summarize_playlist_dto(playlist: &Playlist, tracks: &[IndexedTrack]) -> PlaylistSummaryDto {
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

fn shuffle_label(mode: ShuffleMode) -> &'static str {
    match mode {
        ShuffleMode::Off => "Off",
        ShuffleMode::Random => "Random",
        ShuffleMode::Smart => "Smart",
    }
}

fn repeat_label(mode: RepeatMode) -> &'static str {
    match mode {
        RepeatMode::Off => "Off",
        RepeatMode::All => "All",
        RepeatMode::One => "One",
    }
}

/// Converts a QML `file://` URL or filesystem path into a normalized local `PathBuf`.
pub(crate) fn normalize_local_path(raw: &str) -> PathBuf {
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

/// Converts a local filesystem path into a properly escaped `file://` URL for QML `Image`.
pub(crate) fn path_to_file_url(path: &Path) -> String {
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

    #[test]
    fn default_controller_loads_builtin_eq_presets_and_queue_defaults() {
        let state = PlayerControllerRust::default();
        assert!(!state.playing);
        assert!(!state.has_track);
        assert_eq!(state.playback_state.to_string(), "Stopped");
        assert_eq!(state.volume, 1.0);
        assert_eq!(state.playback_speed, 1.0);
        assert_eq!(state.active_eq_preset.to_string(), "Flat");
        assert!(!state.eq_bypassed);
        assert!(state.eq_active_built_in);
        assert!(!state.eq_modified);
        assert_eq!(state.repeat_mode.to_string(), "Off");
        assert_eq!(state.shuffle_mode.to_string(), "Off");
        assert_eq!(state.queue_count, 0);
        assert_eq!(state.eq_bank.all_profiles().len(), 7);
        assert_eq!(state.theme_mode.to_string(), "dark");
        assert_eq!(state.theme_display_name.to_string(), "Dark");
        assert!(!state.waveform_loading);
        assert!(state.waveform_peaks.is_empty());
        assert_eq!(state.media_backend_name.to_string(), "noop");
        assert!(state.library.is_some());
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
    fn encodes_local_paths_to_qml_file_urls() {
        assert_eq!(
            path_to_file_url(Path::new("/Users/test/My Art/cover #1.jpg")),
            "file:///Users/test/My%20Art/cover%20%231.jpg"
        );
    }
}
