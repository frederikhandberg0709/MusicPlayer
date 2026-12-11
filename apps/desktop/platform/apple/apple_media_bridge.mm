#import "apple_media_bridge.h"

#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <MediaPlayer/MediaPlayer.h>

#include <atomic>
#include <mutex>

struct AppleMediaBridge {
    AppleMediaEventCallback callback;
    void* user_data;
    std::atomic<bool> active;
    std::mutex info_mutex;

    NSMutableDictionary<NSString*, id>* now_playing_info;
    NSMutableArray<id>* command_targets;
    NSMutableArray<id>* notification_observers;

    NSString* last_artwork_path;
    MPMediaItemArtwork* cached_artwork;
};

static void dispatch_event(AppleMediaBridge* bridge, AppleMediaEventKind kind, double value) {
    if (bridge && bridge->active.load(std::memory_order_acquire) && bridge->callback) {
        bridge->callback(static_cast<int32_t>(kind), value, bridge->user_data);
    }
}

static MPMediaItemArtwork* load_artwork_for_path(NSString* path) {
    if (!path || path.length == 0) {
        return nil;
    }

    NSImage* image = [[NSImage alloc] initWithContentsOfFile:path];
    if (!image) {
        return nil;
    }
    NSSize size = image.size;
    return [[MPMediaItemArtwork alloc] initWithBoundsSize:size
                                           requestHandler:^NSImage* _Nonnull(CGSize) {
                                               return image;
                                           }];
}

static void publish_now_playing_info(AppleMediaBridge* bridge, NSDictionary<NSString*, id>* snapshot) {
    if (!bridge || !bridge->active.load(std::memory_order_acquire)) {
        return;
    }
    auto apply = ^{
        [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = snapshot;
    };
    if ([NSThread isMainThread]) {
        apply();
    } else {
        dispatch_async(dispatch_get_main_queue(), apply);
    }
}

extern "C" void* apple_media_create(AppleMediaEventCallback callback, void* user_data) {
    @autoreleasepool {
        AppleMediaBridge* bridge = new AppleMediaBridge();
        bridge->callback = callback;
        bridge->user_data = user_data;
        bridge->active.store(true, std::memory_order_release);
        bridge->now_playing_info = [[NSMutableDictionary alloc] init];
        bridge->command_targets = [[NSMutableArray alloc] init];
        bridge->notification_observers = [[NSMutableArray alloc] init];
        bridge->last_artwork_path = nil;
        bridge->cached_artwork = nil;

        MPRemoteCommandCenter* center = [MPRemoteCommandCenter sharedCommandCenter];

        auto register_cmd = ^(MPRemoteCommand* cmd, MPRemoteCommandHandlerStatus (^handler)(MPRemoteCommandEvent*)) {
            id token = [cmd addTargetWithHandler:handler];
            if (token) {
                [bridge->command_targets addObject:@[cmd, token]];
            }
        };

        register_cmd(center.playCommand, ^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent*) {
            dispatch_event(bridge, APPLE_MEDIA_EVENT_PLAY, 0.0);
            return MPRemoteCommandHandlerStatusSuccess;
        });

        register_cmd(center.pauseCommand, ^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent*) {
            dispatch_event(bridge, APPLE_MEDIA_EVENT_PAUSE, 0.0);
            return MPRemoteCommandHandlerStatusSuccess;
        });

        register_cmd(center.togglePlayPauseCommand, ^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent*) {
            dispatch_event(bridge, APPLE_MEDIA_EVENT_TOGGLE, 0.0);
            return MPRemoteCommandHandlerStatusSuccess;
        });

        register_cmd(center.stopCommand, ^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent*) {
            dispatch_event(bridge, APPLE_MEDIA_EVENT_STOP, 0.0);
            return MPRemoteCommandHandlerStatusSuccess;
        });

        register_cmd(center.nextTrackCommand, ^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent*) {
            dispatch_event(bridge, APPLE_MEDIA_EVENT_NEXT, 0.0);
            return MPRemoteCommandHandlerStatusSuccess;
        });

        register_cmd(center.previousTrackCommand, ^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent*) {
            dispatch_event(bridge, APPLE_MEDIA_EVENT_PREVIOUS, 0.0);
            return MPRemoteCommandHandlerStatusSuccess;
        });

        register_cmd(center.changePlaybackPositionCommand, ^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent* event) {
            if ([event isKindOfClass:[MPChangePlaybackPositionCommandEvent class]]) {
                MPChangePlaybackPositionCommandEvent* posEvent =
                    static_cast<MPChangePlaybackPositionCommandEvent*>(event);
                dispatch_event(bridge, APPLE_MEDIA_EVENT_SET_POSITION, posEvent.positionTime);
                return MPRemoteCommandHandlerStatusSuccess;
            }
            return MPRemoteCommandHandlerStatusCommandFailed;
        });

        center.skipForwardCommand.preferredIntervals = @[@15];
        register_cmd(center.skipForwardCommand, ^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent* event) {
            double interval = 15.0;
            if ([event isKindOfClass:[MPSkipIntervalCommandEvent class]]) {
                interval = static_cast<MPSkipIntervalCommandEvent*>(event).interval;
            }
            dispatch_event(bridge, APPLE_MEDIA_EVENT_SEEK_RELATIVE, interval);
            return MPRemoteCommandHandlerStatusSuccess;
        });

        center.skipBackwardCommand.preferredIntervals = @[@15];
        register_cmd(center.skipBackwardCommand, ^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent* event) {
            double interval = 15.0;
            if ([event isKindOfClass:[MPSkipIntervalCommandEvent class]]) {
                interval = static_cast<MPSkipIntervalCommandEvent*>(event).interval;
            }
            dispatch_event(bridge, APPLE_MEDIA_EVENT_SEEK_RELATIVE, -interval);
            return MPRemoteCommandHandlerStatusSuccess;
        });

        return static_cast<void*>(bridge);
    }
}

extern "C" void apple_media_destroy(void* handle) {
    if (!handle) {
        return;
    }
    @autoreleasepool {
        AppleMediaBridge* bridge = static_cast<AppleMediaBridge*>(handle);
        bridge->active.store(false, std::memory_order_release);

        for (NSArray* pair in bridge->command_targets) {
            if (pair.count == 2) {
                MPRemoteCommand* cmd = pair[0];
                id token = pair[1];
                [cmd removeTarget:token];
            }
        }
        [bridge->command_targets removeAllObjects];

        NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
        for (id obs in bridge->notification_observers) {
            [nc removeObserver:obs];
        }
        [bridge->notification_observers removeAllObjects];

        [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = nil;
        if (@available(macOS 10.12.2, *)) {
            [MPNowPlayingInfoCenter defaultCenter].playbackState = MPNowPlayingPlaybackStateStopped;
        }

        delete bridge;
    }
}

extern "C" void apple_media_set_metadata(
    void* handle,
    const char* title,
    const char* artist,
    const char* album,
    double duration_secs,
    const char* artwork_path
) {
    if (!handle) {
        return;
    }
    @autoreleasepool {
        AppleMediaBridge* bridge = static_cast<AppleMediaBridge*>(handle);
        std::lock_guard<std::mutex> lock(bridge->info_mutex);

        if (!title) {
            [bridge->now_playing_info removeAllObjects];
            bridge->last_artwork_path = nil;
            bridge->cached_artwork = nil;
            publish_now_playing_info(bridge, nil);
            return;
        }

        bridge->now_playing_info[MPMediaItemPropertyTitle] = [NSString stringWithUTF8String:title];
        if (artist && artist[0] != '\0') {
            bridge->now_playing_info[MPMediaItemPropertyArtist] = [NSString stringWithUTF8String:artist];
        } else {
            [bridge->now_playing_info removeObjectForKey:MPMediaItemPropertyArtist];
        }
        if (album && album[0] != '\0') {
            bridge->now_playing_info[MPMediaItemPropertyAlbumTitle] = [NSString stringWithUTF8String:album];
        } else {
            [bridge->now_playing_info removeObjectForKey:MPMediaItemPropertyAlbumTitle];
        }
        if (duration_secs > 0.0) {
            bridge->now_playing_info[MPMediaItemPropertyPlaybackDuration] = @(duration_secs);
        } else {
            [bridge->now_playing_info removeObjectForKey:MPMediaItemPropertyPlaybackDuration];
        }

        NSString* nextArtPath = (artwork_path && artwork_path[0] != '\0')
                                    ? [NSString stringWithUTF8String:artwork_path]
                                    : nil;
        if ((nextArtPath == nil) != (bridge->last_artwork_path == nil) ||
            (nextArtPath != nil && ![nextArtPath isEqualToString:bridge->last_artwork_path])) {
            bridge->last_artwork_path = nextArtPath;
            bridge->cached_artwork = load_artwork_for_path(nextArtPath);
        }
        if (bridge->cached_artwork) {
            bridge->now_playing_info[MPMediaItemPropertyArtwork] = bridge->cached_artwork;
        } else {
            [bridge->now_playing_info removeObjectForKey:MPMediaItemPropertyArtwork];
        }

        NSDictionary<NSString*, id>* snapshot = [bridge->now_playing_info copy];
        publish_now_playing_info(bridge, snapshot);
    }
}

extern "C" void apple_media_set_playback(
    void* handle,
    int32_t state,
    double position_secs,
    double playback_rate
) {
    if (!handle) {
        return;
    }
    @autoreleasepool {
        AppleMediaBridge* bridge = static_cast<AppleMediaBridge*>(handle);
        std::lock_guard<std::mutex> lock(bridge->info_mutex);

        double clamped_pos = position_secs > 0.0 ? position_secs : 0.0;
        double effective_rate = (state == APPLE_MEDIA_STATE_PLAYING) ? playback_rate : 0.0;

        bridge->now_playing_info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @(clamped_pos);
        bridge->now_playing_info[MPNowPlayingInfoPropertyPlaybackRate] = @(effective_rate);
        bridge->now_playing_info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = @(playback_rate);

        NSDictionary<NSString*, id>* snapshot =
            bridge->now_playing_info.count > 0 ? [bridge->now_playing_info copy] : nil;

        auto apply = ^{
            MPNowPlayingInfoCenter* center = [MPNowPlayingInfoCenter defaultCenter];
            center.nowPlayingInfo = snapshot;
            if (@available(macOS 10.12.2, *)) {
                if (state == APPLE_MEDIA_STATE_PLAYING) {
                    center.playbackState = MPNowPlayingPlaybackStatePlaying;
                } else if (state == APPLE_MEDIA_STATE_PAUSED) {
                    center.playbackState = MPNowPlayingPlaybackStatePaused;
                } else {
                    center.playbackState = MPNowPlayingPlaybackStateStopped;
                }
            }
        };
        if ([NSThread isMainThread]) {
            apply();
        } else {
            dispatch_async(dispatch_get_main_queue(), apply);
        }
    }
}

extern "C" void apple_media_set_capabilities(
    void* handle,
    bool can_play,
    bool can_pause,
    bool can_stop,
    bool can_next,
    bool can_previous,
    bool can_seek
) {
    if (!handle) {
        return;
    }
    @autoreleasepool {
        auto apply = ^{
            MPRemoteCommandCenter* center = [MPRemoteCommandCenter sharedCommandCenter];
            center.playCommand.enabled = can_play;
            center.pauseCommand.enabled = can_pause;
            center.togglePlayPauseCommand.enabled = can_play || can_pause;
            center.stopCommand.enabled = can_stop;
            center.nextTrackCommand.enabled = can_next;
            center.previousTrackCommand.enabled = can_previous;
            center.changePlaybackPositionCommand.enabled = can_seek;
            center.skipForwardCommand.enabled = can_seek;
            center.skipBackwardCommand.enabled = can_seek;
        };
        if ([NSThread isMainThread]) {
            apply();
        } else {
            dispatch_async(dispatch_get_main_queue(), apply);
        }
    }
}
