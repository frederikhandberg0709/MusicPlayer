use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

use uuid::Uuid;
use walkdir::WalkDir;

use crate::library::metadata::{extract_track_metadata, ArtworkCache};
use crate::library::storage::{canonicalize_or_normalize, IndexedTrack, LibraryStore};
use crate::library::LibraryError;
use crate::track::{AudioFormat, Track, TrackFingerprint};

/// Summary counters produced by an incremental library scan.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct ScanStats {
    pub scanned_files: usize,
    pub added: usize,
    pub updated: usize,
    pub unchanged: usize,
    pub removed: usize,
    pub failed: usize,
}

impl ScanStats {
    pub fn merge(&mut self, other: ScanStats) {
        self.scanned_files += other.scanned_files;
        self.added += other.added;
        self.updated += other.updated;
        self.unchanged += other.unchanged;
        self.removed += other.removed;
        self.failed += other.failed;
    }

    pub fn changed(&self) -> bool {
        self.added > 0 || self.updated > 0 || self.removed > 0
    }
}

/// Incrementally scans a single watched folder recursively, skipping unchanged files
/// (matching size + modification timestamp) and removing entries deleted on disk.
pub fn scan_folder_incremental(
    root: &Path,
    store: &mut LibraryStore,
) -> Result<ScanStats, LibraryError> {
    let canonical_root = canonicalize_or_normalize(root);
    let existing_list = store.tracks_for_root(&canonical_root)?;

    let mut existing_by_path: HashMap<PathBuf, IndexedTrack> = existing_list
        .into_iter()
        .map(|entry| (entry.absolute_path.clone(), entry))
        .collect();

    let mut stats = ScanStats::default();
    let mut seen_paths: HashSet<PathBuf> = HashSet::new();
    let mut candidates_to_index: Vec<(PathBuf, u64, i64, Option<Uuid>)> = Vec::new();

    if canonical_root.is_dir() {
        for entry in WalkDir::new(&canonical_root)
            .follow_links(false)
            .into_iter()
            .filter_map(Result::ok)
        {
            if !entry.file_type().is_file() {
                continue;
            }
            let path = entry.path();
            if AudioFormat::from_path(path).is_none() {
                continue;
            }

            let abs_path = canonicalize_or_normalize(path);
            seen_paths.insert(abs_path.clone());
            stats.scanned_files += 1;

            let Ok((file_size, modified_ms)) = file_stamp(&abs_path) else {
                stats.failed += 1;
                continue;
            };

            if let Some(prev) = existing_by_path.get(&abs_path) {
                let artwork_still_present = prev
                    .track
                    .artwork_hash
                    .as_deref()
                    .map(|h| store.artwork_cache().resolve(h).is_some())
                    .unwrap_or(true);

                if prev.file_size == file_size
                    && prev.modified_ms == modified_ms
                    && artwork_still_present
                {
                    stats.unchanged += 1;
                    continue;
                }
                candidates_to_index.push((abs_path, file_size, modified_ms, Some(prev.track.id)));
            } else {
                candidates_to_index.push((abs_path, file_size, modified_ms, None));
            }
        }
    }

    // Collect deleted/moved-away paths and preserve their UUIDs by fingerprint in case of rename/move.
    let mut removed_paths = Vec::new();
    let mut removed_ids_by_fp: HashMap<TrackFingerprint, Uuid> = HashMap::new();
    for (old_path, old_entry) in existing_by_path.drain() {
        if !seen_paths.contains(&old_path) {
            removed_ids_by_fp.insert(old_entry.track.fingerprint(), old_entry.track.id);
            removed_paths.push(old_path);
        }
    }

    let artwork_cache = store.artwork_cache().clone();
    let mut to_upsert = Vec::with_capacity(candidates_to_index.len());

    for (abs_path, file_size, modified_ms, existing_id) in candidates_to_index {
        match build_indexed_track(
            &canonical_root,
            &abs_path,
            file_size,
            modified_ms,
            existing_id,
            &mut removed_ids_by_fp,
            &artwork_cache,
        ) {
            Ok(indexed) => {
                if existing_id.is_some() {
                    stats.updated += 1;
                } else {
                    stats.added += 1;
                }
                to_upsert.push(indexed);
            }
            Err(_) => {
                stats.failed += 1;
            }
        }
    }

    if !removed_paths.is_empty() {
        stats.removed = store.delete_tracks_by_paths(&removed_paths)?;
    }
    if !to_upsert.is_empty() {
        store.upsert_tracks_batch(&to_upsert)?;
    }

    Ok(stats)
}

/// Scans every registered watched folder incrementally.
pub fn scan_all_folders(store: &mut LibraryStore) -> Result<ScanStats, LibraryError> {
    let folders = store.watched_folders()?;
    let mut total = ScanStats::default();
    for folder in folders {
        let folder_stats = scan_folder_incremental(&folder, store)?;
        total.merge(folder_stats);
    }
    Ok(total)
}

/// Indexes or updates a single audio file incrementally (used by the directory watcher).
/// Returns `Ok(Some(IndexedTrack))` if the file was added/updated, or `Ok(None)` if unchanged or unsupported.
pub fn index_single_file(
    root: &Path,
    file_path: &Path,
    store: &mut LibraryStore,
    reclaimed_ids: &mut HashMap<TrackFingerprint, Uuid>,
) -> Result<Option<IndexedTrack>, LibraryError> {
    if AudioFormat::from_path(file_path).is_none() || !file_path.is_file() {
        return Ok(None);
    }

    let canonical_root = canonicalize_or_normalize(root);
    let abs_path = canonicalize_or_normalize(file_path);
    let (file_size, modified_ms) = file_stamp(&abs_path)?;

    let existing = store.track_by_absolute_path(&abs_path)?;
    if let Some(ref prev) = existing {
        let artwork_ok = prev
            .track
            .artwork_hash
            .as_deref()
            .map(|h| store.artwork_cache().resolve(h).is_some())
            .unwrap_or(true);
        if prev.file_size == file_size && prev.modified_ms == modified_ms && artwork_ok {
            return Ok(None);
        }
    }

    let artwork_cache = store.artwork_cache().clone();
    let indexed = build_indexed_track(
        &canonical_root,
        &abs_path,
        file_size,
        modified_ms,
        existing.map(|e| e.track.id),
        reclaimed_ids,
        &artwork_cache,
    )?;

    store.upsert_tracks_batch(std::slice::from_ref(&indexed))?;
    Ok(Some(indexed))
}

fn build_indexed_track(
    root: &Path,
    abs_path: &Path,
    file_size: u64,
    modified_ms: i64,
    existing_id: Option<Uuid>,
    reclaimed_ids: &mut HashMap<TrackFingerprint, Uuid>,
    artwork_cache: &ArtworkCache,
) -> Result<IndexedTrack, LibraryError> {
    let meta = extract_track_metadata(abs_path)?;
    let relative_path = normalize_relative_path(root, abs_path);

    let (artwork_hash, artwork_path) = match meta.artwork {
        Some(ref art) => match artwork_cache.store_thumbnail(&art.data) {
            Ok(cached) => (Some(cached.hash), Some(cached.path)),
            Err(_) => (None, None),
        },
        None => (None, None),
    };

    let fp = TrackFingerprint::new(&meta.title, &meta.artist, meta.duration_secs);
    let id = existing_id
        .or_else(|| reclaimed_ids.remove(&fp))
        .unwrap_or_else(Uuid::new_v4);

    let track = Track {
        id,
        relative_path,
        title: meta.title,
        artist: meta.artist,
        album: meta.album,
        duration_secs: meta.duration_secs,
        format: meta.format,
        album_artist: meta.album_artist,
        track_number: meta.track_number,
        disc_number: meta.disc_number,
        year: meta.year,
        artwork_hash,
    };

    Ok(IndexedTrack {
        track,
        root_path: root.to_path_buf(),
        absolute_path: abs_path.to_path_buf(),
        file_size,
        modified_ms,
        artwork_path,
    })
}

pub(crate) fn normalize_relative_path(root: &Path, abs_path: &Path) -> String {
    let rel = abs_path.strip_prefix(root).unwrap_or(abs_path);
    rel.components()
        .map(|c| c.as_os_str().to_string_lossy())
        .collect::<Vec<_>>()
        .join("/")
}

pub(crate) fn file_stamp(path: &Path) -> Result<(u64, i64), LibraryError> {
    let meta = fs::metadata(path).map_err(|source| LibraryError::Io {
        path: Some(path.to_path_buf()),
        source,
    })?;
    let modified_ms = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    Ok((meta.len(), modified_ms))
}
