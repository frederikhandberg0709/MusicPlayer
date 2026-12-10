use std::sync::{Mutex, OnceLock};

use jni::objects::{JClass, JValue};
use jni::sys::{jdouble, jint, jlong};
use jni::{JNIEnv, JavaVM};
use music_core::{
    MediaCapabilities, MediaControlEvent, MediaControlsBackend, MediaMetadata, MediaPlaybackState,
    MediaPlaybackStatus,
};

static JAVA_VM: OnceLock<JavaVM> = OnceLock::new();
static PENDING_EVENTS: OnceLock<Mutex<Vec<MediaControlEvent>>> = OnceLock::new();

fn event_queue() -> &'static Mutex<Vec<MediaControlEvent>> {
    PENDING_EVENTS.get_or_init(|| Mutex::new(Vec::new()))
}

fn push_event(event: MediaControlEvent) {
    if let Ok(mut guard) = event_queue().lock() {
        guard.push(event);
    }
}

/// Captures the Android `JavaVM` when `MediaPlaybackService` loads the native library.
#[no_mangle]
pub extern "system" fn Java_org_musicplayer_MediaPlaybackService_nativeRegisterBridge(
    env: JNIEnv<'_>,
    _class: JClass<'_>,
) {
    if let Ok(vm) = env.get_java_vm() {
        let _ = JAVA_VM.set(vm);
    }
}

/// Receives transport actions from Android `MediaSession.Callback` / lock-screen notification buttons.
#[no_mangle]
pub extern "system" fn Java_org_musicplayer_MediaPlaybackService_nativeOnMediaAction(
    _env: JNIEnv<'_>,
    _class: JClass<'_>,
    action_code: jint,
) {
    let event = match action_code {
        1 => Some(MediaControlEvent::Play),
        2 => Some(MediaControlEvent::Pause),
        3 => Some(MediaControlEvent::TogglePlayPause),
        4 => Some(MediaControlEvent::Stop),
        5 => Some(MediaControlEvent::Next),
        6 => Some(MediaControlEvent::Previous),
        _ => None,
    };
    if let Some(ev) = event {
        push_event(ev);
    }
}

/// Receives seek commands from Android lock-screen scrubber.
#[no_mangle]
pub extern "system" fn Java_org_musicplayer_MediaPlaybackService_nativeOnSeekTo(
    _env: JNIEnv<'_>,
    _class: JClass<'_>,
    position_ms: jlong,
) {
    push_event(MediaControlEvent::SetPosition(
        (position_ms.max(0) as f64) / 1000.0,
    ));
}

/// Receives relative skip commands from headset / Android Auto controls.
#[no_mangle]
pub extern "system" fn Java_org_musicplayer_MediaPlaybackService_nativeOnSeekRelative(
    _env: JNIEnv<'_>,
    _class: JClass<'_>,
    delta_secs: jdouble,
) {
    push_event(MediaControlEvent::SeekRelative(delta_secs));
}

/// Native Android `MediaSession` + Foreground Service backend over JNI.
pub struct AndroidMediaSessionBackend;

impl AndroidMediaSessionBackend {
    pub fn new() -> Self {
        Self
    }

    fn with_env<F>(&self, f: F)
    where
        F: FnOnce(&mut JNIEnv<'_>),
    {
        let Some(vm) = JAVA_VM.get() else {
            return;
        };
        if let Ok(mut env) = vm.attach_current_thread() {
            f(&mut env);
        }
    }
}

impl MediaControlsBackend for AndroidMediaSessionBackend {
    fn backend_name(&self) -> &'static str {
        "android-media-session"
    }

    fn set_metadata(&mut self, metadata: Option<&MediaMetadata>) {
        self.with_env(|env| {
            let Ok(class) = env.find_class("org/musicplayer/MediaPlaybackService") else {
                return;
            };
            match metadata {
                Some(meta) => {
                    let Ok(title) = env.new_string(&meta.title) else {
                        return;
                    };
                    let Ok(artist) = env.new_string(&meta.artist) else {
                        return;
                    };
                    let Ok(album) = env.new_string(&meta.album) else {
                        return;
                    };
                    let art_str = meta
                        .artwork_path
                        .as_ref()
                        .map(|p| p.to_string_lossy().into_owned())
                        .unwrap_or_default();
                    let Ok(artwork) = env.new_string(&art_str) else {
                        return;
                    };
                    let duration_ms = (meta.duration_secs.unwrap_or(0.0).max(0.0) * 1000.0) as jlong;
                    let _ = env.call_static_method(
                        class,
                        "updateMetadata",
                        "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;JLjava/lang/String;)V",
                        &[
                            JValue::Object(&title),
                            JValue::Object(&artist),
                            JValue::Object(&album),
                            JValue::Long(duration_ms),
                            JValue::Object(&artwork),
                        ],
                    );
                }
                None => {
                    let _ = env.call_static_method(class, "clearMetadata", "()V", &[]);
                }
            }
        });
    }

    fn set_playback(&mut self, status: &MediaPlaybackStatus) {
        self.with_env(|env| {
            let Ok(class) = env.find_class("org/musicplayer/MediaPlaybackService") else {
                return;
            };
            let state_code: jint = match status.state {
                MediaPlaybackState::Stopped => 0,
                MediaPlaybackState::Playing => 1,
                MediaPlaybackState::Paused => 2,
            };
            let pos_ms = (status.position_secs.max(0.0) * 1000.0) as jlong;
            let rate = status.playback_rate as f32;
            let _ = env.call_static_method(
                class,
                "updatePlaybackState",
                "(IJF)V",
                &[
                    JValue::Int(state_code),
                    JValue::Long(pos_ms),
                    JValue::Float(rate),
                ],
            );
        });
    }

    fn set_capabilities(&mut self, capabilities: &MediaCapabilities) {
        self.with_env(|env| {
            let Ok(class) = env.find_class("org/musicplayer/MediaPlaybackService") else {
                return;
            };
            let _ = env.call_static_method(
                class,
                "updateCapabilities",
                "(ZZZZZZ)V",
                &[
                    JValue::Bool(u8::from(capabilities.can_play)),
                    JValue::Bool(u8::from(capabilities.can_pause)),
                    JValue::Bool(u8::from(capabilities.can_stop)),
                    JValue::Bool(u8::from(capabilities.can_next)),
                    JValue::Bool(u8::from(capabilities.can_previous)),
                    JValue::Bool(u8::from(capabilities.can_seek)),
                ],
            );
        });
    }

    fn drain_events(&mut self) -> Vec<MediaControlEvent> {
        event_queue()
            .lock()
            .map(|mut guard| std::mem::take(&mut *guard))
            .unwrap_or_default()
    }
}
