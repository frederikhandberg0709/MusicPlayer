//! UniFFI facade over [`music_core::AppController`] generating strongly-typed Swift (iOS/macOS)
//! and Kotlin (Android) bindings from a single Rust crate.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};

use music_core::{
    AlbumDto, AppController, AppState as CoreAppState, ArtistDto, EqProfileDto, EqStateDto,
    MediaControlEvent as CoreMediaControlEvent, NoopMediaControlsBackend,
    PlaybackState as CorePlaybackState, PlaylistSummaryDto, PlaylistTrackDto,
    QueueSection as CoreQueueSection, QueueStateDto, RepeatMode as CoreRepeatMode,
    SearchResponseDto, ShuffleMode as CoreShuffleMode, SongDto, ThemeMode as CoreThemeMode,
};
use uuid::Uuid;

uniffi::setup_scaffolding!();

// -----------------------------------------------------------------------------
// FFI Enums
// -----------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PlaybackState {
    Stopped,
    Playing,
    Paused,
}

impl From<CorePlaybackState> for PlaybackState {
    fn from(value: CorePlaybackState) -> Self {
        match value {
            CorePlaybackState::Stopped => Self::Stopped,
            CorePlaybackState::Playing => Self::Playing,
            CorePlaybackState::Paused => Self::Paused,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ShuffleMode {
    Off,
    Random,
    Smart,
}

impl From<CoreShuffleMode> for ShuffleMode {
    fn from(value: CoreShuffleMode) -> Self {
        match value {
            CoreShuffleMode::Off => Self::Off,
            CoreShuffleMode::Random => Self::Random,
            CoreShuffleMode::Smart => Self::Smart,
        }
    }
}

impl From<ShuffleMode> for CoreShuffleMode {
    fn from(value: ShuffleMode) -> Self {
        match value {
            ShuffleMode::Off => Self::Off,
            ShuffleMode::Random => Self::Random,
            ShuffleMode::Smart => Self::Smart,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum RepeatMode {
    Off,
    All,
    One,
}

impl From<CoreRepeatMode> for RepeatMode {
    fn from(value: CoreRepeatMode) -> Self {
        match value {
            CoreRepeatMode::Off => Self::Off,
            CoreRepeatMode::All => Self::All,
            CoreRepeatMode::One => Self::One,
        }
    }
}

impl From<RepeatMode> for CoreRepeatMode {
    fn from(value: RepeatMode) -> Self {
        match value {
            RepeatMode::Off => Self::Off,
            RepeatMode::All => Self::All,
            RepeatMode::One => Self::One,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ThemeMode {
    Light,
    Dark,
    OledBlack,
}

impl From<CoreThemeMode> for ThemeMode {
    fn from(value: CoreThemeMode) -> Self {
        match value {
            CoreThemeMode::Light => Self::Light,
            CoreThemeMode::Dark => Self::Dark,
            CoreThemeMode::OledBlack => Self::OledBlack,
        }
    }
}

impl From<ThemeMode> for CoreThemeMode {
    fn from(value: ThemeMode) -> Self {
        match value {
            ThemeMode::Light => Self::Light,
            ThemeMode::Dark => Self::Dark,
            ThemeMode::OledBlack => Self::OledBlack,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum QueueSection {
    UpNext,
    Upcoming,
}

impl From<QueueSection> for CoreQueueSection {
    fn from(value: QueueSection) -> Self {
        match value {
            QueueSection::UpNext => Self::UpNext,
            QueueSection::Upcoming => Self::Upcoming,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum MediaControlEvent {
    Play,
    Pause,
    TogglePlayPause,
    Stop,
    Next,
    Previous,
    SeekRelative { delta_secs: f64 },
    SetPosition { position_secs: f64 },
    SetVolume { volume: f64 },
}

impl From<MediaControlEvent> for CoreMediaControlEvent {
    fn from(value: MediaControlEvent) -> Self {
        match value {
            MediaControlEvent::Play => Self::Play,
            MediaControlEvent::Pause => Self::Pause,
            MediaControlEvent::TogglePlayPause => Self::TogglePlayPause,
            MediaControlEvent::Stop => Self::Stop,
            MediaControlEvent::Next => Self::Next,
            MediaControlEvent::Previous => Self::Previous,
            MediaControlEvent::SeekRelative { delta_secs } => Self::SeekRelative(delta_secs),
            MediaControlEvent::SetPosition { position_secs } => Self::SetPosition(position_secs),
            MediaControlEvent::SetVolume { volume } => Self::SetVolume(volume),
        }
    }
}

// -----------------------------------------------------------------------------
// FFI Records (Strongly-typed Swift structs & Kotlin data classes)
// -----------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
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
    pub current_artwork_path: Option<String>,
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
    pub queue_count: u32,
    pub queue_revision: u64,
    pub playlists_revision: u64,
    pub error_message: String,
    pub library_scanning: bool,
    pub library_scan_processed: u32,
    pub library_scan_total: u32,
    pub library_track_count: u32,
    pub library_album_count: u32,
    pub library_artist_count: u32,
    pub library_revision: u64,
    pub theme_mode: ThemeMode,
    pub blur_strength: f64,
    pub glow_strength: f64,
    pub glow_hover_strength: f64,
    pub waveform_revision: u64,
    pub waveform_loading: bool,
}

impl From<&CoreAppState> for AppState {
    fn from(s: &CoreAppState) -> Self {
        Self {
            playing: s.playing,
            playback_state: s.playback_state.into(),
            has_track: s.has_track,
            current_track_id: s.current_track_id.clone(),
            current_title: s.current_title.clone(),
            current_artist: s.current_artist.clone(),
            current_album: s.current_album.clone(),
            current_file_path: s.current_file_path.clone(),
            current_format: s.current_format.clone(),
            current_artwork_path: s
                .current_artwork_path
                .as_ref()
                .map(|p| p.to_string_lossy().into_owned()),
            artwork_accent: s.artwork_accent.clone(),
            artwork_accent_alt: s.artwork_accent_alt.clone(),
            sample_rate: s.sample_rate,
            channels: s.channels,
            position_secs: s.position_secs,
            duration_secs: s.duration_secs,
            volume: s.volume,
            playback_speed: s.playback_speed,
            active_eq_preset: s.active_eq_preset.clone(),
            eq_bypassed: s.eq_bypassed,
            eq_preamp_db: s.eq_preamp_db,
            eq_active_built_in: s.eq_active_built_in,
            eq_modified: s.eq_modified,
            eq_limiter_reduction_db: s.eq_limiter_reduction_db,
            eq_revision: s.eq_revision,
            shuffle_mode: s.shuffle_mode.into(),
            repeat_mode: s.repeat_mode.into(),
            can_go_previous: s.can_go_previous,
            can_go_next: s.can_go_next,
            queue_count: s.queue_count as u32,
            queue_revision: s.queue_revision,
            playlists_revision: s.playlists_revision,
            error_message: s.error_message.clone(),
            library_scanning: s.library_scanning,
            library_scan_processed: s.library_scan_processed as u32,
            library_scan_total: s.library_scan_total as u32,
            library_track_count: s.library_track_count as u32,
            library_album_count: s.library_album_count as u32,
            library_artist_count: s.library_artist_count as u32,
            library_revision: s.library_revision,
            theme_mode: s.theme_mode.into(),
            blur_strength: s.blur_strength,
            glow_strength: s.glow_strength,
            glow_hover_strength: s.glow_hover_strength,
            waveform_revision: s.waveform_revision,
            waveform_loading: s.waveform_loading,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct Song {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_secs: u64,
    pub format: String,
    pub lossless: bool,
    pub absolute_path: String,
    pub artwork_path: Option<String>,
    pub track_number: Option<u32>,
    pub year: Option<u32>,
}

impl From<SongDto> for Song {
    fn from(d: SongDto) -> Self {
        Self {
            id: d.id,
            title: d.title,
            artist: d.artist,
            album: d.album,
            duration_secs: d.duration_secs,
            format: d.format,
            lossless: d.lossless,
            absolute_path: d.absolute_path,
            artwork_path: d.artwork_path.map(|p| p.to_string_lossy().into_owned()),
            track_number: d.track_number,
            year: d.year,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct Album {
    pub album: String,
    pub artist: String,
    pub track_count: u32,
    pub total_duration_secs: u64,
    pub year: Option<u32>,
    pub artwork_path: Option<String>,
}

impl From<AlbumDto> for Album {
    fn from(d: AlbumDto) -> Self {
        Self {
            album: d.album,
            artist: d.artist,
            track_count: d.track_count as u32,
            total_duration_secs: d.total_duration_secs,
            year: d.year,
            artwork_path: d.artwork_path.map(|p| p.to_string_lossy().into_owned()),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct Artist {
    pub artist: String,
    pub album_count: u32,
    pub track_count: u32,
    pub total_duration_secs: u64,
    pub artwork_path: Option<String>,
}

impl From<ArtistDto> for Artist {
    fn from(d: ArtistDto) -> Self {
        Self {
            artist: d.artist,
            album_count: d.album_count as u32,
            track_count: d.track_count as u32,
            total_duration_secs: d.total_duration_secs,
            artwork_path: d.artwork_path.map(|p| p.to_string_lossy().into_owned()),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PlaylistSummary {
    pub id: String,
    pub name: String,
    pub track_count: u32,
    pub total_duration_secs: u64,
    pub missing_count: u32,
}

impl From<PlaylistSummaryDto> for PlaylistSummary {
    fn from(d: PlaylistSummaryDto) -> Self {
        Self {
            id: d.id,
            name: d.name,
            track_count: d.track_count as u32,
            total_duration_secs: d.total_duration_secs,
            missing_count: d.missing_count as u32,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PlaylistTrack {
    pub index: u32,
    pub id: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_secs: u64,
    pub format: String,
    pub lossless: bool,
    pub absolute_path: String,
    pub relative_path: String,
    pub artwork_path: Option<String>,
    pub missing: bool,
}

impl From<PlaylistTrackDto> for PlaylistTrack {
    fn from(d: PlaylistTrackDto) -> Self {
        Self {
            index: d.index as u32,
            id: d.id,
            title: d.title,
            artist: d.artist,
            album: d.album,
            duration_secs: d.duration_secs,
            format: d.format,
            lossless: d.lossless,
            absolute_path: d.absolute_path,
            relative_path: d.relative_path,
            artwork_path: d.artwork_path.map(|p| p.to_string_lossy().into_owned()),
            missing: d.missing,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct QueueState {
    pub current: Option<Song>,
    pub previous: Option<Song>,
    pub up_next: Vec<Song>,
    pub upcoming: Vec<Song>,
}

impl From<QueueStateDto> for QueueState {
    fn from(d: QueueStateDto) -> Self {
        Self {
            current: d.current.map(Into::into),
            previous: d.previous.map(Into::into),
            up_next: d.up_next.into_iter().map(Into::into).collect(),
            upcoming: d.upcoming.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SearchResponse {
    pub elapsed_ms: f64,
    pub total_songs: u32,
    pub songs: Vec<Song>,
    pub playlists: Vec<PlaylistSummary>,
    pub artists: Vec<Artist>,
    pub albums: Vec<Album>,
}

impl From<SearchResponseDto> for SearchResponse {
    fn from(d: SearchResponseDto) -> Self {
        Self {
            elapsed_ms: d.elapsed_ms,
            total_songs: d.total_songs as u32,
            songs: d.songs.into_iter().map(Into::into).collect(),
            playlists: d.playlists.into_iter().map(Into::into).collect(),
            artists: d.artists.into_iter().map(Into::into).collect(),
            albums: d.albums.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct EqProfile {
    pub name: String,
    pub built_in: bool,
    pub preamp_db: f32,
    pub gains: Vec<f32>,
}

impl From<EqProfileDto> for EqProfile {
    fn from(d: EqProfileDto) -> Self {
        Self {
            name: d.name,
            built_in: d.built_in,
            preamp_db: d.preamp_db,
            gains: d.gains.to_vec(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct EqState {
    pub active_name: String,
    pub built_in: bool,
    pub modified: bool,
    pub bypassed: bool,
    pub preamp_db: f32,
    pub frequencies: Vec<f32>,
    pub gains: Vec<f32>,
    pub curve_db: Vec<f32>,
}

impl From<EqStateDto> for EqState {
    fn from(d: EqStateDto) -> Self {
        Self {
            active_name: d.active_name,
            built_in: d.built_in,
            modified: d.modified,
            bypassed: d.bypassed,
            preamp_db: d.preamp_db,
            frequencies: d.frequencies.to_vec(),
            gains: d.gains.to_vec(),
            curve_db: d.curve_db,
        }
    }
}

// -----------------------------------------------------------------------------
// FFI Object: MusicPlayerController
// -----------------------------------------------------------------------------

#[derive(uniffi::Object)]
pub struct MusicPlayerController {
    inner: Mutex<AppController>,
}

#[uniffi::export]
impl MusicPlayerController {
    /// Creates a controller whose SQLite library, playlists, settings, and artwork cache
    /// are stored inside `data_dir` (pass iOS Application Support or Android `filesDir`).
    #[uniffi::constructor]
    pub fn new_in_dir(data_dir: String) -> Arc<Self> {
        let controller = AppController::new_in_dir(data_dir, Box::new(NoopMediaControlsBackend));
        Arc::new(Self {
            inner: Mutex::new(controller),
        })
    }

    /// Creates a controller using standard platform-default directories.
    #[uniffi::constructor]
    pub fn new_default() -> Arc<Self> {
        Arc::new(Self {
            inner: Mutex::new(AppController::new_default()),
        })
    }

    /// Polls audio playback, off-thread waveform/artwork jobs, and library scan progress,
    /// returning the latest strongly-typed [`AppState`].
    pub fn sync_state(&self) -> AppState {
        let mut ctrl = self.inner.lock().expect("controller lock");
        let _ = ctrl.sync_state();
        AppState::from(ctrl.state())
    }

    /// Returns the current [`AppState`] snapshot without polling.
    pub fn state(&self) -> AppState {
        let ctrl = self.inner.lock().expect("controller lock");
        AppState::from(ctrl.state())
    }

    /// Dispatches an OS lock-screen / headphone / Bluetooth remote command and returns the updated state.
    pub fn dispatch_media_event(&self, event: MediaControlEvent) -> AppState {
        let mut ctrl = self.inner.lock().expect("controller lock");
        let _ = ctrl.dispatch_media_event(event.into());
        AppState::from(ctrl.state())
    }

    // -- Playback & Transport --

    pub fn open_file(&self, path_or_url: String) -> bool {
        self.inner
            .lock()
            .expect("controller lock")
            .open_file(&path_or_url)
    }

    pub fn play_library_track(&self, absolute_path: String) -> bool {
        self.inner
            .lock()
            .expect("controller lock")
            .play_library_track(&absolute_path)
    }

    pub fn play_track_list(&self, track_ids: Vec<String>, start_index: u32) -> bool {
        let uuids: Vec<Uuid> = track_ids
            .iter()
            .filter_map(|s| Uuid::parse_str(s.trim()).ok())
            .collect();
        self.inner
            .lock()
            .expect("controller lock")
            .play_track_list(&uuids, start_index as usize)
    }

    pub fn play_playlist(
        &self,
        playlist_id: String,
        start_index: Option<u32>,
        shuffled: bool,
    ) -> bool {
        let Ok(uuid) = Uuid::parse_str(playlist_id.trim()) else {
            return false;
        };
        self.inner.lock().expect("controller lock").play_playlist(
            uuid,
            start_index.map(|i| i as usize),
            shuffled,
        )
    }

    pub fn play(&self) {
        self.inner.lock().expect("controller lock").play();
    }

    pub fn pause(&self) {
        self.inner.lock().expect("controller lock").pause();
    }

    pub fn stop(&self) {
        self.inner.lock().expect("controller lock").stop();
    }

    pub fn toggle_playback(&self) {
        self.inner
            .lock()
            .expect("controller lock")
            .toggle_playback();
    }

    pub fn next_track(&self) -> bool {
        self.inner.lock().expect("controller lock").next_track()
    }

    pub fn previous_track(&self) -> bool {
        self.inner
            .lock()
            .expect("controller lock")
            .previous_track()
    }

    pub fn skip_to_previous_track(&self) -> bool {
        self.inner
            .lock()
            .expect("controller lock")
            .skip_to_previous_track()
    }

    pub fn seek_to(&self, position_secs: f64) {
        self.inner
            .lock()
            .expect("controller lock")
            .seek_to(position_secs);
    }

    pub fn seek_relative(&self, delta_secs: f64) {
        self.inner
            .lock()
            .expect("controller lock")
            .seek_relative(delta_secs);
    }

    pub fn apply_volume(&self, volume: f64) {
        self.inner
            .lock()
            .expect("controller lock")
            .apply_volume(volume);
    }

    pub fn adjust_volume(&self, delta: f64) {
        self.inner
            .lock()
            .expect("controller lock")
            .adjust_volume(delta);
    }

    pub fn apply_playback_speed(&self, speed: f64) {
        self.inner
            .lock()
            .expect("controller lock")
            .apply_playback_speed(speed);
    }

    pub fn clear_error(&self) {
        self.inner.lock().expect("controller lock").clear_error();
    }

    // -- Library & Folders --

    pub fn add_music_folder(&self, path_or_url: String) -> bool {
        self.inner
            .lock()
            .expect("controller lock")
            .add_music_folder(&path_or_url)
    }

    pub fn remove_music_folder(&self, path_or_url: String) {
        self.inner
            .lock()
            .expect("controller lock")
            .remove_music_folder(&path_or_url);
    }

    pub fn rescan_library(&self) {
        self.inner.lock().expect("controller lock").rescan_library();
    }

    pub fn watched_folders(&self) -> Vec<String> {
        self.inner
            .lock()
            .expect("controller lock")
            .watched_folders()
    }

    pub fn library_songs(&self, artist_filter: String, album_filter: String) -> Vec<Song> {
        self.inner
            .lock()
            .expect("controller lock")
            .library_songs(&artist_filter, &album_filter)
            .into_iter()
            .map(Into::into)
            .collect()
    }

    pub fn library_albums(&self, artist_filter: String) -> Vec<Album> {
        self.inner
            .lock()
            .expect("controller lock")
            .library_albums(&artist_filter)
            .into_iter()
            .map(Into::into)
            .collect()
    }

    pub fn library_artists(&self) -> Vec<Artist> {
        self.inner
            .lock()
            .expect("controller lock")
            .library_artists()
            .into_iter()
            .map(Into::into)
            .collect()
    }

    // -- Playlists --

    pub fn playlists(&self) -> Vec<PlaylistSummary> {
        self.inner
            .lock()
            .expect("controller lock")
            .playlists()
            .into_iter()
            .map(Into::into)
            .collect()
    }

    pub fn playlist_tracks(&self, playlist_id: String) -> Vec<PlaylistTrack> {
        let Ok(uuid) = Uuid::parse_str(playlist_id.trim()) else {
            return Vec::new();
        };
        self.inner
            .lock()
            .expect("controller lock")
            .playlist_tracks(uuid)
            .into_iter()
            .map(Into::into)
            .collect()
    }

    pub fn playlist_track_counts(&self, track_id: String) -> HashMap<String, u32> {
        let Ok(uuid) = Uuid::parse_str(track_id.trim()) else {
            return HashMap::new();
        };
        self.inner
            .lock()
            .expect("controller lock")
            .playlist_track_counts(uuid)
            .into_iter()
            .map(|(k, v)| (k, v as u32))
            .collect()
    }

    pub fn create_playlist(&self, name: String) -> Option<String> {
        self.inner
            .lock()
            .expect("controller lock")
            .create_playlist(&name)
            .map(|u| u.to_string())
    }

    pub fn rename_playlist(&self, playlist_id: String, new_name: String) -> bool {
        let Ok(uuid) = Uuid::parse_str(playlist_id.trim()) else {
            return false;
        };
        self.inner
            .lock()
            .expect("controller lock")
            .rename_playlist(uuid, &new_name)
    }

    pub fn delete_playlist(&self, playlist_id: String) -> bool {
        let Ok(uuid) = Uuid::parse_str(playlist_id.trim()) else {
            return false;
        };
        self.inner
            .lock()
            .expect("controller lock")
            .delete_playlist(uuid)
    }

    pub fn add_track_to_playlist(&self, playlist_id: String, track_id: String) -> bool {
        let (Ok(pl_uuid), Ok(tr_uuid)) = (
            Uuid::parse_str(playlist_id.trim()),
            Uuid::parse_str(track_id.trim()),
        ) else {
            return false;
        };
        self.inner
            .lock()
            .expect("controller lock")
            .add_track_to_playlist(pl_uuid, tr_uuid)
    }

    pub fn remove_track_from_playlist(&self, playlist_id: String, index: u32) -> bool {
        let Ok(uuid) = Uuid::parse_str(playlist_id.trim()) else {
            return false;
        };
        self.inner
            .lock()
            .expect("controller lock")
            .remove_track_from_playlist(uuid, index as usize)
    }

    pub fn reorder_playlist_track(
        &self,
        playlist_id: String,
        from_index: u32,
        to_index: u32,
    ) -> bool {
        let Ok(uuid) = Uuid::parse_str(playlist_id.trim()) else {
            return false;
        };
        self.inner
            .lock()
            .expect("controller lock")
            .reorder_playlist_track(uuid, from_index as usize, to_index as usize)
    }

    pub fn import_playlist_m3u(&self, path_or_url: String) -> Option<String> {
        self.inner
            .lock()
            .expect("controller lock")
            .import_playlist_m3u(&path_or_url)
            .map(|u| u.to_string())
    }

    pub fn export_playlist_m3u(&self, playlist_id: String, dest_path_or_url: String) -> bool {
        let Ok(uuid) = Uuid::parse_str(playlist_id.trim()) else {
            return false;
        };
        self.inner
            .lock()
            .expect("controller lock")
            .export_playlist_m3u(uuid, &dest_path_or_url)
    }

    // -- Queue, Shuffle & Repeat --

    pub fn play_next(&self, track_id: String) -> bool {
        let Ok(uuid) = Uuid::parse_str(track_id.trim()) else {
            return false;
        };
        self.inner.lock().expect("controller lock").play_next(uuid)
    }

    pub fn add_to_queue(&self, track_id: String) -> bool {
        let Ok(uuid) = Uuid::parse_str(track_id.trim()) else {
            return false;
        };
        self.inner
            .lock()
            .expect("controller lock")
            .add_to_queue(uuid)
    }

    pub fn remove_from_queue(&self, index: u32) -> bool {
        self.inner
            .lock()
            .expect("controller lock")
            .remove_from_queue(index as usize)
    }

    pub fn reorder_queue(&self, from_index: u32, to_index: u32) -> bool {
        self.inner
            .lock()
            .expect("controller lock")
            .reorder_queue(from_index as usize, to_index as usize)
    }

    pub fn move_queue_item(
        &self,
        from_section: QueueSection,
        from_index: u32,
        to_section: QueueSection,
        to_index: u32,
    ) -> bool {
        self.inner
            .lock()
            .expect("controller lock")
            .move_queue_item(
                from_section.into(),
                from_index as usize,
                to_section.into(),
                to_index as usize,
            )
    }

    pub fn clear_queue(&self) {
        self.inner.lock().expect("controller lock").clear_queue();
    }

    pub fn play_queue_index(&self, index: u32) -> bool {
        self.inner
            .lock()
            .expect("controller lock")
            .play_queue_index(index as usize)
    }

    pub fn queue_state(&self) -> QueueState {
        self.inner
            .lock()
            .expect("controller lock")
            .queue_state()
            .into()
    }

    pub fn cycle_shuffle_mode(&self) {
        self.inner
            .lock()
            .expect("controller lock")
            .cycle_shuffle_mode();
    }

    pub fn set_shuffle_mode(&self, mode: ShuffleMode) {
        self.inner
            .lock()
            .expect("controller lock")
            .set_shuffle_mode(mode.into());
    }

    pub fn cycle_repeat_mode(&self) {
        self.inner
            .lock()
            .expect("controller lock")
            .cycle_repeat_mode();
    }

    pub fn set_repeat_mode(&self, mode: RepeatMode) {
        self.inner
            .lock()
            .expect("controller lock")
            .set_repeat_mode(mode.into());
    }

    // -- Search --

    pub fn search_library(
        &self,
        query: String,
        lossless_only: bool,
        min_duration_secs: Option<u64>,
        max_duration_secs: Option<u64>,
    ) -> SearchResponse {
        self.inner
            .lock()
            .expect("controller lock")
            .search_library(&query, lossless_only, min_duration_secs, max_duration_secs)
            .into()
    }

    // -- Equalizer --

    pub fn eq_preset_names(&self) -> Vec<String> {
        self.inner
            .lock()
            .expect("controller lock")
            .eq_preset_names()
    }

    pub fn eq_profiles(&self) -> Vec<EqProfile> {
        self.inner
            .lock()
            .expect("controller lock")
            .eq_profiles()
            .into_iter()
            .map(Into::into)
            .collect()
    }

    pub fn eq_state(&self) -> EqState {
        self.inner
            .lock()
            .expect("controller lock")
            .eq_state()
            .into()
    }

    pub fn select_eq_preset(&self, name: String) {
        self.inner
            .lock()
            .expect("controller lock")
            .select_eq_preset(&name);
    }

    pub fn set_eq_bypass(&self, bypassed: bool) {
        self.inner
            .lock()
            .expect("controller lock")
            .set_eq_bypass(bypassed);
    }

    pub fn set_eq_preamp(&self, preamp_db: f64) {
        self.inner
            .lock()
            .expect("controller lock")
            .set_eq_preamp(preamp_db);
    }

    pub fn set_eq_band_gain(&self, band_index: u32, gain_db: f64) {
        self.inner
            .lock()
            .expect("controller lock")
            .set_eq_band_gain(band_index as usize, gain_db);
    }

    pub fn reset_eq_to_active(&self) {
        self.inner
            .lock()
            .expect("controller lock")
            .reset_eq_to_active();
    }

    pub fn create_custom_eq_profile(&self, name: String) -> bool {
        self.inner
            .lock()
            .expect("controller lock")
            .create_custom_eq_profile(&name)
    }

    pub fn rename_custom_eq_profile(&self, old_name: String, new_name: String) -> bool {
        self.inner
            .lock()
            .expect("controller lock")
            .rename_custom_eq_profile(&old_name, &new_name)
    }

    pub fn delete_custom_eq_profile(&self, name: String) -> bool {
        self.inner
            .lock()
            .expect("controller lock")
            .delete_custom_eq_profile(&name)
    }

    // -- Theme, Appearance & Waveform --

    pub fn apply_theme_mode(&self, mode: ThemeMode) {
        self.inner
            .lock()
            .expect("controller lock")
            .apply_theme_mode(mode.into());
    }

    pub fn cycle_theme_mode(&self) {
        self.inner
            .lock()
            .expect("controller lock")
            .cycle_theme_mode();
    }

    pub fn apply_blur_strength(&self, strength: f64) {
        self.inner
            .lock()
            .expect("controller lock")
            .apply_blur_strength(strength);
    }

    pub fn apply_glow_strength(&self, strength: f64) {
        self.inner
            .lock()
            .expect("controller lock")
            .apply_glow_strength(strength);
    }

    pub fn apply_glow_hover_strength(&self, strength: f64) {
        self.inner
            .lock()
            .expect("controller lock")
            .apply_glow_hover_strength(strength);
    }

    pub fn waveform_peaks(&self) -> Vec<f32> {
        self.inner
            .lock()
            .expect("controller lock")
            .waveform_peaks()
            .to_vec()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::TempDir;

    #[test]
    fn ffi_controller_round_trips_state_playlists_and_eq() {
        let tmp = TempDir::new().unwrap();
        let ctrl = MusicPlayerController::new_in_dir(tmp.path().to_string_lossy().into_owned());

        let state = ctrl.sync_state();
        assert_eq!(state.playback_state, PlaybackState::Stopped);
        assert_eq!(state.active_eq_preset, "Flat");
        assert_eq!(state.theme_mode, ThemeMode::Dark);
        assert_eq!(ctrl.eq_profiles().len(), 7);

        let pl_id = ctrl.create_playlist("Favorites".to_string()).unwrap();
        assert_eq!(ctrl.playlists().len(), 1);
        assert!(ctrl.rename_playlist(pl_id.clone(), "Top Picks".to_string()));
        assert_eq!(ctrl.playlists()[0].name, "Top Picks");

        ctrl.set_eq_band_gain(2, 3.0);
        assert!(ctrl.eq_state().modified);
        assert!(ctrl.create_custom_eq_profile("Warm".to_string()));
        assert_eq!(ctrl.state().active_eq_preset, "Warm");

        let updated = ctrl.dispatch_media_event(MediaControlEvent::SetVolume { volume: 0.75 });
        assert!((updated.volume - 0.75).abs() < 1e-4);

        assert!(ctrl.delete_playlist(pl_id));
    }
}
