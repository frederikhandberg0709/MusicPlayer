use std::collections::{BTreeMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use directories::ProjectDirs;
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::eq::EqProfile;
use crate::library::metadata::ArtworkCache;
use crate::library::LibraryError;
use crate::playlist::Playlist;
use crate::queue::{RepeatMode, ShuffleMode};
use crate::theme::ThemeMode;
use crate::track::{AudioFormat, Track};

/// Filesystem locations for SQLite library database, JSON state, and cached artwork.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StoragePaths {
    pub data_dir: PathBuf,
    pub db_path: PathBuf,
    pub playlists_path: PathBuf,
    pub settings_path: PathBuf,
    pub artwork_dir: PathBuf,
}

impl StoragePaths {
    /// Resolves standard platform-native data and cache directories for MusicPlayer.
    pub fn default_system() -> Result<Self, LibraryError> {
        let proj = ProjectDirs::from("org", "MusicPlayer", "MusicPlayer")
            .ok_or_else(|| LibraryError::Storage("could not resolve OS application data directory".into()))?;
        let data_dir = proj.data_local_dir().to_path_buf();
        let cache_dir = proj.cache_dir().to_path_buf();
        Ok(Self {
            db_path: data_dir.join("library.db"),
            playlists_path: data_dir.join("playlists.json"),
            settings_path: data_dir.join("settings.json"),
            artwork_dir: cache_dir.join("artwork"),
            data_dir,
        })
    }

    /// Places all storage files inside `dir` (ideal for isolated tests and portable installs).
    pub fn in_dir(dir: impl AsRef<Path>) -> Self {
        let base = dir.as_ref().to_path_buf();
        Self {
            db_path: base.join("library.db"),
            playlists_path: base.join("playlists.json"),
            settings_path: base.join("settings.json"),
            artwork_dir: base.join("artwork"),
            data_dir: base,
        }
    }
}

/// Persisted user preferences stored in `settings.json`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct AppSettings {
    pub watched_folders: Vec<PathBuf>,
    pub volume: f32,
    pub playback_speed: f64,
    pub active_eq_preset: String,
    pub eq_bypassed: bool,
    pub shuffle_mode: ShuffleMode,
    pub repeat_mode: RepeatMode,
    pub custom_eq_profiles: Vec<EqProfile>,
    pub theme_mode: ThemeMode,
    /// Strength of the blurred-artwork backdrop behind the window, 0.0 (off) to 1.0.
    pub blur_strength: f64,
    /// Strength of the colored glow around the Now Playing artwork, 0.0 (off) to 1.0.
    pub glow_strength: f64,
    /// How much the artwork glow swells while the pointer hovers the cover, 0.0 (off) to 1.0 (very bright).
    pub glow_hover_strength: f64,
}

/// Default strength of the hover glow boost.
pub const DEFAULT_GLOW_HOVER_STRENGTH: f64 = 0.7;

/// Default strength of the UI backdrop blur.
pub const DEFAULT_BLUR_STRENGTH: f64 = 0.6;
/// Default strength of the artwork glow.
pub const DEFAULT_GLOW_STRENGTH: f64 = 0.6;

impl Default for AppSettings {
    fn default() -> Self {
        Self {
            watched_folders: Vec::new(),
            volume: 1.0,
            playback_speed: 1.0,
            active_eq_preset: "Flat".to_string(),
            eq_bypassed: false,
            shuffle_mode: ShuffleMode::Off,
            repeat_mode: RepeatMode::Off,
            custom_eq_profiles: Vec::new(),
            theme_mode: ThemeMode::Dark,
            blur_strength: DEFAULT_BLUR_STRENGTH,
            glow_strength: DEFAULT_GLOW_STRENGTH,
            glow_hover_strength: DEFAULT_GLOW_HOVER_STRENGTH,
        }
    }
}

/// A persisted track record combining canonical [`Track`] metadata with local file & cache state.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct IndexedTrack {
    pub track: Track,
    pub root_path: PathBuf,
    pub absolute_path: PathBuf,
    pub file_size: u64,
    pub modified_ms: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub artwork_path: Option<PathBuf>,
}

/// Aggregated album view for the Library UI.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AlbumSummary {
    pub album: String,
    pub artist: String,
    pub track_count: usize,
    pub total_duration_secs: u64,
    pub year: Option<u32>,
    pub artwork_path: Option<PathBuf>,
}

/// Aggregated artist view for the Library UI.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ArtistSummary {
    pub artist: String,
    pub album_count: usize,
    pub track_count: usize,
    pub total_duration_secs: u64,
    pub artwork_path: Option<PathBuf>,
}

/// Summarizes indexed tracks into sorted album cards.
pub fn summarize_albums(tracks: &[IndexedTrack]) -> Vec<AlbumSummary> {
    let mut grouped: BTreeMap<(String, String), AlbumSummary> = BTreeMap::new();

    for entry in tracks {
        let album_name = if entry.track.album.trim().is_empty() {
            "Unknown Album"
        } else {
            entry.track.album.trim()
        };
        let artist_name = entry.track.display_album_artist().trim();
        let artist_display = if artist_name.is_empty() {
            "Unknown Artist"
        } else {
            artist_name
        };

        let key = (album_name.to_lowercase(), artist_display.to_lowercase());
        let agg = grouped.entry(key).or_insert_with(|| AlbumSummary {
            album: album_name.to_string(),
            artist: artist_display.to_string(),
            track_count: 0,
            total_duration_secs: 0,
            year: entry.track.year,
            artwork_path: entry.artwork_path.clone(),
        });

        agg.track_count += 1;
        agg.total_duration_secs += entry.track.duration_secs;
        if agg.year.is_none() {
            agg.year = entry.track.year;
        }
        if agg.artwork_path.is_none() && entry.artwork_path.is_some() {
            agg.artwork_path = entry.artwork_path.clone();
        }
    }

    grouped.into_values().collect()
}

/// Summarizes indexed tracks into sorted artist entries.
pub fn summarize_artists(tracks: &[IndexedTrack]) -> Vec<ArtistSummary> {
    struct Accumulator {
        display_name: String,
        albums: HashSet<String>,
        track_count: usize,
        total_duration_secs: u64,
        artwork_path: Option<PathBuf>,
    }

    let mut grouped: BTreeMap<String, Accumulator> = BTreeMap::new();

    for entry in tracks {
        let raw_artist = entry.track.artist.trim();
        let display_artist = if raw_artist.is_empty() {
            "Unknown Artist"
        } else {
            raw_artist
        };
        let key = display_artist.to_lowercase();

        let agg = grouped.entry(key).or_insert_with(|| Accumulator {
            display_name: display_artist.to_string(),
            albums: HashSet::new(),
            track_count: 0,
            total_duration_secs: 0,
            artwork_path: entry.artwork_path.clone(),
        });

        agg.albums.insert(entry.track.album.trim().to_lowercase());
        agg.track_count += 1;
        agg.total_duration_secs += entry.track.duration_secs;
        if agg.artwork_path.is_none() && entry.artwork_path.is_some() {
            agg.artwork_path = entry.artwork_path.clone();
        }
    }

    grouped
        .into_values()
        .map(|a| ArtistSummary {
            artist: a.display_name,
            album_count: a.albums.len(),
            track_count: a.track_count,
            total_duration_secs: a.total_duration_secs,
            artwork_path: a.artwork_path,
        })
        .collect()
}

/// Local SQLite + JSON persistence backend for the music library, virtual playlists, and settings.
pub struct LibraryStore {
    paths: StoragePaths,
    conn: Connection,
    artwork_cache: ArtworkCache,
}

impl LibraryStore {
    pub fn open(paths: StoragePaths) -> Result<Self, LibraryError> {
        fs::create_dir_all(&paths.data_dir).map_err(|source| LibraryError::Io {
            path: Some(paths.data_dir.clone()),
            source,
        })?;
        let artwork_cache = ArtworkCache::new(paths.artwork_dir.clone())?;

        let conn = Connection::open(&paths.db_path)?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        conn.pragma_update(None, "synchronous", "NORMAL")?;
        conn.pragma_update(None, "foreign_keys", "ON")?;

        conn.execute_batch(
            r#"
            CREATE TABLE IF NOT EXISTS watched_folders (
                path TEXT PRIMARY KEY,
                added_at INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS tracks (
                id TEXT PRIMARY KEY,
                root_path TEXT NOT NULL,
                relative_path TEXT NOT NULL,
                absolute_path TEXT NOT NULL UNIQUE,
                title TEXT NOT NULL,
                artist TEXT NOT NULL,
                album TEXT NOT NULL,
                album_artist TEXT,
                track_number INTEGER,
                disc_number INTEGER,
                year INTEGER,
                duration_secs INTEGER NOT NULL,
                format TEXT NOT NULL,
                artwork_hash TEXT,
                file_size INTEGER NOT NULL,
                modified_ms INTEGER NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_tracks_root ON tracks(root_path);
            CREATE INDEX IF NOT EXISTS idx_tracks_artist ON tracks(artist COLLATE NOCASE);
            CREATE INDEX IF NOT EXISTS idx_tracks_album ON tracks(album COLLATE NOCASE);
            CREATE INDEX IF NOT EXISTS idx_tracks_title ON tracks(title COLLATE NOCASE);
            "#,
        )?;

        Ok(Self {
            paths,
            conn,
            artwork_cache,
        })
    }

    pub fn paths(&self) -> &StoragePaths {
        &self.paths
    }

    pub fn artwork_cache(&self) -> &ArtworkCache {
        &self.artwork_cache
    }

    pub fn watched_folders(&self) -> Result<Vec<PathBuf>, LibraryError> {
        let mut stmt = self
            .conn
            .prepare("SELECT path FROM watched_folders ORDER BY added_at ASC, path ASC")?;
        let rows = stmt.query_map([], |row| row.get::<_, String>(0))?;
        let mut folders = Vec::new();
        for row in rows {
            folders.push(PathBuf::from(row?));
        }
        Ok(folders)
    }

    pub fn add_watched_folder(&mut self, folder: &Path) -> Result<PathBuf, LibraryError> {
        let canonical = canonicalize_or_normalize(folder);
        let now_ms = unix_now_ms();
        self.conn.execute(
            "INSERT OR IGNORE INTO watched_folders (path, added_at) VALUES (?1, ?2)",
            params![canonical.to_string_lossy().as_ref(), now_ms],
        )?;

        let mut settings = self.load_settings()?;
        if !settings.watched_folders.iter().any(|p| p == &canonical) {
            settings.watched_folders.push(canonical.clone());
            self.save_settings(&settings)?;
        }
        Ok(canonical)
    }

    pub fn remove_watched_folder(&mut self, folder: &Path) -> Result<usize, LibraryError> {
        let canonical = canonicalize_or_normalize(folder);
        let canonical_str = canonical.to_string_lossy();
        let raw_str = folder.to_string_lossy();

        let tx = self.conn.transaction()?;
        tx.execute(
            "DELETE FROM watched_folders WHERE path = ?1 OR path = ?2",
            params![canonical_str.as_ref(), raw_str.as_ref()],
        )?;
        let removed_tracks = tx.execute(
            "DELETE FROM tracks WHERE root_path = ?1 OR root_path = ?2",
            params![canonical_str.as_ref(), raw_str.as_ref()],
        )?;
        tx.commit()?;

        let mut settings = self.load_settings()?;
        settings
            .watched_folders
            .retain(|p| p != &canonical && p != folder);
        self.save_settings(&settings)?;

        Ok(removed_tracks)
    }

    pub fn all_tracks(&self) -> Result<Vec<IndexedTrack>, LibraryError> {
        let mut stmt = self.conn.prepare(
            "SELECT id, root_path, relative_path, absolute_path, title, artist, album,
                    album_artist, track_number, disc_number, year, duration_secs, format,
                    artwork_hash, file_size, modified_ms
             FROM tracks
             ORDER BY artist COLLATE NOCASE ASC, album COLLATE NOCASE ASC,
                      COALESCE(disc_number, 0) ASC, COALESCE(track_number, 0) ASC,
                      title COLLATE NOCASE ASC",
        )?;

        let rows = stmt.query_map([], |row| row_to_indexed_track(row, &self.artwork_cache))?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    pub fn tracks_for_root(&self, root: &Path) -> Result<Vec<IndexedTrack>, LibraryError> {
        let root_str = root.to_string_lossy();
        let mut stmt = self.conn.prepare(
            "SELECT id, root_path, relative_path, absolute_path, title, artist, album,
                    album_artist, track_number, disc_number, year, duration_secs, format,
                    artwork_hash, file_size, modified_ms
             FROM tracks
             WHERE root_path = ?1",
        )?;

        let rows = stmt.query_map(params![root_str.as_ref()], |row| {
            row_to_indexed_track(row, &self.artwork_cache)
        })?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    pub fn track_by_absolute_path(&self, path: &Path) -> Result<Option<IndexedTrack>, LibraryError> {
        let canonical = canonicalize_or_normalize(path);
        let mut stmt = self.conn.prepare(
            "SELECT id, root_path, relative_path, absolute_path, title, artist, album,
                    album_artist, track_number, disc_number, year, duration_secs, format,
                    artwork_hash, file_size, modified_ms
             FROM tracks
             WHERE absolute_path = ?1 OR absolute_path = ?2
             LIMIT 1",
        )?;

        let found = stmt
            .query_row(
                params![
                    canonical.to_string_lossy().as_ref(),
                    path.to_string_lossy().as_ref()
                ],
                |row| row_to_indexed_track(row, &self.artwork_cache),
            )
            .optional()?;
        Ok(found)
    }

    /// Inserts or updates a batch of tracks inside a single SQLite transaction.
    pub fn upsert_tracks_batch(&mut self, tracks: &[IndexedTrack]) -> Result<(), LibraryError> {
        if tracks.is_empty() {
            return Ok(());
        }

        let tx = self.conn.transaction()?;
        {
            let mut stmt = tx.prepare(
                "INSERT INTO tracks (
                    id, root_path, relative_path, absolute_path, title, artist, album,
                    album_artist, track_number, disc_number, year, duration_secs, format,
                    artwork_hash, file_size, modified_ms
                 ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16)
                 ON CONFLICT(absolute_path) DO UPDATE SET
                    id = excluded.id,
                    root_path = excluded.root_path,
                    relative_path = excluded.relative_path,
                    title = excluded.title,
                    artist = excluded.artist,
                    album = excluded.album,
                    album_artist = excluded.album_artist,
                    track_number = excluded.track_number,
                    disc_number = excluded.disc_number,
                    year = excluded.year,
                    duration_secs = excluded.duration_secs,
                    format = excluded.format,
                    artwork_hash = excluded.artwork_hash,
                    file_size = excluded.file_size,
                    modified_ms = excluded.modified_ms",
            )?;

            for entry in tracks {
                stmt.execute(params![
                    entry.track.id.to_string(),
                    entry.root_path.to_string_lossy().as_ref(),
                    entry.track.relative_path.as_str(),
                    entry.absolute_path.to_string_lossy().as_ref(),
                    entry.track.title.as_str(),
                    entry.track.artist.as_str(),
                    entry.track.album.as_str(),
                    entry.track.album_artist.as_deref(),
                    entry.track.track_number.map(i64::from),
                    entry.track.disc_number.map(i64::from),
                    entry.track.year.map(i64::from),
                    entry.track.duration_secs as i64,
                    format_to_str(entry.track.format),
                    entry.track.artwork_hash.as_deref(),
                    entry.file_size as i64,
                    entry.modified_ms,
                ])?;
            }
        }
        tx.commit()?;
        Ok(())
    }

    pub fn delete_tracks_by_paths(&mut self, paths: &[PathBuf]) -> Result<usize, LibraryError> {
        if paths.is_empty() {
            return Ok(0);
        }
        let tx = self.conn.transaction()?;
        let mut deleted = 0usize;
        {
            let mut stmt = tx.prepare("DELETE FROM tracks WHERE absolute_path = ?1")?;
            for path in paths {
                deleted += stmt.execute(params![path.to_string_lossy().as_ref()])?;
            }
        }
        tx.commit()?;
        Ok(deleted)
    }

    /// Deletes a single file path OR all indexed tracks under a deleted directory prefix.
    pub fn delete_path_or_subtree(&mut self, path: &Path) -> Result<usize, LibraryError> {
        let raw = path.to_string_lossy().to_string();
        let mut prefix = raw.clone();
        if !prefix.ends_with(std::path::MAIN_SEPARATOR) && !prefix.ends_with('/') {
            prefix.push(std::path::MAIN_SEPARATOR);
        }
        let like_pattern = format!("{}%", escape_like(&prefix));

        let deleted = self.conn.execute(
            "DELETE FROM tracks WHERE absolute_path = ?1 OR absolute_path LIKE ?2 ESCAPE '\\'",
            params![raw, like_pattern],
        )?;
        Ok(deleted)
    }

    /// Loads virtual playlists from `playlists.json` (returns empty vec if file doesn't exist yet).
    pub fn load_playlists(&self) -> Result<Vec<Playlist>, LibraryError> {
        if !self.paths.playlists_path.is_file() {
            return Ok(Vec::new());
        }
        let text = fs::read_to_string(&self.paths.playlists_path).map_err(|source| {
            LibraryError::Io {
                path: Some(self.paths.playlists_path.clone()),
                source,
            }
        })?;
        let playlists = serde_json::from_str(&text)?;
        Ok(playlists)
    }

    /// Atomically persists virtual playlists to `playlists.json`.
    pub fn save_playlists(&self, playlists: &[Playlist]) -> Result<(), LibraryError> {
        write_json_atomic(&self.paths.playlists_path, playlists)
    }

    /// Loads user settings from `settings.json` (falls back to defaults if absent).
    pub fn load_settings(&self) -> Result<AppSettings, LibraryError> {
        if !self.paths.settings_path.is_file() {
            return Ok(AppSettings::default());
        }
        let text = fs::read_to_string(&self.paths.settings_path).map_err(|source| {
            LibraryError::Io {
                path: Some(self.paths.settings_path.clone()),
                source,
            }
        })?;
        let settings = serde_json::from_str(&text)?;
        Ok(settings)
    }

    /// Atomically persists user settings to `settings.json`.
    pub fn save_settings(&self, settings: &AppSettings) -> Result<(), LibraryError> {
        write_json_atomic(&self.paths.settings_path, settings)
    }
}

pub(crate) fn canonicalize_or_normalize(path: &Path) -> PathBuf {
    fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf())
}

fn row_to_indexed_track(
    row: &rusqlite::Row<'_>,
    artwork_cache: &ArtworkCache,
) -> rusqlite::Result<IndexedTrack> {
    let id_str: String = row.get(0)?;
    let id = Uuid::parse_str(&id_str).unwrap_or_else(|_| Uuid::new_v4());
    let root_path = PathBuf::from(row.get::<_, String>(1)?);
    let relative_path: String = row.get(2)?;
    let absolute_path = PathBuf::from(row.get::<_, String>(3)?);
    let title: String = row.get(4)?;
    let artist: String = row.get(5)?;
    let album: String = row.get(6)?;
    let album_artist: Option<String> = row.get(7)?;
    let track_number: Option<i64> = row.get(8)?;
    let disc_number: Option<i64> = row.get(9)?;
    let year: Option<i64> = row.get(10)?;
    let duration_secs = row.get::<_, i64>(11)?.max(0) as u64;
    let format_str: String = row.get(12)?;
    let format = AudioFormat::from_extension(&format_str).unwrap_or(AudioFormat::Mp3);
    let artwork_hash: Option<String> = row.get(13)?;
    let file_size = row.get::<_, i64>(14)?.max(0) as u64;
    let modified_ms: i64 = row.get(15)?;

    let artwork_path = artwork_hash
        .as_deref()
        .and_then(|hash| artwork_cache.resolve(hash));

    Ok(IndexedTrack {
        track: Track {
            id,
            relative_path,
            title,
            artist,
            album,
            duration_secs,
            format,
            album_artist,
            track_number: track_number.and_then(|v| u32::try_from(v).ok()),
            disc_number: disc_number.and_then(|v| u32::try_from(v).ok()),
            year: year.and_then(|v| u32::try_from(v).ok()),
            artwork_hash,
        },
        root_path,
        absolute_path,
        file_size,
        modified_ms,
        artwork_path,
    })
}

fn format_to_str(format: AudioFormat) -> &'static str {
    match format {
        AudioFormat::Mp3 => "mp3",
        AudioFormat::Flac => "flac",
        AudioFormat::Wav => "wav",
        AudioFormat::Ogg => "ogg",
        AudioFormat::Aac => "aac",
        AudioFormat::Opus => "opus",
    }
}

fn write_json_atomic<T: Serialize + ?Sized>(path: &Path, value: &T) -> Result<(), LibraryError> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|source| LibraryError::Io {
            path: Some(parent.to_path_buf()),
            source,
        })?;
    }
    let json = serde_json::to_string_pretty(value)?;
    let file_name = path
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("state.json");
    let tmp_path = path.with_file_name(format!(".{file_name}.{}.tmp", std::process::id()));
    fs::write(&tmp_path, json).map_err(|source| LibraryError::Io {
        path: Some(tmp_path.clone()),
        source,
    })?;
    fs::rename(&tmp_path, path).map_err(|source| {
        let _ = fs::remove_file(&tmp_path);
        LibraryError::Io {
            path: Some(path.to_path_buf()),
            source,
        }
    })?;
    Ok(())
}

fn escape_like(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for ch in input.chars() {
        match ch {
            '\\' | '%' | '_' => {
                out.push('\\');
                out.push(ch);
            }
            _ => out.push(ch),
        }
    }
    out
}

fn unix_now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}
