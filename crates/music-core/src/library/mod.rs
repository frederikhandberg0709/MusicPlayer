//! Local music library indexing, metadata/artwork extraction, filesystem watching,
//! and hybrid SQLite + JSON persistence.

pub mod metadata;
pub mod scanner;
pub mod service;
pub mod storage;

use std::path::PathBuf;
use thiserror::Error;

pub use metadata::{
    extract_track_metadata, fallback_title_from_path, ArtworkCache, CachedArtwork,
    EmbeddedArtwork, ExtractedMetadata, ARTWORK_LARGE_SIZE, ARTWORK_THUMBNAIL_SIZE,
};
pub use scanner::{
    index_single_file, scan_all_folders, scan_folder_incremental,
    scan_folder_incremental_with_progress, ScanOutcome, ScanProgress, ScanStats,
};
pub use service::{LibraryService, LibrarySnapshot};
pub use storage::{
    summarize_albums, summarize_artists, AlbumSummary, AppSettings, ArtistSummary, IndexedTrack,
    LibraryStore, StoragePaths,
};

#[derive(Debug, Error)]
pub enum LibraryError {
    #[error("filesystem error at {path:?}: {source}")]
    Io {
        path: Option<PathBuf>,
        #[source]
        source: std::io::Error,
    },
    #[error("unsupported audio file: {0}")]
    UnsupportedFile(PathBuf),
    #[error("metadata artwork error: {0}")]
    Artwork(String),
    #[error("sqlite storage error: {0}")]
    Sqlite(#[from] rusqlite::Error),
    #[error("json serialization error: {0}")]
    Json(#[from] serde_json::Error),
    #[error("equalizer profile error: {0}")]
    EqProfile(#[from] crate::eq::EqProfileError),
    #[error("storage error: {0}")]
    Storage(String),
    #[error("library worker service has stopped")]
    ServiceStopped,
}
