package org.musicplayer.android

import android.app.Application
import android.content.Intent
import android.os.Build
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.musicplayer.android.service.MediaPlaybackService
import org.musicplayer.ffi.Album
import org.musicplayer.ffi.AppState
import org.musicplayer.ffi.Artist
import org.musicplayer.ffi.EqProfile
import org.musicplayer.ffi.EqState
import org.musicplayer.ffi.MediaControlEvent
import org.musicplayer.ffi.MusicPlayerController
import org.musicplayer.ffi.PlaylistSummary
import org.musicplayer.ffi.QueueState
import org.musicplayer.ffi.SearchResponse
import org.musicplayer.ffi.Song
import org.musicplayer.ffi.ThemeMode
import java.io.File

data class PlayerUiSnapshot(
    val state: AppState,
    val songs: List<Song> = emptyList(),
    val albums: List<Album> = emptyList(),
    val artists: List<Artist> = emptyList(),
    val watchedFolders: List<String> = emptyList(),
    val playlists: List<PlaylistSummary> = emptyList(),
    val queue: QueueState = QueueState(null, null, emptyList(), emptyList()),
    val eqState: EqState,
    val eqProfiles: List<EqProfile> = emptyList(),
    val waveformPeaks: List<Float> = emptyList(),
)

/**
 * Shared Android ViewModel wrapping Rust's UniFFI [MusicPlayerController].
 * Keeps UI lists cached by revision so 10 Hz playback ticks avoid redundant FFI copies.
 */
class PlayerViewModel(application: Application) : AndroidViewModel(application) {
    private val controller: MusicPlayerController

    private var lastLibraryRev: ULong = ULong.MAX_VALUE
    private var lastPlaylistsRev: ULong = ULong.MAX_VALUE
    private var lastQueueRev: ULong = ULong.MAX_VALUE
    private var lastEqRev: ULong = ULong.MAX_VALUE
    private var lastWaveformRev: ULong = ULong.MAX_VALUE

    private val _ui: MutableStateFlow<PlayerUiSnapshot>
    val ui: StateFlow<PlayerUiSnapshot>

    init {
        val dataDir = File(application.filesDir, "musicplayer").apply { mkdirs() }
        controller = MusicPlayerController.newInDir(dataDir.absolutePath)
        MediaPlaybackService.bindController(controller)

        val initialState = controller.syncState()
        _ui = MutableStateFlow(
            PlayerUiSnapshot(
                state = initialState,
                eqState = controller.eqState(),
            )
        )
        ui = _ui.asStateFlow()
        refreshSnapshots(initialState, force = true)
        startPollingLoop()
    }

    override fun onCleared() {
        MediaPlaybackService.unbindController(controller)
        controller.close()
        super.onCleared()
    }

    private fun startPollingLoop() {
        viewModelScope.launch(Dispatchers.Default) {
            while (isActive) {
                val next = controller.syncState()
                refreshSnapshots(next, force = false)
                MediaPlaybackService.syncFromState(next)
                delay(100L)
            }
        }
    }

    private fun refreshSnapshots(next: AppState, force: Boolean) {
        val current = _ui.value
        var songs = current.songs
        var albums = current.albums
        var artists = current.artists
        var watchedFolders = current.watchedFolders
        var playlists = current.playlists
        var queue = current.queue
        var eqState = current.eqState
        var eqProfiles = current.eqProfiles
        var waveformPeaks = current.waveformPeaks

        if (force || next.libraryRevision != lastLibraryRev) {
            lastLibraryRev = next.libraryRevision
            songs = controller.librarySongs("", "")
            albums = controller.libraryAlbums("")
            artists = controller.libraryArtists()
            watchedFolders = controller.watchedFolders()
            playlists = controller.playlists()
        }
        if (force || next.playlistsRevision != lastPlaylistsRev) {
            lastPlaylistsRev = next.playlistsRevision
            playlists = controller.playlists()
        }
        if (force || next.queueRevision != lastQueueRev) {
            lastQueueRev = next.queueRevision
            queue = controller.queueState()
        }
        if (force || next.eqRevision != lastEqRev) {
            lastEqRev = next.eqRevision
            eqState = controller.eqState()
            eqProfiles = controller.eqProfiles()
        }
        if (force || next.waveformRevision != lastWaveformRev) {
            lastWaveformRev = next.waveformRevision
            waveformPeaks = controller.waveformPeaks()
        }

        val updated = PlayerUiSnapshot(
            state = next,
            songs = songs,
            albums = albums,
            artists = artists,
            watchedFolders = watchedFolders,
            playlists = playlists,
            queue = queue,
            eqState = eqState,
            eqProfiles = eqProfiles,
            waveformPeaks = waveformPeaks,
        )
        if (updated != current) {
            _ui.value = updated
        }
    }

    private fun ensureServiceStarted() {
        val ctx = getApplication<Application>()
        val intent = Intent(ctx, MediaPlaybackService::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            ctx.startForegroundService(intent)
        } else {
            ctx.startService(intent)
        }
    }

    private fun syncNow() {
        val next = controller.syncState()
        refreshSnapshots(next, force = false)
        MediaPlaybackService.syncFromState(next)
    }

    fun playTrackList(ids: List<String>, startIndex: Int) {
        ensureServiceStarted()
        controller.playTrackList(ids, startIndex.coerceAtLeast(0).toUInt())
        syncNow()
    }

    fun playPlaylist(playlistId: String, startIndex: Int? = null, shuffled: Boolean = false) {
        ensureServiceStarted()
        controller.playPlaylist(playlistId, startIndex?.coerceAtLeast(0)?.toUInt(), shuffled)
        syncNow()
    }

    fun togglePlayback() {
        ensureServiceStarted()
        controller.togglePlayback()
        syncNow()
    }

    fun nextTrack() {
        controller.nextTrack()
        syncNow()
    }

    fun previousTrack() {
        controller.previousTrack()
        syncNow()
    }

    fun seekTo(seconds: Double) {
        controller.seekTo(seconds)
        syncNow()
    }

    fun cycleShuffleMode() {
        controller.cycleShuffleMode()
        syncNow()
    }

    fun cycleRepeatMode() {
        controller.cycleRepeatMode()
        syncNow()
    }

    fun addMusicFolder(path: String) {
        controller.addMusicFolder(path)
        syncNow()
    }

    fun removeMusicFolder(path: String) {
        controller.removeMusicFolder(path)
        syncNow()
    }

    fun rescanLibrary() {
        controller.rescanLibrary()
        syncNow()
    }

    fun createPlaylist(name: String) {
        controller.createPlaylist(name)
        syncNow()
    }

    fun deletePlaylist(playlistId: String) {
        controller.deletePlaylist(playlistId)
        syncNow()
    }

    fun selectEqPreset(name: String) {
        controller.selectEqPreset(name)
        syncNow()
    }

    fun setEqBypass(bypassed: Boolean) {
        controller.setEqBypass(bypassed)
        syncNow()
    }

    fun setEqBandGain(index: Int, db: Double) {
        controller.setEqBandGain(index.toUInt(), db)
        syncNow()
    }

    fun applyThemeMode(mode: ThemeMode) {
        controller.applyThemeMode(mode)
        syncNow()
    }

    fun search(query: String, losslessOnly: Boolean = false): SearchResponse =
        controller.searchLibrary(query, losslessOnly, null, null)

    fun dispatchMediaEvent(event: MediaControlEvent) {
        val next = controller.dispatchMediaEvent(event)
        refreshSnapshots(next, force = false)
        MediaPlaybackService.syncFromState(next)
    }
}
