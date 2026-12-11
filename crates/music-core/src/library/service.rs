use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{mpsc, Arc, Mutex, RwLock};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use notify::{Event, RecommendedWatcher, RecursiveMode, Watcher};
use uuid::Uuid;
use walkdir::WalkDir;

use crate::library::scanner::{
    index_single_file, scan_folder_incremental_with_progress, ScanProgress, ScanStats,
};
use crate::library::storage::{
    canonicalize_or_normalize, summarize_albums, summarize_artists, AlbumSummary, AppSettings,
    ArtistSummary, IndexedTrack, LibraryStore, StoragePaths,
};
use crate::eq::{EqProfile, EqProfileBank};
use crate::library::LibraryError;
use crate::playlist::Playlist;
use crate::track::{AudioFormat, TrackFingerprint};

const WATCH_DEBOUNCE_MS: u64 = 150;
const WATCH_MAX_DELAY_MS: u64 = 600;
const LIVE_PUBLISH_INTERVAL_MS: u64 = 200;

/// Immutable UI-facing snapshot of the indexed library catalog.
#[derive(Debug, Clone)]
pub struct LibrarySnapshot {
    pub revision: u64,
    pub scanning: bool,
    pub scan_processed: usize,
    pub scan_total: usize,
    pub watched_folders: Vec<PathBuf>,
    pub tracks: Vec<IndexedTrack>,
    pub albums: Vec<AlbumSummary>,
    pub artists: Vec<ArtistSummary>,
    pub last_stats: Option<ScanStats>,
    pub last_error: Option<String>,
}

enum LibraryCommand {
    AddFolder {
        path: PathBuf,
        reply: Option<mpsc::Sender<Result<ScanStats, LibraryError>>>,
    },
    RemoveFolder {
        path: PathBuf,
        reply: Option<mpsc::Sender<Result<usize, LibraryError>>>,
    },
    RescanAll {
        reply: Option<mpsc::Sender<Result<ScanStats, LibraryError>>>,
    },
    SaveSettings {
        settings: AppSettings,
        reply: Option<mpsc::Sender<Result<(), LibraryError>>>,
    },
    SavePlaylists {
        playlists: Vec<Playlist>,
        reply: Option<mpsc::Sender<Result<(), LibraryError>>>,
    },
    MutatePlaylists {
        op: Box<dyn FnOnce(&mut Vec<Playlist>, &[IndexedTrack]) -> bool + Send>,
        reply: mpsc::Sender<Result<bool, LibraryError>>,
    },
    FsPaths(Vec<PathBuf>),
    Shutdown,
}

/// Off-UI-thread library service managing SQLite + JSON persistence, incremental scanning,
/// album art thumbnail caching, virtual playlists, and live recursive directory watching.
pub struct LibraryService {
    cmd_tx: mpsc::Sender<LibraryCommand>,
    revision: Arc<AtomicU64>,
    playlists_revision: Arc<AtomicU64>,
    scanning: Arc<AtomicBool>,
    scan_processed: Arc<AtomicUsize>,
    scan_total: Arc<AtomicUsize>,
    interrupt_epoch: Arc<AtomicU64>,
    shutdown: Arc<AtomicBool>,
    snapshot: Arc<RwLock<LibrarySnapshot>>,
    settings: Arc<RwLock<AppSettings>>,
    playlists: Arc<RwLock<Vec<Playlist>>>,
    worker: Option<JoinHandle<()>>,
}

impl LibraryService {
    /// Opens local persistence immediately (without blocking on a full scan) and starts
    /// background recursive watching + incremental reconciliation for all persisted folders.
    pub fn open(paths: StoragePaths) -> Result<Self, LibraryError> {
        let store = LibraryStore::open(paths)?;
        let watched_folders = store.watched_folders()?;
        let tracks = store.all_tracks()?;
        let playlists = store.load_playlists()?;
        let settings = store.load_settings()?;

        let albums = summarize_albums(&tracks);
        let artists = summarize_artists(&tracks);

        let initial_snapshot = LibrarySnapshot {
            revision: 1,
            scanning: !watched_folders.is_empty(),
            scan_processed: 0,
            scan_total: 0,
            watched_folders: watched_folders.clone(),
            tracks,
            albums,
            artists,
            last_stats: None,
            last_error: None,
        };

        let revision = Arc::new(AtomicU64::new(1));
        let playlists_revision = Arc::new(AtomicU64::new(1));
        let scanning = Arc::new(AtomicBool::new(!watched_folders.is_empty()));
        let scan_processed = Arc::new(AtomicUsize::new(0));
        let scan_total = Arc::new(AtomicUsize::new(0));
        let interrupt_epoch = Arc::new(AtomicU64::new(0));
        let shutdown = Arc::new(AtomicBool::new(false));
        let snapshot = Arc::new(RwLock::new(initial_snapshot));
        let settings_lock = Arc::new(RwLock::new(settings));
        let playlists_lock = Arc::new(RwLock::new(playlists));

        let (cmd_tx, cmd_rx) = mpsc::channel();
        let watch_tx = cmd_tx.clone();

        let worker_rev = Arc::clone(&revision);
        let worker_pl_rev = Arc::clone(&playlists_revision);
        let worker_scan = Arc::clone(&scanning);
        let worker_scan_processed = Arc::clone(&scan_processed);
        let worker_scan_total = Arc::clone(&scan_total);
        let worker_interrupt = Arc::clone(&interrupt_epoch);
        let worker_shutdown = Arc::clone(&shutdown);
        let worker_snap = Arc::clone(&snapshot);
        let worker_settings = Arc::clone(&settings_lock);
        let worker_playlists = Arc::clone(&playlists_lock);

        let worker = thread::Builder::new()
            .name("music-library-worker".into())
            .spawn(move || {
                let mut runner = LibraryWorker::new(
                    store,
                    watch_tx,
                    worker_rev,
                    worker_pl_rev,
                    worker_scan,
                    worker_scan_processed,
                    worker_scan_total,
                    worker_interrupt,
                    worker_shutdown,
                    worker_snap,
                    worker_settings,
                    worker_playlists,
                );
                runner.watch_existing_folders();
                // Trigger an off-thread incremental reconciliation scan on startup so
                // offline edits/moves/deletes are detected without blocking UI startup.
                if !watched_folders.is_empty() {
                    let _ = runner.run_rescan_all(true);
                } else {
                    runner.set_scanning(false);
                }
                runner.run(cmd_rx);
            })
            .expect("spawn library worker thread");

        Ok(Self {
            cmd_tx,
            revision,
            playlists_revision,
            scanning,
            scan_processed,
            scan_total,
            interrupt_epoch,
            shutdown,
            snapshot,
            settings: settings_lock,
            playlists: playlists_lock,
            worker: Some(worker),
        })
    }

    pub fn revision(&self) -> u64 {
        self.revision.load(Ordering::Acquire)
    }

    pub fn playlists_revision(&self) -> u64 {
        self.playlists_revision.load(Ordering::Acquire)
    }

    pub fn is_scanning(&self) -> bool {
        self.scanning.load(Ordering::Acquire)
    }

    /// Returns lock-free `(processed_files, total_files)` progress for the active scan.
    pub fn scan_progress(&self) -> (usize, usize) {
        (
            self.scan_processed.load(Ordering::Acquire),
            self.scan_total.load(Ordering::Acquire),
        )
    }

    pub fn snapshot(&self) -> LibrarySnapshot {
        self.snapshot
            .read()
            .expect("library snapshot lock")
            .clone()
    }

    pub fn settings(&self) -> AppSettings {
        self.settings
            .read()
            .expect("settings lock")
            .clone()
    }

    pub fn playlists(&self) -> Vec<Playlist> {
        self.playlists
            .read()
            .expect("playlists lock")
            .clone()
    }

    /// Registers a folder, starts watching it, and queues an asynchronous background scan.
    pub fn add_folder_async(&self, path: PathBuf) -> Result<(), LibraryError> {
        self.interrupt_epoch.fetch_add(1, Ordering::AcqRel);
        self.cmd_tx
            .send(LibraryCommand::AddFolder { path, reply: None })
            .map_err(|_| LibraryError::ServiceStopped)
    }

    /// Registers a folder, starts watching it, and waits for the initial scan to finish (great for tests).
    pub fn add_folder_blocking(&self, path: PathBuf) -> Result<ScanStats, LibraryError> {
        self.interrupt_epoch.fetch_add(1, Ordering::AcqRel);
        let (tx, rx) = mpsc::channel();
        self.cmd_tx
            .send(LibraryCommand::AddFolder {
                path,
                reply: Some(tx),
            })
            .map_err(|_| LibraryError::ServiceStopped)?;
        rx.recv().map_err(|_| LibraryError::ServiceStopped)?
    }

    /// Removes a watched folder and its indexed tracks asynchronously.
    pub fn remove_folder_async(&self, path: PathBuf) -> Result<(), LibraryError> {
        self.interrupt_epoch.fetch_add(1, Ordering::AcqRel);
        self.cmd_tx
            .send(LibraryCommand::RemoveFolder { path, reply: None })
            .map_err(|_| LibraryError::ServiceStopped)
    }

    /// Removes a watched folder and waits for completion.
    pub fn remove_folder_blocking(&self, path: PathBuf) -> Result<usize, LibraryError> {
        self.interrupt_epoch.fetch_add(1, Ordering::AcqRel);
        let (tx, rx) = mpsc::channel();
        self.cmd_tx
            .send(LibraryCommand::RemoveFolder {
                path,
                reply: Some(tx),
            })
            .map_err(|_| LibraryError::ServiceStopped)?;
        rx.recv().map_err(|_| LibraryError::ServiceStopped)?
    }

    /// Triggers an asynchronous incremental rescan of all watched folders.
    pub fn rescan_async(&self) -> Result<(), LibraryError> {
        self.interrupt_epoch.fetch_add(1, Ordering::AcqRel);
        self.cmd_tx
            .send(LibraryCommand::RescanAll { reply: None })
            .map_err(|_| LibraryError::ServiceStopped)
    }

    /// Runs an incremental rescan of all watched folders and waits for stats.
    pub fn rescan_blocking(&self) -> Result<ScanStats, LibraryError> {
        self.interrupt_epoch.fetch_add(1, Ordering::AcqRel);
        let (tx, rx) = mpsc::channel();
        self.cmd_tx
            .send(LibraryCommand::RescanAll { reply: Some(tx) })
            .map_err(|_| LibraryError::ServiceStopped)?;
        rx.recv().map_err(|_| LibraryError::ServiceStopped)?
    }

    /// Persists user settings asynchronously to `settings.json`.
    pub fn update_settings_async(&self, settings: AppSettings) -> Result<(), LibraryError> {
        if let Ok(mut guard) = self.settings.write() {
            *guard = settings.clone();
        }
        self.cmd_tx
            .send(LibraryCommand::SaveSettings {
                settings,
                reply: None,
            })
            .map_err(|_| LibraryError::ServiceStopped)
    }

    /// Persists user settings and waits for the atomic JSON write to complete.
    pub fn update_settings_blocking(&self, settings: AppSettings) -> Result<(), LibraryError> {
        if let Ok(mut guard) = self.settings.write() {
            *guard = settings.clone();
        }
        let (tx, rx) = mpsc::channel();
        self.cmd_tx
            .send(LibraryCommand::SaveSettings {
                settings,
                reply: Some(tx),
            })
            .map_err(|_| LibraryError::ServiceStopped)?;
        rx.recv().map_err(|_| LibraryError::ServiceStopped)?
    }

    /// Returns all 7 immutable built-in EQ presets followed by persisted custom EQ profiles.
    pub fn all_eq_profiles(&self) -> Vec<EqProfile> {
        let settings = self.settings();
        EqProfileBank::from_custom(settings.custom_eq_profiles).all_profiles()
    }

    /// Creates and persists a new custom 10-band EQ profile without altering built-in presets.
    pub fn create_custom_eq_profile(
        &self,
        name: &str,
        preamp_db: f32,
        gains_db: [f32; 10],
    ) -> Result<EqProfile, LibraryError> {
        let mut settings = self.settings();
        let mut bank = EqProfileBank::from_custom(settings.custom_eq_profiles);
        let created = bank.create_custom(name, preamp_db, gains_db)?;
        settings.custom_eq_profiles = bank.custom_profiles().to_vec();
        settings.active_eq_preset = created.name.clone();
        self.update_settings_blocking(settings)?;
        Ok(created)
    }

    /// Updates an existing custom 10-band EQ profile and persists it to `settings.json`.
    pub fn update_custom_eq_profile(
        &self,
        name: &str,
        preamp_db: f32,
        gains_db: [f32; 10],
    ) -> Result<EqProfile, LibraryError> {
        let mut settings = self.settings();
        let mut bank = EqProfileBank::from_custom(settings.custom_eq_profiles);
        let updated = bank.update_custom(name, preamp_db, gains_db)?;
        settings.custom_eq_profiles = bank.custom_profiles().to_vec();
        self.update_settings_blocking(settings)?;
        Ok(updated)
    }

    /// Renames an existing custom EQ profile and persists the change to `settings.json`.
    pub fn rename_custom_eq_profile(
        &self,
        old_name: &str,
        new_name: &str,
    ) -> Result<EqProfile, LibraryError> {
        let mut settings = self.settings();
        let mut bank = EqProfileBank::from_custom(settings.custom_eq_profiles);
        let renamed = bank.rename_custom(old_name, new_name)?;
        settings.custom_eq_profiles = bank.custom_profiles().to_vec();
        if settings.active_eq_preset.eq_ignore_ascii_case(old_name.trim()) {
            settings.active_eq_preset = renamed.name.clone();
        }
        self.update_settings_blocking(settings)?;
        Ok(renamed)
    }

    /// Deletes a custom EQ profile and persists the change (falling back to "Flat" if active).
    pub fn delete_custom_eq_profile(&self, name: &str) -> Result<(), LibraryError> {
        let mut settings = self.settings();
        let mut bank = EqProfileBank::from_custom(settings.custom_eq_profiles);
        bank.delete_custom(name)?;
        settings.custom_eq_profiles = bank.custom_profiles().to_vec();
        if settings.active_eq_preset.eq_ignore_ascii_case(name.trim()) {
            settings.active_eq_preset = "Flat".to_string();
        }
        self.update_settings_blocking(settings)?;
        Ok(())
    }

    /// Persists virtual playlists to `playlists.json` and waits for completion.
    pub fn save_playlists_blocking(&self, playlists: Vec<Playlist>) -> Result<(), LibraryError> {
        let (tx, rx) = mpsc::channel();
        self.cmd_tx
            .send(LibraryCommand::SavePlaylists {
                playlists,
                reply: Some(tx),
            })
            .map_err(|_| LibraryError::ServiceStopped)?;
        rx.recv().map_err(|_| LibraryError::ServiceStopped)?
    }

    fn mutate_playlists<F>(&self, op: F) -> Result<bool, LibraryError>
    where
        F: FnOnce(&mut Vec<Playlist>, &[IndexedTrack]) -> bool + Send + 'static,
    {
        let (tx, rx) = mpsc::channel();
        self.cmd_tx
            .send(LibraryCommand::MutatePlaylists {
                op: Box::new(op),
                reply: tx,
            })
            .map_err(|_| LibraryError::ServiceStopped)?;
        rx.recv().map_err(|_| LibraryError::ServiceStopped)?
    }

    /// Creates a new empty virtual playlist and persists it atomically.
    pub fn create_playlist(&self, name: impl Into<String>) -> Result<Playlist, LibraryError> {
        let trimmed = name.into().trim().to_string();
        if trimmed.is_empty() {
            return Err(LibraryError::Storage(
                "playlist name cannot be empty".into(),
            ));
        }
        let playlist = Playlist::new(trimmed);
        let created = playlist.clone();
        self.mutate_playlists(move |playlists, _| {
            playlists.push(playlist);
            true
        })?;
        Ok(created)
    }

    /// Renames an existing virtual playlist.
    pub fn rename_playlist(
        &self,
        playlist_id: Uuid,
        new_name: impl Into<String>,
    ) -> Result<bool, LibraryError> {
        let trimmed = new_name.into().trim().to_string();
        if trimmed.is_empty() {
            return Ok(false);
        }
        self.mutate_playlists(move |playlists, _| {
            if let Some(pl) = playlists.iter_mut().find(|p| p.id == playlist_id) {
                pl.rename(trimmed)
            } else {
                false
            }
        })
    }

    /// Deletes a virtual playlist without touching any audio files on disk.
    pub fn delete_playlist(&self, playlist_id: Uuid) -> Result<bool, LibraryError> {
        self.mutate_playlists(move |playlists, _| {
            let before = playlists.len();
            playlists.retain(|p| p.id != playlist_id);
            playlists.len() != before
        })
    }

    /// Appends a library track reference to a virtual playlist.
    pub fn add_track_to_playlist(
        &self,
        playlist_id: Uuid,
        track_id: Uuid,
    ) -> Result<bool, LibraryError> {
        self.mutate_playlists(move |playlists, tracks| {
            let Some(found) = tracks.iter().find(|t| t.track.id == track_id) else {
                return false;
            };
            let Some(pl) = playlists.iter_mut().find(|p| p.id == playlist_id) else {
                return false;
            };
            pl.add_track(&found.track);
            true
        })
    }

    /// Removes a track reference at `index` from a virtual playlist.
    pub fn remove_track_from_playlist(
        &self,
        playlist_id: Uuid,
        index: usize,
    ) -> Result<bool, LibraryError> {
        self.mutate_playlists(move |playlists, _| {
            playlists
                .iter_mut()
                .find(|p| p.id == playlist_id)
                .and_then(|pl| pl.remove_track(index))
                .is_some()
        })
    }

    /// Reorders a track within a virtual playlist (drag-and-drop).
    pub fn reorder_playlist_track(
        &self,
        playlist_id: Uuid,
        from_index: usize,
        to_index: usize,
    ) -> Result<bool, LibraryError> {
        self.mutate_playlists(move |playlists, _| {
            playlists
                .iter_mut()
                .find(|p| p.id == playlist_id)
                .map(|pl| pl.reorder(from_index, to_index))
                .unwrap_or(false)
        })
    }

    /// Imports an `.m3u` or `.m3u8` file from disk, matching & relinking against the indexed library.
    pub fn import_playlist_m3u8(&self, path: &Path) -> Result<Playlist, LibraryError> {
        let tracks = self.snapshot().tracks;
        let imported = Playlist::import_m3u8_file(path, &tracks).map_err(|source| {
            LibraryError::Io {
                path: Some(path.to_path_buf()),
                source,
            }
        })?;
        let created = imported.clone();
        self.mutate_playlists(move |playlists, _| {
            playlists.push(imported);
            true
        })?;
        Ok(created)
    }

    /// Exports a virtual playlist to a UTF-8 `.m3u8` file compatible with external players.
    pub fn export_playlist_m3u8(
        &self,
        playlist_id: Uuid,
        dest: &Path,
    ) -> Result<(), LibraryError> {
        let playlists = self.playlists();
        let Some(playlist) = playlists.iter().find(|p| p.id == playlist_id) else {
            return Err(LibraryError::Storage("playlist not found".into()));
        };
        let tracks = self.snapshot().tracks;
        playlist
            .export_m3u8_file(dest, &tracks)
            .map_err(|source| LibraryError::Io {
                path: Some(dest.to_path_buf()),
                source,
            })
    }

    /// Looks up a cached artwork path for a given local file path from the live snapshot.
    /// Returns the indexed library entry for `path`, if the file is part of the library.
    pub fn track_for_file(&self, path: &Path) -> Option<IndexedTrack> {
        let canonical = canonicalize_or_normalize(path);
        let guard = self.snapshot.read().ok()?;
        guard
            .tracks
            .iter()
            .find(|t| t.absolute_path == canonical || t.absolute_path == path)
            .cloned()
    }

    pub fn artwork_for_file(&self, path: &Path) -> Option<PathBuf> {
        let canonical = canonicalize_or_normalize(path);
        let guard = self.snapshot.read().ok()?;
        guard
            .tracks
            .iter()
            .find(|t| t.absolute_path == canonical || t.absolute_path == path)
            .and_then(|t| t.artwork_path.clone())
    }
}

impl Drop for LibraryService {
    fn drop(&mut self) {
        self.shutdown.store(true, Ordering::Release);
        self.interrupt_epoch.fetch_add(1, Ordering::AcqRel);
        let _ = self.cmd_tx.send(LibraryCommand::Shutdown);
        if let Some(handle) = self.worker.take() {
            let _ = handle.join();
        }
    }
}

struct LibraryWorker {
    store: LibraryStore,
    watcher: Option<RecommendedWatcher>,
    watched_roots: HashSet<PathBuf>,
    revision: Arc<AtomicU64>,
    playlists_revision: Arc<AtomicU64>,
    scanning: Arc<AtomicBool>,
    scan_processed: Arc<AtomicUsize>,
    scan_total: Arc<AtomicUsize>,
    interrupt_epoch: Arc<AtomicU64>,
    shutdown: Arc<AtomicBool>,
    snapshot: Arc<RwLock<LibrarySnapshot>>,
    settings: Arc<RwLock<AppSettings>>,
    playlists: Arc<RwLock<Vec<Playlist>>>,
    pending_fs_paths: HashSet<PathBuf>,
    first_event_at: Option<Instant>,
    last_event_at: Option<Instant>,
    last_error: Option<String>,
    resume_rescan: bool,
}

impl LibraryWorker {
    #[allow(clippy::too_many_arguments)]
    fn new(
        store: LibraryStore,
        watch_tx: mpsc::Sender<LibraryCommand>,
        revision: Arc<AtomicU64>,
        playlists_revision: Arc<AtomicU64>,
        scanning: Arc<AtomicBool>,
        scan_processed: Arc<AtomicUsize>,
        scan_total: Arc<AtomicUsize>,
        interrupt_epoch: Arc<AtomicU64>,
        shutdown: Arc<AtomicBool>,
        snapshot: Arc<RwLock<LibrarySnapshot>>,
        settings: Arc<RwLock<AppSettings>>,
        playlists: Arc<RwLock<Vec<Playlist>>>,
    ) -> Self {
        // On iOS, `notify::recommended_watcher` falls back to `kqueue`, which opens one
        // file descriptor per watched file and quickly exhausts iOS's 256-FD process limit
        // on music folders. Disable live kqueue watching on iOS (manual Rescan / startup
        // scans handle updates safely).
        #[cfg(target_os = "ios")]
        let watcher: Option<RecommendedWatcher> = {
            let _ = watch_tx;
            None
        };
        #[cfg(not(target_os = "ios"))]
        let watcher = {
            let tx_guard = Arc::new(Mutex::new(watch_tx));
            notify::recommended_watcher(move |res: Result<Event, notify::Error>| {
                if let Ok(event) = res {
                    if !event.paths.is_empty() {
                        if let Ok(tx) = tx_guard.lock() {
                            let _ = tx.send(LibraryCommand::FsPaths(event.paths));
                        }
                    }
                }
            })
            .ok()
        };

        Self {
            store,
            watcher,
            watched_roots: HashSet::new(),
            revision,
            playlists_revision,
            scanning,
            scan_processed,
            scan_total,
            interrupt_epoch,
            shutdown,
            snapshot,
            settings,
            playlists,
            pending_fs_paths: HashSet::new(),
            first_event_at: None,
            last_event_at: None,
            last_error: None,
            resume_rescan: false,
        }
    }

    fn watch_existing_folders(&mut self) {
        if let Ok(folders) = self.store.watched_folders() {
            for folder in folders {
                self.watch_root(&folder);
            }
        }
    }

    fn watch_root(&mut self, root: &Path) {
        let canonical = canonicalize_or_normalize(root);
        if self.watched_roots.contains(&canonical) {
            return;
        }
        if canonical.is_dir() {
            if let Some(watcher) = self.watcher.as_mut() {
                if watcher.watch(&canonical, RecursiveMode::Recursive).is_ok() {
                    self.watched_roots.insert(canonical);
                }
            }
        }
    }

    fn unwatch_root(&mut self, root: &Path) {
        let canonical = canonicalize_or_normalize(root);
        if self.watched_roots.remove(&canonical) {
            if let Some(watcher) = self.watcher.as_mut() {
                let _ = watcher.unwatch(&canonical);
            }
        }
    }

    fn set_scanning(&self, value: bool) {
        self.scanning.store(value, Ordering::Release);
        if let Ok(mut guard) = self.snapshot.write() {
            guard.scanning = value;
        }
    }

    fn set_scan_progress(&self, processed: usize, total: usize) {
        self.scan_processed.store(processed, Ordering::Release);
        self.scan_total.store(total, Ordering::Release);
        if let Ok(mut guard) = self.snapshot.write() {
            guard.scan_processed = processed;
            guard.scan_total = total;
        }
    }

    fn run(&mut self, cmd_rx: mpsc::Receiver<LibraryCommand>) {
        loop {
            if self.shutdown.load(Ordering::Acquire) {
                return;
            }

            if self.resume_rescan {
                match cmd_rx.try_recv() {
                    Ok(cmd) => {
                        if !self.handle_command(cmd) {
                            return;
                        }
                        continue;
                    }
                    Err(mpsc::TryRecvError::Disconnected) => return,
                    Err(mpsc::TryRecvError::Empty) => {
                        self.resume_rescan = false;
                        let has_folders = self
                            .store
                            .watched_folders()
                            .map(|f| !f.is_empty())
                            .unwrap_or(false);
                        if has_folders {
                            let _ = self.run_rescan_all(true);
                        } else {
                            self.set_scan_progress(0, 0);
                            self.set_scanning(false);
                        }
                        continue;
                    }
                }
            }

            let timeout = self.next_debounce_timeout();
            let recv_result = match timeout {
                Some(dur) => cmd_rx.recv_timeout(dur),
                None => cmd_rx.recv().map_err(|_| mpsc::RecvTimeoutError::Disconnected),
            };

            match recv_result {
                Ok(cmd) => {
                    if !self.handle_command(cmd) {
                        return;
                    }
                }
                Err(mpsc::RecvTimeoutError::Timeout) => {
                    self.flush_pending_fs_events();
                }
                Err(mpsc::RecvTimeoutError::Disconnected) => return,
            }

            // Flush immediately if max debounce window has elapsed under continuous FS churn.
            if let Some(first) = self.first_event_at {
                if first.elapsed() >= Duration::from_millis(WATCH_MAX_DELAY_MS) {
                    self.flush_pending_fs_events();
                }
            }
        }
    }

    fn next_debounce_timeout(&self) -> Option<Duration> {
        let last = self.last_event_at?;
        let elapsed = last.elapsed();
        let target = Duration::from_millis(WATCH_DEBOUNCE_MS);
        Some(target.saturating_sub(elapsed))
    }

    fn handle_command(&mut self, cmd: LibraryCommand) -> bool {
        match cmd {
            LibraryCommand::AddFolder { path, reply } => {
                let interruptible = reply.is_none();
                let res = self.handle_add_folder(&path, interruptible);
                if let Some(tx) = reply {
                    let _ = tx.send(res);
                }
            }
            LibraryCommand::RemoveFolder { path, reply } => {
                let res = self.handle_remove_folder(&path);
                if let Some(tx) = reply {
                    let _ = tx.send(res);
                }
            }
            LibraryCommand::RescanAll { reply } => {
                let interruptible = reply.is_none();
                let res = self.run_rescan_all(interruptible);
                if let Some(tx) = reply {
                    let _ = tx.send(res);
                }
            }
            LibraryCommand::SaveSettings { settings, reply } => {
                let res = self.store.save_settings(&settings);
                if res.is_ok() {
                    if let Ok(mut guard) = self.settings.write() {
                        *guard = settings;
                    }
                }
                if let Some(tx) = reply {
                    let _ = tx.send(res);
                }
            }
            LibraryCommand::SavePlaylists { playlists, reply } => {
                let res = self.store.save_playlists(&playlists);
                if res.is_ok() {
                    if let Ok(mut guard) = self.playlists.write() {
                        *guard = playlists;
                    }
                    self.playlists_revision.fetch_add(1, Ordering::AcqRel);
                }
                if let Some(tx) = reply {
                    let _ = tx.send(res);
                }
            }
            LibraryCommand::MutatePlaylists { op, reply } => {
                let res = self.handle_mutate_playlists(op);
                let _ = reply.send(res);
            }
            LibraryCommand::FsPaths(paths) => {
                let now = Instant::now();
                if self.first_event_at.is_none() {
                    self.first_event_at = Some(now);
                }
                self.last_event_at = Some(now);
                for p in paths {
                    self.pending_fs_paths.insert(p);
                }
            }
            LibraryCommand::Shutdown => return false,
        }
        true
    }

    fn handle_add_folder(
        &mut self,
        path: &Path,
        interruptible: bool,
    ) -> Result<ScanStats, LibraryError> {
        if !path.is_dir() {
            let err = LibraryError::Io {
                path: Some(path.to_path_buf()),
                source: std::io::Error::new(
                    std::io::ErrorKind::NotFound,
                    "folder does not exist or is not a directory",
                ),
            };
            self.last_error = Some(err.to_string());
            self.publish_snapshot(None);
            return Err(err);
        }

        self.set_scanning(true);
        self.set_scan_progress(0, 0);
        let canonical = match self.store.add_watched_folder(path) {
            Ok(c) => c,
            Err(err) => {
                self.set_scanning(false);
                self.last_error = Some(err.to_string());
                self.publish_snapshot(None);
                return Err(err);
            }
        };
        self.watch_root(&canonical);
        self.last_error = None;
        // Publish immediately so the UI shows the newly added watched folder right away
        // instead of staying at "Folders (0)" while a large folder is scanned.
        self.publish_snapshot(None);

        let epoch = self.interrupt_epoch.load(Ordering::Acquire);
        let shutdown_ref = Arc::clone(&self.shutdown);
        let interrupt_ref = Arc::clone(&self.interrupt_epoch);
        let should_cancel = move || {
            shutdown_ref.load(Ordering::Acquire)
                || (interruptible && interrupt_ref.load(Ordering::Acquire) != epoch)
        };

        let rev_ref = Arc::clone(&self.revision);
        let scan_ref = Arc::clone(&self.scanning);
        let proc_ref = Arc::clone(&self.scan_processed);
        let total_ref = Arc::clone(&self.scan_total);
        let snap_ref = Arc::clone(&self.snapshot);
        let settings_ref = Arc::clone(&self.settings);
        let last_error = self.last_error.clone();
        let mut last_live_publish: Option<Instant> = None;

        let result = scan_folder_incremental_with_progress(
            &canonical,
            &mut self.store,
            &should_cancel,
            &mut |store, progress: ScanProgress, mutated: bool| {
                proc_ref.store(progress.processed, Ordering::Release);
                total_ref.store(progress.total, Ordering::Release);
                let due = last_live_publish
                    .map(|t| t.elapsed() >= Duration::from_millis(LIVE_PUBLISH_INTERVAL_MS))
                    .unwrap_or(true);
                if mutated && due {
                    last_live_publish = Some(Instant::now());
                    publish_snapshot_from_store(
                        store,
                        &rev_ref,
                        &scan_ref,
                        &proc_ref,
                        &total_ref,
                        &snap_ref,
                        &settings_ref,
                        None,
                        &last_error,
                    );
                }
            },
        );

        match result {
            Ok(outcome) => {
                if outcome.cancelled {
                    if !self.shutdown.load(Ordering::Acquire) {
                        self.resume_rescan = true;
                    }
                    self.publish_snapshot(Some(outcome.stats));
                    return Ok(outcome.stats);
                }
                self.set_scan_progress(0, 0);
                self.set_scanning(false);
                self.last_error = None;
                self.relink_saved_playlists();
                self.publish_snapshot(Some(outcome.stats));
                Ok(outcome.stats)
            }
            Err(err) => {
                self.set_scan_progress(0, 0);
                self.set_scanning(false);
                self.last_error = Some(err.to_string());
                self.publish_snapshot(None);
                Err(err)
            }
        }
    }

    fn handle_remove_folder(&mut self, path: &Path) -> Result<usize, LibraryError> {
        self.unwatch_root(path);
        let removed = self.store.remove_watched_folder(path)?;
        self.last_error = None;
        let remaining_empty = self
            .store
            .watched_folders()
            .map(|f| f.is_empty())
            .unwrap_or(true);
        if remaining_empty {
            self.resume_rescan = false;
            self.set_scan_progress(0, 0);
            self.set_scanning(false);
        }
        self.publish_snapshot(None);
        Ok(removed)
    }

    fn run_rescan_all(&mut self, interruptible: bool) -> Result<ScanStats, LibraryError> {
        let folders = self.store.watched_folders()?;
        if folders.is_empty() {
            self.set_scan_progress(0, 0);
            self.set_scanning(false);
            self.publish_snapshot(Some(ScanStats::default()));
            return Ok(ScanStats::default());
        }

        self.set_scanning(true);
        self.set_scan_progress(0, 0);

        let epoch = self.interrupt_epoch.load(Ordering::Acquire);
        let shutdown_ref = Arc::clone(&self.shutdown);
        let interrupt_ref = Arc::clone(&self.interrupt_epoch);
        let should_cancel = move || {
            shutdown_ref.load(Ordering::Acquire)
                || (interruptible && interrupt_ref.load(Ordering::Acquire) != epoch)
        };

        let rev_ref = Arc::clone(&self.revision);
        let scan_ref = Arc::clone(&self.scanning);
        let proc_ref = Arc::clone(&self.scan_processed);
        let total_ref = Arc::clone(&self.scan_total);
        let snap_ref = Arc::clone(&self.snapshot);
        let settings_ref = Arc::clone(&self.settings);
        let last_error = self.last_error.clone();

        let mut total_stats = ScanStats::default();
        let mut last_live_publish: Option<Instant> = None;

        for folder in folders {
            if should_cancel() {
                if !self.shutdown.load(Ordering::Acquire) {
                    self.resume_rescan = true;
                }
                self.publish_snapshot(Some(total_stats));
                return Ok(total_stats);
            }

            let res = scan_folder_incremental_with_progress(
                &folder,
                &mut self.store,
                &should_cancel,
                &mut |store, progress: ScanProgress, mutated: bool| {
                    proc_ref.store(progress.processed, Ordering::Release);
                    total_ref.store(progress.total, Ordering::Release);
                    let due = last_live_publish
                        .map(|t| t.elapsed() >= Duration::from_millis(LIVE_PUBLISH_INTERVAL_MS))
                        .unwrap_or(true);
                    if mutated && due {
                        last_live_publish = Some(Instant::now());
                        publish_snapshot_from_store(
                            store,
                            &rev_ref,
                            &scan_ref,
                            &proc_ref,
                            &total_ref,
                            &snap_ref,
                            &settings_ref,
                            None,
                            &last_error,
                        );
                    }
                },
            );

            match res {
                Ok(outcome) => {
                    total_stats.merge(outcome.stats);
                    if outcome.cancelled {
                        if !self.shutdown.load(Ordering::Acquire) {
                            self.resume_rescan = true;
                        }
                        self.publish_snapshot(Some(total_stats));
                        return Ok(total_stats);
                    }
                }
                Err(err) => {
                    self.set_scan_progress(0, 0);
                    self.set_scanning(false);
                    self.last_error = Some(err.to_string());
                    self.publish_snapshot(None);
                    return Err(err);
                }
            }
        }

        self.set_scan_progress(0, 0);
        self.set_scanning(false);
        self.last_error = None;
        self.relink_saved_playlists();
        self.publish_snapshot(Some(total_stats));
        Ok(total_stats)
    }

    fn flush_pending_fs_events(&mut self) {
        self.first_event_at = None;
        self.last_event_at = None;
        if self.pending_fs_paths.is_empty() {
            return;
        }

        let dirty: Vec<PathBuf> = self.pending_fs_paths.drain().collect();
        let Ok(roots) = self.store.watched_folders() else {
            return;
        };
        if roots.is_empty() {
            return;
        }

        let mut deleted_paths = Vec::new();
        let mut existing_paths = Vec::new();
        for p in dirty {
            if p.exists() {
                existing_paths.push(canonicalize_or_normalize(&p));
            } else {
                deleted_paths.push(p);
            }
        }

        let mut reclaimed_ids: HashMap<TrackFingerprint, Uuid> = HashMap::new();
        let mut stats = ScanStats::default();

        // First process deleted/moved-from paths so their Track UUIDs can be reclaimed on renames/moves.
        for del_path in deleted_paths {
            let candidates = [del_path.clone(), canonicalize_nonexistent_parent(&del_path)];
            for candidate in candidates {
                if let Ok(Some(prev)) = self.store.track_by_absolute_path(&candidate) {
                    reclaimed_ids.insert(prev.track.fingerprint(), prev.track.id);
                }
                if let Ok(removed) = self.store.delete_path_or_subtree(&candidate) {
                    stats.removed += removed;
                }
            }
        }

        // Next process created/modified/moved-to files and directories.
        for path in existing_paths {
            let Some(owner_root) = find_owning_root(&path, &roots) else {
                continue;
            };

            if path.is_file() {
                if AudioFormat::from_path(&path).is_some() {
                    stats.scanned_files += 1;
                    let existed = self
                        .store
                        .track_by_absolute_path(&path)
                        .ok()
                        .flatten()
                        .is_some();
                    match index_single_file(&owner_root, &path, &mut self.store, &mut reclaimed_ids)
                    {
                        Ok(Some(_)) => {
                            if existed {
                                stats.updated += 1;
                            } else {
                                stats.added += 1;
                            }
                        }
                        Ok(None) => stats.unchanged += 1,
                        Err(_) => stats.failed += 1,
                    }
                }
            } else if path.is_dir() {
                // New or moved directory: walk and index audio files inside it.
                for entry in WalkDir::new(&path)
                    .follow_links(false)
                    .into_iter()
                    .filter_map(Result::ok)
                {
                    if entry.file_type().is_file() && AudioFormat::from_path(entry.path()).is_some()
                    {
                        stats.scanned_files += 1;
                        let file_path = canonicalize_or_normalize(entry.path());
                        let existed = self
                            .store
                            .track_by_absolute_path(&file_path)
                            .ok()
                            .flatten()
                            .is_some();
                        match index_single_file(
                            &owner_root,
                            &file_path,
                            &mut self.store,
                            &mut reclaimed_ids,
                        ) {
                            Ok(Some(_)) => {
                                if existed {
                                    stats.updated += 1;
                                } else {
                                    stats.added += 1;
                                }
                            }
                            Ok(None) => stats.unchanged += 1,
                            Err(_) => stats.failed += 1,
                        }
                    }
                }
            }
        }

        if stats.changed() {
            self.relink_saved_playlists();
            self.publish_snapshot(Some(stats));
        }
    }

    fn handle_mutate_playlists(
        &mut self,
        op: Box<dyn FnOnce(&mut Vec<Playlist>, &[IndexedTrack]) -> bool + Send>,
    ) -> Result<bool, LibraryError> {
        let mut playlists = self.store.load_playlists()?;
        let tracks = self.store.all_tracks()?;
        let changed = op(&mut playlists, &tracks);
        if changed {
            self.store.save_playlists(&playlists)?;
            if let Ok(mut guard) = self.playlists.write() {
                *guard = playlists;
            }
            self.playlists_revision.fetch_add(1, Ordering::AcqRel);
        }
        Ok(changed)
    }

    fn relink_saved_playlists(&mut self) {
        let Ok(tracks) = self.store.all_tracks() else {
            return;
        };
        let Ok(mut playlists) = self.store.load_playlists() else {
            return;
        };
        if playlists.is_empty() {
            return;
        }
        let mut repaired_total = 0usize;
        for playlist in &mut playlists {
            repaired_total += playlist.relink_moved_indexed_tracks(&tracks);
        }
        if repaired_total > 0 {
            let _ = self.store.save_playlists(&playlists);
            if let Ok(mut guard) = self.playlists.write() {
                *guard = playlists;
            }
            self.playlists_revision.fetch_add(1, Ordering::AcqRel);
        }
    }

    fn publish_snapshot(&mut self, last_stats: Option<ScanStats>) {
        publish_snapshot_from_store(
            &self.store,
            &self.revision,
            &self.scanning,
            &self.scan_processed,
            &self.scan_total,
            &self.snapshot,
            &self.settings,
            last_stats,
            &self.last_error,
        );
    }
}

#[allow(clippy::too_many_arguments)]
fn publish_snapshot_from_store(
    store: &LibraryStore,
    revision: &AtomicU64,
    scanning: &AtomicBool,
    scan_processed: &AtomicUsize,
    scan_total: &AtomicUsize,
    snapshot: &RwLock<LibrarySnapshot>,
    settings: &RwLock<AppSettings>,
    last_stats: Option<ScanStats>,
    last_error: &Option<String>,
) {
    let watched_folders = store.watched_folders().unwrap_or_default();
    let tracks = store.all_tracks().unwrap_or_default();
    let albums = summarize_albums(&tracks);
    let artists = summarize_artists(&tracks);
    let next_rev = revision.fetch_add(1, Ordering::AcqRel) + 1;
    let is_scanning = scanning.load(Ordering::Acquire);
    let processed = scan_processed.load(Ordering::Acquire);
    let total = scan_total.load(Ordering::Acquire);

    if let Ok(mut guard) = snapshot.write() {
        *guard = LibrarySnapshot {
            revision: next_rev,
            scanning: is_scanning,
            scan_processed: processed,
            scan_total: total,
            watched_folders,
            tracks,
            albums,
            artists,
            last_stats: last_stats.or(guard.last_stats),
            last_error: last_error.clone(),
        };
    }
    if let Ok(updated_settings) = store.load_settings() {
        if let Ok(mut guard) = settings.write() {
            *guard = updated_settings;
        }
    }
}

fn find_owning_root(path: &Path, roots: &[PathBuf]) -> Option<PathBuf> {
    // Pick the deepest matching watched root if nested folders exist.
    roots
        .iter()
        .filter(|root| path.starts_with(root))
        .max_by_key(|root| root.as_os_str().len())
        .cloned()
}

/// Canonicalizes the nearest existing ancestor of a deleted path so macOS `/var` -> `/private/var`
/// symlink differences still match the canonical `absolute_path` stored in SQLite.
fn canonicalize_nonexistent_parent(path: &Path) -> PathBuf {
    let mut suffix = Vec::new();
    let mut cursor = path;
    while !cursor.exists() {
        if let Some(name) = cursor.file_name() {
            suffix.push(name.to_os_string());
        } else {
            return path.to_path_buf();
        }
        match cursor.parent() {
            Some(parent) => cursor = parent,
            None => return path.to_path_buf(),
        }
    }
    let mut resolved = canonicalize_or_normalize(cursor);
    for part in suffix.into_iter().rev() {
        resolved.push(part);
    }
    resolved
}
