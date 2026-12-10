use std::sync::{Arc, Mutex};
use std::time::Duration;

use music_core::{
    MediaCapabilities, MediaControlEvent, MediaControlsBackend, MediaMetadata, MediaPlaybackState,
    MediaPlaybackStatus,
};
use souvlaki::{
    MediaControlEvent as SouvlakiEvent, MediaControls, MediaMetadata as SouvlakiMetadata,
    MediaPlayback, MediaPosition, PlatformConfig, SeekDirection,
};

/// Native Linux MPRIS2 (`org.mpris.MediaPlayer2.musicplayer`) backend over session D-Bus.
pub struct LinuxMprisBackend {
    controls: MediaControls,
    events: Arc<Mutex<Vec<MediaControlEvent>>>,
}

impl LinuxMprisBackend {
    pub fn new() -> Option<Self> {
        let config = PlatformConfig {
            dbus_name: "musicplayer",
            display_name: "MusicPlayer",
            hwnd: None,
        };
        let mut controls = MediaControls::new(config).ok()?;
        let events = Arc::new(Mutex::new(Vec::new()));
        let event_sink = Arc::clone(&events);

        controls
            .attach(move |ev| {
                if let Some(mapped) = map_souvlaki_event(ev) {
                    if let Ok(mut guard) = event_sink.lock() {
                        guard.push(mapped);
                    }
                }
            })
            .ok()?;

        Some(Self { controls, events })
    }
}

impl MediaControlsBackend for LinuxMprisBackend {
    fn backend_name(&self) -> &'static str {
        "linux-mpris"
    }

    fn set_metadata(&mut self, metadata: Option<&MediaMetadata>) {
        let Some(meta) = metadata else {
            let _ = self.controls.set_metadata(SouvlakiMetadata::default());
            return;
        };

        let duration = meta
            .duration_secs
            .filter(|d| d.is_finite() && *d > 0.0)
            .map(Duration::from_secs_f64);

        let _ = self.controls.set_metadata(SouvlakiMetadata {
            title: Some(meta.title.as_str()),
            album: (!meta.album.is_empty()).then_some(meta.album.as_str()),
            artist: (!meta.artist.is_empty()).then_some(meta.artist.as_str()),
            cover_url: meta.artwork_url.as_deref(),
            duration,
        });
    }

    fn set_playback(&mut self, status: &MediaPlaybackStatus) {
        let progress = Some(MediaPosition(Duration::from_secs_f64(
            status.position_secs.max(0.0),
        )));
        let playback = match status.state {
            MediaPlaybackState::Stopped => MediaPlayback::Stopped,
            MediaPlaybackState::Playing => MediaPlayback::Playing { progress },
            MediaPlaybackState::Paused => MediaPlayback::Paused { progress },
        };
        let _ = self.controls.set_playback(playback);
    }

    fn set_capabilities(&mut self, _capabilities: &MediaCapabilities) {
        // MPRIS capabilities are managed dynamically by the underlying souvlaki D-Bus service.
    }

    fn drain_events(&mut self) -> Vec<MediaControlEvent> {
        self.events
            .lock()
            .map(|mut guard| std::mem::take(&mut *guard))
            .unwrap_or_default()
    }
}

fn map_souvlaki_event(ev: SouvlakiEvent) -> Option<MediaControlEvent> {
    match ev {
        SouvlakiEvent::Play => Some(MediaControlEvent::Play),
        SouvlakiEvent::Pause => Some(MediaControlEvent::Pause),
        SouvlakiEvent::Toggle => Some(MediaControlEvent::TogglePlayPause),
        SouvlakiEvent::Stop => Some(MediaControlEvent::Stop),
        SouvlakiEvent::Next => Some(MediaControlEvent::Next),
        SouvlakiEvent::Previous => Some(MediaControlEvent::Previous),
        SouvlakiEvent::Seek(SeekDirection::Forward) => Some(MediaControlEvent::SeekRelative(10.0)),
        SouvlakiEvent::Seek(SeekDirection::Backward) => {
            Some(MediaControlEvent::SeekRelative(-10.0))
        }
        SouvlakiEvent::SeekBy(direction, duration) => {
            let secs = duration.as_secs_f64();
            let signed = match direction {
                SeekDirection::Forward => secs,
                SeekDirection::Backward => -secs,
            };
            Some(MediaControlEvent::SeekRelative(signed))
        }
        SouvlakiEvent::SetPosition(MediaPosition(pos)) => {
            Some(MediaControlEvent::SetPosition(pos.as_secs_f64()))
        }
        SouvlakiEvent::SetVolume(vol) => Some(MediaControlEvent::SetVolume(vol)),
        SouvlakiEvent::Raise => Some(MediaControlEvent::RaiseWindow),
        SouvlakiEvent::Quit => Some(MediaControlEvent::Quit),
        SouvlakiEvent::OpenUri(_) => None,
    }
}
