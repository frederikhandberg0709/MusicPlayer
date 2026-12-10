use std::collections::{HashMap, HashSet};

use crate::library::storage::{AlbumSummary, ArtistSummary, IndexedTrack};
use crate::{playlist::Playlist, track::Track};

#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct SearchFilter {
    pub lossless_only: bool,
    pub min_duration_secs: Option<u64>,
    pub max_duration_secs: Option<u64>,
}

impl SearchFilter {
    #[inline]
    pub fn matches(&self, is_lossless: bool, duration_secs: u64) -> bool {
        if self.lossless_only && !is_lossless {
            return false;
        }
        if let Some(min_d) = self.min_duration_secs {
            if duration_secs < min_d {
                return false;
            }
        }
        if let Some(max_d) = self.max_duration_secs {
            if duration_secs > max_d {
                return false;
            }
        }
        true
    }
}

#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct SearchResults {
    pub songs: Vec<Track>,
    pub playlists: Vec<Playlist>,
    pub artists: Vec<String>,
    pub albums: Vec<String>,
}

/// Rich categorized search output backed by an in-memory [`SearchIndex`].
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct IndexedSearchResults {
    /// Indices into the indexed tracks slice used to build the [`SearchIndex`], sorted by relevance.
    pub song_indices: Vec<usize>,
    /// Matching virtual playlists sorted by relevance.
    pub playlists: Vec<Playlist>,
    /// Matching deduplicated artists with filtered counts and cached artwork.
    pub artists: Vec<ArtistSummary>,
    /// Matching deduplicated albums with filtered counts and cached artwork.
    pub albums: Vec<AlbumSummary>,
}

struct PrecomputedTrack {
    title_lower: String,
    artist_lower: String,
    album_lower: String,
    is_lossless: bool,
    duration_secs: u64,
    ascii_only: bool,
}

/// Pre-lowercased in-memory search index for near-zero-latency queries over 10,000+ track libraries.
#[derive(Default)]
pub struct SearchIndex {
    revision: u64,
    entries: Vec<PrecomputedTrack>,
}

impl SearchIndex {
    pub fn build(revision: u64, tracks: &[IndexedTrack]) -> Self {
        let mut entries = Vec::with_capacity(tracks.len());
        for item in tracks {
            let t = &item.track;
            let ascii_only = t.title.is_ascii() && t.artist.is_ascii() && t.album.is_ascii();
            entries.push(PrecomputedTrack {
                title_lower: t.title.to_lowercase(),
                artist_lower: t.artist.to_lowercase(),
                album_lower: t.album.to_lowercase(),
                is_lossless: t.format.is_lossless(),
                duration_secs: t.duration_secs,
                ascii_only,
            });
        }
        Self { revision, entries }
    }

    pub fn revision(&self) -> u64 {
        self.revision
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    /// Executes an instant categorized search over pre-indexed tracks and playlists.
    pub fn search(
        &self,
        query: &str,
        tracks: &[IndexedTrack],
        playlists: &[Playlist],
        filter: &SearchFilter,
    ) -> IndexedSearchResults {
        let needle = query.trim().to_lowercase();
        let needle_ascii = needle.is_ascii();
        let tokens: Vec<&str> = needle.split_whitespace().collect();
        let multi_token = tokens.len() > 1;

        let mut scored_songs: Vec<(u32, usize)> = Vec::new();
        let mut artist_map: HashMap<&str, (u32, ArtistAccumulator<'_>)> = HashMap::new();
        let mut album_map: HashMap<(&str, &str), (u32, AlbumSummary)> = HashMap::new();

        let count = self.entries.len().min(tracks.len());
        for idx in 0..count {
            let pre = &self.entries[idx];
            if !filter.matches(pre.is_lossless, pre.duration_secs) {
                continue;
            }
            let item = &tracks[idx];
            let track = &item.track;

            if needle.is_empty() {
                scored_songs.push((1, idx));
                record_artist_hit(&mut artist_map, &pre.artist_lower, 1, item);
                record_album_hit(&mut album_map, &pre.album_lower, &pre.artist_lower, 1, item);
                continue;
            }

            let (title_score, artist_score, album_score) = if pre.ascii_only && needle_ascii {
                (
                    score_ascii_lower(pre.title_lower.as_bytes(), needle.as_bytes()),
                    score_ascii_lower(pre.artist_lower.as_bytes(), needle.as_bytes()),
                    score_ascii_lower(pre.album_lower.as_bytes(), needle.as_bytes()),
                )
            } else {
                (
                    score_unicode_lower(&pre.title_lower, &needle),
                    score_unicode_lower(&pre.artist_lower, &needle),
                    score_unicode_lower(&pre.album_lower, &needle),
                )
            };

            let mut song_score = title_score
                .saturating_add(if title_score > 0 { 40 } else { 0 })
                .max(artist_score)
                .max(album_score);

            // Multi-word queries (e.g. "daft around") match when every token hits at least one field.
            if song_score == 0 && multi_token {
                let mut token_sum = 0u32;
                let mut all_matched = true;
                for tok in &tokens {
                    let s = if pre.ascii_only && needle_ascii {
                        score_ascii_lower(pre.title_lower.as_bytes(), tok.as_bytes())
                            .max(score_ascii_lower(pre.artist_lower.as_bytes(), tok.as_bytes()))
                            .max(score_ascii_lower(pre.album_lower.as_bytes(), tok.as_bytes()))
                    } else {
                        score_unicode_lower(&pre.title_lower, tok)
                            .max(score_unicode_lower(&pre.artist_lower, tok))
                            .max(score_unicode_lower(&pre.album_lower, tok))
                    };
                    if s == 0 {
                        all_matched = false;
                        break;
                    }
                    token_sum = token_sum.saturating_add(s);
                }
                if all_matched {
                    song_score = token_sum / (tokens.len() as u32);
                }
            }

            if song_score > 0 {
                scored_songs.push((song_score, idx));
            }
            if artist_score > 0 && !track.artist.trim().is_empty() {
                record_artist_hit(&mut artist_map, &pre.artist_lower, artist_score, item);
            }
            if album_score > 0 && !track.album.trim().is_empty() {
                record_album_hit(
                    &mut album_map,
                    &pre.album_lower,
                    &pre.artist_lower,
                    album_score,
                    item,
                );
            }
        }

        if !needle.is_empty() {
            scored_songs.sort_unstable_by(|a, b| {
                b.0.cmp(&a.0)
                    .then_with(|| self.entries[a.1].title_lower.cmp(&self.entries[b.1].title_lower))
            });
        }

        let mut scored_artists: Vec<(u32, ArtistSummary)> = artist_map
            .into_values()
            .map(|(score, acc)| (score, acc.finish()))
            .collect();
        scored_artists.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.artist.cmp(&b.1.artist)));

        let mut scored_albums: Vec<(u32, AlbumSummary)> = album_map.into_values().collect();
        scored_albums.sort_by(|a, b| {
            b.0.cmp(&a.0)
                .then_with(|| a.1.album.cmp(&b.1.album))
                .then_with(|| a.1.artist.cmp(&b.1.artist))
        });

        let matched_playlists = match_playlists(&needle, playlists);

        IndexedSearchResults {
            song_indices: scored_songs.into_iter().map(|(_, idx)| idx).collect(),
            playlists: matched_playlists,
            artists: scored_artists.into_iter().map(|(_, a)| a).collect(),
            albums: scored_albums.into_iter().map(|(_, a)| a).collect(),
        }
    }
}

struct ArtistAccumulator<'a> {
    display_name: &'a str,
    albums: HashSet<&'a str>,
    track_count: usize,
    total_duration_secs: u64,
    artwork_path: Option<std::path::PathBuf>,
}

impl ArtistAccumulator<'_> {
    fn finish(self) -> ArtistSummary {
        ArtistSummary {
            artist: self.display_name.to_string(),
            album_count: self.albums.len(),
            track_count: self.track_count,
            total_duration_secs: self.total_duration_secs,
            artwork_path: self.artwork_path,
        }
    }
}

fn record_artist_hit<'a>(
    map: &mut HashMap<&'a str, (u32, ArtistAccumulator<'a>)>,
    artist_lower: &'a str,
    score: u32,
    item: &'a IndexedTrack,
) {
    let raw = item.track.artist.trim();
    if raw.is_empty() {
        return;
    }
    let entry = map.entry(artist_lower).or_insert_with(|| {
        (
            score,
            ArtistAccumulator {
                display_name: raw,
                albums: HashSet::new(),
                track_count: 0,
                total_duration_secs: 0,
                artwork_path: item.artwork_path.clone(),
            },
        )
    });
    if score > entry.0 {
        entry.0 = score;
    }
    entry.1.albums.insert(item.track.album.trim());
    entry.1.track_count += 1;
    entry.1.total_duration_secs += item.track.duration_secs;
    if entry.1.artwork_path.is_none() && item.artwork_path.is_some() {
        entry.1.artwork_path = item.artwork_path.clone();
    }
}

fn record_album_hit<'a>(
    map: &mut HashMap<(&'a str, &'a str), (u32, AlbumSummary)>,
    album_lower: &'a str,
    artist_lower: &'a str,
    score: u32,
    item: &'a IndexedTrack,
) {
    let raw_album = item.track.album.trim();
    if raw_album.is_empty() {
        return;
    }
    let raw_artist = item.track.display_album_artist().trim();
    let display_artist = if raw_artist.is_empty() {
        "Unknown Artist"
    } else {
        raw_artist
    };

    let entry = map.entry((album_lower, artist_lower)).or_insert_with(|| {
        (
            score,
            AlbumSummary {
                album: raw_album.to_string(),
                artist: display_artist.to_string(),
                track_count: 0,
                total_duration_secs: 0,
                year: item.track.year,
                artwork_path: item.artwork_path.clone(),
            },
        )
    });
    if score > entry.0 {
        entry.0 = score;
    }
    entry.1.track_count += 1;
    entry.1.total_duration_secs += item.track.duration_secs;
    if entry.1.year.is_none() {
        entry.1.year = item.track.year;
    }
    if entry.1.artwork_path.is_none() && item.artwork_path.is_some() {
        entry.1.artwork_path = item.artwork_path.clone();
    }
}

/// Instant in-memory search across songs, playlists, artists, and albums.
///
/// Optimized with a zero-allocation ASCII fast path so filtering 10,000+ tracks runs well under 50 ms.
pub fn search_library(
    query: &str,
    tracks: &[Track],
    playlists: &[Playlist],
    filter: &SearchFilter,
) -> SearchResults {
    let needle = query.trim().to_lowercase();
    let needle_ascii = needle.is_ascii();
    let tokens: Vec<&str> = needle.split_whitespace().collect();
    let multi_token = tokens.len() > 1;

    let mut scored_songs: Vec<(u32, usize)> = Vec::new();
    let mut artist_scores: HashMap<&str, u32> = HashMap::new();
    let mut album_scores: HashMap<&str, u32> = HashMap::new();
    let mut scratch = String::new();

    for (idx, track) in tracks.iter().enumerate() {
        if !filter.matches(track.format.is_lossless(), track.duration_secs) {
            continue;
        }

        if needle.is_empty() {
            scored_songs.push((1, idx));
            if !track.artist.is_empty() {
                artist_scores.entry(track.artist.as_str()).or_insert(1);
            }
            if !track.album.is_empty() {
                album_scores.entry(track.album.as_str()).or_insert(1);
            }
            continue;
        }

        let title_score = score_mixed(&track.title, &needle, needle_ascii, &mut scratch);
        let artist_score = score_mixed(&track.artist, &needle, needle_ascii, &mut scratch);
        let album_score = score_mixed(&track.album, &needle, needle_ascii, &mut scratch);

        let mut song_score = title_score
            .saturating_add(if title_score > 0 { 40 } else { 0 })
            .max(artist_score)
            .max(album_score);

        if song_score == 0 && multi_token {
            let mut sum = 0u32;
            let mut all_ok = true;
            for tok in &tokens {
                let s = score_mixed(&track.title, tok, needle_ascii, &mut scratch)
                    .max(score_mixed(&track.artist, tok, needle_ascii, &mut scratch))
                    .max(score_mixed(&track.album, tok, needle_ascii, &mut scratch));
                if s == 0 {
                    all_ok = false;
                    break;
                }
                sum = sum.saturating_add(s);
            }
            if all_ok {
                song_score = sum / (tokens.len() as u32);
            }
        }

        if song_score > 0 {
            scored_songs.push((song_score, idx));
        }
        if artist_score > 0 && !track.artist.is_empty() {
            let e = artist_scores.entry(track.artist.as_str()).or_insert(0);
            if artist_score > *e {
                *e = artist_score;
            }
        }
        if album_score > 0 && !track.album.is_empty() {
            let e = album_scores.entry(track.album.as_str()).or_insert(0);
            if album_score > *e {
                *e = album_score;
            }
        }
    }

    if !needle.is_empty() {
        scored_songs.sort_unstable_by(|a, b| {
            b.0.cmp(&a.0)
                .then_with(|| tracks[a.1].title.cmp(&tracks[b.1].title))
        });
    }

    let mut artists: Vec<(&str, u32)> = artist_scores.into_iter().collect();
    artists.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(b.0)));

    let mut albums: Vec<(&str, u32)> = album_scores.into_iter().collect();
    albums.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(b.0)));

    SearchResults {
        songs: scored_songs
            .into_iter()
            .map(|(_, idx)| tracks[idx].clone())
            .collect(),
        playlists: match_playlists(&needle, playlists),
        artists: artists.into_iter().map(|(a, _)| a.to_string()).collect(),
        albums: albums.into_iter().map(|(a, _)| a.to_string()).collect(),
    }
}

fn match_playlists(needle_lower: &str, playlists: &[Playlist]) -> Vec<Playlist> {
    if needle_lower.is_empty() {
        return playlists.to_vec();
    }
    let needle_ascii = needle_lower.is_ascii();
    let mut scratch = String::new();
    let mut scored: Vec<(u32, &Playlist)> = playlists
        .iter()
        .filter_map(|pl| {
            let score = score_mixed(&pl.name, needle_lower, needle_ascii, &mut scratch);
            (score > 0).then_some((score, pl))
        })
        .collect();
    scored.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.name.cmp(&b.1.name)));
    scored.into_iter().map(|(_, pl)| pl.clone()).collect()
}

#[inline]
fn score_mixed(
    haystack: &str,
    needle_lower: &str,
    needle_ascii: bool,
    scratch: &mut String,
) -> u32 {
    if needle_lower.is_empty() {
        return 1;
    }
    if haystack.is_empty() {
        return 0;
    }
    if needle_ascii && haystack.is_ascii() {
        return score_ascii_mixed_case(haystack.as_bytes(), needle_lower.as_bytes());
    }
    scratch.clear();
    for ch in haystack.chars() {
        for lower in ch.to_lowercase() {
            scratch.push(lower);
        }
    }
    score_unicode_lower(scratch, needle_lower)
}

#[inline]
fn is_word_sep_byte(b: u8) -> bool {
    matches!(b, b' ' | b'-' | b'_' | b'/' | b'(' | b'[' | b'.')
}

/// Fast zero-allocation fuzzy + substring scorer for pre-lowercased ASCII byte slices.
#[inline]
fn score_ascii_lower(hay: &[u8], needle: &[u8]) -> u32 {
    if needle.is_empty() {
        return 1;
    }
    if needle.len() > hay.len() {
        return 0;
    }
    if hay == needle {
        return 1000;
    }
    if hay.starts_with(needle) {
        return 860u32.saturating_sub((hay.len() - needle.len()).min(60) as u32);
    }

    // Fast substring scan
    let first = needle[0];
    let limit = hay.len() - needle.len();
    let mut i = 0;
    while i <= limit {
        if hay[i] == first && &hay[i..i + needle.len()] == needle {
            let boundary = i == 0 || is_word_sep_byte(hay[i - 1]);
            let base = if boundary { 720 } else { 560 };
            return base - (i.min(120) as u32);
        }
        i += 1;
    }

    // Subsequence scan with consecutive & word-boundary bonuses
    let mut n_idx = 0usize;
    let mut consecutive = 0u32;
    let mut bonus = 0u32;
    let mut prev_match: Option<usize> = None;

    for (h_idx, &hb) in hay.iter().enumerate() {
        if hb == needle[n_idx] {
            if prev_match.map(|p| p + 1 == h_idx).unwrap_or(false) {
                consecutive += 1;
                bonus += consecutive * 12;
            } else {
                consecutive = 0;
            }
            if h_idx == 0 || is_word_sep_byte(hay[h_idx - 1]) {
                bonus += 20;
            }
            prev_match = Some(h_idx);
            n_idx += 1;
            if n_idx == needle.len() {
                let spread_penalty = (h_idx.saturating_sub(needle.len())).min(180) as u32;
                return (240 + bonus).saturating_sub(spread_penalty).max(10);
            }
        }
    }

    0
}

/// Fast zero-allocation fuzzy + substring scorer for raw mixed-case ASCII haystacks.
#[inline]
fn score_ascii_mixed_case(hay: &[u8], needle_lower: &[u8]) -> u32 {
    if needle_lower.is_empty() {
        return 1;
    }
    if needle_lower.len() > hay.len() {
        return 0;
    }

    if hay.len() == needle_lower.len()
        && hay
            .iter()
            .zip(needle_lower.iter())
            .all(|(&h, &n)| h.to_ascii_lowercase() == n)
    {
        return 1000;
    }

    if hay
        .iter()
        .take(needle_lower.len())
        .zip(needle_lower.iter())
        .all(|(&h, &n)| h.to_ascii_lowercase() == n)
    {
        return 860u32.saturating_sub((hay.len() - needle_lower.len()).min(60) as u32);
    }

    let first = needle_lower[0];
    let limit = hay.len() - needle_lower.len();
    let mut i = 0;
    while i <= limit {
        if hay[i].to_ascii_lowercase() == first
            && hay[i..i + needle_lower.len()]
                .iter()
                .zip(needle_lower.iter())
                .all(|(&h, &n)| h.to_ascii_lowercase() == n)
        {
            let boundary = i == 0 || is_word_sep_byte(hay[i - 1]);
            let base = if boundary { 720 } else { 560 };
            return base - (i.min(120) as u32);
        }
        i += 1;
    }

    let mut n_idx = 0usize;
    let mut consecutive = 0u32;
    let mut bonus = 0u32;
    let mut prev_match: Option<usize> = None;

    for (h_idx, &hb) in hay.iter().enumerate() {
        if hb.to_ascii_lowercase() == needle_lower[n_idx] {
            if prev_match.map(|p| p + 1 == h_idx).unwrap_or(false) {
                consecutive += 1;
                bonus += consecutive * 12;
            } else {
                consecutive = 0;
            }
            if h_idx == 0 || is_word_sep_byte(hay[h_idx - 1]) {
                bonus += 20;
            }
            prev_match = Some(h_idx);
            n_idx += 1;
            if n_idx == needle_lower.len() {
                let spread_penalty = (h_idx.saturating_sub(needle_lower.len())).min(180) as u32;
                return (240 + bonus).saturating_sub(spread_penalty).max(10);
            }
        }
    }

    0
}

fn score_unicode_lower(hay_lower: &str, needle_lower: &str) -> u32 {
    if needle_lower.is_empty() {
        return 1;
    }
    if hay_lower == needle_lower {
        return 1000;
    }
    if hay_lower.starts_with(needle_lower) {
        return 850;
    }
    if let Some(pos) = hay_lower.find(needle_lower) {
        return 600u32.saturating_sub(pos.min(120) as u32);
    }

    let mut chars = needle_lower.chars().peekable();
    for ch in hay_lower.chars() {
        if chars.peek() == Some(&ch) {
            chars.next();
            if chars.peek().is_none() {
                return 200;
            }
        }
    }
    0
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

    #[test]
    fn ranks_exact_and_prefix_above_fuzzy_subsequence_and_supports_multi_token() {
        let tracks = vec![
            Track::new("1.mp3", "A Random Track", "Someone", "Other", 180, AudioFormat::Mp3),
            Track::new("2.flac", "Teardrop", "Massive Attack", "Mezzanine", 329, AudioFormat::Flac),
            Track::new("3.mp3", "Teardrop (Live)", "Massive Attack", "Live", 350, AudioFormat::Mp3),
            Track::new("4.mp3", "The Earth Drops", "Other", "Alb", 200, AudioFormat::Mp3),
        ];

        let res = search_library("teardrop", &tracks, &[], &SearchFilter::default());
        assert!(res.songs.len() >= 2);
        assert_eq!(res.songs[0].title, "Teardrop");
        assert_eq!(res.songs[1].title, "Teardrop (Live)");

        let multi = search_library("massive teardrop", &tracks, &[], &SearchFilter::default());
        assert_eq!(multi.songs.len(), 2);
    }
}
