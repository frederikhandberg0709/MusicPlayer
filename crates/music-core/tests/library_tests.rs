use std::fs;
use std::io::Cursor;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

use image::{ImageBuffer, ImageFormat, Rgb};
use lofty::config::WriteOptions;
use lofty::file::{AudioFile, TaggedFileExt};
use lofty::picture::{MimeType, Picture, PictureType};
use lofty::probe::Probe;
use lofty::tag::items::Timestamp;
use lofty::tag::Accessor;
use tempfile::TempDir;

use music_core::library::{
    extract_track_metadata, fallback_title_from_path, scan_all_folders,
    scan_folder_incremental_with_progress, summarize_albums, summarize_artists, AppSettings,
    ArtworkCache, LibraryService, LibraryStore, StoragePaths, ARTWORK_LARGE_SIZE,
    ARTWORK_THUMBNAIL_SIZE,
};
use music_core::{AudioFormat, EqProfile, Playlist, RepeatMode, ShuffleMode, ThemeMode};

fn fixture_path(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests")
        .join("fixtures")
        .join(name)
}

#[test]
fn large_artwork_shares_the_thumbnail_hash_and_keeps_detail() {
    let dir = TempDir::new().expect("tempdir");
    let cache = ArtworkCache::new(dir.path().join("artwork")).expect("artwork cache");
    let cover = generate_test_png(2000, 1600, [200, 40, 90]);

    let thumb = cache.store_thumbnail(&cover).expect("thumbnail");
    assert!(cache.resolve_large(&thumb.hash).is_none(), "large copy is generated lazily");

    let large = cache.store_large(&cover).expect("large copy");
    assert_eq!(large.hash, thumb.hash);
    assert_eq!(cache.resolve_large(&thumb.hash).as_deref(), Some(large.path.as_path()));

    let large_img = image::open(&large.path).expect("open large copy");
    assert_eq!(large_img.width(), ARTWORK_LARGE_SIZE);
    assert_eq!(large_img.height(), ARTWORK_LARGE_SIZE * 1600 / 2000);

    // Covers already smaller than the limit are never upscaled.
    let small = generate_test_png(500, 500, [10, 120, 220]);
    let small_large = cache.store_large(&small).expect("small large copy");
    assert_eq!(image::open(&small_large.path).expect("open").width(), 500);
}

fn generate_test_png(width: u32, height: u32, color: [u8; 3]) -> Vec<u8> {
    let img: ImageBuffer<Rgb<u8>, Vec<u8>> =
        ImageBuffer::from_fn(width, height, |_, _| Rgb(color));
    let mut bytes = Cursor::new(Vec::new());
    img.write_to(&mut bytes, ImageFormat::Png)
        .expect("encode test png");
    bytes.into_inner()
}

fn embed_tags_and_cover(
    path: &Path,
    title: &str,
    artist: &str,
    album: &str,
    year: u16,
    track_no: u32,
    cover_png: Option<&[u8]>,
) {
    let mut tagged = Probe::open(path)
        .expect("open audio")
        .guess_file_type()
        .expect("guess file type")
        .read()
        .expect("read tags");

    let tag = tagged
        .primary_tag_mut()
        .expect("fixture should have primary tag");
    tag.set_title(title.to_string());
    tag.set_artist(artist.to_string());
    tag.set_album(album.to_string());
    tag.set_track(track_no);
    tag.set_date(Timestamp {
        year,
        month: None,
        day: None,
        hour: None,
        minute: None,
        second: None,
    });
    if let Some(png_bytes) = cover_png {
        tag.remove_picture_type(PictureType::CoverFront);
        tag.push_picture(Picture::unchecked(png_bytes.to_vec())
            .pic_type(PictureType::CoverFront)
            .mime_type(MimeType::Png)
            .build());
    }
    tagged
        .save_to_path(path, WriteOptions::default())
        .expect("save updated tags");
}

fn wait_until<F>(timeout: Duration, mut predicate: F) -> bool
where
    F: FnMut() -> bool,
{
    let deadline = Instant::now() + timeout;
    while Instant::now() < deadline {
        if predicate() {
            return true;
        }
        thread::sleep(Duration::from_millis(40));
    }
    predicate()
}

#[test]
fn extracts_id3_vorbis_mp4_metadata_and_untagged_fallbacks() {
    let tmp = TempDir::new().expect("temp dir");

    // Untagged WAV with numbered filename fallback.
    let wav_path = tmp.path().join("04 - Midnight Jam.wav");
    fs::copy(fixture_path("tone.wav"), &wav_path).expect("copy wav");

    let wav_meta = extract_track_metadata(&wav_path).expect("extract wav metadata");
    assert_eq!(wav_meta.title, "Midnight Jam");
    assert_eq!(wav_meta.track_number, Some(4));
    assert_eq!(wav_meta.artist, "Unknown Artist");
    assert_eq!(wav_meta.album, "Unknown Album");
    assert_eq!(wav_meta.format, AudioFormat::Wav);
    assert!(wav_meta.duration_secs >= 1);

    // Tagged ID3 (MP3), Vorbis (FLAC/OGG/OPUS), and MP4 (M4A).
    let tagged_cases = [
        ("tone_cbr.mp3", AudioFormat::Mp3, "Test Tone CBR MP3"),
        ("tone.flac", AudioFormat::Flac, "Test Tone FLAC"),
        ("tone.ogg", AudioFormat::Ogg, "Test Tone OGG"),
        ("tone.m4a", AudioFormat::Aac, "Test Tone AAC"),
        ("tone.opus", AudioFormat::Opus, "Test Tone OPUS"),
    ];
    for (file, expected_fmt, expected_title) in tagged_cases {
        let meta = extract_track_metadata(&fixture_path(file))
            .unwrap_or_else(|e| panic!("extract {file}: {e}"));
        assert_eq!(meta.format, expected_fmt, "format for {file}");
        assert_eq!(meta.title, expected_title, "title for {file}");
        assert_eq!(meta.artist, "Signal Lab", "artist for {file}");
        assert_eq!(meta.album, "Fixtures", "album for {file}");
        assert!(meta.duration_secs >= 1, "duration for {file}");
    }

    // Filename fallback parser edge cases.
    assert_eq!(
        fallback_title_from_path(Path::new("01. Intro.flac")),
        (Some(1), "Intro".to_string())
    );
    assert_eq!(
        fallback_title_from_path(Path::new("2026_session.wav")),
        (None, "2026_session".to_string())
    );
}

#[test]
fn multi_folder_incremental_indexing_artwork_dedup_and_storage_round_trip() {
    let storage_dir = TempDir::new().expect("storage dir");
    let folder_a = TempDir::new().expect("folder a");
    let folder_b = TempDir::new().expect("folder b");

    // Populate folder_a with nested album tracks sharing an embedded 512x512 cover art PNG.
    let album_dir = folder_a.path().join("Artist One").join("Neon Nights");
    fs::create_dir_all(&album_dir).expect("create nested dir");

    let track1 = album_dir.join("01-opening.flac");
    let track2 = album_dir.join("02-finale.mp3");
    fs::copy(fixture_path("tone.flac"), &track1).expect("copy flac");
    fs::copy(fixture_path("tone_cbr.mp3"), &track2).expect("copy mp3");

    let cover_png = generate_test_png(512, 512, [40, 140, 220]);
    embed_tags_and_cover(&track1, "Opening", "Artist One", "Neon Nights", 2024, 1, Some(&cover_png));
    embed_tags_and_cover(&track2, "Finale", "Artist One", "Neon Nights", 2024, 2, Some(&cover_png));

    // Populate folder_b with an M4A and an untagged WAV (plus a non-audio text file to ignore).
    let track3 = folder_b.path().join("solo.m4a");
    let track4 = folder_b.path().join("07 - Field Tape.wav");
    fs::copy(fixture_path("tone.m4a"), &track3).expect("copy m4a");
    fs::copy(fixture_path("tone.wav"), &track4).expect("copy wav");
    fs::write(folder_b.path().join("notes.txt"), "not audio").expect("write txt");

    let paths = StoragePaths::in_dir(storage_dir.path());
    let mut store = LibraryStore::open(paths.clone()).expect("open store");
    store.add_watched_folder(folder_a.path()).expect("add folder a");
    store.add_watched_folder(folder_b.path()).expect("add folder b");

    // First scan indexes all 4 audio files and ignores notes.txt.
    let first_stats = scan_all_folders(&mut store).expect("first scan");
    assert_eq!(first_stats.scanned_files, 4);
    assert_eq!(first_stats.added, 4);
    assert_eq!(first_stats.unchanged, 0);
    assert_eq!(first_stats.removed, 0);

    // Second scan skips every unchanged file without re-indexing.
    let second_stats = scan_all_folders(&mut store).expect("second scan");
    assert_eq!(second_stats.scanned_files, 4);
    assert_eq!(second_stats.added, 0);
    assert_eq!(second_stats.updated, 0);
    assert_eq!(second_stats.unchanged, 4);

    // Verify artwork thumbnail caching + deduplication + resize <= 256px.
    let tracks = store.all_tracks().expect("load tracks");
    assert_eq!(tracks.len(), 4);

    let opening = tracks.iter().find(|t| t.track.title == "Opening").expect("Opening");
    let finale = tracks.iter().find(|t| t.track.title == "Finale").expect("Finale");
    assert!(opening.track.artwork_hash.is_some());
    assert_eq!(opening.track.artwork_hash, finale.track.artwork_hash);
    assert_eq!(opening.artwork_path, finale.artwork_path);

    let thumb_path = opening.artwork_path.as_ref().expect("thumbnail path");
    assert!(thumb_path.is_file());
    let thumb_img = image::open(thumb_path).expect("open cached thumbnail");
    assert!(thumb_img.width() <= ARTWORK_THUMBNAIL_SIZE);
    assert!(thumb_img.height() <= ARTWORK_THUMBNAIL_SIZE);

    let cached_art_files: Vec<_> = fs::read_dir(&paths.artwork_dir)
        .expect("read artwork dir")
        .filter_map(Result::ok)
        .collect();
    assert_eq!(cached_art_files.len(), 1, "identical cover art should be deduplicated to one file");

    // Verify Album & Artist summaries.
    let albums = summarize_albums(&tracks);
    let artists = summarize_artists(&tracks);
    assert_eq!(albums.len(), 3); // Fixtures, Neon Nights, Unknown Album
    assert_eq!(artists.len(), 3); // Artist One, Signal Lab, Unknown Artist
    let neon = albums.iter().find(|a| a.album == "Neon Nights").expect("Neon Nights album");
    assert_eq!(neon.track_count, 2);
    assert_eq!(neon.year, Some(2024));
    assert!(neon.artwork_path.is_some());

    // Round-trip settings.json and playlists.json + reopen SQLite store fresh.
    let mut playlist = Playlist::new("Roadtrip");
    playlist.add_track(&opening.track);
    playlist.add_track(&finale.track);
    store.save_playlists(&[playlist.clone()]).expect("save playlists");

    let custom_eq = EqProfile::from_ten_band_gains("Late Night", -1.5, [2.0; 10], false);
    let settings = AppSettings {
        watched_folders: store.watched_folders().expect("watched folders"),
        volume: 0.65,
        playback_speed: 1.25,
        active_eq_preset: "Rock".to_string(),
        eq_bypassed: false,
        shuffle_mode: ShuffleMode::Smart,
        repeat_mode: RepeatMode::All,
        custom_eq_profiles: vec![custom_eq],
        theme_mode: ThemeMode::OledBlack,
        blur_strength: 0.35,
        glow_strength: 0.8,
        glow_hover_strength: 0.9,
    };
    store.save_settings(&settings).expect("save settings");
    drop(store);

    // Reopen cleanly from disk (simulating app restart).
    let reopened = LibraryStore::open(paths).expect("reopen store");
    assert_eq!(reopened.watched_folders().expect("folders").len(), 2);
    assert_eq!(reopened.all_tracks().expect("tracks").len(), 4);
    assert_eq!(reopened.load_playlists().expect("playlists"), vec![playlist]);
    assert_eq!(reopened.load_settings().expect("settings"), settings);
}

#[test]
fn directory_watcher_reflects_adds_edits_moves_and_deletes_automatically() {
    let storage_dir = TempDir::new().expect("storage dir");
    let folder_a = TempDir::new().expect("folder a");
    let folder_b = TempDir::new().expect("folder b");

    let paths = StoragePaths::in_dir(storage_dir.path());
    let service = LibraryService::open(paths.clone()).expect("open service");

    service
        .add_folder_blocking(folder_a.path().to_path_buf())
        .expect("watch folder a");
    service
        .add_folder_blocking(folder_b.path().to_path_buf())
        .expect("watch folder b");
    assert_eq!(service.snapshot().tracks.len(), 0);

    // 1. Add a file into a new subdirectory inside folder_a.
    let sub_dir = folder_a.path().join("incoming");
    fs::create_dir_all(&sub_dir).expect("create incoming dir");
    let added_path = sub_dir.join("watch_test.flac");
    fs::copy(fixture_path("tone.flac"), &added_path).expect("copy flac");

    assert!(
        wait_until(Duration::from_secs(5), || {
            service
                .snapshot()
                .tracks
                .iter()
                .any(|t| t.track.title == "Test Tone FLAC")
        }),
        "watcher did not detect newly added FLAC file"
    );

    let initial_entry = service
        .snapshot()
        .tracks
        .into_iter()
        .find(|t| t.track.title == "Test Tone FLAC")
        .expect("added track");
    let original_id = initial_entry.track.id;

    // Save a virtual playlist referencing the track so we verify relinking on move.
    let mut pl = Playlist::new("Watched Playlist");
    pl.add_track(&initial_entry.track);
    service
        .save_playlists_blocking(vec![pl])
        .expect("save playlist");

    // 2. Edit the file's title tag on disk (bump content/mtime) and wait for watcher update.
    thread::sleep(Duration::from_millis(50));
    embed_tags_and_cover(
        &added_path,
        "Edited Title FLAC",
        "Signal Lab",
        "Updated Album",
        2025,
        3,
        None,
    );

    assert!(
        wait_until(Duration::from_secs(5), || {
            service
                .snapshot()
                .tracks
                .iter()
                .any(|t| t.track.title == "Edited Title FLAC" && t.track.album == "Updated Album")
        }),
        "watcher did not detect on-disk tag modification"
    );

    // Update playlist entry to match the edited fingerprint before testing move relinking.
    let edited_entry = service
        .snapshot()
        .tracks
        .into_iter()
        .find(|t| t.track.title == "Edited Title FLAC")
        .expect("edited track");
    assert_eq!(edited_entry.track.id, original_id);

    let mut pl_updated = Playlist::new("Watched Playlist");
    pl_updated.add_track(&edited_entry.track);
    service
        .save_playlists_blocking(vec![pl_updated])
        .expect("save updated playlist");

    // 3. Move the file across watched folders (folder_a -> folder_b/archive/relocated.flac).
    let archive_dir = folder_b.path().join("archive");
    fs::create_dir_all(&archive_dir).expect("create archive dir");
    let moved_path = archive_dir.join("relocated.flac");
    fs::rename(&added_path, &moved_path).expect("move flac across watched folders");

    assert!(
        wait_until(Duration::from_secs(5), || {
            let snap = service.snapshot();
            snap.tracks.len() == 1
                && snap.tracks[0].track.relative_path == "archive/relocated.flac"
        }),
        "watcher did not reflect moved file (current tracks: {:?})",
        service
            .snapshot()
            .tracks
            .iter()
            .map(|t| &t.track.relative_path)
            .collect::<Vec<_>>()
    );

    // Verify playlist reference was automatically relinked to the moved relative path.
    let playlists = service.playlists();
    assert_eq!(playlists[0].tracks[0].relative_path, "archive/relocated.flac");

    // 4. Delete the moved file and verify watcher removes it cleanly.
    fs::remove_file(&moved_path).expect("delete flac");
    assert!(
        wait_until(Duration::from_secs(5), || service.snapshot().tracks.is_empty()),
        "watcher did not remove deleted file"
    );

    drop(service);

    // Verify clean persistence after shutdown.
    let store = LibraryStore::open(paths).expect("reopen store");
    assert!(store.all_tracks().expect("tracks").is_empty());
}

#[test]
fn service_persists_across_restarts_without_rescanning_unchanged_files() {
    let storage_dir = TempDir::new().expect("storage dir");
    let music_dir = TempDir::new().expect("music dir");

    fs::copy(fixture_path("tone.flac"), music_dir.path().join("a.flac")).expect("copy a");
    fs::copy(fixture_path("tone_cbr.mp3"), music_dir.path().join("b.mp3")).expect("copy b");
    fs::copy(fixture_path("tone.opus"), music_dir.path().join("c.opus")).expect("copy c");

    let paths = StoragePaths::in_dir(storage_dir.path());

    // First session: add folder and index 3 files.
    {
        let service = LibraryService::open(paths.clone()).expect("first session");
        let stats = service
            .add_folder_blocking(music_dir.path().to_path_buf())
            .expect("initial scan");
        assert_eq!(stats.added, 3);
        assert_eq!(stats.unchanged, 0);
        assert_eq!(service.snapshot().tracks.len(), 3);
    }

    // Second session (restart): tracks load immediately from SQLite and reconciliation skips all 3 unchanged files.
    let restarted = LibraryService::open(paths).expect("restarted session");
    assert_eq!(
        restarted.snapshot().tracks.len(),
        3,
        "persisted tracks should be immediately available on restart"
    );

    assert!(
        wait_until(Duration::from_secs(5), || !restarted.is_scanning()),
        "startup background reconciliation should finish promptly"
    );

    let snap = restarted.snapshot();
    let stats = snap.last_stats.expect("reconciliation stats");
    assert_eq!(stats.scanned_files, 3);
    assert_eq!(stats.unchanged, 3);
    assert_eq!(stats.added, 0);
    assert_eq!(stats.updated, 0);
    assert_eq!(stats.removed, 0);
}

#[test]
fn batched_scan_persists_progress_and_resumes_cleanly_after_cancel() {
    let storage_dir = TempDir::new().expect("storage dir");
    let music_dir = TempDir::new().expect("music dir");

    // Create 60 audio files (> 2 batches of 24) so cancelling after the first batch leaves work to resume.
    for i in 0..60 {
        let dest = music_dir.path().join(format!("track_{i:03}.flac"));
        fs::copy(fixture_path("tone.flac"), &dest).expect("copy flac");
    }

    let paths = StoragePaths::in_dir(storage_dir.path());
    let mut store = LibraryStore::open(paths).expect("open store");
    let canonical = store
        .add_watched_folder(music_dir.path())
        .expect("add folder");

    let cancel = Arc::new(AtomicBool::new(false));
    let cancel_for_cb = Arc::clone(&cancel);
    let mut saw_partial_batch = false;

    let first_outcome = scan_folder_incremental_with_progress(
        &canonical,
        &mut store,
        &|| cancel.load(Ordering::Acquire),
        &mut |store_ref, progress, mutated| {
            if mutated && progress.processed > 0 && progress.processed < progress.total {
                let saved = store_ref.all_tracks().expect("partial tracks").len();
                assert!(saved > 0, "first batch should already be persisted to SQLite");
                saw_partial_batch = true;
                cancel_for_cb.store(true, Ordering::Release);
            }
        },
    )
    .expect("first partial scan");

    assert!(saw_partial_batch, "expected at least one partial progress callback");
    assert!(first_outcome.cancelled, "scan should report cancellation");
    let saved_after_cancel = store.all_tracks().expect("saved partial").len();
    assert!(
        saved_after_cancel > 0 && saved_after_cancel < 60,
        "expected partial tracks persisted, got {saved_after_cancel}"
    );

    // Resuming the scan should skip already-saved tracks as unchanged and finish the rest.
    let resume_outcome = scan_folder_incremental_with_progress(
        &canonical,
        &mut store,
        &|| false,
        &mut |_, _, _| {},
    )
    .expect("resumed scan");

    assert!(!resume_outcome.cancelled);
    assert_eq!(resume_outcome.stats.unchanged, saved_after_cancel);
    assert_eq!(resume_outcome.stats.added, 60 - saved_after_cancel);
    assert_eq!(store.all_tracks().expect("all tracks").len(), 60);
}

#[test]
fn add_folder_publishes_watched_folder_and_remove_interrupts_active_scan() {
    let storage_dir = TempDir::new().expect("storage dir");
    let music_dir = TempDir::new().expect("music dir");

    for i in 0..40 {
        let dest = music_dir.path().join(format!("song_{i:03}.flac"));
        fs::copy(fixture_path("tone.flac"), &dest).expect("copy flac");
    }

    let paths = StoragePaths::in_dir(storage_dir.path());
    let service = LibraryService::open(paths).expect("open service");

    service
        .add_folder_async(music_dir.path().to_path_buf())
        .expect("queue add folder");

    // Watched folder should appear in the snapshot immediately without waiting for scan completion.
    assert!(
        wait_until(Duration::from_secs(3), || {
            service.snapshot().watched_folders.len() == 1
        }),
        "watched folder should be published promptly"
    );

    // Removing the folder while scanning (or immediately after) should complete cleanly and clear state.
    service
        .remove_folder_async(music_dir.path().to_path_buf())
        .expect("queue remove folder");

    assert!(
        wait_until(Duration::from_secs(5), || {
            let snap = service.snapshot();
            snap.watched_folders.is_empty() && snap.tracks.is_empty() && !service.is_scanning()
        }),
        "remove_folder_async should cancel scan and clear watched folder and tracks"
    );
}
