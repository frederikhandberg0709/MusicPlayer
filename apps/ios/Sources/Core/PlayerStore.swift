import Foundation

/// Bitmask describing which slices of `PlayerStore` changed since the previous tick,
/// letting UIKit view controllers perform surgical updates without unnecessary table reloads.
struct PlayerStoreChanges: OptionSet {
    let rawValue: UInt

    static let state     = PlayerStoreChanges(rawValue: 1 << 0)
    static let library   = PlayerStoreChanges(rawValue: 1 << 1)
    static let playlists = PlayerStoreChanges(rawValue: 1 << 2)
    static let queue     = PlayerStoreChanges(rawValue: 1 << 3)
    static let eq        = PlayerStoreChanges(rawValue: 1 << 4)
    static let waveform  = PlayerStoreChanges(rawValue: 1 << 5)
    static let theme     = PlayerStoreChanges(rawValue: 1 << 6)
    static let track     = PlayerStoreChanges(rawValue: 1 << 7)

    static let all: PlayerStoreChanges = [.state, .library, .playlists, .queue, .eq, .waveform, .theme, .track]

    func intersects(_ other: PlayerStoreChanges) -> Bool {
        !isDisjoint(with: other)
    }
}

/// Main-thread UIKit store wrapping Rust's `MusicPlayerController`.
/// Caches view models by revision so 10 Hz playback ticks never re-query unchanged library lists.
final class PlayerStore {
    static let shared = PlayerStore()

    private(set) var state: AppState
    private(set) var songs: [Song] = []
    private(set) var albums: [Album] = []
    private(set) var artists: [Artist] = []
    private(set) var watchedFolders: [String] = []
    private(set) var playlists: [PlaylistSummary] = []
    private(set) var queue: QueueState = QueueState(current: nil, previous: nil, upNext: [], upcoming: [])
    private(set) var eqState: EqState
    private(set) var eqProfiles: [EqProfile] = []
    private(set) var waveformPeaks: [Float] = []

    private let controller: MusicPlayerController
    private var nowPlaying: NowPlayingBridge?
    private var syncTimer: Timer?
    private var observers: [UUID: (PlayerStoreChanges) -> Void] = [:]

    private var lastLibraryRevision: UInt64 = .max
    private var lastPlaylistsRevision: UInt64 = .max
    private var lastQueueRevision: UInt64 = .max
    private var lastEqRevision: UInt64 = .max
    private var lastWaveformRevision: UInt64 = .max

    private init() {
        BookmarkManager.shared.restoreAll()

        let dataDir = Self.resolveAppDataDirectory()
        self.controller = MusicPlayerController.newInDir(dataDir: dataDir)
        let initial = controller.syncState()
        self.state = initial
        self.eqState = controller.eqState()

        _ = refreshChangedSnapshots(for: initial, force: true)

        self.nowPlaying = NowPlayingBridge { [weak self] event in
            DispatchQueue.main.async {
                guard let self else { return }
                let updated = self.controller.dispatchMediaEvent(event: event)
                self.applyState(updated, forceMediaPosition: true)
            }
        }
        self.nowPlaying?.sync(state: initial, forcePositionSync: true)

        startTimer()
    }

    deinit {
        syncTimer?.invalidate()
    }

    @discardableResult
    func addObserver(_ handler: @escaping (PlayerStoreChanges) -> Void) -> UUID {
        let token = UUID()
        observers[token] = handler
        return token
    }

    func removeObserver(_ token: UUID) {
        observers.removeValue(forKey: token)
    }

    private func notify(_ changes: PlayerStoreChanges) {
        guard !changes.isEmpty else { return }
        for handler in observers.values {
            handler(changes)
        }
    }

    private static func resolveAppDataDirectory() -> String {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let dir = base.appendingPathComponent("MusicPlayer", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    private func startTimer() {
        syncTimer?.invalidate()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.pollTick()
        }
        RunLoop.main.add(timer, forMode: .common)
        syncTimer = timer
    }

    private func pollTick() {
        let next = controller.syncState()
        applyState(next, forceMediaPosition: false)
    }

    private func applyState(_ next: AppState, forceMediaPosition: Bool) {
        var changes: PlayerStoreChanges = []
        let prev = state

        if next != prev {
            changes.insert(.state)
            if next.themeMode != prev.themeMode
                || next.artworkAccent != prev.artworkAccent
                || next.artworkAccentAlt != prev.artworkAccentAlt
                || abs(next.blurStrength - prev.blurStrength) > 1e-4
                || abs(next.glowStrength - prev.glowStrength) > 1e-4
            {
                changes.insert(.theme)
            }
            if next.currentTrackId != prev.currentTrackId
                || next.currentFilePath != prev.currentFilePath
                || next.currentArtworkPath != prev.currentArtworkPath
                || next.hasTrack != prev.hasTrack
                || next.playing != prev.playing
            {
                changes.insert(.track)
            }
            state = next
        }

        changes.formUnion(refreshChangedSnapshots(for: next, force: false))
        nowPlaying?.sync(state: next, forcePositionSync: forceMediaPosition)
        notify(changes)
    }

    private func refreshChangedSnapshots(for next: AppState, force: Bool) -> PlayerStoreChanges {
        var changes: PlayerStoreChanges = []
        if force || next.libraryRevision != lastLibraryRevision {
            lastLibraryRevision = next.libraryRevision
            songs = controller.librarySongs(artistFilter: "", albumFilter: "")
            albums = controller.libraryAlbums(artistFilter: "")
            artists = controller.libraryArtists()
            watchedFolders = controller.watchedFolders()
            playlists = controller.playlists()
            changes.insert(.library)
            changes.insert(.playlists)
        }
        if force || next.playlistsRevision != lastPlaylistsRevision {
            lastPlaylistsRevision = next.playlistsRevision
            playlists = controller.playlists()
            changes.insert(.playlists)
        }
        if force || next.queueRevision != lastQueueRevision {
            lastQueueRevision = next.queueRevision
            queue = controller.queueState()
            changes.insert(.queue)
        }
        if force || next.eqRevision != lastEqRevision {
            lastEqRevision = next.eqRevision
            eqState = controller.eqState()
            eqProfiles = controller.eqProfiles()
            changes.insert(.eq)
        }
        if force || next.waveformRevision != lastWaveformRevision {
            lastWaveformRevision = next.waveformRevision
            waveformPeaks = controller.waveformPeaks()
            changes.insert(.waveform)
        }
        return changes
    }

    private func syncAfterMutation(forceMediaPosition: Bool = false) {
        let next = controller.syncState()
        applyState(next, forceMediaPosition: forceMediaPosition)
    }

    // MARK: - Playback & Transport

    func openFile(_ path: String) {
        _ = controller.openFile(pathOrUrl: path)
        syncAfterMutation(forceMediaPosition: true)
    }

    func playLibraryTrack(_ path: String) {
        _ = controller.playLibraryTrack(absolutePath: path)
        syncAfterMutation(forceMediaPosition: true)
    }

    func playTrackList(_ ids: [String], startIndex: Int) {
        _ = controller.playTrackList(trackIds: ids, startIndex: UInt32(max(0, startIndex)))
        syncAfterMutation(forceMediaPosition: true)
    }

    func playPlaylist(_ id: String, startIndex: Int? = nil, shuffled: Bool = false) {
        _ = controller.playPlaylist(
            playlistId: id,
            startIndex: startIndex.map { UInt32(max(0, $0)) },
            shuffled: shuffled
        )
        syncAfterMutation(forceMediaPosition: true)
    }

    func togglePlayback() {
        controller.togglePlayback()
        syncAfterMutation(forceMediaPosition: true)
    }

    func nextTrack() {
        _ = controller.nextTrack()
        syncAfterMutation(forceMediaPosition: true)
    }

    func previousTrack() {
        _ = controller.previousTrack()
        syncAfterMutation(forceMediaPosition: true)
    }

    /// Jumps straight to the previous queue item, without the restart-if-past-3s behavior.
    func skipToPreviousTrack() {
        _ = controller.skipToPreviousTrack()
        syncAfterMutation(forceMediaPosition: true)
    }

    func seekTo(_ seconds: Double) {
        controller.seekTo(positionSecs: seconds)
        syncAfterMutation(forceMediaPosition: true)
    }

    func applyPlaybackSpeed(_ speed: Double) {
        controller.applyPlaybackSpeed(speed: speed)
        syncAfterMutation(forceMediaPosition: true)
    }

    func clearError() {
        controller.clearError()
        syncAfterMutation()
    }

    // MARK: - Library

    func addMusicFolder(_ path: String) {
        _ = controller.addMusicFolder(pathOrUrl: path)
        watchedFolders = controller.watchedFolders()
        syncAfterMutation()
        notify(.library)
    }

    func removeMusicFolder(_ path: String) {
        controller.removeMusicFolder(pathOrUrl: path)
        watchedFolders = controller.watchedFolders()
        syncAfterMutation()
        notify(.library)
    }

    func rescanLibrary() {
        controller.rescanLibrary()
        syncAfterMutation()
    }

    func songs(artist: String = "", album: String = "") -> [Song] {
        controller.librarySongs(artistFilter: artist, albumFilter: album)
    }

    func albums(artist: String) -> [Album] {
        controller.libraryAlbums(artistFilter: artist)
    }

    // MARK: - Playlists

    func playlistTracks(_ playlistId: String) -> [PlaylistTrack] {
        controller.playlistTracks(playlistId: playlistId)
    }

    func createPlaylist(name: String) -> String? {
        let id = controller.createPlaylist(name: name)
        syncAfterMutation()
        return id
    }

    func renamePlaylist(id: String, newName: String) {
        _ = controller.renamePlaylist(playlistId: id, newName: newName)
        syncAfterMutation()
    }

    func deletePlaylist(id: String) {
        _ = controller.deletePlaylist(playlistId: id)
        syncAfterMutation()
    }

    func addTrack(_ trackId: String, toPlaylist playlistId: String) {
        _ = controller.addTrackToPlaylist(playlistId: playlistId, trackId: trackId)
        syncAfterMutation()
    }

    func removeTrackFromPlaylist(playlistId: String, index: Int) {
        _ = controller.removeTrackFromPlaylist(playlistId: playlistId, index: UInt32(max(0, index)))
        syncAfterMutation()
    }

    func reorderPlaylistTrack(playlistId: String, from: Int, to: Int) {
        _ = controller.reorderPlaylistTrack(
            playlistId: playlistId,
            fromIndex: UInt32(max(0, from)),
            toIndex: UInt32(max(0, to))
        )
        syncAfterMutation()
    }

    // MARK: - Queue, Shuffle & Repeat

    func playNext(_ trackId: String) {
        _ = controller.playNext(trackId: trackId)
        syncAfterMutation()
    }

    func addToQueue(_ trackId: String) {
        _ = controller.addToQueue(trackId: trackId)
        syncAfterMutation()
    }

    func removeFromQueue(index: Int) {
        _ = controller.removeFromQueue(index: UInt32(max(0, index)))
        syncAfterMutation()
    }

    func reorderQueue(from: Int, to: Int) {
        _ = controller.reorderQueue(fromIndex: UInt32(max(0, from)), toIndex: UInt32(max(0, to)))
        syncAfterMutation()
    }

    func clearQueue() {
        controller.clearQueue()
        syncAfterMutation()
    }

    func playQueueIndex(_ index: Int) {
        _ = controller.playQueueIndex(index: UInt32(max(0, index)))
        syncAfterMutation(forceMediaPosition: true)
    }

    func cycleShuffleMode() {
        controller.cycleShuffleMode()
        syncAfterMutation()
    }

    func cycleRepeatMode() {
        controller.cycleRepeatMode()
        syncAfterMutation()
    }

    // MARK: - Search

    func search(query: String, losslessOnly: Bool = false) -> SearchResponse {
        controller.searchLibrary(
            query: query,
            losslessOnly: losslessOnly,
            minDurationSecs: nil,
            maxDurationSecs: nil
        )
    }

    // MARK: - Equalizer

    func selectEqPreset(_ name: String) {
        controller.selectEqPreset(name: name)
        syncAfterMutation()
    }

    func setEqBypass(_ bypassed: Bool) {
        controller.setEqBypass(bypassed: bypassed)
        syncAfterMutation()
    }

    func setEqPreamp(_ db: Double) {
        controller.setEqPreamp(preampDb: db)
        syncAfterMutation()
    }

    func setEqBandGain(index: Int, db: Double) {
        controller.setEqBandGain(bandIndex: UInt32(index), gainDb: db)
        syncAfterMutation()
    }

    func resetEqToActive() {
        controller.resetEqToActive()
        syncAfterMutation()
    }

    @discardableResult
    func createCustomEqProfile(name: String) -> Bool {
        let ok = controller.createCustomEqProfile(name: name)
        syncAfterMutation()
        return ok
    }

    func deleteCustomEqProfile(name: String) {
        _ = controller.deleteCustomEqProfile(name: name)
        syncAfterMutation()
    }

    // MARK: - Theme & Appearance

    func applyThemeMode(_ mode: ThemeMode) {
        controller.applyThemeMode(mode: mode)
        syncAfterMutation()
    }

    func applyBlurStrength(_ strength: Double) {
        controller.applyBlurStrength(strength: strength)
        syncAfterMutation()
    }

    func applyGlowStrength(_ strength: Double) {
        controller.applyGlowStrength(strength: strength)
        syncAfterMutation()
    }
}

func formatDuration(_ seconds: Double) -> String {
    guard seconds.isFinite && seconds > 0 else { return "0:00" }
    let total = Int(seconds.rounded(.down))
    let hrs = total / 3600
    let mins = (total % 3600) / 60
    let secs = total % 60
    if hrs > 0 {
        return String(format: "%d:%02d:%02d", hrs, mins, secs)
    }
    return String(format: "%d:%02d", mins, secs)
}
