use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::track::{Track, TrackFingerprint};

/// A lightweight reference to a track inside a virtual playlist.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PlaylistTrackRef {
    pub relative_path: String,
    pub fingerprint: TrackFingerprint,
}

impl From<&Track> for PlaylistTrackRef {
    fn from(track: &Track) -> Self {
        Self {
            relative_path: track.relative_path.clone(),
            fingerprint: track.fingerprint(),
        }
    }
}

/// Virtual playlist stored as metadata references (never copied audio files).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Playlist {
    pub id: Uuid,
    pub name: String,
    pub tracks: Vec<PlaylistTrackRef>,
}

impl Playlist {
    pub fn new(name: impl Into<String>) -> Self {
        Self {
            id: Uuid::new_v4(),
            name: name.into(),
            tracks: Vec::new(),
        }
    }

    pub fn add_track(&mut self, track: &Track) {
        self.tracks.push(PlaylistTrackRef::from(track));
    }

    pub fn reorder(&mut self, from_index: usize, to_index: usize) -> bool {
        if from_index >= self.tracks.len() || to_index >= self.tracks.len() {
            return false;
        }
        let item = self.tracks.remove(from_index);
        self.tracks.insert(to_index, item);
        true
    }

    /// Re-links moved or renamed track paths against the current library using
    /// each entry's metadata fingerprint. Returns the number of repaired entries.
    pub fn relink_moved_tracks(&mut self, library: &[Track]) -> usize {
        let mut repaired = 0;
        for entry in &mut self.tracks {
            let path_exists = library
                .iter()
                .any(|track| track.relative_path == entry.relative_path);
            if path_exists {
                continue;
            }
            if let Some(matched) = library
                .iter()
                .find(|track| track.fingerprint() == entry.fingerprint)
            {
                entry.relative_path = matched.relative_path.clone();
                repaired += 1;
            }
        }
        repaired
    }

    /// Exports the playlist to extended M3U8 plain-text format.
    pub fn to_m3u8(&self) -> String {
        let mut out = String::from("#EXTM3U\n");
        out.push_str(&format!("#PLAYLIST:{}\n", self.name));
        for entry in &self.tracks {
            out.push_str(&format!(
                "#EXTINF:{},{} - {}\n{}\n",
                entry.fingerprint.duration_secs,
                entry.fingerprint.normalized_artist,
                entry.fingerprint.normalized_title,
                entry.relative_path
            ));
        }
        out
    }

    /// Imports track paths from an M3U / M3U8 string, matching metadata from `library` when found.
    pub fn from_m3u8(name: impl Into<String>, content: &str, library: &[Track]) -> Self {
        let mut playlist_name = name.into();
        let mut tracks = Vec::new();

        for raw_line in content.lines() {
            let line = raw_line.trim();
            if line.is_empty() {
                continue;
            }
            if let Some(header_name) = line.strip_prefix("#PLAYLIST:") {
                let trimmed = header_name.trim();
                if !trimmed.is_empty() {
                    playlist_name = trimmed.to_string();
                }
                continue;
            }
            if line.starts_with('#') {
                continue;
            }
            let normalized_path = line.replace('\\', "/");
            if let Some(found) = library
                .iter()
                .find(|track| track.relative_path == normalized_path)
            {
                tracks.push(PlaylistTrackRef::from(found));
            } else {
                tracks.push(PlaylistTrackRef {
                    relative_path: normalized_path.clone(),
                    fingerprint: TrackFingerprint::new(&normalized_path, "", 0),
                });
            }
        }

        Self {
            id: Uuid::new_v4(),
            name: playlist_name,
            tracks,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::track::AudioFormat;

    #[test]
    fn relinks_moved_file_by_fingerprint() {
        let original = Track::new(
            "unsorted/song.flac",
            "Teardrop",
            "Massive Attack",
            "Mezzanine",
            329,
            AudioFormat::Flac,
        );
        let mut playlist = Playlist::new("Chill");
        playlist.add_track(&original);

        let moved = Track::new(
            "electronic/massive-attack/teardrop.flac",
            "Teardrop",
            "Massive Attack",
            "Mezzanine",
            329,
            AudioFormat::Flac,
        );
        let repaired = playlist.relink_moved_tracks(&[moved]);
        assert_eq!(repaired, 1);
        assert_eq!(
            playlist.tracks[0].relative_path,
            "electronic/massive-attack/teardrop.flac"
        );
    }

    #[test]
    fn round_trips_m3u8_and_json() {
        let track = Track::new(
            "rock/01-intro.mp3",
            "Intro",
            "The xx",
            "xx",
            127,
            AudioFormat::Mp3,
        );
        let mut playlist = Playlist::new("Favorites");
        playlist.add_track(&track);

        let m3u = playlist.to_m3u8();
        let imported = Playlist::from_m3u8("Fallback", &m3u, &[track]);
        assert_eq!(imported.name, "Favorites");
        assert_eq!(imported.tracks.len(), 1);
        assert_eq!(imported.tracks[0].relative_path, "rock/01-intro.mp3");

        let json = serde_json::to_string(&playlist).expect("serialize playlist");
        let decoded: Playlist = serde_json::from_str(&json).expect("deserialize playlist");
        assert_eq!(decoded, playlist);
    }
}
