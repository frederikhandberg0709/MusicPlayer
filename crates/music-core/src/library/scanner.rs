use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::thread;
use std::time::UNIX_EPOCH;

use uuid::Uuid;
use walkdir::WalkDir;

use crate::library::metadata::{
    extract_track_metadata, fallback_metadata_from_path, is_dataless_cloud_file, ArtworkCache,
    ExtractedMetadata,
};
use crate::library::storage::{canonicalize_or_normalize, IndexedTrack, LibraryStore};
use crate::library::LibraryError;
use crate::track::{AudioFormat, Track, TrackFingerprint};

const SCAN_BATCH_SIZE: usize = 24;
const MAX_SCAN_WORKERS: usize = 8;

/// Sentinel modification timestamp stored for cloud-only (dataless) placeholders so they are
/// automatically re-indexed with full tags & artwork as soon as they finish downloading locally.
const DATALESS_MODIFIED_SENTINEL: i64 = -1;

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

/// Live progress snapshot reported while scanning a folder.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct ScanProgress {
    pub processed: usize,
    pub total: usize,
}

/// Outcome of a cancellable incremental scan.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct ScanOutcome {
    pub stats: ScanStats,
    pub cancelled: bool,
}

struct ScanCandidate {
    abs_path: PathBuf,
    file_size: u64,
    modified_ms: i64,
    dataless: bool,
    existing_id: Option<Uuid>,
}

struct PreparedTrack {
    abs_path: PathBuf,
    file_size: u64,
    modified_ms: i64,
    existing_id: Option<Uuid>,
    meta: ExtractedMetadata,
    artwork_hash: Option<String>,
    artwork_path: Option<PathBuf>,
}

/// Incrementally scans a single watched folder recursively, skipping unchanged files
/// (matching size + modification timestamp) and removing entries deleted on disk.
pub fn scan_folder_incremental(
    root: &Path,
    store: &mut LibraryStore,
) -> Result<ScanStats, LibraryError> {
    let outcome =
        scan_folder_incremental_with_progress(root, store, &|| false, &mut |_, _, _| {})?;
    Ok(outcome.stats)
}

/// Incrementally scans a single watched folder in parallel batches, persisting each batch to
/// SQLite immediately and invoking `on_progress(store, progress, batch_mutated_db)` so the UI can
/// stream tracks live and cooperative cancellation can interrupt cleanly between batches.
pub fn scan_folder_incremental_with_progress<F>(
    root: &Path,
    store: &mut LibraryStore,
    should_cancel: &(dyn Fn() -> bool + Sync),
    on_progress: &mut F,
) -> Result<ScanOutcome, LibraryError>
where
    F: FnMut(&LibraryStore, ScanProgress, bool),
{
    let canonical_root = canonicalize_or_normalize(root);
    let existing_list = store.tracks_for_root(&canonical_root)?;

    let mut existing_by_path: HashMap<PathBuf, IndexedTrack> = existing_list
        .into_iter()
        .map(|entry| (entry.absolute_path.clone(), entry))
        .collect();

    let mut stats = ScanStats::default();
    let mut seen_paths: HashSet<PathBuf> = HashSet::new();
    let mut candidates_to_index: Vec<ScanCandidate> = Vec::new();

    if canonical_root.is_dir() {
        for entry in WalkDir::new(&canonical_root)
            .follow_links(false)
            .into_iter()
            .filter_map(Result::ok)
        {
            if should_cancel() {
                return Ok(ScanOutcome {
                    stats,
                    cancelled: true,
                });
            }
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

            let Ok((file_size, modified_ms, dataless)) = file_stamp_info(&abs_path) else {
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
                candidates_to_index.push(ScanCandidate {
                    abs_path,
                    file_size,
                    modified_ms,
                    dataless,
                    existing_id: Some(prev.track.id),
                });
            } else {
                candidates_to_index.push(ScanCandidate {
                    abs_path,
                    file_size,
                    modified_ms,
                    dataless,
                    existing_id: None,
                });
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

    let mut removed_any = false;
    if !removed_paths.is_empty() {
        stats.removed = store.delete_tracks_by_paths(&removed_paths)?;
        removed_any = stats.removed > 0;
    }

    let total_files = stats.scanned_files;
    let mut processed_files = stats.unchanged + stats.failed;
    on_progress(
        store,
        ScanProgress {
            processed: processed_files,
            total: total_files,
        },
        removed_any,
    );

    if candidates_to_index.is_empty() {
        return Ok(ScanOutcome {
            stats,
            cancelled: false,
        });
    }

    let artwork_cache = store.artwork_cache().clone();
    let max_workers = thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(4)
        .clamp(1, MAX_SCAN_WORKERS);

    let mut cancelled = false;

    for chunk in candidates_to_index.chunks(SCAN_BATCH_SIZE) {
        if should_cancel() {
            cancelled = true;
            break;
        }

        let results = extract_chunk_parallel(chunk, &artwork_cache, max_workers, should_cancel);
        let mut batch_to_upsert = Vec::with_capacity(chunk.len());

        for result in results {
            match result {
                Some(Ok(prepared)) => {
                    let is_update = prepared.existing_id.is_some();
                    let indexed = finalize_indexed_track(
                        &canonical_root,
                        prepared,
                        &mut removed_ids_by_fp,
                    );
                    if is_update {
                        stats.updated += 1;
                    } else {
                        stats.added += 1;
                    }
                    processed_files += 1;
                    batch_to_upsert.push(indexed);
                }
                Some(Err(_)) => {
                    stats.failed += 1;
                    processed_files += 1;
                }
                None => {
                    // Skipped due to mid-chunk cancellation.
                    cancelled = true;
                }
            }
        }

        let mutated = !batch_to_upsert.is_empty();
        if mutated {
            store.upsert_tracks_batch(&batch_to_upsert)?;
        }

        on_progress(
            store,
            ScanProgress {
                processed: processed_files.min(total_files),
                total: total_files,
            },
            mutated,
        );

        if cancelled || should_cancel() {
            cancelled = true;
            break;
        }
    }

    Ok(ScanOutcome { stats, cancelled })
}

fn extract_chunk_parallel(
    chunk: &[ScanCandidate],
    artwork_cache: &ArtworkCache,
    max_workers: usize,
    should_cancel: &(dyn Fn() -> bool + Sync),
) -> Vec<Option<Result<PreparedTrack, LibraryError>>> {
    let worker_count = max_workers.min(chunk.len()).max(1);
    if worker_count <= 1 {
        let mut out = Vec::with_capacity(chunk.len());
        for cand in chunk {
            if should_cancel() {
                out.push(None);
                continue;
            }
            out.push(Some(prepare_candidate(cand, artwork_cache)));
        }
        return out;
    }

    let next_idx = AtomicUsize::new(0);
    let mut slots: Vec<Option<Result<PreparedTrack, LibraryError>>> =
        (0..chunk.len()).map(|_| None).collect();

    let per_worker_results: Vec<Vec<(usize, Result<PreparedTrack, LibraryError>)>> =
        thread::scope(|scope| {
            let mut handles = Vec::with_capacity(worker_count);
            for _ in 0..worker_count {
                let next_idx_ref = &next_idx;
                handles.push(scope.spawn(move || {
                    let mut local = Vec::new();
                    loop {
                        if should_cancel() {
                            break;
                        }
                        let idx = next_idx_ref.fetch_add(1, Ordering::AcqRel);
                        if idx >= chunk.len() {
                            break;
                        }
                        let res = prepare_candidate(&chunk[idx], artwork_cache);
                        local.push((idx, res));
                    }
                    local
                }));
            }
            handles
                .into_iter()
                .map(|h| h.join().unwrap_or_default())
                .collect()
        });

    for worker_vec in per_worker_results {
        for (idx, res) in worker_vec {
            slots[idx] = Some(res);
        }
    }

    slots
}

fn prepare_candidate(
    cand: &ScanCandidate,
    artwork_cache: &ArtworkCache,
) -> Result<PreparedTrack, LibraryError> {
    let meta = if cand.dataless {
        fallback_metadata_from_path(&cand.abs_path)?
    } else {
        extract_track_metadata(&cand.abs_path)?
    };

    let (artwork_hash, artwork_path) = match meta.artwork {
        Some(ref art) => match artwork_cache.store_thumbnail(&art.data) {
            Ok(cached) => (Some(cached.hash), Some(cached.path)),
            Err(_) => (None, None),
        },
        None => (None, None),
    };

    Ok(PreparedTrack {
        abs_path: cand.abs_path.clone(),
        file_size: cand.file_size,
        modified_ms: cand.modified_ms,
        existing_id: cand.existing_id,
        meta,
        artwork_hash,
        artwork_path,
    })
}

fn finalize_indexed_track(
    root: &Path,
    prepared: PreparedTrack,
    reclaimed_ids: &mut HashMap<TrackFingerprint, Uuid>,
) -> IndexedTrack {
    let relative_path = normalize_relative_path(root, &prepared.abs_path);
    let fp = TrackFingerprint::new(
        &prepared.meta.title,
        &prepared.meta.artist,
        prepared.meta.duration_secs,
    );
    let id = prepared
        .existing_id
        .or_else(|| reclaimed_ids.remove(&fp))
        .unwrap_or_else(Uuid::new_v4);

    let track = Track {
        id,
        relative_path,
        title: prepared.meta.title,
        artist: prepared.meta.artist,
        album: prepared.meta.album,
        duration_secs: prepared.meta.duration_secs,
        format: prepared.meta.format,
        album_artist: prepared.meta.album_artist,
        track_number: prepared.meta.track_number,
        disc_number: prepared.meta.disc_number,
        year: prepared.meta.year,
        artwork_hash: prepared.artwork_hash,
    };

    IndexedTrack {
        track,
        root_path: root.to_path_buf(),
        absolute_path: prepared.abs_path,
        file_size: prepared.file_size,
        modified_ms: prepared.modified_ms,
        artwork_path: prepared.artwork_path,
    }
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
    let (file_size, modified_ms, dataless) = file_stamp_info(&abs_path)?;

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
    let prepared = prepare_candidate(
        &ScanCandidate {
            abs_path,
            file_size,
            modified_ms,
            dataless,
            existing_id: existing.map(|e| e.track.id),
        },
        &artwork_cache,
    )?;
    let indexed = finalize_indexed_track(&canonical_root, prepared, reclaimed_ids);

    store.upsert_tracks_batch(std::slice::from_ref(&indexed))?;
    Ok(Some(indexed))
}

pub(crate) fn normalize_relative_path(root: &Path, abs_path: &Path) -> String {
    let rel = abs_path.strip_prefix(root).unwrap_or(abs_path);
    rel.components()
        .map(|c| c.as_os_str().to_string_lossy())
        .collect::<Vec<_>>()
        .join("/")
}

fn file_stamp_info(path: &Path) -> Result<(u64, i64, bool), LibraryError> {
    let meta = fs::metadata(path).map_err(|source| LibraryError::Io {
        path: Some(path.to_path_buf()),
        source,
    })?;
    let dataless = is_dataless_cloud_file(&meta);
    let modified_ms = if dataless {
        DATALESS_MODIFIED_SENTINEL
    } else {
        meta.modified()
            .ok()
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0)
    };
    Ok((meta.len(), modified_ms, dataless))
}
