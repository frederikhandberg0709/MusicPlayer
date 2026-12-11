package org.musicplayer.android.service

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState as AndroidPlaybackState
import android.os.Build
import android.os.IBinder
import org.musicplayer.ffi.AppState
import org.musicplayer.ffi.MediaControlEvent
import org.musicplayer.ffi.MusicPlayerController
import org.musicplayer.ffi.PlaybackState

/**
 * Foreground service + Android [MediaSession] wired directly to Rust's [MusicPlayerController]
 * via UniFFI (no hand-written JNI methods needed).
 */
class MediaPlaybackService : Service() {
    companion object {
        private const val CHANNEL_ID = "musicplayer_playback"
        private const val NOTIFICATION_ID = 1001

        private const val ACTION_PLAY = "org.musicplayer.android.action.PLAY"
        private const val ACTION_PAUSE = "org.musicplayer.android.action.PAUSE"
        private const val ACTION_NEXT = "org.musicplayer.android.action.NEXT"
        private const val ACTION_PREVIOUS = "org.musicplayer.android.action.PREVIOUS"
        private const val ACTION_STOP = "org.musicplayer.android.action.STOP"

        @Volatile
        private var instance: MediaPlaybackService? = null

        @Volatile
        private var boundController: MusicPlayerController? = null

        fun bindController(controller: MusicPlayerController) {
            boundController = controller
        }

        fun unbindController(controller: MusicPlayerController) {
            if (boundController === controller) {
                boundController = null
            }
        }

        fun syncFromState(state: AppState) {
            instance?.applyAppState(state)
        }
    }

    private var mediaSession: MediaSession? = null
    private var audioManager: AudioManager? = null
    private var focusRequest: AudioFocusRequest? = null
    private var noisyReceiverRegistered = false

    private var lastTrackKey = ""
    private var lastArtworkPath: String? = null
    private var cachedArtwork: Bitmap? = null
    private var lastPlaybackState: PlaybackState = PlaybackState.STOPPED

    private val becomingNoisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                dispatch(MediaControlEvent.Pause)
            }
        }
    }

    private val focusListener = AudioManager.OnAudioFocusChangeListener { change ->
        when (change) {
            AudioManager.AUDIOFOCUS_LOSS,
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> dispatch(MediaControlEvent.Pause)
        }
    }

    override fun onCreate() {
        super.onCreate()
        instance = this
        audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        createNotificationChannel()

        mediaSession = MediaSession(this, "MusicPlayerSession").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() {
                    requestAudioFocus()
                    dispatch(MediaControlEvent.Play)
                }

                override fun onPause() = dispatch(MediaControlEvent.Pause)

                override fun onStop() {
                    abandonAudioFocus()
                    dispatch(MediaControlEvent.Stop)
                }

                override fun onSkipToNext() = dispatch(MediaControlEvent.Next)
                override fun onSkipToPrevious() = dispatch(MediaControlEvent.Previous)
                override fun onSeekTo(pos: Long) = dispatch(MediaControlEvent.SetPosition(pos / 1000.0))
                override fun onFastForward() = dispatch(MediaControlEvent.SeekRelative(15.0))
                override fun onRewind() = dispatch(MediaControlEvent.SeekRelative(-15.0))
            })
            isActive = true
        }

        registerReceiver(becomingNoisyReceiver, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        noisyReceiverRegistered = true
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_PLAY -> {
                requestAudioFocus()
                dispatch(MediaControlEvent.Play)
            }
            ACTION_PAUSE -> dispatch(MediaControlEvent.Pause)
            ACTION_NEXT -> dispatch(MediaControlEvent.Next)
            ACTION_PREVIOUS -> dispatch(MediaControlEvent.Previous)
            ACTION_STOP -> {
                abandonAudioFocus()
                dispatch(MediaControlEvent.Stop)
            }
        }
        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        abandonAudioFocus()
        if (noisyReceiverRegistered) {
            unregisterReceiver(becomingNoisyReceiver)
            noisyReceiverRegistered = false
        }
        mediaSession?.apply {
            isActive = false
            release()
        }
        mediaSession = null
        instance = null
        super.onDestroy()
    }

    private fun dispatch(event: MediaControlEvent) {
        val next = boundController?.dispatchMediaEvent(event) ?: return
        applyAppState(next)
    }

    private fun applyAppState(state: AppState) {
        val session = mediaSession ?: return

        val trackKey = "${state.currentTrackId}|${state.currentTitle}|${state.currentArtist}|${state.currentArtworkPath}"
        val metadataChanged = trackKey != lastTrackKey
        val stateChanged = state.playbackState != lastPlaybackState

        if (metadataChanged) {
            lastTrackKey = trackKey
            if (state.currentArtworkPath != lastArtworkPath) {
                lastArtworkPath = state.currentArtworkPath
                cachedArtwork = state.currentArtworkPath
                    ?.takeIf { it.isNotEmpty() }
                    ?.let { BitmapFactory.decodeFile(it) }
            }

            if (state.hasTrack) {
                val meta = MediaMetadata.Builder()
                    .putString(MediaMetadata.METADATA_KEY_TITLE, state.currentTitle)
                    .putString(MediaMetadata.METADATA_KEY_ARTIST, state.currentArtist)
                    .putString(MediaMetadata.METADATA_KEY_ALBUM, state.currentAlbum)
                    .apply {
                        if (state.durationSecs > 0) {
                            putLong(MediaMetadata.METADATA_KEY_DURATION, (state.durationSecs * 1000).toLong())
                        }
                        cachedArtwork?.let { putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, it) }
                    }
                    .build()
                session.setMetadata(meta)
            } else {
                session.setMetadata(null)
            }
        }

        if (metadataChanged || stateChanged) {
            lastPlaybackState = state.playbackState
            val androidState = when (state.playbackState) {
                PlaybackState.PLAYING -> {
                    requestAudioFocus()
                    AndroidPlaybackState.STATE_PLAYING
                }
                PlaybackState.PAUSED -> AndroidPlaybackState.STATE_PAUSED
                PlaybackState.STOPPED -> AndroidPlaybackState.STATE_STOPPED
            }
            val actions = AndroidPlaybackState.ACTION_PLAY or
                AndroidPlaybackState.ACTION_PAUSE or
                AndroidPlaybackState.ACTION_PLAY_PAUSE or
                AndroidPlaybackState.ACTION_STOP or
                AndroidPlaybackState.ACTION_SKIP_TO_NEXT or
                AndroidPlaybackState.ACTION_SKIP_TO_PREVIOUS or
                AndroidPlaybackState.ACTION_SEEK_TO

            val speed = if (state.playing) state.playbackSpeed.toFloat() else 0f
            val playback = AndroidPlaybackState.Builder()
                .setActions(actions)
                .setState(androidState, (state.positionSecs * 1000).toLong().coerceAtLeast(0L), speed)
                .build()
            session.setPlaybackState(playback)
            refreshNotification(state)
        }
    }

    private fun refreshNotification(state: AppState) {
        val notification = buildNotification(state)
        when (state.playbackState) {
            PlaybackState.PLAYING -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(
                        NOTIFICATION_ID,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                    )
                } else {
                    startForeground(NOTIFICATION_ID, notification)
                }
            }
            PlaybackState.PAUSED -> {
                val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                nm?.notify(NOTIFICATION_ID, notification)
                stopForeground(STOP_FOREGROUND_DETACH)
            }
            PlaybackState.STOPPED -> stopForeground(STOP_FOREGROUND_REMOVE)
        }
    }

    private fun buildNotification(state: AppState): Notification {
        val session = mediaSession
        val builder = Notification.Builder(this, CHANNEL_ID)
            .setContentTitle(state.currentTitle)
            .setContentText(state.currentArtist)
            .setSubText(state.currentAlbum)
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOngoing(state.playing)
            .addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_media_previous,
                    "Previous",
                    serviceActionIntent(ACTION_PREVIOUS, 1)
                ).build()
            )
            .addAction(
                Notification.Action.Builder(
                    if (state.playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
                    if (state.playing) "Pause" else "Play",
                    serviceActionIntent(if (state.playing) ACTION_PAUSE else ACTION_PLAY, 2)
                ).build()
            )
            .addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_media_next,
                    "Next",
                    serviceActionIntent(ACTION_NEXT, 3)
                ).build()
            )

        if (session != null) {
            builder.setStyle(
                Notification.MediaStyle()
                    .setMediaSession(session.sessionToken)
                    .setShowActionsInCompactView(0, 1, 2)
            )
        }
        cachedArtwork?.let { builder.setLargeIcon(it) }
        return builder.build()
    }

    private fun serviceActionIntent(action: String, requestCode: Int): PendingIntent {
        val intent = Intent(this, MediaPlaybackService::class.java).apply { this.action = action }
        return PendingIntent.getService(
            this,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun createNotificationChannel() {
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Music Playback",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Lock-screen and background music playback controls"
            setShowBadge(false)
        }
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        nm?.createNotificationChannel(channel)
    }

    private fun requestAudioFocus() {
        val am = audioManager ?: return
        if (focusRequest == null) {
            focusRequest = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                        .build()
                )
                .setOnAudioFocusChangeListener(focusListener)
                .build()
        }
        focusRequest?.let { am.requestAudioFocus(it) }
    }

    private fun abandonAudioFocus() {
        val am = audioManager ?: return
        focusRequest?.let { am.abandonAudioFocusRequest(it) }
    }
}
