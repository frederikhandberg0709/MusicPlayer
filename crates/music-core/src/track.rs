use std::path::Path;

use serde::{Deserialize, Serialize};
use uuid::Uuid;

/// Supported local audio formats decoded natively in Rust.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum AudioFormat {
    Mp3,
    Flac,
    Wav,
    Ogg,
    Aac,
    Opus,
}

impl AudioFormat {
    pub fn from_extension(ext: &str) -> Option<Self> {
        match ext.trim().to_ascii_lowercase().as_str() {
            "mp3" => Some(Self::Mp3),
            "flac" => Some(Self::Flac),
            "wav" => Some(Self::Wav),
            "ogg" | "oga" => Some(Self::Ogg),
            "aac" | "m4a" => Some(Self::Aac),
            "opus" => Some(Self::Opus),
            _ => None,
        }
    }

    pub fn from_path(path: impl AsRef<Path>) -> Option<Self> {
        path.as_ref()
            .extension()
            .and_then(|ext| ext.to_str())
            .and_then(Self::from_extension)
    }

    pub fn is_lossless(self) -> bool {
        matches!(self, Self::Flac | Self::Wav)
    }
}

/// Lightweight metadata fingerprint (normalized title + artist + duration)
/// used to re-link moved or renamed files inside virtual playlists.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct TrackFingerprint {
    pub normalized_title: String,
    pub normalized_artist: String,
    pub duration_secs: u64,
}

impl TrackFingerprint {
    pub fn new(title: &str, artist: &str, duration_secs: u64) -> Self {
        Self {
            normalized_title: normalize_key(title),
            normalized_artist: normalize_key(artist),
            duration_secs,
        }
    }
}

/// Canonical library track metadata.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Track {
    pub id: Uuid,
    /// Path relative to the watched library root using `/` separators.
    pub relative_path: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_secs: u64,
    pub format: AudioFormat,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub album_artist: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub track_number: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub disc_number: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub year: Option<u32>,
    /// BLAKE3 hash key referencing a cached album artwork thumbnail.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub artwork_hash: Option<String>,
}

impl Track {
    pub fn new(
        relative_path: impl Into<String>,
        title: impl Into<String>,
        artist: impl Into<String>,
        album: impl Into<String>,
        duration_secs: u64,
        format: AudioFormat,
    ) -> Self {
        Self {
            id: Uuid::new_v4(),
            relative_path: relative_path.into(),
            title: title.into(),
            artist: artist.into(),
            album: album.into(),
            duration_secs,
            format,
            album_artist: None,
            track_number: None,
            disc_number: None,
            year: None,
            artwork_hash: None,
        }
    }

    pub fn display_album_artist(&self) -> &str {
        self.album_artist
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(&self.artist)
    }

    pub fn fingerprint(&self) -> TrackFingerprint {
        TrackFingerprint::new(&self.title, &self.artist, self.duration_secs)
    }
}

fn normalize_key(input: &str) -> String {
    input
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_lowercase()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recognizes_supported_formats_and_lossless_flag() {
        assert_eq!(AudioFormat::from_path("album/01.FLAC"), Some(AudioFormat::Flac));
        assert!(AudioFormat::Flac.is_lossless());
        assert!(AudioFormat::Wav.is_lossless());
        assert!(!AudioFormat::Mp3.is_lossless());
        assert_eq!(AudioFormat::from_path("notes.txt"), None);
    }

    #[test]
    fn fingerprint_normalizes_case_and_whitespace() {
        let a = TrackFingerprint::new("  Midnight  City ", "M83", 243);
        let b = TrackFingerprint::new("midnight city", "m83", 243);
        assert_eq!(a, b);
    }
}
