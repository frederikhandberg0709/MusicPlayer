//! Toolkit-independent Rust core for the offline music player.
//!
//! Owns domain models and business logic (track metadata & fingerprinting,
//! virtual playlists with JSON and M3U/M3U8 support, 10-band EQ profiles,
//! playback queue & smart shuffle, and in-memory search).

pub mod artwork_colors;
mod background;
pub mod audio;
pub mod controller;
pub mod eq;
pub mod library;
pub mod media_controls;
pub mod playlist;
pub mod queue;
pub mod search;
pub mod theme;
pub mod track;

pub use artwork_colors::{extract_artwork_accents, ArtworkAccents, Rgb};
pub use controller::{
    normalize_local_path, path_to_file_url, repeat_label, sample_eq_response_curve, shuffle_label,
    summarize_playlist_dto, AlbumDto, AppController, AppState, ArtistDto, EqProfileDto,
    EqStateDto, PlaylistSummaryDto, PlaylistTrackDto, QueueStateDto, SearchResponseDto, SongDto,
    SyncOutcome, QUEUE_UPCOMING_PREVIEW_LIMIT, SEARCH_MAX_SONGS_PAYLOAD,
};
pub use audio::{
    db_to_linear, extract_waveform_peaks, extract_waveform_peaks_from_decoder,
    profile_frequency_response_db, AudioDecoder, AudioEngine, AudioError, BiquadCoeffs,
    DecodedPacket, HeadlessSinkHandle, OutputSpec, PlaybackSnapshot, PlaybackState,
    SharedEqAtomics, StreamingResampler, TenBandEqProcessor, TrackAudioInfo, WaveformPeaks,
    DEFAULT_WAVEFORM_BINS, EQ_BAND_COUNT, MAX_DSP_CHANNELS, MAX_PLAYBACK_SPEED,
    MAX_WAVEFORM_BINS, MIN_PLAYBACK_SPEED,
};
pub use eq::{
    EqBand, EqProfile, EqProfileBank, EqProfileError, EQ_MAX_GAIN_DB, EQ_MIN_GAIN_DB,
    TEN_BAND_FREQUENCIES_HZ,
};
pub use library::{
    summarize_albums, summarize_artists, AlbumSummary, AppSettings, ArtistSummary, ArtworkCache,
    IndexedTrack, LibraryError, LibraryService, LibrarySnapshot, LibraryStore, ScanStats,
    StoragePaths,
};
pub use media_controls::{
    MediaCapabilities, MediaControlEvent, MediaControlsBackend, MediaMetadata, MediaPlaybackState,
    MediaPlaybackStatus, MediaSessionCoordinator, NoopMediaControlsBackend,
};
pub use playlist::{Playlist, PlaylistTrackRef};
pub use queue::{PlaybackQueue, QueueSection, RepeatMode, ShuffleMode};
pub use search::{IndexedSearchResults, SearchFilter, SearchIndex, SearchResults, search_library};
pub use theme::ThemeMode;
pub use track::{AudioFormat, Track, TrackFingerprint};
