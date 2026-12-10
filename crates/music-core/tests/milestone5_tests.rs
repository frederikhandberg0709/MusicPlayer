use std::fs;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use music_core::{
    extract_waveform_peaks, AppSettings, LibraryStore, MediaCapabilities, MediaControlEvent,
    MediaControlsBackend, MediaMetadata, MediaPlaybackState, MediaPlaybackStatus,
    MediaSessionCoordinator, StoragePaths, ThemeMode, DEFAULT_WAVEFORM_BINS,
};
use tempfile::TempDir;

fn fixture_path(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests")
        .join("fixtures")
        .join(name)
}

#[test]
fn waveform_extraction_produces_normalized_peaks_for_all_six_formats() {
    let fixtures = [
        "tone.wav",
        "tone.flac",
        "tone_cbr.mp3",
        "tone_vbr.mp3",
        "tone.ogg",
        "tone.m4a",
        "tone.opus",
    ];

    for fixture in fixtures {
        let wf = extract_waveform_peaks(fixture_path(fixture), DEFAULT_WAVEFORM_BINS)
            .unwrap_or_else(|e| panic!("waveform extraction failed for {fixture}: {e}"));

        assert_eq!(
            wf.peaks.len(),
            DEFAULT_WAVEFORM_BINS,
            "expected {DEFAULT_WAVEFORM_BINS} bins for {fixture}"
        );
        assert!(
            wf.duration_secs > 0.5,
            "expected positive duration for {fixture}, got {}",
            wf.duration_secs
        );

        let max_peak = wf
            .peaks
            .iter()
            .copied()
            .fold(0.0_f32, f32::max);
        let min_peak = wf
            .peaks
            .iter()
            .copied()
            .fold(f32::INFINITY, f32::min);

        assert!(
            (max_peak - 1.0).abs() < 1e-4,
            "expected normalized max peak 1.0 for {fixture}, got {max_peak}"
        );
        assert!(
            min_peak >= 0.0 && wf.peaks.iter().all(|p| p.is_finite() && *p <= 1.0),
            "peaks out of [0, 1] range for {fixture}"
        );
    }
}

#[test]
fn theme_mode_persists_across_restarts_and_migrates_legacy_settings_json() {
    let temp = TempDir::new().expect("temp dir");
    let paths = StoragePaths::in_dir(temp.path());

    // Simulate an older settings.json written before Milestone 5 (no `theme_mode` key).
    let legacy_json = r#"{
        "watched_folders": [],
        "volume": 0.8,
        "playback_speed": 1.0,
        "active_eq_preset": "Rock",
        "eq_bypassed": false,
        "shuffle_mode": "Off",
        "repeat_mode": "Off",
        "custom_eq_profiles": []
    }"#;
    fs::write(&paths.settings_path, legacy_json).expect("write legacy settings");

    let store = LibraryStore::open(paths.clone()).expect("open store");
    let loaded = store.load_settings().expect("load legacy settings");
    assert_eq!(loaded.theme_mode, ThemeMode::Dark);
    assert_eq!(loaded.active_eq_preset, "Rock");

    // Persist Light and OLED Black modes and verify round-trip across fresh store open.
    for mode in [ThemeMode::Light, ThemeMode::OledBlack, ThemeMode::Dark] {
        let updated = AppSettings {
            theme_mode: mode,
            ..loaded.clone()
        };
        store.save_settings(&updated).expect("save theme");
        let reopened = LibraryStore::open(paths.clone()).expect("reopen store");
        assert_eq!(
            reopened.load_settings().expect("reload settings").theme_mode,
            mode
        );
    }
}

#[derive(Default)]
struct SpyMediaState {
    metadata: Vec<Option<MediaMetadata>>,
    playback: Vec<MediaPlaybackStatus>,
    capabilities: Vec<MediaCapabilities>,
    inbound: Vec<MediaControlEvent>,
}

struct SpyMediaBackend {
    state: Arc<Mutex<SpyMediaState>>,
}

impl MediaControlsBackend for SpyMediaBackend {
    fn backend_name(&self) -> &'static str {
        "spy-os-media"
    }

    fn set_metadata(&mut self, metadata: Option<&MediaMetadata>) {
        self.state
            .lock()
            .unwrap()
            .metadata
            .push(metadata.cloned());
    }

    fn set_playback(&mut self, status: &MediaPlaybackStatus) {
        self.state.lock().unwrap().playback.push(*status);
    }

    fn set_capabilities(&mut self, capabilities: &MediaCapabilities) {
        self.state.lock().unwrap().capabilities.push(*capabilities);
    }

    fn drain_events(&mut self) -> Vec<MediaControlEvent> {
        std::mem::take(&mut self.state.lock().unwrap().inbound)
    }
}

#[test]
fn os_media_session_coordinator_syncs_lock_screen_state_and_drains_remote_events() {
    let spy = Arc::new(Mutex::new(SpyMediaState::default()));
    let mut coord = MediaSessionCoordinator::new(Box::new(SpyMediaBackend {
        state: Arc::clone(&spy),
    }));

    let meta = MediaMetadata {
        track_id: Some("t-42".into()),
        title: "Time".into(),
        artist: "Pink Floyd".into(),
        album: "The Dark Side of the Moon".into(),
        duration_secs: Some(413.0),
        artwork_path: Some(PathBuf::from("/tmp/dsotm.jpg")),
        artwork_url: Some("file:///tmp/dsotm.jpg".into()),
    };

    assert!(coord.sync_metadata(Some(meta.clone())));
    assert!(!coord.sync_metadata(Some(meta)));

    let caps = MediaCapabilities {
        can_play: true,
        can_pause: true,
        can_stop: true,
        can_next: true,
        can_previous: true,
        can_seek: true,
    };
    assert!(coord.sync_capabilities(caps));
    assert!(!coord.sync_capabilities(caps));

    // Playing at 1.0x -> rate change to 1.5x -> force seek sync -> stopped.
    assert!(coord.sync_playback(
        MediaPlaybackStatus {
            state: MediaPlaybackState::Playing,
            position_secs: 0.0,
            playback_rate: 1.0,
        },
        false
    ));
    assert!(coord.sync_playback(
        MediaPlaybackStatus {
            state: MediaPlaybackState::Playing,
            position_secs: 0.1,
            playback_rate: 1.5,
        },
        false
    ));
    assert!(coord.sync_playback(
        MediaPlaybackStatus {
            state: MediaPlaybackState::Playing,
            position_secs: 120.0,
            playback_rate: 1.5,
        },
        true
    ));
    assert!(coord.sync_playback(
        MediaPlaybackStatus {
            state: MediaPlaybackState::Stopped,
            position_secs: 0.0,
            playback_rate: 1.5,
        },
        false
    ));

    // Simulate OS media keys & lock-screen scrubber commands.
    spy.lock().unwrap().inbound.extend([
        MediaControlEvent::TogglePlayPause,
        MediaControlEvent::SeekRelative(15.0),
        MediaControlEvent::SetPosition(205.5),
        MediaControlEvent::Next,
        MediaControlEvent::Previous,
    ]);

    let drained = coord.drain_events();
    assert_eq!(drained.len(), 5);
    assert_eq!(drained[0], MediaControlEvent::TogglePlayPause);
    assert_eq!(drained[2], MediaControlEvent::SetPosition(205.5));
    assert!(coord.drain_events().is_empty());

    let locked = spy.lock().unwrap();
    assert_eq!(locked.metadata.len(), 1);
    assert_eq!(locked.capabilities.len(), 1);
    assert_eq!(locked.playback.len(), 4);
}
