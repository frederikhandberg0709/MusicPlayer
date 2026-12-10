use std::ffi::c_void;
use std::ptr;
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
use windows_sys::Win32::Foundation::HWND;
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DestroyWindow, HWND_MESSAGE,
};

/// Native Windows System Media Transport Controls (SMTC) backend.
pub struct WindowsSmtcBackend {
    controls: MediaControls,
    events: Arc<Mutex<Vec<MediaControlEvent>>>,
    hidden_hwnd: HWND,
}

// SAFETY: `WindowsSmtcBackend` is exclusively owned by `PlayerController` on the Qt UI thread.
unsafe impl Send for WindowsSmtcBackend {}

impl WindowsSmtcBackend {
    pub fn new() -> Option<Self> {
        let hidden_hwnd = create_message_only_window()?;
        let config = PlatformConfig {
            dbus_name: "musicplayer",
            display_name: "MusicPlayer",
            hwnd: Some(hidden_hwnd as *mut c_void),
        };
        let mut controls = match MediaControls::new(config) {
            Ok(c) => c,
            Err(_) => {
                unsafe {
                    DestroyWindow(hidden_hwnd);
                }
                return None;
            }
        };

        let events = Arc::new(Mutex::new(Vec::new()));
        let event_sink = Arc::clone(&events);
        if controls
            .attach(move |ev| {
                if let Some(mapped) = map_souvlaki_event(ev) {
                    if let Ok(mut guard) = event_sink.lock() {
                        guard.push(mapped);
                    }
                }
            })
            .is_err()
        {
            unsafe {
                DestroyWindow(hidden_hwnd);
            }
            return None;
        }

        Some(Self {
            controls,
            events,
            hidden_hwnd,
        })
    }
}

impl MediaControlsBackend for WindowsSmtcBackend {
    fn backend_name(&self) -> &'static str {
        "windows-smtc"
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

    fn set_capabilities(&mut self, _capabilities: &MediaCapabilities) {}

    fn drain_events(&mut self) -> Vec<MediaControlEvent> {
        self.events
            .lock()
            .map(|mut guard| std::mem::take(&mut *guard))
            .unwrap_or_default()
    }
}

impl Drop for WindowsSmtcBackend {
    fn drop(&mut self) {
        if !self.hidden_hwnd.is_null() {
            unsafe {
                DestroyWindow(self.hidden_hwnd);
            }
            self.hidden_hwnd = ptr::null_mut();
        }
    }
}

fn create_message_only_window() -> Option<HWND> {
    let class_name: Vec<u16> = "STATIC\0".encode_utf16().collect();
    let window_name: Vec<u16> = "MusicPlayerSMTC\0".encode_utf16().collect();
    let hwnd = unsafe {
        let hinstance = GetModuleHandleW(ptr::null());
        CreateWindowExW(
            0,
            class_name.as_ptr(),
            window_name.as_ptr(),
            0,
            0,
            0,
            0,
            0,
            HWND_MESSAGE,
            ptr::null_mut(),
            hinstance,
            ptr::null(),
        )
    };
    if hwnd.is_null() {
        None
    } else {
        Some(hwnd)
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
