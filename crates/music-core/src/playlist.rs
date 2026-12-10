use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::library::storage::IndexedTrack;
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

impl PlaylistTrackRef {
    /// Resolves this virtual reference against indexed library tracks, preferring
    /// an exact `(relative_path, fingerprint)` match, then path match, then fingerprint match.
    pub fn resolve<'a>(&self, library: &'a [IndexedTrack]) -> Option<&'a IndexedTrack> {
        if let Some(exact) = library.iter().find(|entry| {
            entry.track.relative_path == self.relative_path
                && entry.track.fingerprint() == self.fingerprint
        }) {
            return Some(exact);
        }
        if let Some(by_path) = library
            .iter()
            .find(|entry| entry.track.relative_path == self.relative_path)
        {
            return Some(by_path);
        }
        if !self.fingerprint.normalized_title.is_empty() {
            if let Some(by_fp) = library
                .iter()
                .find(|entry| entry.track.fingerprint() == self.fingerprint)
            {
                return Some(by_fp);
            }
        }
        None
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

    /// Renames the playlist. Returns `false` if the trimmed name is empty.
    pub fn rename(&mut self, new_name: impl Into<String>) -> bool {
        let trimmed = new_name.into().trim().to_string();
        if trimmed.is_empty() {
            return false;
        }
        self.name = trimmed;
        true
    }

    pub fn add_track(&mut self, track: &Track) {
        self.tracks.push(PlaylistTrackRef::from(track));
    }

    pub fn add_tracks<'a>(&mut self, tracks: impl IntoIterator<Item = &'a Track>) {
        for track in tracks {
            self.add_track(track);
        }
    }

    pub fn remove_track(&mut self, index: usize) -> Option<PlaylistTrackRef> {
        if index >= self.tracks.len() {
            return None;
        }
        Some(self.tracks.remove(index))
    }

    pub fn reorder(&mut self, from_index: usize, to_index: usize) -> bool {
        if from_index >= self.tracks.len() || to_index >= self.tracks.len() {
            return false;
        }
        if from_index == to_index {
            return true;
        }
        let item = self.tracks.remove(from_index);
        self.tracks.insert(to_index, item);
        true
    }

    /// Resolves every track reference in this playlist against the indexed library.
    pub fn resolve_tracks<'a>(&self, library: &'a [IndexedTrack]) -> Vec<Option<&'a IndexedTrack>> {
        let mut exact_map: HashMap<(&str, TrackFingerprint), &'a IndexedTrack> =
            HashMap::with_capacity(library.len());
        let mut by_path: HashMap<&str, &'a IndexedTrack> = HashMap::with_capacity(library.len());
        let mut by_fp: HashMap<TrackFingerprint, &'a IndexedTrack> =
            HashMap::with_capacity(library.len());

        for entry in library {
            let fp = entry.track.fingerprint();
            exact_map
                .entry((entry.track.relative_path.as_str(), fp.clone()))
                .or_insert(entry);
            by_path
                .entry(entry.track.relative_path.as_str())
                .or_insert(entry);
            by_fp.entry(fp).or_insert(entry);
        }

        self.tracks
            .iter()
            .map(|track_ref| {
                exact_map
                    .get(&(track_ref.relative_path.as_str(), track_ref.fingerprint.clone()))
                    .copied()
                    .or_else(|| by_path.get(track_ref.relative_path.as_str()).copied())
                    .or_else(|| {
                        if track_ref.fingerprint.normalized_title.is_empty() {
                            None
                        } else {
                            by_fp.get(&track_ref.fingerprint).copied()
                        }
                    })
            })
            .collect()
    }

    /// Re-links moved or renamed track paths against the current library using
    /// each entry's metadata fingerprint. Returns the number of repaired entries.
    pub fn relink_moved_tracks(&mut self, library: &[Track]) -> usize {
        relink_refs(&mut self.tracks, library.iter())
    }

    /// Re-links moved or renamed track paths directly against `IndexedTrack` records.
    pub fn relink_moved_indexed_tracks(&mut self, library: &[IndexedTrack]) -> usize {
        relink_refs(&mut self.tracks, library.iter().map(|entry| &entry.track))
    }

    /// Exports the playlist to extended M3U8 plain-text format using virtual relative paths.
    pub fn to_m3u8(&self) -> String {
        let mut out = String::from("#EXTM3U\n");
        out.push_str(&format!("#PLAYLIST:{}\n", sanitize_m3u_line(&self.name)));
        for entry in &self.tracks {
            let label = format_extinf_label(
                &entry.fingerprint.normalized_artist,
                &entry.fingerprint.normalized_title,
            );
            out.push_str(&format!(
                "#EXTINF:{},{}\n{}\n",
                entry.fingerprint.duration_secs, label, entry.relative_path
            ));
        }
        out
    }

    /// Exports the playlist to extended M3U8 format enriched with library display metadata.
    ///
    /// When `base_dir` is provided (typically the parent directory of the exported `.m3u8` file),
    /// tracks located inside `base_dir` are written as clean relative paths and tracks outside
    /// `base_dir` are written as canonical paths so external players (VLC, mpv, foobar2000, etc.)
    /// can open every track directly.
    pub fn to_m3u8_with_library(
        &self,
        library: &[IndexedTrack],
        base_dir: Option<&Path>,
    ) -> String {
        let resolved = self.resolve_tracks(library);
        let canonical_base = base_dir.map(|d| fs::canonicalize(d).unwrap_or_else(|_| d.to_path_buf()));

        let mut out = String::from("#EXTM3U\n");
        out.push_str(&format!("#PLAYLIST:{}\n", sanitize_m3u_line(&self.name)));

        for (entry, maybe_track) in self.tracks.iter().zip(resolved.into_iter()) {
            if let Some(indexed) = maybe_track {
                let label = format_extinf_label(&indexed.track.artist, &indexed.track.title);
                let exported_path = match canonical_base.as_deref() {
                    Some(base) => {
                        let abs = fs::canonicalize(&indexed.absolute_path)
                            .unwrap_or_else(|_| indexed.absolute_path.clone());
                        if let Ok(rel) = abs.strip_prefix(base) {
                            normalize_slashes(&rel.to_string_lossy())
                        } else {
                            normalize_slashes(&abs.to_string_lossy())
                        }
                    }
                    None => entry.relative_path.clone(),
                };
                out.push_str(&format!(
                    "#EXTINF:{},{}\n{}\n",
                    indexed.track.duration_secs,
                    sanitize_m3u_line(&label),
                    exported_path
                ));
            } else {
                let label = format_extinf_label(
                    &entry.fingerprint.normalized_artist,
                    &entry.fingerprint.normalized_title,
                );
                out.push_str(&format!(
                    "#EXTINF:{},{}\n{}\n",
                    entry.fingerprint.duration_secs,
                    sanitize_m3u_line(&label),
                    entry.relative_path
                ));
            }
        }
        out
    }

    /// Writes this playlist as a UTF-8 `.m3u8` file compatible with external players.
    pub fn export_m3u8_file(
        &self,
        dest: &Path,
        library: &[IndexedTrack],
    ) -> Result<(), std::io::Error> {
        if let Some(parent) = dest.parent() {
            if !parent.as_os_str().is_empty() {
                fs::create_dir_all(parent)?;
            }
        }
        let content = self.to_m3u8_with_library(library, dest.parent());
        fs::write(dest, content)
    }

    /// Imports track paths from an M3U / M3U8 string, matching metadata from `library` when found
    /// (by relative path, path suffix, or `#EXTINF` fingerprint).
    pub fn from_m3u8(name: impl Into<String>, content: &str, library: &[Track]) -> Self {
        let parsed = parse_m3u_document(name.into(), content);
        let mut by_rel: HashMap<&str, &Track> = HashMap::with_capacity(library.len());
        let mut by_fp: HashMap<TrackFingerprint, &Track> = HashMap::with_capacity(library.len());
        for track in library {
            by_rel.entry(track.relative_path.as_str()).or_insert(track);
            by_fp.entry(track.fingerprint()).or_insert(track);
        }

        let mut tracks = Vec::with_capacity(parsed.entries.len());
        for entry in parsed.entries {
            let normalized = normalize_m3u_location(&entry.location);
            let matched = by_rel
                .get(normalized.as_str())
                .copied()
                .or_else(|| match_by_suffix(&normalized, library))
                .or_else(|| {
                    entry
                        .extinf
                        .as_ref()
                        .and_then(|meta| meta.to_fingerprint())
                        .and_then(|fp| by_fp.get(&fp).copied())
                });

            if let Some(found) = matched {
                tracks.push(PlaylistTrackRef::from(found));
            } else {
                tracks.push(fallback_track_ref(normalized, entry.extinf));
            }
        }

        Self {
            id: Uuid::new_v4(),
            name: parsed.name,
            tracks,
        }
    }

    /// Imports an M3U / M3U8 document against `IndexedTrack`s, resolving both relative paths
    /// (against `base_dir` and library roots) and absolute/`file://` paths from external players.
    pub fn from_m3u8_with_indexed(
        name: impl Into<String>,
        content: &str,
        library: &[IndexedTrack],
        base_dir: Option<&Path>,
    ) -> Self {
        let parsed = parse_m3u_document(name.into(), content);

        let mut by_abs: HashMap<PathBuf, &IndexedTrack> = HashMap::with_capacity(library.len());
        let mut by_rel: HashMap<&str, &IndexedTrack> = HashMap::with_capacity(library.len());
        let mut by_fp: HashMap<TrackFingerprint, &IndexedTrack> =
            HashMap::with_capacity(library.len());

        for entry in library {
            by_abs.insert(entry.absolute_path.clone(), entry);
            if let Ok(canon) = fs::canonicalize(&entry.absolute_path) {
                by_abs.entry(canon).or_insert(entry);
            }
            by_rel
                .entry(entry.track.relative_path.as_str())
                .or_insert(entry);
            by_fp.entry(entry.track.fingerprint()).or_insert(entry);
        }

        let mut tracks = Vec::with_capacity(parsed.entries.len());
        for entry in parsed.entries {
            let normalized = normalize_m3u_location(&entry.location);
            let raw_path = PathBuf::from(&normalized);

            let mut matched: Option<&IndexedTrack> = None;

            // 1. Direct absolute path or path resolved relative to the M3U file's directory.
            if raw_path.is_absolute() {
                matched = by_abs.get(&raw_path).copied().or_else(|| {
                    fs::canonicalize(&raw_path)
                        .ok()
                        .and_then(|c| by_abs.get(&c).copied())
                });
            } else if let Some(base) = base_dir {
                let joined = base.join(&raw_path);
                matched = by_abs.get(&joined).copied().or_else(|| {
                    fs::canonicalize(&joined)
                        .ok()
                        .and_then(|c| by_abs.get(&c).copied())
                });
            }

            // 2. Exact library relative path match.
            if matched.is_none() {
                matched = by_rel.get(normalized.as_str()).copied();
            }

            // 3. Suffix match (handles playlists exported from another mount point / OS prefix).
            if matched.is_none() {
                matched = library.iter().find(|item| {
                    let rel = item.track.relative_path.as_str();
                    !rel.is_empty()
                        && (normalized.ends_with(&format!("/{rel}")) || normalized == rel)
                });
            }

            // 4. Fingerprint match from `#EXTINF` metadata (handles moved/renamed files).
            if matched.is_none() {
                if let Some(fp) = entry.extinf.as_ref().and_then(|m| m.to_fingerprint()) {
                    matched = by_fp.get(&fp).copied();
                }
            }

            if let Some(found) = matched {
                tracks.push(PlaylistTrackRef::from(&found.track));
            } else {
                tracks.push(fallback_track_ref(normalized, entry.extinf));
            }
        }

        Self {
            id: Uuid::new_v4(),
            name: parsed.name,
            tracks,
        }
    }

    /// Reads an `.m3u` or `.m3u8` file from disk and imports it as a virtual playlist.
    pub fn import_m3u8_file(
        path: &Path,
        library: &[IndexedTrack],
    ) -> Result<Self, std::io::Error> {
        let bytes = fs::read(path)?;
        let content = String::from_utf8(bytes)
            .unwrap_or_else(|err| String::from_utf8_lossy(err.as_bytes()).into_owned());
        let fallback_name = path
            .file_stem()
            .and_then(|s| s.to_str())
            .filter(|s| !s.trim().is_empty())
            .unwrap_or("Imported Playlist");
        Ok(Self::from_m3u8_with_indexed(
            fallback_name,
            &content,
            library,
            path.parent(),
        ))
    }
}

fn relink_refs<'a>(
    entries: &mut [PlaylistTrackRef],
    library: impl Iterator<Item = &'a Track>,
) -> usize {
    let mut exact_set: HashSet<(&str, TrackFingerprint)> = HashSet::new();
    let mut by_fp: HashMap<TrackFingerprint, &Track> = HashMap::new();
    let mut by_path: HashMap<&str, &Track> = HashMap::new();

    for track in library {
        let fp = track.fingerprint();
        exact_set.insert((track.relative_path.as_str(), fp.clone()));
        by_fp.entry(fp).or_insert(track);
        by_path.entry(track.relative_path.as_str()).or_insert(track);
    }

    let mut repaired = 0usize;
    for entry in entries {
        if exact_set.contains(&(entry.relative_path.as_str(), entry.fingerprint.clone())) {
            continue;
        }
        if !entry.fingerprint.normalized_title.is_empty() {
            if let Some(matched) = by_fp.get(&entry.fingerprint) {
                if entry.relative_path != matched.relative_path {
                    entry.relative_path = matched.relative_path.clone();
                    repaired += 1;
                }
                continue;
            }
        }
        // If the track still lives at the same relative path (e.g. tags edited in place
        // or imported from minimal M3U), refresh its stored fingerprint so future moves relink.
        if let Some(matched) = by_path.get(entry.relative_path.as_str()) {
            let refreshed = matched.fingerprint();
            if entry.fingerprint != refreshed {
                entry.fingerprint = refreshed;
                repaired += 1;
            }
        }
    }
    repaired
}

struct ParsedM3u {
    name: String,
    entries: Vec<ParsedM3uEntry>,
}

struct ParsedM3uEntry {
    location: String,
    extinf: Option<ExtInfMeta>,
}

struct ExtInfMeta {
    duration_secs: u64,
    artist: String,
    title: String,
}

impl ExtInfMeta {
    fn to_fingerprint(&self) -> Option<TrackFingerprint> {
        if self.title.trim().is_empty() {
            return None;
        }
        Some(TrackFingerprint::new(
            &self.title,
            &self.artist,
            self.duration_secs,
        ))
    }
}

fn parse_m3u_document(default_name: String, content: &str) -> ParsedM3u {
    let clean = content.strip_prefix('\u{FEFF}').unwrap_or(content);
    let mut playlist_name = default_name;
    let mut entries = Vec::new();
    let mut pending_extinf: Option<ExtInfMeta> = None;

    for raw_line in clean.lines() {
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
        if let Some(extinf_body) = line.strip_prefix("#EXTINF:") {
            pending_extinf = parse_extinf(extinf_body);
            continue;
        }
        if line.starts_with('#') {
            continue;
        }
        entries.push(ParsedM3uEntry {
            location: line.to_string(),
            extinf: pending_extinf.take(),
        });
    }

    ParsedM3u {
        name: playlist_name,
        entries,
    }
}

fn parse_extinf(body: &str) -> Option<ExtInfMeta> {
    let (dur_part, label_part) = match body.split_once(',') {
        Some((d, l)) => (d.trim(), l.trim()),
        None => (body.trim(), ""),
    };
    // Duration may have extra attributes after whitespace (e.g. "245 tvg-id=...").
    let dur_token = dur_part.split_whitespace().next().unwrap_or("0");
    let duration_secs = dur_token
        .parse::<f64>()
        .ok()
        .filter(|v| v.is_finite() && *v > 0.0)
        .map(|v| v.round() as u64)
        .unwrap_or(0);

    let (artist, title) = if let Some((a, t)) = label_part.split_once(" - ") {
        (a.trim().to_string(), t.trim().to_string())
    } else {
        (String::new(), label_part.to_string())
    };

    Some(ExtInfMeta {
        duration_secs,
        artist,
        title,
    })
}

fn normalize_m3u_location(raw: &str) -> String {
    let trimmed = raw.trim();
    if let Some(rest) = trimmed.strip_prefix("file://") {
        let decoded = percent_decode(rest);
        let stripped = decoded.strip_prefix("localhost").unwrap_or(&decoded);
        let normalized = normalize_slashes(stripped);
        let bytes = normalized.as_bytes();
        if bytes.len() >= 3
            && bytes[0] == b'/'
            && bytes[1].is_ascii_alphabetic()
            && bytes[2] == b':'
        {
            normalized[1..].to_string()
        } else {
            normalized
        }
    } else {
        normalize_slashes(trimmed)
    }
}

fn normalize_slashes(path: &str) -> String {
    path.replace('\\', "/")
}

fn sanitize_m3u_line(input: &str) -> String {
    input.replace(['\r', '\n'], " ").trim().to_string()
}

fn format_extinf_label(artist: &str, title: &str) -> String {
    let a = artist.trim();
    let t = title.trim();
    if a.is_empty() {
        t.to_string()
    } else {
        format!("{a} - {t}")
    }
}

fn match_by_suffix<'a>(normalized_path: &str, library: &'a [Track]) -> Option<&'a Track> {
    library.iter().find(|track| {
        let rel = track.relative_path.as_str();
        !rel.is_empty() && (normalized_path.ends_with(&format!("/{rel}")) || normalized_path == rel)
    })
}

fn fallback_track_ref(normalized_path: String, extinf: Option<ExtInfMeta>) -> PlaylistTrackRef {
    let fingerprint = extinf
        .and_then(|meta| meta.to_fingerprint())
        .unwrap_or_else(|| {
            let title = Path::new(&normalized_path)
                .file_stem()
                .and_then(|s| s.to_str())
                .filter(|s| !s.is_empty())
                .unwrap_or(&normalized_path);
            TrackFingerprint::new(title, "", 0)
        });
    PlaylistTrackRef {
        relative_path: normalized_path,
        fingerprint,
    }
}

fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let (Some(hi), Some(lo)) = (hex_val(bytes[i + 1]), hex_val(bytes[i + 2])) {
                out.push((hi << 4) | lo);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn hex_val(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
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

    #[test]
    fn imports_external_player_m3u8_with_bom_file_urls_and_extinf_relink() {
        let track1 = Track::new(
            "ambient/01-daydream.flac",
            "Daydream",
            "Tycho",
            "Dive",
            225,
            AudioFormat::Flac,
        );
        let track2 = Track::new(
            "moved/synth/midnight.mp3",
            "Midnight City",
            "M83",
            "Hurry Up",
            243,
            AudioFormat::Mp3,
        );
        let lib = vec![track1.clone(), track2.clone()];

        // Simulated VLC/foobar2000 M3U8 with UTF-8 BOM, CRLF, file:// URL, and moved path matched via EXTINF.
        let external_m3u = "\u{FEFF}#EXTM3U\r\n\
            #PLAYLIST:External Mix\r\n\
            #EXTINF:225,Tycho - Daydream\r\n\
            file:///Users/alice/Music/ambient/01-daydream.flac\r\n\
            #EXTINF:243,M83 - Midnight City\r\n\
            C:\\OldDrive\\Unsorted\\midnight.mp3\r\n";

        let imported = Playlist::from_m3u8("Ignored", external_m3u, &lib);
        assert_eq!(imported.name, "External Mix");
        assert_eq!(imported.tracks.len(), 2);
        assert_eq!(imported.tracks[0].relative_path, "ambient/01-daydream.flac");
        assert_eq!(imported.tracks[1].relative_path, "moved/synth/midnight.mp3");
    }

    #[test]
    fn rename_remove_and_reorder_playlist_tracks() {
        let t1 = Track::new("1.mp3", "One", "A", "Alb", 100, AudioFormat::Mp3);
        let t2 = Track::new("2.mp3", "Two", "B", "Alb", 120, AudioFormat::Mp3);
        let t3 = Track::new("3.mp3", "Three", "C", "Alb", 140, AudioFormat::Mp3);

        let mut pl = Playlist::new("Draft");
        pl.add_tracks([&t1, &t2, &t3]);

        assert!(!pl.rename("   "));
        assert!(pl.rename("  Road Trip  "));
        assert_eq!(pl.name, "Road Trip");

        assert!(pl.reorder(2, 0));
        assert_eq!(pl.tracks[0].relative_path, "3.mp3");
        assert_eq!(pl.tracks[1].relative_path, "1.mp3");
        assert_eq!(pl.tracks[2].relative_path, "2.mp3");

        let removed = pl.remove_track(1).expect("remove middle");
        assert_eq!(removed.relative_path, "1.mp3");
        assert_eq!(pl.tracks.len(), 2);
        assert!(pl.remove_track(99).is_none());
    }
}
