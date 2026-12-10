use std::ffi::{c_char, c_void, CString};
use std::ptr;
use std::sync::{Arc, Mutex};

use music_core::{
    MediaCapabilities, MediaControlEvent, MediaControlsBackend, MediaMetadata, MediaPlaybackState,
    MediaPlaybackStatus,
};

const APPLE_MEDIA_EVENT_PLAY: i32 = 1;
const APPLE_MEDIA_EVENT_PAUSE: i32 = 2;
const APPLE_MEDIA_EVENT_TOGGLE: i32 = 3;
const APPLE_MEDIA_EVENT_STOP: i32 = 4;
const APPLE_MEDIA_EVENT_NEXT: i32 = 5;
const APPLE_MEDIA_EVENT_PREVIOUS: i32 = 6;
const APPLE_MEDIA_EVENT_SEEK_RELATIVE: i32 = 7;
const APPLE_MEDIA_EVENT_SET_POSITION: i32 = 8;

const APPLE_MEDIA_STATE_STOPPED: i32 = 0;
const APPLE_MEDIA_STATE_PLAYING: i32 = 1;
const APPLE_MEDIA_STATE_PAUSED: i32 = 2;

type AppleMediaEventCallback = extern "C" fn(event_kind: i32, value: f64, user_data: *mut c_void);

unsafe extern "C" {
    fn apple_media_create(callback: AppleMediaEventCallback, user_data: *mut c_void)
        -> *mut c_void;
    fn apple_media_destroy(handle: *mut c_void);
    fn apple_media_set_metadata(
        handle: *mut c_void,
        title: *const c_char,
        artist: *const c_char,
        album: *const c_char,
        duration_secs: f64,
        artwork_path: *const c_char,
    );
    fn apple_media_set_playback(
        handle: *mut c_void,
        state: i32,
        position_secs: f64,
        playback_rate: f64,
    );
    fn apple_media_set_capabilities(
        handle: *mut c_void,
        can_play: bool,
        can_pause: bool,
        can_stop: bool,
        can_next: bool,
        can_previous: bool,
        can_seek: bool,
    );
}

struct EventQueueHandle {
    events: Arc<Mutex<Vec<MediaControlEvent>>>,
}

extern "C" fn on_apple_media_event(event_kind: i32, value: f64, user_data: *mut c_void) {
    if user_data.is_null() {
        return;
    }
    let event = match event_kind {
        APPLE_MEDIA_EVENT_PLAY => Some(MediaControlEvent::Play),
        APPLE_MEDIA_EVENT_PAUSE => Some(MediaControlEvent::Pause),
        APPLE_MEDIA_EVENT_TOGGLE => Some(MediaControlEvent::TogglePlayPause),
        APPLE_MEDIA_EVENT_STOP => Some(MediaControlEvent::Stop),
        APPLE_MEDIA_EVENT_NEXT => Some(MediaControlEvent::Next),
        APPLE_MEDIA_EVENT_PREVIOUS => Some(MediaControlEvent::Previous),
        APPLE_MEDIA_EVENT_SEEK_RELATIVE => Some(MediaControlEvent::SeekRelative(value)),
        APPLE_MEDIA_EVENT_SET_POSITION => Some(MediaControlEvent::SetPosition(value)),
        _ => None,
    };

    if let Some(ev) = event {
        // SAFETY: `user_data` points to the heap-allocated `EventQueueHandle` that stays alive
        // until after `apple_media_destroy` completes in `Drop`.
        let handle = unsafe { &*(user_data as *const EventQueueHandle) };
        if let Ok(mut guard) = handle.events.lock() {
            guard.push(ev);
        }
    }
}

/// Native Apple `MediaPlayer.framework` backend:
/// - macOS: Now Playing info center, Control Center, Touch Bar, AirPods & hardware media keys.
/// - iOS: `AVAudioSessionCategoryPlayback` background audio + Lock Screen controls.
pub struct AppleMediaBackend {
    raw: *mut c_void,
    callback_ctx: *mut EventQueueHandle,
    events: Arc<Mutex<Vec<MediaControlEvent>>>,
}

// SAFETY: The Objective-C++ bridge synchronizes internal state with a mutex and dispatches
// MediaPlayer/AppKit/UIKit calls safely onto the main queue when invoked from another thread.
unsafe impl Send for AppleMediaBackend {}

impl AppleMediaBackend {
    pub fn new() -> Option<Self> {
        let events = Arc::new(Mutex::new(Vec::new()));
        let ctx = Box::into_raw(Box::new(EventQueueHandle {
            events: Arc::clone(&events),
        }));
        let raw = unsafe { apple_media_create(on_apple_media_event, ctx as *mut c_void) };
        if raw.is_null() {
            // SAFETY: `ctx` was just allocated by `Box::into_raw` and not stored elsewhere.
            unsafe {
                drop(Box::from_raw(ctx));
            }
            return None;
        }
        Some(Self {
            raw,
            callback_ctx: ctx,
            events,
        })
    }
}

impl MediaControlsBackend for AppleMediaBackend {
    fn backend_name(&self) -> &'static str {
        #[cfg(target_os = "ios")]
        {
            "ios-now-playing"
        }
        #[cfg(not(target_os = "ios"))]
        {
            "macos-now-playing"
        }
    }

    fn set_metadata(&mut self, metadata: Option<&MediaMetadata>) {
        match metadata {
            Some(meta) => {
                let title = to_cstring(&meta.title);
                let artist = to_cstring(&meta.artist);
                let album = to_cstring(&meta.album);
                let artwork = meta
                    .artwork_path
                    .as_ref()
                    .and_then(|p| to_cstring(&p.to_string_lossy()));
                let duration = meta.duration_secs.unwrap_or(0.0);

                unsafe {
                    apple_media_set_metadata(
                        self.raw,
                        title.as_ref().map_or(ptr::null(), |s| s.as_ptr()),
                        artist.as_ref().map_or(ptr::null(), |s| s.as_ptr()),
                        album.as_ref().map_or(ptr::null(), |s| s.as_ptr()),
                        duration,
                        artwork.as_ref().map_or(ptr::null(), |s| s.as_ptr()),
                    );
                }
            }
            None => unsafe {
                apple_media_set_metadata(
                    self.raw,
                    ptr::null(),
                    ptr::null(),
                    ptr::null(),
                    0.0,
                    ptr::null(),
                );
            },
        }
    }

    fn set_playback(&mut self, status: &MediaPlaybackStatus) {
        let state_code = match status.state {
            MediaPlaybackState::Stopped => APPLE_MEDIA_STATE_STOPPED,
            MediaPlaybackState::Playing => APPLE_MEDIA_STATE_PLAYING,
            MediaPlaybackState::Paused => APPLE_MEDIA_STATE_PAUSED,
        };
        unsafe {
            apple_media_set_playback(
                self.raw,
                state_code,
                status.position_secs,
                status.playback_rate,
            );
        }
    }

    fn set_capabilities(&mut self, capabilities: &MediaCapabilities) {
        unsafe {
            apple_media_set_capabilities(
                self.raw,
                capabilities.can_play,
                capabilities.can_pause,
                capabilities.can_stop,
                capabilities.can_next,
                capabilities.can_previous,
                capabilities.can_seek,
            );
        }
    }

    fn drain_events(&mut self) -> Vec<MediaControlEvent> {
        self.events
            .lock()
            .map(|mut guard| std::mem::take(&mut *guard))
            .unwrap_or_default()
    }
}

impl Drop for AppleMediaBackend {
    fn drop(&mut self) {
        unsafe {
            apple_media_destroy(self.raw);
            if !self.callback_ctx.is_null() {
                drop(Box::from_raw(self.callback_ctx));
                self.callback_ctx = ptr::null_mut();
            }
        }
    }
}

fn to_cstring(s: &str) -> Option<CString> {
    let sanitized = s.replace('\0', "");
    CString::new(sanitized).ok()
}
