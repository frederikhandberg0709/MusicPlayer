use std::path::PathBuf;
use std::time::Instant;

/// Normalized track metadata published to OS media control surfaces
/// (Linux MPRIS, macOS Now Playing, Windows SMTC, Android MediaSession, iOS Lock Screen).
#[derive(Debug, Clone, PartialEq)]
pub struct MediaMetadata {
    pub track_id: Option<String>,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_secs: Option<f64>,
    pub artwork_path: Option<PathBuf>,
    pub artwork_url: Option<String>,
}

/// Transport state reported to OS media control surfaces.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MediaPlaybackState {
    Stopped,
    Playing,
    Paused,
}

/// Playback transport state, timeline position, and playback speed published to the OS.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct MediaPlaybackStatus {
    pub state: MediaPlaybackState,
    pub position_secs: f64,
    pub playback_rate: f64,
}

impl Default for MediaPlaybackStatus {
    fn default() -> Self {
        Self {
            state: MediaPlaybackState::Stopped,
            position_secs: 0.0,
            playback_rate: 1.0,
        }
    }
}

/// Enabled transport actions advertised to OS lock screens and media keys.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct MediaCapabilities {
    pub can_play: bool,
    pub can_pause: bool,
    pub can_stop: bool,
    pub can_next: bool,
    pub can_previous: bool,
    pub can_seek: bool,
}

/// Inbound media-control commands received from hardware media keys, lock screens,
/// headphone buttons, Bluetooth controllers, or OS control centers.
#[derive(Debug, Clone, PartialEq)]
pub enum MediaControlEvent {
    Play,
    Pause,
    TogglePlayPause,
    Stop,
    Next,
    Previous,
    /// Relative seek offset in seconds (positive = forward, negative = backward).
    SeekRelative(f64),
    /// Absolute target position in seconds from track start.
    SetPosition(f64),
    /// Target normalized volume in `[0.0, 1.0]`.
    SetVolume(f64),
    RaiseWindow,
    Quit,
}

/// Platform-specific OS media integration backend.
pub trait MediaControlsBackend: Send {
    /// Human-readable backend identifier (e.g., `"apple-now-playing"`, `"linux-mpris"`, `"windows-smtc"`, `"android-media-session"`, `"noop"`).
    fn backend_name(&self) -> &'static str;

    /// Updates now-playing track metadata (or clears it when `None`).
    fn set_metadata(&mut self, metadata: Option<&MediaMetadata>);

    /// Updates playback state, elapsed position, and playback rate.
    fn set_playback(&mut self, status: &MediaPlaybackStatus);

    /// Updates enabled remote commands (next/previous/seek/play/pause/stop).
    fn set_capabilities(&mut self, capabilities: &MediaCapabilities);

    /// Drains all pending commands dispatched by the OS since the last poll.
    fn drain_events(&mut self) -> Vec<MediaControlEvent>;
}

/// Safe fallback backend used in headless tests or unsupported environments.
#[derive(Debug, Default)]
pub struct NoopMediaControlsBackend;

impl MediaControlsBackend for NoopMediaControlsBackend {
    fn backend_name(&self) -> &'static str {
        "noop"
    }

    fn set_metadata(&mut self, _metadata: Option<&MediaMetadata>) {}

    fn set_playback(&mut self, _status: &MediaPlaybackStatus) {}

    fn set_capabilities(&mut self, _capabilities: &MediaCapabilities) {}

    fn drain_events(&mut self) -> Vec<MediaControlEvent> {
        Vec::new()
    }
}

/// Coordinates state synchronization with an OS [`MediaControlsBackend`], deduplicating
/// metadata, capability, and timeline updates so periodic UI polling does not spam OS IPC.
pub struct MediaSessionCoordinator {
    backend: Box<dyn MediaControlsBackend>,
    last_metadata: Option<MediaMetadata>,
    has_synced_metadata: bool,
    last_capabilities: Option<MediaCapabilities>,
    last_status: Option<MediaPlaybackStatus>,
    last_status_at: Option<Instant>,
}

impl MediaSessionCoordinator {
    /// Tolerance (in seconds) between extrapolated and observed playback position before
    /// pushing a fresh timeline sync to the OS (catches seeks, buffering stalls, and speed jumps).
    const POSITION_DRIFT_TOLERANCE_SECS: f64 = 1.25;

    pub fn new(backend: Box<dyn MediaControlsBackend>) -> Self {
        Self {
            backend,
            last_metadata: None,
            has_synced_metadata: false,
            last_capabilities: None,
            last_status: None,
            last_status_at: None,
        }
    }

    pub fn noop() -> Self {
        Self::new(Box::new(NoopMediaControlsBackend))
    }

    pub fn backend_name(&self) -> &'static str {
        self.backend.backend_name()
    }

    /// Publishes metadata to the OS only if it changed since the previous sync.
    pub fn sync_metadata(&mut self, metadata: Option<MediaMetadata>) -> bool {
        if self.has_synced_metadata && self.last_metadata == metadata {
            return false;
        }
        self.backend.set_metadata(metadata.as_ref());
        self.last_metadata = metadata;
        self.has_synced_metadata = true;
        true
    }

    /// Publishes enabled remote commands to the OS only if they changed.
    pub fn sync_capabilities(&mut self, capabilities: MediaCapabilities) -> bool {
        if self.last_capabilities == Some(capabilities) {
            return false;
        }
        self.backend.set_capabilities(&capabilities);
        self.last_capabilities = Some(capabilities);
        true
    }

    /// Publishes playback state/position/rate when transport state changes, rate changes,
    /// a seek/drift occurs, or `force_position_sync` is requested.
    pub fn sync_playback(
        &mut self,
        status: MediaPlaybackStatus,
        force_position_sync: bool,
    ) -> bool {
        let now = Instant::now();
        let should_push = force_position_sync
            || match (self.last_status, self.last_status_at) {
                (None, _) => true,
                (Some(prev), Some(prev_at)) => {
                    if prev.state != status.state
                        || (prev.playback_rate - status.playback_rate).abs() > 0.01
                    {
                        true
                    } else if status.state == MediaPlaybackState::Playing {
                        let elapsed = now.saturating_duration_since(prev_at).as_secs_f64();
                        let expected_pos = prev.position_secs + elapsed * prev.playback_rate;
                        (status.position_secs - expected_pos).abs()
                            > Self::POSITION_DRIFT_TOLERANCE_SECS
                    } else {
                        (status.position_secs - prev.position_secs).abs()
                            > Self::POSITION_DRIFT_TOLERANCE_SECS
                    }
                }
                (Some(_), None) => true,
            };

        if !should_push {
            return false;
        }

        self.backend.set_playback(&status);
        self.last_status = Some(status);
        self.last_status_at = Some(now);
        true
    }

    /// Drains any pending commands triggered by OS media keys or lock-screen controls.
    pub fn drain_events(&mut self) -> Vec<MediaControlEvent> {
        self.backend.drain_events()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Mutex};

    #[derive(Default)]
    struct RecordingState {
        metadata_updates: Vec<Option<MediaMetadata>>,
        playback_updates: Vec<MediaPlaybackStatus>,
        capability_updates: Vec<MediaCapabilities>,
        queued_events: Vec<MediaControlEvent>,
    }

    struct RecordingBackend {
        state: Arc<Mutex<RecordingState>>,
    }

    impl MediaControlsBackend for RecordingBackend {
        fn backend_name(&self) -> &'static str {
            "recording-mock"
        }

        fn set_metadata(&mut self, metadata: Option<&MediaMetadata>) {
            self.state
                .lock()
                .unwrap()
                .metadata_updates
                .push(metadata.cloned());
        }

        fn set_playback(&mut self, status: &MediaPlaybackStatus) {
            self.state.lock().unwrap().playback_updates.push(*status);
        }

        fn set_capabilities(&mut self, capabilities: &MediaCapabilities) {
            self.state
                .lock()
                .unwrap()
                .capability_updates
                .push(*capabilities);
        }

        fn drain_events(&mut self) -> Vec<MediaControlEvent> {
            std::mem::take(&mut self.state.lock().unwrap().queued_events)
        }
    }

    #[test]
    fn coordinator_deduplicates_unchanged_updates_and_detects_seeks() {
        let state = Arc::new(Mutex::new(RecordingState::default()));
        let mut coord = MediaSessionCoordinator::new(Box::new(RecordingBackend {
            state: Arc::clone(&state),
        }));
        assert_eq!(coord.backend_name(), "recording-mock");

        let meta = MediaMetadata {
            track_id: Some("track-1".into()),
            title: "Midnight City".into(),
            artist: "M83".into(),
            album: "Hurry Up, We're Dreaming".into(),
            duration_secs: Some(243.0),
            artwork_path: None,
            artwork_url: None,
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

        // Initial playback status pushes once.
        let playing = MediaPlaybackStatus {
            state: MediaPlaybackState::Playing,
            position_secs: 10.0,
            playback_rate: 1.0,
        };
        assert!(coord.sync_playback(playing, false));

        // Minor tick progression does not spam the OS backend.
        let small_tick = MediaPlaybackStatus {
            state: MediaPlaybackState::Playing,
            position_secs: 10.1,
            playback_rate: 1.0,
        };
        assert!(!coord.sync_playback(small_tick, false));

        // Seek jump pushes immediately.
        let seeked = MediaPlaybackStatus {
            state: MediaPlaybackState::Playing,
            position_secs: 65.0,
            playback_rate: 1.0,
        };
        assert!(coord.sync_playback(seeked, false));

        // Pause transition pushes immediately.
        let paused = MediaPlaybackStatus {
            state: MediaPlaybackState::Paused,
            position_secs: 65.0,
            playback_rate: 1.0,
        };
        assert!(coord.sync_playback(paused, false));

        state
            .lock()
            .unwrap()
            .queued_events
            .extend([MediaControlEvent::Next, MediaControlEvent::SetPosition(42.0)]);
        assert_eq!(
            coord.drain_events(),
            vec![MediaControlEvent::Next, MediaControlEvent::SetPosition(42.0)]
        );
        assert!(coord.drain_events().is_empty());

        let recorded = state.lock().unwrap();
        assert_eq!(recorded.metadata_updates.len(), 1);
        assert_eq!(recorded.capability_updates.len(), 1);
        assert_eq!(recorded.playback_updates.len(), 3);
    }
}
