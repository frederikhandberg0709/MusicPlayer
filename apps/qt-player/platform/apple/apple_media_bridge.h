#pragma once

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Event tags delivered from macOS Now Playing / iOS Lock Screen & AVAudioSession.
typedef enum AppleMediaEventKind {
    APPLE_MEDIA_EVENT_PLAY = 1,
    APPLE_MEDIA_EVENT_PAUSE = 2,
    APPLE_MEDIA_EVENT_TOGGLE = 3,
    APPLE_MEDIA_EVENT_STOP = 4,
    APPLE_MEDIA_EVENT_NEXT = 5,
    APPLE_MEDIA_EVENT_PREVIOUS = 6,
    APPLE_MEDIA_EVENT_SEEK_RELATIVE = 7,
    APPLE_MEDIA_EVENT_SET_POSITION = 8
} AppleMediaEventKind;

// Playback state values matching music_core::MediaPlaybackState.
typedef enum AppleMediaPlaybackState {
    APPLE_MEDIA_STATE_STOPPED = 0,
    APPLE_MEDIA_STATE_PLAYING = 1,
    APPLE_MEDIA_STATE_PAUSED = 2
} AppleMediaPlaybackState;

typedef void (*AppleMediaEventCallback)(int32_t event_kind, double value, void* user_data);

void* apple_media_create(AppleMediaEventCallback callback, void* user_data);
void apple_media_destroy(void* handle);

void apple_media_set_metadata(
    void* handle,
    const char* title,
    const char* artist,
    const char* album,
    double duration_secs,
    const char* artwork_path
);

void apple_media_set_playback(
    void* handle,
    int32_t state,
    double position_secs,
    double playback_rate
);

void apple_media_set_capabilities(
    void* handle,
    bool can_play,
    bool can_pause,
    bool can_stop,
    bool can_next,
    bool can_previous,
    bool can_seek
);

#ifdef __cplusplus
}
#endif
