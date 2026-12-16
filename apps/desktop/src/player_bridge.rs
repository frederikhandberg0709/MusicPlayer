use std::pin::Pin;
use std::sync::OnceLock;

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QList, QString, QVariant};
use music_core::{
    repeat_label, shuffle_label, AppController, QueueSection, StoragePaths,
};
use uuid::Uuid;

use crate::platform::{create_platform_media_backend, reveal_in_file_manager};

static INITIAL_FILE_ARG: OnceLock<String> = OnceLock::new();

pub fn set_initial_file_arg(path: String) {
    let _ = INITIAL_FILE_ARG.set(path);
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
        #[qproperty(bool, track_loading, cxx_name = "trackLoading")]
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
        #[cxx_name = "revealInFileManager"]
        fn reveal_in_file_manager(self: &PlayerController, absolute_path: &QString) -> bool;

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

        // Theme & Waveform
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
    track_loading: bool,
    media_backend_name: QString,
    core: AppController,
}

impl Default for PlayerControllerRust {
    fn default() -> Self {
        let core = AppController::new(default_storage_paths(), create_platform_media_backend());
        Self::from_core(core)
    }
}

impl PlayerControllerRust {
    fn from_core(core: AppController) -> Self {
        let s = core.state().clone();
        Self {
            playing: s.playing,
            playback_state: QString::from(s.playback_state.as_str()),
            has_track: s.has_track,
            current_track_id: QString::from(s.current_track_id.as_str()),
            current_title: QString::from(s.current_title.as_str()),
            current_artist: QString::from(s.current_artist.as_str()),
            current_album: QString::from(s.current_album.as_str()),
            current_file_path: QString::from(s.current_file_path.as_str()),
            current_format: QString::from(s.current_format.as_str()),
            current_artwork_url: QString::from(s.current_artwork_url.as_str()),
            artwork_accent: QString::from(s.artwork_accent.as_str()),
            artwork_accent_alt: QString::from(s.artwork_accent_alt.as_str()),
            sample_rate: s.sample_rate as i32,
            channels: s.channels as i32,
            position_secs: s.position_secs,
            duration_secs: s.duration_secs,
            volume: s.volume,
            playback_speed: s.playback_speed,
            active_eq_preset: QString::from(s.active_eq_preset.as_str()),
            eq_bypassed: s.eq_bypassed,
            eq_preamp_db: s.eq_preamp_db,
            eq_active_built_in: s.eq_active_built_in,
            eq_modified: s.eq_modified,
            eq_limiter_reduction_db: s.eq_limiter_reduction_db,
            eq_revision: s.eq_revision as i32,
            shuffle_mode: QString::from(shuffle_label(s.shuffle_mode)),
            repeat_mode: QString::from(repeat_label(s.repeat_mode)),
            can_go_previous: s.can_go_previous,
            can_go_next: s.can_go_next,
            queue_count: s.queue_count as i32,
            queue_revision: s.queue_revision as i32,
            playlists_revision: s.playlists_revision as i32,
            error_message: QString::from(s.error_message.as_str()),
            library_scanning: s.library_scanning,
            library_scan_processed: s.library_scan_processed as i32,
            library_scan_total: s.library_scan_total as i32,
            library_track_count: s.library_track_count as i32,
            library_album_count: s.library_album_count as i32,
            library_artist_count: s.library_artist_count as i32,
            library_revision: s.library_revision as i32,
            theme_mode: QString::from(s.theme_mode.as_key()),
            theme_display_name: QString::from(s.theme_mode.display_name()),
            blur_strength: s.blur_strength,
            glow_strength: s.glow_strength,
            glow_hover_strength: s.glow_hover_strength,
            waveform_revision: s.waveform_revision as i32,
            waveform_loading: s.waveform_loading,
            track_loading: s.track_loading,
            media_backend_name: QString::from(s.media_backend_name.as_str()),
            core,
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
    fn sync_qproperties(mut self: Pin<&mut Self>) {
        let s = self.core.state().clone();

        if *self.playing() != s.playing {
            self.as_mut().set_playing(s.playing);
        }
        let pb_label = s.playback_state.as_str();
        if self.playback_state().to_string() != pb_label {
            self.as_mut().set_playback_state(QString::from(pb_label));
        }
        if *self.has_track() != s.has_track {
            self.as_mut().set_has_track(s.has_track);
        }
        if self.current_track_id().to_string() != s.current_track_id {
            self.as_mut()
                .set_current_track_id(QString::from(s.current_track_id.as_str()));
        }
        if self.current_title().to_string() != s.current_title {
            self.as_mut()
                .set_current_title(QString::from(s.current_title.as_str()));
        }
        if self.current_artist().to_string() != s.current_artist {
            self.as_mut()
                .set_current_artist(QString::from(s.current_artist.as_str()));
        }
        if self.current_album().to_string() != s.current_album {
            self.as_mut()
                .set_current_album(QString::from(s.current_album.as_str()));
        }
        if self.current_file_path().to_string() != s.current_file_path {
            self.as_mut()
                .set_current_file_path(QString::from(s.current_file_path.as_str()));
        }
        if self.current_format().to_string() != s.current_format {
            self.as_mut()
                .set_current_format(QString::from(s.current_format.as_str()));
        }
        if self.current_artwork_url().to_string() != s.current_artwork_url {
            self.as_mut()
                .set_current_artwork_url(QString::from(s.current_artwork_url.as_str()));
        }
        if self.artwork_accent().to_string() != s.artwork_accent {
            self.as_mut()
                .set_artwork_accent(QString::from(s.artwork_accent.as_str()));
        }
        if self.artwork_accent_alt().to_string() != s.artwork_accent_alt {
            self.as_mut()
                .set_artwork_accent_alt(QString::from(s.artwork_accent_alt.as_str()));
        }
        if *self.sample_rate() != s.sample_rate as i32 {
            self.as_mut().set_sample_rate(s.sample_rate as i32);
        }
        if *self.channels() != s.channels as i32 {
            self.as_mut().set_channels(s.channels as i32);
        }
        if (*self.position_secs() - s.position_secs).abs() > 1e-6 {
            self.as_mut().set_position_secs(s.position_secs);
        }
        if (*self.duration_secs() - s.duration_secs).abs() > 1e-6 {
            self.as_mut().set_duration_secs(s.duration_secs);
        }
        if (*self.volume() - s.volume).abs() > 1e-6 {
            self.as_mut().set_volume(s.volume);
        }
        if (*self.playback_speed() - s.playback_speed).abs() > 1e-6 {
            self.as_mut().set_playback_speed(s.playback_speed);
        }
        if self.active_eq_preset().to_string() != s.active_eq_preset {
            self.as_mut()
                .set_active_eq_preset(QString::from(s.active_eq_preset.as_str()));
        }
        if *self.eq_bypassed() != s.eq_bypassed {
            self.as_mut().set_eq_bypassed(s.eq_bypassed);
        }
        if (*self.eq_preamp_db() - s.eq_preamp_db).abs() > 1e-6 {
            self.as_mut().set_eq_preamp_db(s.eq_preamp_db);
        }
        if *self.eq_active_built_in() != s.eq_active_built_in {
            self.as_mut().set_eq_active_built_in(s.eq_active_built_in);
        }
        if *self.eq_modified() != s.eq_modified {
            self.as_mut().set_eq_modified(s.eq_modified);
        }
        if (*self.eq_limiter_reduction_db() - s.eq_limiter_reduction_db).abs() > 1e-6 {
            self.as_mut()
                .set_eq_limiter_reduction_db(s.eq_limiter_reduction_db);
        }
        if *self.eq_revision() != s.eq_revision as i32 {
            self.as_mut().set_eq_revision(s.eq_revision as i32);
        }
        let shuf = shuffle_label(s.shuffle_mode);
        if self.shuffle_mode().to_string() != shuf {
            self.as_mut().set_shuffle_mode(QString::from(shuf));
        }
        let rep = repeat_label(s.repeat_mode);
        if self.repeat_mode().to_string() != rep {
            self.as_mut().set_repeat_mode(QString::from(rep));
        }
        if *self.can_go_previous() != s.can_go_previous {
            self.as_mut().set_can_go_previous(s.can_go_previous);
        }
        if *self.can_go_next() != s.can_go_next {
            self.as_mut().set_can_go_next(s.can_go_next);
        }
        if *self.queue_count() != s.queue_count as i32 {
            self.as_mut().set_queue_count(s.queue_count as i32);
        }
        if *self.queue_revision() != s.queue_revision as i32 {
            self.as_mut().set_queue_revision(s.queue_revision as i32);
        }
        if *self.playlists_revision() != s.playlists_revision as i32 {
            self.as_mut()
                .set_playlists_revision(s.playlists_revision as i32);
        }
        if self.error_message().to_string() != s.error_message {
            self.as_mut()
                .set_error_message(QString::from(s.error_message.as_str()));
        }
        if *self.library_scanning() != s.library_scanning {
            self.as_mut().set_library_scanning(s.library_scanning);
        }
        if *self.library_scan_processed() != s.library_scan_processed as i32 {
            self.as_mut()
                .set_library_scan_processed(s.library_scan_processed as i32);
        }
        if *self.library_scan_total() != s.library_scan_total as i32 {
            self.as_mut()
                .set_library_scan_total(s.library_scan_total as i32);
        }
        if *self.library_track_count() != s.library_track_count as i32 {
            self.as_mut()
                .set_library_track_count(s.library_track_count as i32);
        }
        if *self.library_album_count() != s.library_album_count as i32 {
            self.as_mut()
                .set_library_album_count(s.library_album_count as i32);
        }
        if *self.library_artist_count() != s.library_artist_count as i32 {
            self.as_mut()
                .set_library_artist_count(s.library_artist_count as i32);
        }
        if *self.library_revision() != s.library_revision as i32 {
            self.as_mut()
                .set_library_revision(s.library_revision as i32);
        }
        let theme_key = s.theme_mode.as_key();
        if self.theme_mode().to_string() != theme_key {
            self.as_mut().set_theme_mode(QString::from(theme_key));
        }
        let theme_name = s.theme_mode.display_name();
        if self.theme_display_name().to_string() != theme_name {
            self.as_mut()
                .set_theme_display_name(QString::from(theme_name));
        }
        if (*self.blur_strength() - s.blur_strength).abs() > 1e-6 {
            self.as_mut().set_blur_strength(s.blur_strength);
        }
        if (*self.glow_strength() - s.glow_strength).abs() > 1e-6 {
            self.as_mut().set_glow_strength(s.glow_strength);
        }
        if (*self.glow_hover_strength() - s.glow_hover_strength).abs() > 1e-6 {
            self.as_mut()
                .set_glow_hover_strength(s.glow_hover_strength);
        }
        if *self.waveform_revision() != s.waveform_revision as i32 {
            self.as_mut()
                .set_waveform_revision(s.waveform_revision as i32);
        }
        if *self.waveform_loading() != s.waveform_loading {
            self.as_mut().set_waveform_loading(s.waveform_loading);
        }
        if *self.track_loading() != s.track_loading {
            self.as_mut().set_track_loading(s.track_loading);
        }
    }

    // -------------------------------------------------------------------------
    // Playback & Transport
    // -------------------------------------------------------------------------

    fn open_file(mut self: Pin<&mut Self>, path_or_url: &QString) -> bool {
        let ok = self
            .as_mut()
            .rust_mut()
            .core
            .open_file(&path_or_url.to_string());
        self.as_mut().sync_qproperties();
        ok
    }

    fn play_library_track(mut self: Pin<&mut Self>, absolute_path: &QString) -> bool {
        let ok = self
            .as_mut()
            .rust_mut()
            .core
            .play_library_track(&absolute_path.to_string());
        self.as_mut().sync_qproperties();
        ok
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
        let start = start_index.max(0) as usize;
        let ok = self
            .as_mut()
            .rust_mut()
            .core
            .play_track_list(&ids, start);
        self.as_mut().sync_qproperties();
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
        let start = (start_index >= 0).then_some(start_index as usize);
        let ok = self
            .as_mut()
            .rust_mut()
            .core
            .play_playlist(pl_uuid, start, shuffled);
        self.as_mut().sync_qproperties();
        ok
    }

    fn play(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().core.play();
        self.as_mut().sync_qproperties();
    }

    fn pause(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().core.pause();
        self.as_mut().sync_qproperties();
    }

    fn stop(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().core.stop();
        self.as_mut().sync_qproperties();
    }

    fn toggle_playback(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().core.toggle_playback();
        self.as_mut().sync_qproperties();
    }

    fn next_track(mut self: Pin<&mut Self>) -> bool {
        let ok = self.as_mut().rust_mut().core.next_track();
        self.as_mut().sync_qproperties();
        ok
    }

    fn previous_track(mut self: Pin<&mut Self>) -> bool {
        let ok = self.as_mut().rust_mut().core.previous_track();
        self.as_mut().sync_qproperties();
        ok
    }

    fn skip_to_previous_track(mut self: Pin<&mut Self>) -> bool {
        let ok = self.as_mut().rust_mut().core.skip_to_previous_track();
        self.as_mut().sync_qproperties();
        ok
    }

    fn seek_to(mut self: Pin<&mut Self>, position_secs: f64) {
        self.as_mut().rust_mut().core.seek_to(position_secs);
        self.as_mut().sync_qproperties();
    }

    fn seek_relative(mut self: Pin<&mut Self>, delta_secs: f64) {
        self.as_mut().rust_mut().core.seek_relative(delta_secs);
        self.as_mut().sync_qproperties();
    }

    fn apply_volume(mut self: Pin<&mut Self>, volume: f64) {
        self.as_mut().rust_mut().core.apply_volume(volume);
        self.as_mut().sync_qproperties();
    }

    fn adjust_volume(mut self: Pin<&mut Self>, delta: f64) {
        self.as_mut().rust_mut().core.adjust_volume(delta);
        self.as_mut().sync_qproperties();
    }

    fn apply_playback_speed(mut self: Pin<&mut Self>, speed: f64) {
        self.as_mut().rust_mut().core.apply_playback_speed(speed);
        self.as_mut().sync_qproperties();
    }

    fn sync_state(mut self: Pin<&mut Self>) {
        let outcome = self.as_mut().rust_mut().core.sync_state();
        self.as_mut().sync_qproperties();
        if outcome.raise_window_requested {
            self.as_mut().raise_window_requested();
        }
    }

    fn clear_error(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().core.clear_error();
        self.as_mut().sync_qproperties();
    }

    fn initial_file_arg(&self) -> QString {
        INITIAL_FILE_ARG
            .get()
            .map(|s| QString::from(s.as_str()))
            .unwrap_or_else(|| QString::from(""))
    }

    // -------------------------------------------------------------------------
    // Library & Folders
    // -------------------------------------------------------------------------

    fn add_music_folder(mut self: Pin<&mut Self>, path_or_url: &QString) -> bool {
        let ok = self
            .as_mut()
            .rust_mut()
            .core
            .add_music_folder(&path_or_url.to_string());
        self.as_mut().sync_qproperties();
        ok
    }

    fn remove_music_folder(mut self: Pin<&mut Self>, path: &QString) {
        self.as_mut()
            .rust_mut()
            .core
            .remove_music_folder(&path.to_string());
        self.as_mut().sync_qproperties();
    }

    fn rescan_library(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().core.rescan_library();
        self.as_mut().sync_qproperties();
    }

    fn watched_folders_json(&self) -> QString {
        let folders = self.core.watched_folders();
        let json = serde_json::to_string(&folders).unwrap_or_else(|_| "[]".to_string());
        QString::from(json.as_str())
    }

    fn library_songs_json(&self, artist_filter: &QString, album_filter: &QString) -> QString {
        let songs = self
            .core
            .library_songs(&artist_filter.to_string(), &album_filter.to_string());
        let json = serde_json::to_string(&songs).unwrap_or_else(|_| "[]".to_string());
        QString::from(json.as_str())
    }

    fn library_albums_json(&self, artist_filter: &QString) -> QString {
        let albums = self.core.library_albums(&artist_filter.to_string());
        let json = serde_json::to_string(&albums).unwrap_or_else(|_| "[]".to_string());
        QString::from(json.as_str())
    }

    fn library_artists_json(&self) -> QString {
        let artists = self.core.library_artists();
        let json = serde_json::to_string(&artists).unwrap_or_else(|_| "[]".to_string());
        QString::from(json.as_str())
    }

    // -------------------------------------------------------------------------
    // Virtual Playlists + M3U/M3U8 Import & Export
    // -------------------------------------------------------------------------

    fn playlists_json(&self) -> QString {
        let playlists = self.core.playlists();
        let json = serde_json::to_string(&playlists).unwrap_or_else(|_| "[]".to_string());
        QString::from(json.as_str())
    }

    fn playlist_tracks_json(&self, playlist_id: &QString) -> QString {
        let Ok(pl_uuid) = Uuid::parse_str(playlist_id.to_string().trim()) else {
            return QString::from("[]");
        };
        let tracks = self.core.playlist_tracks(pl_uuid);
        let json = serde_json::to_string(&tracks).unwrap_or_else(|_| "[]".to_string());
        QString::from(json.as_str())
    }

    fn playlist_track_counts_json(&self, track_id: &QString) -> QString {
        let Ok(track_uuid) = Uuid::parse_str(track_id.to_string().trim()) else {
            return QString::from("{}");
        };
        let counts = self.core.playlist_track_counts(track_uuid);
        let json = serde_json::to_string(&counts).unwrap_or_else(|_| "{}".to_string());
        QString::from(json.as_str())
    }

    fn create_playlist(mut self: Pin<&mut Self>, name: &QString) -> QString {
        let id = self
            .as_mut()
            .rust_mut()
            .core
            .create_playlist(&name.to_string());
        self.as_mut().sync_qproperties();
        id.map(|u| QString::from(u.to_string().as_str()))
            .unwrap_or_else(|| QString::from(""))
    }

    fn rename_playlist(
        mut self: Pin<&mut Self>,
        playlist_id: &QString,
        new_name: &QString,
    ) -> bool {
        let Ok(pl_uuid) = Uuid::parse_str(playlist_id.to_string().trim()) else {
            return false;
        };
        let ok = self
            .as_mut()
            .rust_mut()
            .core
            .rename_playlist(pl_uuid, &new_name.to_string());
        self.as_mut().sync_qproperties();
        ok
    }

    fn delete_playlist(mut self: Pin<&mut Self>, playlist_id: &QString) -> bool {
        let Ok(pl_uuid) = Uuid::parse_str(playlist_id.to_string().trim()) else {
            return false;
        };
        let ok = self.as_mut().rust_mut().core.delete_playlist(pl_uuid);
        self.as_mut().sync_qproperties();
        ok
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
        let ok = self
            .as_mut()
            .rust_mut()
            .core
            .add_track_to_playlist(pl_uuid, track_uuid);
        self.as_mut().sync_qproperties();
        ok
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
        let ok = self
            .as_mut()
            .rust_mut()
            .core
            .remove_track_from_playlist(pl_uuid, index as usize);
        self.as_mut().sync_qproperties();
        ok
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
        let ok = self.as_mut().rust_mut().core.reorder_playlist_track(
            pl_uuid,
            from_index as usize,
            to_index as usize,
        );
        self.as_mut().sync_qproperties();
        ok
    }

    fn import_playlist_m3u(mut self: Pin<&mut Self>, path_or_url: &QString) -> QString {
        let id = self
            .as_mut()
            .rust_mut()
            .core
            .import_playlist_m3u(&path_or_url.to_string());
        self.as_mut().sync_qproperties();
        id.map(|u| QString::from(u.to_string().as_str()))
            .unwrap_or_else(|| QString::from(""))
    }

    fn export_playlist_m3u(
        mut self: Pin<&mut Self>,
        playlist_id: &QString,
        dest_path_or_url: &QString,
    ) -> bool {
        let Ok(pl_uuid) = Uuid::parse_str(playlist_id.to_string().trim()) else {
            return false;
        };
        let ok = self
            .as_mut()
            .rust_mut()
            .core
            .export_playlist_m3u(pl_uuid, &dest_path_or_url.to_string());
        self.as_mut().sync_qproperties();
        ok
    }

    // -------------------------------------------------------------------------
    // Interactive Up Next Queue, Shuffle & Repeat
    // -------------------------------------------------------------------------

    fn play_next(mut self: Pin<&mut Self>, track_id: &QString) -> bool {
        let Ok(uuid) = Uuid::parse_str(track_id.to_string().trim()) else {
            return false;
        };
        let ok = self.as_mut().rust_mut().core.play_next(uuid);
        self.as_mut().sync_qproperties();
        ok
    }

    fn add_to_queue(mut self: Pin<&mut Self>, track_id: &QString) -> bool {
        let Ok(uuid) = Uuid::parse_str(track_id.to_string().trim()) else {
            return false;
        };
        let ok = self.as_mut().rust_mut().core.add_to_queue(uuid);
        self.as_mut().sync_qproperties();
        ok
    }

    fn remove_from_queue(mut self: Pin<&mut Self>, index: i32) -> bool {
        if index < 0 {
            return false;
        }
        let ok = self
            .as_mut()
            .rust_mut()
            .core
            .remove_from_queue(index as usize);
        self.as_mut().sync_qproperties();
        ok
    }

    fn reorder_queue(mut self: Pin<&mut Self>, from_index: i32, to_index: i32) -> bool {
        if from_index < 0 || to_index < 0 {
            return false;
        }
        let ok = self
            .as_mut()
            .rust_mut()
            .core
            .reorder_queue(from_index as usize, to_index as usize);
        self.as_mut().sync_qproperties();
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
        let ok = self.as_mut().rust_mut().core.move_queue_item(
            from,
            from_index as usize,
            to,
            to_index as usize,
        );
        self.as_mut().sync_qproperties();
        ok
    }

    fn clear_queue(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().core.clear_queue();
        self.as_mut().sync_qproperties();
    }

    fn play_queue_index(mut self: Pin<&mut Self>, index: i32) -> bool {
        if index < 0 {
            return false;
        }
        let ok = self
            .as_mut()
            .rust_mut()
            .core
            .play_queue_index(index as usize);
        self.as_mut().sync_qproperties();
        ok
    }

    fn reveal_in_file_manager(&self, absolute_path: &QString) -> bool {
        let path = absolute_path.to_string();
        let path = path.trim();
        if path.is_empty() {
            return false;
        }
        reveal_in_file_manager(std::path::Path::new(path))
    }

    fn queue_state_json(mut self: Pin<&mut Self>) -> QString {
        let payload = self.as_mut().rust_mut().core.queue_state();
        let json = serde_json::to_string(&payload).unwrap_or_else(|_| {
            r#"{"current":null,"previous":null,"upNext":[],"upcoming":[]}"#.to_string()
        });
        QString::from(json.as_str())
    }

    fn cycle_shuffle_mode(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().core.cycle_shuffle_mode();
        self.as_mut().sync_qproperties();
    }

    fn cycle_repeat_mode(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().core.cycle_repeat_mode();
        self.as_mut().sync_qproperties();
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
        let response = self.core.search_library(
            &query.to_string(),
            lossless_only,
            (min_duration_secs >= 0).then_some(min_duration_secs as u64),
            (max_duration_secs >= 0).then_some(max_duration_secs as u64),
        );
        let json = serde_json::to_string(&response).unwrap_or_else(|_| {
            r#"{"elapsedMs":0,"totalSongs":0,"songs":[],"playlists":[],"artists":[],"albums":[]}"#
                .to_string()
        });
        QString::from(json.as_str())
    }

    // -------------------------------------------------------------------------
    // EQ
    // -------------------------------------------------------------------------

    fn eq_preset_names(&self) -> QVariant {
        let names = self.core.eq_preset_names();
        let list: QList<QVariant> = names
            .iter()
            .map(|name| QVariant::from(&QString::from(name.as_str())))
            .collect();
        QVariant::from(&list)
    }

    fn eq_profiles_json(&self) -> QString {
        let profiles = self.core.eq_profiles();
        let json = serde_json::to_string(&profiles).unwrap_or_else(|_| "[]".to_string());
        QString::from(json.as_str())
    }

    fn eq_state_json(&self) -> QString {
        let state = self.core.eq_state();
        let json = serde_json::to_string(&state).unwrap_or_else(|_| "{}".to_string());
        QString::from(json.as_str())
    }

    fn select_eq_preset(mut self: Pin<&mut Self>, name: &QString) {
        self.as_mut()
            .rust_mut()
            .core
            .select_eq_preset(&name.to_string());
        self.as_mut().sync_qproperties();
    }

    fn set_eq_bypass(mut self: Pin<&mut Self>, bypassed: bool) {
        self.as_mut().rust_mut().core.set_eq_bypass(bypassed);
        self.as_mut().sync_qproperties();
    }

    fn set_eq_preamp(mut self: Pin<&mut Self>, preamp_db: f64) {
        self.as_mut().rust_mut().core.set_eq_preamp(preamp_db);
        self.as_mut().sync_qproperties();
    }

    fn set_eq_band_gain(mut self: Pin<&mut Self>, band_index: i32, gain_db: f64) {
        if band_index < 0 {
            return;
        }
        self.as_mut()
            .rust_mut()
            .core
            .set_eq_band_gain(band_index as usize, gain_db);
        self.as_mut().sync_qproperties();
    }

    fn reset_eq_to_active(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().core.reset_eq_to_active();
        self.as_mut().sync_qproperties();
    }

    fn create_custom_eq_profile(mut self: Pin<&mut Self>, name: &QString) -> bool {
        let ok = self
            .as_mut()
            .rust_mut()
            .core
            .create_custom_eq_profile(&name.to_string());
        self.as_mut().sync_qproperties();
        ok
    }

    fn rename_custom_eq_profile(
        mut self: Pin<&mut Self>,
        old_name: &QString,
        new_name: &QString,
    ) -> bool {
        let ok = self
            .as_mut()
            .rust_mut()
            .core
            .rename_custom_eq_profile(&old_name.to_string(), &new_name.to_string());
        self.as_mut().sync_qproperties();
        ok
    }

    fn delete_custom_eq_profile(mut self: Pin<&mut Self>, name: &QString) -> bool {
        let ok = self
            .as_mut()
            .rust_mut()
            .core
            .delete_custom_eq_profile(&name.to_string());
        self.as_mut().sync_qproperties();
        ok
    }

    // -------------------------------------------------------------------------
    // Theme & Waveform
    // -------------------------------------------------------------------------

    fn apply_theme_mode(mut self: Pin<&mut Self>, mode: &QString) {
        self.as_mut()
            .rust_mut()
            .core
            .apply_theme_mode_key(&mode.to_string());
        self.as_mut().sync_qproperties();
    }

    fn cycle_theme_mode(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().core.cycle_theme_mode();
        self.as_mut().sync_qproperties();
    }

    fn apply_blur_strength(mut self: Pin<&mut Self>, strength: f64) {
        self.as_mut().rust_mut().core.apply_blur_strength(strength);
        self.as_mut().sync_qproperties();
    }

    fn apply_glow_strength(mut self: Pin<&mut Self>, strength: f64) {
        self.as_mut().rust_mut().core.apply_glow_strength(strength);
        self.as_mut().sync_qproperties();
    }

    fn apply_glow_hover_strength(mut self: Pin<&mut Self>, strength: f64) {
        self.as_mut()
            .rust_mut()
            .core
            .apply_glow_hover_strength(strength);
        self.as_mut().sync_qproperties();
    }

    fn waveform_peaks_json(&self) -> QString {
        let json = serde_json::to_string(self.core.waveform_peaks())
            .unwrap_or_else(|_| "[]".to_string());
        QString::from(json.as_str())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use music_core::{normalize_local_path, path_to_file_url};
    use std::path::{Path, PathBuf};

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
        assert_eq!(state.core.eq_bank().all_profiles().len(), 7);
        assert_eq!(state.theme_mode.to_string(), "dark");
        assert_eq!(state.theme_display_name.to_string(), "Dark");
        assert!(!state.waveform_loading);
        assert!(state.core.waveform_peaks().is_empty());
        assert_eq!(state.media_backend_name.to_string(), "noop");
        assert!(state.core.has_library());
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
