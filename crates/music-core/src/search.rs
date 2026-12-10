use std::collections::BTreeSet;

use crate::{playlist::Playlist, track::Track};

#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct SearchFilter {
    pub lossless_only: bool,
    pub min_duration_secs: Option<u64>,
    pub max_duration_secs: Option<u64>,
}

#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct SearchResults {
    pub songs: Vec<Track>,
    pub playlists: Vec<Playlist>,
    pub artists: Vec<String>,
    pub albums: Vec<String>,
}

/// Instant in-memory search across songs, playlists, artists, and albums.
pub fn search_library(
    query: &str,
    tracks: &[Track],
    playlists: &[Playlist],
    filter: &SearchFilter,
) -> SearchResults {
    let needle = query.trim().to_lowercase();
    let mut songs = Vec::new();
    let mut artists = BTreeSet::new();
    let mut albums = BTreeSet::new();

    for track in tracks {
        if filter.lossless_only && !track.format.is_lossless() {
            continue;
        }
        if let Some(min_d) = filter.min_duration_secs {
            if track.duration_secs < min_d {
                continue;
            }
        }
        if let Some(max_d) = filter.max_duration_secs {
            if track.duration_secs > max_d {
                continue;
            }
        }

        let title_matches = fuzzy_match(&track.title, &needle);
        let artist_matches = fuzzy_match(&track.artist, &needle);
        let album_matches = fuzzy_match(&track.album, &needle);

        if needle.is_empty() || title_matches || artist_matches || album_matches {
            songs.push(track.clone());
        }
        if !track.artist.is_empty() && (needle.is_empty() || artist_matches) {
            artists.insert(track.artist.clone());
        }
        if !track.album.is_empty() && (needle.is_empty() || album_matches) {
            albums.insert(track.album.clone());
        }
    }

    let matched_playlists = playlists
        .iter()
        .filter(|pl| needle.is_empty() || fuzzy_match(&pl.name, &needle))
        .cloned()
        .collect();

    SearchResults {
        songs,
        playlists: matched_playlists,
        artists: artists.into_iter().collect(),
        albums: albums.into_iter().collect(),
    }
}

/// Lightweight subsequence + substring matcher for instant zero-latency search.
fn fuzzy_match(haystack: &str, needle_lower: &str) -> bool {
    if needle_lower.is_empty() {
        return true;
    }
    let hay = haystack.to_lowercase();
    if hay.contains(needle_lower) {
        return true;
    }
    let mut chars = needle_lower.chars().peekable();
    for ch in hay.chars() {
        if chars.peek() == Some(&ch) {
            chars.next();
            if chars.peek().is_none() {
                return true;
            }
        }
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::track::AudioFormat;

    #[test]
    fn categorizes_and_filters_lossless_results() {
        let tracks = vec![
            Track::new(
                "daft/around.flac",
                "Around the World",
                "Daft Punk",
                "Homework",
                429,
                AudioFormat::Flac,
            ),
            Track::new(
                "daft/instant.mp3",
                "Instant Crush",
                "Daft Punk",
                "Random Access Memories",
                337,
                AudioFormat::Mp3,
            ),
        ];
        let playlists = vec![Playlist::new("Daft Classics")];

        let results = search_library(
            "daft",
            &tracks,
            &playlists,
            &SearchFilter {
                lossless_only: true,
                ..Default::default()
            },
        );
        assert_eq!(results.songs.len(), 1);
        assert_eq!(results.songs[0].title, "Around the World");
        assert_eq!(results.artists, vec!["Daft Punk"]);
        assert_eq!(results.playlists.len(), 1);
    }
}
