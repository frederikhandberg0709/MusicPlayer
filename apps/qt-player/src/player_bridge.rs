use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::OnceLock;

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QList, QString, QVariant};
use music_core::{
    AppSettings, AudioEngine, EqProfile, LibraryService, PlaybackState, ShuffleMode, StoragePaths,
    TrackAudioInfo,
};
use serde::Serialize;

static INITIAL_FILE_ARG: OnceLock<String> = OnceLock::new();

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
    absolute_path: String,
    artwork_url: String,
    track_number: Option<u32>,
    year: Option<u32>,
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
        #[qproperty(QString, current_title, cxx_name = "currentTitle")]
        #[qproperty(QString, current_artist, cxx_name = "currentArtist")]
        #[qproperty(QString, current_album, cxx_name = "currentAlbum")]
        #[qproperty(QString, current_file_path, cxx_name = "currentFilePath")]
        #[qproperty(QString, current_format, cxx_name = "currentFormat")]
        #[qproperty(QString, current_artwork_url, cxx_name = "currentArtworkUrl")]
        #[qproperty(i32, sample_rate, cxx_name = "sampleRate")]
        #[qproperty(i32, channels)]
        #[qproperty(f64, position_secs, cxx_name = "positionSecs")]
        #[qproperty(f64, duration_secs, cxx_name = "durationSecs")]
        #[qproperty(f64, volume)]
        #[qproperty(f64, playback_speed, cxx_name = "playbackSpeed")]
        #[qproperty(QString, active_eq_preset, cxx_name = "activeEqPreset")]
        #[qproperty(QString, shuffle_mode, cxx_name = "shuffleMode")]
        #[qproperty(QString, error_message, cxx_name = "errorMessage")]
        #[qproperty(bool, library_scanning, cxx_name = "libraryScanning")]
        #[qproperty(i32, library_track_count, cxx_name = "libraryTrackCount")]
        #[qproperty(i32, library_album_count, cxx_name = "libraryAlbumCount")]
        #[qproperty(i32, library_artist_count, cxx_name = "libraryArtistCount")]
        #[qproperty(i32, library_revision, cxx_name = "libraryRevision")]
        type PlayerController = super::PlayerControllerRust;

        #[qinvokable]
        #[cxx_name = "openFile"]
        fn open_file(self: Pin<&mut PlayerController>, path_or_url: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "playLibraryTrack"]
        fn play_library_track(self: Pin<&mut PlayerController>, absolute_path: &QString) -> bool;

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
        #[cxx_name = "seekTo"]
        fn seek_to(self: Pin<&mut PlayerController>, position_secs: f64);

        #[qinvokable]
        #[cxx_name = "applyVolume"]
        fn apply_volume(self: Pin<&mut PlayerController>, volume: f64);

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

        #[qinvokable]
        #[cxx_name = "eqPresetNames"]
        fn eq_preset_names(self: &PlayerController) -> QVariant;

        #[qinvokable]
        #[cxx_name = "selectEqPreset"]
        fn select_eq_preset(self: Pin<&mut PlayerController>, name: &QString);

        #[qinvokable]
        #[cxx_name = "cycleShuffleMode"]
        fn cycle_shuffle_mode(self: Pin<&mut PlayerController>);
    }
}

pub struct PlayerControllerRust {
    playing: bool,
    playback_state: QString,
    has_track: bool,
    current_title: QString,
    current_artist: QString,
    current_album: QString,
    current_file_path: QString,
    current_format: QString,
    current_artwork_url: QString,
    sample_rate: i32,
    channels: i32,
    position_secs: f64,
    duration_secs: f64,
    volume: f64,
    playback_speed: f64,
    active_eq_preset: QString,
    shuffle_mode: QString,
    error_message: QString,
    library_scanning: bool,
    library_track_count: i32,
    library_album_count: i32,
    library_artist_count: i32,
    library_revision: i32,
    eq_presets: Vec<EqProfile>,
    shuffle: ShuffleMode,
    engine: Option<AudioEngine>,
    library: Option<LibraryService>,
    last_library_revision: u64,
}

impl Default for PlayerControllerRust {
    fn default() -> Self {
        let storage_paths = default_storage_paths();
        Self::with_storage_paths(storage_paths)
    }
}

impl PlayerControllerRust {
    fn with_storage_paths(storage_paths: Option<StoragePaths>) -> Self {
        let eq_presets = EqProfile::built_in_presets();
        let default_eq = eq_presets
            .first()
            .map(|p| p.name.clone())
            .unwrap_or_else(|| "Flat".to_string());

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
        let active_eq_name = if eq_presets.iter().any(|p| p.name == restored.active_eq_preset) {
            restored.active_eq_preset.clone()
        } else {
            default_eq
        };
        let shuffle = restored.shuffle_mode;

        let engine = match AudioEngine::new() {
            Ok(eng) => {
                eng.set_volume(initial_volume as f32);
                eng.set_playback_speed(initial_speed);
                Some(eng)
            }
            Err(err) => {
                errors.push(format!("Audio output unavailable: {err}"));
                None
            }
        };

        let (scanning, track_count, album_count, artist_count, rev) = library
            .as_ref()
            .map(|svc| {
                let snap = svc.snapshot();
                (
                    snap.scanning,
                    snap.tracks.len() as i32,
                    snap.albums.len() as i32,
                    snap.artists.len() as i32,
                    snap.revision,
                )
            })
            .unwrap_or((false, 0, 0, 0, 0));

        let startup_error = errors.join(" | ");

        Self {
            playing: false,
            playback_state: QString::from(PlaybackState::Stopped.as_str()),
            has_track: false,
            current_title: QString::from("No Track Selected"),
            current_artist: QString::from("Add a music folder or open a file to begin"),
            current_album: QString::from(""),
            current_file_path: QString::from(""),
            current_format: QString::from(""),
            current_artwork_url: QString::from(""),
            sample_rate: 0,
            channels: 0,
            position_secs: 0.0,
            duration_secs: 0.0,
            volume: initial_volume,
            playback_speed: initial_speed,
            active_eq_preset: QString::from(active_eq_name.as_str()),
            shuffle_mode: QString::from(shuffle_label(shuffle)),
            error_message: QString::from(startup_error.as_str()),
            library_scanning: scanning,
            library_track_count: track_count,
            library_album_count: album_count,
            library_artist_count: artist_count,
            library_revision: rev as i32,
            eq_presets,
            shuffle,
            engine,
            library,
            last_library_revision: rev,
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

        let load_and_play = match self.engine.as_ref() {
            Some(engine) => match engine.load_file(&path) {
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
                let artwork_url = self
                    .library
                    .as_ref()
                    .and_then(|svc| svc.artwork_for_file(&path))
                    .map(|p| path_to_file_url(&p))
                    .unwrap_or_default();
                self.as_mut().apply_track_info(&path, &info, &artwork_url);
                self.as_mut().set_error_message(QString::from(""));
                self.as_mut().sync_state();
                true
            }
            Err(msg) => {
                self.as_mut().set_error_message(QString::from(msg.as_str()));
                self.as_mut().sync_state();
                false
            }
        }
    }

    fn play_library_track(self: Pin<&mut Self>, absolute_path: &QString) -> bool {
        self.open_file(absolute_path)
    }

    fn play(mut self: Pin<&mut Self>) {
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

    fn seek_to(mut self: Pin<&mut Self>, position_secs: f64) {
        if !*self.has_track() {
            return;
        }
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

            if let Some(err) = snapshot.last_error {
                if self.error_message().to_string() != err {
                    self.as_mut().set_error_message(QString::from(err.as_str()));
                }
            }
        }

        // Poll library worker atomics lock-free; only fetch snapshot when revision changes.
        let lib_poll = self
            .library
            .as_ref()
            .map(|svc| (svc.is_scanning(), svc.revision()));
        if let Some((scanning, rev)) = lib_poll {
            if *self.library_scanning() != scanning {
                self.as_mut().set_library_scanning(scanning);
            }
            if rev != self.last_library_revision {
                let maybe_snap = self.library.as_ref().map(|svc| svc.snapshot());
                if let Some(snap) = maybe_snap {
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
        }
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
                    .into_iter()
                    .filter(|entry| {
                        let artist_ok = artist_q.is_empty()
                            || entry.track.artist.trim().to_lowercase() == artist_q
                            || entry.track.display_album_artist().trim().to_lowercase() == artist_q;
                        let album_ok = album_q.is_empty()
                            || entry.track.album.trim().to_lowercase() == album_q;
                        artist_ok && album_ok
                    })
                    .map(|entry| SongDto {
                        id: entry.track.id.to_string(),
                        title: entry.track.title,
                        artist: entry.track.artist,
                        album: entry.track.album,
                        duration_secs: entry.track.duration_secs,
                        format: format!("{:?}", entry.track.format).to_uppercase(),
                        absolute_path: entry.absolute_path.to_string_lossy().into_owned(),
                        artwork_url: entry
                            .artwork_path
                            .as_deref()
                            .map(path_to_file_url)
                            .unwrap_or_default(),
                        track_number: entry.track.track_number,
                        year: entry.track.year,
                    })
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

    fn eq_preset_names(&self) -> QVariant {
        let list: QList<QVariant> = self
            .eq_presets
            .iter()
            .map(|preset| QVariant::from(&QString::from(preset.name.as_str())))
            .collect();
        QVariant::from(&list)
    }

    fn select_eq_preset(mut self: Pin<&mut Self>, name: &QString) {
        let requested = name.to_string();
        if self.eq_presets.iter().any(|preset| preset.name == requested) {
            self.as_mut()
                .set_active_eq_preset(QString::from(requested.as_str()));
            self.persist_current_settings();
        }
    }

    fn cycle_shuffle_mode(mut self: Pin<&mut Self>) {
        let next_mode = match self.shuffle {
            ShuffleMode::Off => ShuffleMode::Random,
            ShuffleMode::Random => ShuffleMode::Smart,
            ShuffleMode::Smart => ShuffleMode::Off,
        };
        self.as_mut().rust_mut().shuffle = next_mode;
        self.as_mut()
            .set_shuffle_mode(QString::from(shuffle_label(next_mode)));
        self.persist_current_settings();
    }

    fn persist_current_settings(&self) {
        let Some(svc) = self.library.as_ref() else {
            return;
        };
        let mut settings = svc.settings();
        settings.volume = *self.volume() as f32;
        settings.playback_speed = *self.playback_speed();
        settings.active_eq_preset = self.active_eq_preset().to_string();
        settings.shuffle_mode = self.shuffle;
        let _ = svc.update_settings_async(settings);
    }
}

fn shuffle_label(mode: ShuffleMode) -> &'static str {
    match mode {
        ShuffleMode::Off => "Off",
        ShuffleMode::Random => "Random",
        ShuffleMode::Smart => "Smart",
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
    fn default_controller_loads_builtin_eq_presets() {
        let state = PlayerControllerRust::default();
        assert!(!state.playing);
        assert!(!state.has_track);
        assert_eq!(state.playback_state.to_string(), "Stopped");
        assert_eq!(state.volume, 1.0);
        assert_eq!(state.playback_speed, 1.0);
        assert_eq!(state.active_eq_preset.to_string(), "Flat");
        assert_eq!(state.eq_presets.len(), 7);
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
