//! Toolkit-independent Rust core for the offline music player.
//!
//! Owns domain models and business logic (track metadata & fingerprinting,
//! virtual playlists with JSON and M3U/M3U8 support, 10-band EQ profiles,
//! playback queue & smart shuffle, and in-memory search).

pub mod audio;
pub mod eq;
pub mod library;
pub mod playlist;
pub mod queue;
pub mod search;
pub mod track;

pub use audio::{
    db_to_linear, profile_frequency_response_db, AudioDecoder, AudioEngine, AudioError,
    BiquadCoeffs, DecodedPacket, HeadlessSinkHandle, OutputSpec, PlaybackSnapshot, PlaybackState,
    SharedEqAtomics, StreamingResampler, TenBandEqProcessor, TrackAudioInfo, EQ_BAND_COUNT,
    MAX_DSP_CHANNELS, MAX_PLAYBACK_SPEED, MIN_PLAYBACK_SPEED,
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
pub use playlist::{Playlist, PlaylistTrackRef};
pub use queue::{PlaybackQueue, RepeatMode, ShuffleMode};
pub use search::{IndexedSearchResults, SearchFilter, SearchIndex, SearchResults, search_library};
pub use track::{AudioFormat, Track, TrackFingerprint};
