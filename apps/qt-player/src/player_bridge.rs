use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::OnceLock;

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QList, QString, QVariant};
use music_core::{AudioEngine, EqProfile, PlaybackState, ShuffleMode, TrackAudioInfo};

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
        #[qproperty(QString, current_title, cxx_name = "currentTitle")]
        #[qproperty(QString, current_artist, cxx_name = "currentArtist")]
        #[qproperty(QString, current_album, cxx_name = "currentAlbum")]
        #[qproperty(QString, current_file_path, cxx_name = "currentFilePath")]
        #[qproperty(QString, current_format, cxx_name = "currentFormat")]
        #[qproperty(i32, sample_rate, cxx_name = "sampleRate")]
        #[qproperty(i32, channels)]
        #[qproperty(f64, position_secs, cxx_name = "positionSecs")]
        #[qproperty(f64, duration_secs, cxx_name = "durationSecs")]
        #[qproperty(f64, volume)]
        #[qproperty(f64, playback_speed, cxx_name = "playbackSpeed")]
        #[qproperty(QString, active_eq_preset, cxx_name = "activeEqPreset")]
        #[qproperty(QString, shuffle_mode, cxx_name = "shuffleMode")]
        #[qproperty(QString, error_message, cxx_name = "errorMessage")]
        type PlayerController = super::PlayerControllerRust;

        #[qinvokable]
        #[cxx_name = "openFile"]
        fn open_file(self: Pin<&mut PlayerController>, path_or_url: &QString) -> bool;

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
    sample_rate: i32,
    channels: i32,
    position_secs: f64,
    duration_secs: f64,
    volume: f64,
    playback_speed: f64,
    active_eq_preset: QString,
    shuffle_mode: QString,
    error_message: QString,
    eq_presets: Vec<EqProfile>,
    shuffle: ShuffleMode,
    engine: Option<AudioEngine>,
}

impl Default for PlayerControllerRust {
    fn default() -> Self {
        let eq_presets = EqProfile::built_in_presets();
        let active_eq_preset = eq_presets
            .first()
            .map(|p| QString::from(p.name.as_str()))
            .unwrap_or_else(|| QString::from("Flat"));

        let (engine, startup_error) = match AudioEngine::new() {
            Ok(eng) => (Some(eng), String::new()),
            Err(err) => (None, format!("Audio output unavailable: {err}")),
        };

        Self {
            playing: false,
            playback_state: QString::from(PlaybackState::Stopped.as_str()),
            has_track: false,
            current_title: QString::from("No Track Selected"),
            current_artist: QString::from("Open a local audio file to begin"),
            current_album: QString::from(""),
            current_file_path: QString::from(""),
            current_format: QString::from(""),
            sample_rate: 0,
            channels: 0,
            position_secs: 0.0,
            duration_secs: 0.0,
            volume: 1.0,
            playback_speed: 1.0,
            active_eq_preset,
            shuffle_mode: QString::from("Off"),
            error_message: QString::from(startup_error.as_str()),
            eq_presets,
            shuffle: ShuffleMode::Off,
            engine,
        }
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
                self.as_mut().apply_track_info(&path, &info);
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
            Some(engine) => engine.toggle_play_pause().map(|_| ()).map_err(|e| e.to_string()),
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
        }
    }

    fn sync_state(mut self: Pin<&mut Self>) {
        let Some(snapshot) = self.engine.as_ref().map(|e| e.snapshot()) else {
            return;
        };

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

    fn clear_error(mut self: Pin<&mut Self>) {
        self.as_mut().set_error_message(QString::from(""));
    }

    fn initial_file_arg(&self) -> QString {
        INITIAL_FILE_ARG
            .get()
            .map(|s| QString::from(s.as_str()))
            .unwrap_or_else(|| QString::from(""))
    }

    fn apply_track_info(mut self: Pin<&mut Self>, path: &Path, info: &TrackAudioInfo) {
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
        }
    }

    fn cycle_shuffle_mode(mut self: Pin<&mut Self>) {
        let next_mode = match self.shuffle {
            ShuffleMode::Off => ShuffleMode::Random,
            ShuffleMode::Random => ShuffleMode::Smart,
            ShuffleMode::Smart => ShuffleMode::Off,
        };
        self.as_mut().rust_mut().shuffle = next_mode;
        let label = match next_mode {
            ShuffleMode::Off => "Off",
            ShuffleMode::Random => "Random",
            ShuffleMode::Smart => "Smart",
        };
        self.as_mut().set_shuffle_mode(QString::from(label));
    }
}

/// Converts a QML `file://` URL or filesystem path into a normalized local `PathBuf`.
pub(crate) fn normalize_local_path(raw: &str) -> PathBuf {
    let trimmed = raw.trim();
    if let Some(rest) = trimmed.strip_prefix("file://") {
        let decoded = percent_decode(rest);
        // Handle `file://localhost/path` and Windows `file:///C:/path`.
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
}
