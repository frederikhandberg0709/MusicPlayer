package org.musicplayer;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.ServiceInfo;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.media.AudioAttributes;
import android.media.AudioFocusRequest;
import android.media.AudioManager;
import android.media.MediaMetadata;
import android.media.session.MediaSession;
import android.media.session.PlaybackState;
import android.os.Build;
import android.os.IBinder;

/**
 * Android Foreground Service + MediaSession keeping offline Rust audio playback
 * alive on locked screens with synchronized lock-screen & Bluetooth media controls.
 */
public class MediaPlaybackService extends Service {
    private static final String CHANNEL_ID = "musicplayer_playback";
    private static final int NOTIFICATION_ID = 1001;

    private static final String ACTION_PLAY = "org.musicplayer.action.PLAY";
    private static final String ACTION_PAUSE = "org.musicplayer.action.PAUSE";
    private static final String ACTION_NEXT = "org.musicplayer.action.NEXT";
    private static final String ACTION_PREVIOUS = "org.musicplayer.action.PREVIOUS";
    private static final String ACTION_STOP = "org.musicplayer.action.STOP";

    private static final int NATIVE_PLAY = 1;
    private static final int NATIVE_PAUSE = 2;
    private static final int NATIVE_TOGGLE = 3;
    private static final int NATIVE_STOP = 4;
    private static final int NATIVE_NEXT = 5;
    private static final int NATIVE_PREVIOUS = 6;

    private static volatile MediaPlaybackService sInstance;

    private MediaSession mediaSession;
    private AudioManager audioManager;
    private AudioFocusRequest focusRequest;
    private boolean noisyReceiverRegistered = false;

    private String currentTitle = "MusicPlayer";
    private String currentArtist = "";
    private String currentAlbum = "";
    private Bitmap currentArtwork = null;
    private int currentStateCode = 0; // 0 = Stopped, 1 = Playing, 2 = Paused
    private long currentPositionMs = 0L;
    private float currentPlaybackRate = 1.0f;
    private long supportedActions =
            PlaybackState.ACTION_PLAY
                    | PlaybackState.ACTION_PAUSE
                    | PlaybackState.ACTION_PLAY_PAUSE
                    | PlaybackState.ACTION_STOP
                    | PlaybackState.ACTION_SKIP_TO_NEXT
                    | PlaybackState.ACTION_SKIP_TO_PREVIOUS
                    | PlaybackState.ACTION_SEEK_TO;

    private static native void nativeRegisterBridge();
    private static native void nativeOnMediaAction(int actionCode);
    private static native void nativeOnSeekTo(long positionMs);
    private static native void nativeOnSeekRelative(double deltaSecs);

    private final BroadcastReceiver becomingNoisyReceiver = new BroadcastReceiver() {
        @Override
        public void onReceive(Context context, Intent intent) {
            if (AudioManager.ACTION_AUDIO_BECOMING_NOISY.equals(intent.getAction())) {
                safeNotifyAction(NATIVE_PAUSE);
            }
        }
    };

    private final AudioManager.OnAudioFocusChangeListener focusListener = focusChange -> {
        switch (focusChange) {
            case AudioManager.AUDIOFOCUS_LOSS:
            case AudioManager.AUDIOFOCUS_LOSS_TRANSIENT:
                safeNotifyAction(NATIVE_PAUSE);
                break;
            case AudioManager.AUDIOFOCUS_GAIN:
                // Resume only if user explicitly resumes or transient loss ended cleanly.
                break;
            default:
                break;
        }
    };

    @Override
    public void onCreate() {
        super.onCreate();
        sInstance = this;
        try {
            nativeRegisterBridge();
        } catch (UnsatisfiedLinkError ignored) {
        }

        audioManager = (AudioManager) getSystemService(Context.AUDIO_SERVICE);
        createNotificationChannel();

        mediaSession = new MediaSession(this, "MusicPlayerSession");
        mediaSession.setCallback(new MediaSession.Callback() {
            @Override
            public void onPlay() {
                requestAudioFocus();
                safeNotifyAction(NATIVE_PLAY);
            }

            @Override
            public void onPause() {
                safeNotifyAction(NATIVE_PAUSE);
            }

            @Override
            public void onStop() {
                abandonAudioFocus();
                safeNotifyAction(NATIVE_STOP);
            }

            @Override
            public void onSkipToNext() {
                safeNotifyAction(NATIVE_NEXT);
            }

            @Override
            public void onSkipToPrevious() {
                safeNotifyAction(NATIVE_PREVIOUS);
            }

            @Override
            public void onSeekTo(long pos) {
                try {
                    nativeOnSeekTo(pos);
                } catch (UnsatisfiedLinkError ignored) {
                }
            }

            @Override
            public void onFastForward() {
                try {
                    nativeOnSeekRelative(15.0);
                } catch (UnsatisfiedLinkError ignored) {
                }
            }

            @Override
            public void onRewind() {
                try {
                    nativeOnSeekRelative(-15.0);
                } catch (UnsatisfiedLinkError ignored) {
                }
            }
        });
        mediaSession.setActive(true);

        IntentFilter noisyFilter = new IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY);
        registerReceiver(becomingNoisyReceiver, noisyFilter);
        noisyReceiverRegistered = true;
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent != null && intent.getAction() != null) {
            switch (intent.getAction()) {
                case ACTION_PLAY:
                    requestAudioFocus();
                    safeNotifyAction(NATIVE_PLAY);
                    break;
                case ACTION_PAUSE:
                    safeNotifyAction(NATIVE_PAUSE);
                    break;
                case ACTION_NEXT:
                    safeNotifyAction(NATIVE_NEXT);
                    break;
                case ACTION_PREVIOUS:
                    safeNotifyAction(NATIVE_PREVIOUS);
                    break;
                case ACTION_STOP:
                    abandonAudioFocus();
                    safeNotifyAction(NATIVE_STOP);
                    break;
                default:
                    break;
            }
        }
        return START_STICKY;
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    @Override
    public void onDestroy() {
        abandonAudioFocus();
        if (noisyReceiverRegistered) {
            unregisterReceiver(becomingNoisyReceiver);
            noisyReceiverRegistered = false;
        }
        if (mediaSession != null) {
            mediaSession.setActive(false);
            mediaSession.release();
            mediaSession = null;
        }
        sInstance = null;
        super.onDestroy();
    }

    public static void updateMetadata(
            String title,
            String artist,
            String album,
            long durationMs,
            String artworkPath
    ) {
        MediaPlaybackService svc = sInstance;
        if (svc == null || svc.mediaSession == null) {
            return;
        }
        svc.currentTitle = title != null ? title : "MusicPlayer";
        svc.currentArtist = artist != null ? artist : "";
        svc.currentAlbum = album != null ? album : "";
        svc.currentArtwork = (artworkPath != null && !artworkPath.isEmpty())
                ? BitmapFactory.decodeFile(artworkPath)
                : null;

        MediaMetadata.Builder builder = new MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, svc.currentTitle)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, svc.currentArtist)
                .putString(MediaMetadata.METADATA_KEY_ALBUM, svc.currentAlbum);
        if (durationMs > 0) {
            builder.putLong(MediaMetadata.METADATA_KEY_DURATION, durationMs);
        }
        if (svc.currentArtwork != null) {
            builder.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, svc.currentArtwork);
        }
        svc.mediaSession.setMetadata(builder.build());
        svc.refreshNotification();
    }

    public static void clearMetadata() {
        MediaPlaybackService svc = sInstance;
        if (svc == null || svc.mediaSession == null) {
            return;
        }
        svc.currentTitle = "MusicPlayer";
        svc.currentArtist = "";
        svc.currentAlbum = "";
        svc.currentArtwork = null;
        svc.mediaSession.setMetadata(null);
    }

    public static void updatePlaybackState(int stateCode, long positionMs, float playbackRate) {
        MediaPlaybackService svc = sInstance;
        if (svc == null || svc.mediaSession == null) {
            return;
        }
        svc.currentStateCode = stateCode;
        svc.currentPositionMs = Math.max(0L, positionMs);
        svc.currentPlaybackRate = playbackRate;

        int androidState;
        float speed;
        if (stateCode == 1) {
            androidState = PlaybackState.STATE_PLAYING;
            speed = playbackRate;
            svc.requestAudioFocus();
        } else if (stateCode == 2) {
            androidState = PlaybackState.STATE_PAUSED;
            speed = 0.0f;
        } else {
            androidState = PlaybackState.STATE_STOPPED;
            speed = 0.0f;
        }

        PlaybackState state = new PlaybackState.Builder()
                .setActions(svc.supportedActions)
                .setState(androidState, svc.currentPositionMs, speed)
                .build();
        svc.mediaSession.setPlaybackState(state);
        svc.refreshNotification();
    }

    public static void updateCapabilities(
            boolean canPlay,
            boolean canPause,
            boolean canStop,
            boolean canNext,
            boolean canPrevious,
            boolean canSeek
    ) {
        MediaPlaybackService svc = sInstance;
        if (svc == null) {
            return;
        }
        long actions = 0L;
        if (canPlay) actions |= PlaybackState.ACTION_PLAY | PlaybackState.ACTION_PLAY_PAUSE;
        if (canPause) actions |= PlaybackState.ACTION_PAUSE | PlaybackState.ACTION_PLAY_PAUSE;
        if (canStop) actions |= PlaybackState.ACTION_STOP;
        if (canNext) actions |= PlaybackState.ACTION_SKIP_TO_NEXT;
        if (canPrevious) actions |= PlaybackState.ACTION_SKIP_TO_PREVIOUS;
        if (canSeek) {
            actions |= PlaybackState.ACTION_SEEK_TO
                    | PlaybackState.ACTION_FAST_FORWARD
                    | PlaybackState.ACTION_REWIND;
        }
        svc.supportedActions = actions;
    }

    private void refreshNotification() {
        Notification notification = buildNotification();
        if (currentStateCode == 1) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                        NOTIFICATION_ID,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                );
            } else {
                startForeground(NOTIFICATION_ID, notification);
            }
        } else if (currentStateCode == 2) {
            NotificationManager nm = (NotificationManager) getSystemService(Context.NOTIFICATION_SERVICE);
            if (nm != null) {
                nm.notify(NOTIFICATION_ID, notification);
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_DETACH);
            } else {
                stopForeground(false);
            }
        } else {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE);
            } else {
                stopForeground(true);
            }
        }
    }

    private Notification buildNotification() {
        boolean isPlaying = currentStateCode == 1;
        Notification.Builder builder = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                ? new Notification.Builder(this, CHANNEL_ID)
                : new Notification.Builder(this);

        builder.setContentTitle(currentTitle)
                .setContentText(currentArtist)
                .setSubText(currentAlbum)
                .setSmallIcon(android.R.drawable.ic_media_play)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setOngoing(isPlaying)
                .addAction(
                        android.R.drawable.ic_media_previous,
                        "Previous",
                        serviceActionIntent(ACTION_PREVIOUS, 1)
                )
                .addAction(
                        isPlaying ? android.R.drawable.ic_media_pause : android.R.drawable.ic_media_play,
                        isPlaying ? "Pause" : "Play",
                        serviceActionIntent(isPlaying ? ACTION_PAUSE : ACTION_PLAY, 2)
                )
                .addAction(
                        android.R.drawable.ic_media_next,
                        "Next",
                        serviceActionIntent(ACTION_NEXT, 3)
                )
                .setStyle(
                        new Notification.MediaStyle()
                                .setMediaSession(mediaSession.getSessionToken())
                                .setShowActionsInCompactView(0, 1, 2)
                );

        if (currentArtwork != null) {
            builder.setLargeIcon(currentArtwork);
        }
        return builder.build();
    }

    private PendingIntent serviceActionIntent(String action, int requestCode) {
        Intent intent = new Intent(this, MediaPlaybackService.class);
        intent.setAction(action);
        int flags = PendingIntent.FLAG_UPDATE_CURRENT;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            flags |= PendingIntent.FLAG_IMMUTABLE;
        }
        return PendingIntent.getService(this, requestCode, intent, flags);
    }

    private void createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationChannel channel = new NotificationChannel(
                    CHANNEL_ID,
                    "Music Playback",
                    NotificationManager.IMPORTANCE_LOW
            );
            channel.setDescription("Lock-screen and background music playback controls");
            channel.setShowBadge(false);
            NotificationManager nm = (NotificationManager) getSystemService(Context.NOTIFICATION_SERVICE);
            if (nm != null) {
                nm.createNotificationChannel(channel);
            }
        }
    }

    private void requestAudioFocus() {
        if (audioManager == null) {
            return;
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            if (focusRequest == null) {
                focusRequest = new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                        .setAudioAttributes(
                                new AudioAttributes.Builder()
                                        .setUsage(AudioAttributes.USAGE_MEDIA)
                                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                                        .build()
                        )
                        .setOnAudioFocusChangeListener(focusListener)
                        .build();
            }
            audioManager.requestAudioFocus(focusRequest);
        } else {
            audioManager.requestAudioFocus(
                    focusListener,
                    AudioManager.STREAM_MUSIC,
                    AudioManager.AUDIOFOCUS_GAIN
            );
        }
    }

    private void abandonAudioFocus() {
        if (audioManager == null) {
            return;
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && focusRequest != null) {
            audioManager.abandonAudioFocusRequest(focusRequest);
        } else {
            audioManager.abandonAudioFocus(focusListener);
        }
    }

    private static void safeNotifyAction(int actionCode) {
        try {
            nativeOnMediaAction(actionCode);
        } catch (UnsatisfiedLinkError ignored) {
        }
    }
}
