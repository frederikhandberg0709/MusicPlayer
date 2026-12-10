use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::thread;
use std::time::{Duration, Instant};

use lofty::config::WriteOptions;
use lofty::file::{AudioFile, TaggedFileExt};
use lofty::probe::Probe;
use lofty::tag::Accessor;
use tempfile::TempDir;

use music_core::{
    search_library, AudioFormat, IndexedTrack, LibraryService, PlaybackQueue, Playlist,
    RepeatMode, SearchFilter, SearchIndex, ShuffleMode, StoragePaths, Track,
};

fn fixture_path(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests")
        .join("fixtures")
        .join(name)
}

fn tag_audio(path: &Path, title: &str, artist: &str, album: &str) {
    let mut tagged = Probe::open(path)
        .expect("open fixture")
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
    tagged
        .save_to_path(path, WriteOptions::default())
        .expect("save tags");
}

fn wait_until<F>(timeout: Duration, mut predicate: F) -> bool
where
    F: FnMut() -> bool,
{
    let start = Instant::now();
    while start.elapsed() < timeout {
        if predicate() {
            return true;
        }
        thread::sleep(Duration::from_millis(40));
    }
    predicate()
}

/// Exit criterion:
/// "Moving a track between watched folders repairs saved playlist references without duplicating audio files."
#[test]
fn moving_track_between_watched_folders_repairs_playlist_without_duplicating_files() {
    let storage_dir = TempDir::new().expect("storage dir");
    let folder_a = TempDir::new().expect("folder a");
    let folder_b = TempDir::new().expect("folder b");

    let inbox_dir = folder_a.path().join("inbox");
    fs::create_dir_all(&inbox_dir).expect("create inbox dir");
    let orig_file = inbox_dir.join("daydream.flac");
    fs::copy(fixture_path("tone.flac"), &orig_file).expect("copy flac");
    tag_audio(&orig_file, "Daydream", "Tycho", "Dive");

    let service = LibraryService::open(StoragePaths::in_dir(storage_dir.path()))
        .expect("open library service");
    service
        .add_folder_blocking(folder_a.path().to_path_buf())
        .expect("add folder a");
    service
        .add_folder_blocking(folder_b.path().to_path_buf())
        .expect("add folder b");

    let initial_tracks = service.snapshot().tracks;
    assert_eq!(initial_tracks.len(), 1);
    let track_id = initial_tracks[0].track.id;

    // Create a virtual playlist referencing the track in folder A.
    let pl = service.create_playlist("Chill").expect("create playlist");
    assert!(service
        .add_track_to_playlist(pl.id, track_id)
        .expect("add track"));
    let before_pl = service.playlists();
    assert_eq!(before_pl[0].tracks[0].relative_path, "inbox/daydream.flac");
    let rev_before = service.playlists_revision();

    // Verify no audio files were copied into the storage/playlists directory.
    let audio_in_storage = fs::read_dir(storage_dir.path())
        .expect("read storage dir")
        .filter_map(Result::ok)
        .filter(|e| AudioFormat::from_path(e.path()).is_some())
        .count();
    assert_eq!(audio_in_storage, 0, "virtual playlist must never duplicate audio files");

    // Move the audio file from watched folder A to watched folder B under a different relative path.
    let dest_dir = folder_b.path().join("ambient").join("tycho");
    fs::create_dir_all(&dest_dir).expect("create dest dir");
    let moved_file = dest_dir.join("01-daydream-renamed.flac");
    fs::rename(&orig_file, &moved_file).expect("move track across watched folders");

    // Wait for automatic watcher OR trigger incremental rescan fallback if OS watcher coalesces slowly.
    let relinked_by_watcher = wait_until(Duration::from_secs(4), || {
        service.playlists().first().and_then(|p| p.tracks.first()).map(|r| r.relative_path.as_str())
            == Some("ambient/tycho/01-daydream-renamed.flac")
    });
    if !relinked_by_watcher {
        service.rescan_blocking().expect("rescan");
    }

    let after_playlists = service.playlists();
    assert_eq!(after_playlists.len(), 1);
    assert_eq!(
        after_playlists[0].tracks[0].relative_path,
        "ambient/tycho/01-daydream-renamed.flac"
    );
    assert!(service.playlists_revision() > rev_before);

    // Ensure the track resolves cleanly to the new location in folder B and original no longer exists.
    let snap = service.snapshot();
    assert_eq!(snap.tracks.len(), 1);
    assert!(!orig_file.exists());
    assert!(moved_file.exists());
    let resolved = after_playlists[0].resolve_tracks(&snap.tracks);
    let resolved_track = resolved[0].expect("relinked track should resolve");
    assert_eq!(
        fs::canonicalize(&resolved_track.absolute_path).unwrap(),
        fs::canonicalize(&moved_file).unwrap()
    );
}

/// Exit criterion:
/// "M3U8 export/import round-trips cleanly with external players."
#[test]
fn m3u8_export_and_import_round_trip_with_external_player_formats() {
    let storage_dir = TempDir::new().expect("storage dir");
    let music_dir = TempDir::new().expect("music dir");
    let export_dir = TempDir::new().expect("export dir");

    let rock_dir = music_dir.path().join("rock");
    fs::create_dir_all(&rock_dir).expect("create rock dir");

    let file1 = rock_dir.join("01 Intro.flac");
    let file2 = rock_dir.join("02 Finale.mp3");
    fs::copy(fixture_path("tone.flac"), &file1).expect("copy flac");
    fs::copy(fixture_path("tone_cbr.mp3"), &file2).expect("copy mp3");
    tag_audio(&file1, "Intro", "The xx", "xx");
    tag_audio(&file2, "Finale", "Madeon", "Adventure");

    let service = LibraryService::open(StoragePaths::in_dir(storage_dir.path()))
        .expect("open service");
    service
        .add_folder_blocking(music_dir.path().to_path_buf())
        .expect("scan music dir");

    let tracks = service.snapshot().tracks;
    assert_eq!(tracks.len(), 2);

    // Build playlist, reorder, rename, export to a separate directory (external player scenario).
    let pl = service.create_playlist("Initial").expect("create");
    assert!(service.rename_playlist(pl.id, "Roadtrip Mix").expect("rename"));
    assert!(service.add_track_to_playlist(pl.id, tracks[0].track.id).expect("add 0"));
    assert!(service.add_track_to_playlist(pl.id, tracks[1].track.id).expect("add 1"));
    assert!(service.reorder_playlist_track(pl.id, 1, 0).expect("reorder"));

    let exported_path = export_dir.path().join("Roadtrip Mix.m3u8");
    service
        .export_playlist_m3u8(pl.id, &exported_path)
        .expect("export m3u8");

    let raw_m3u8 = fs::read_to_string(&exported_path).expect("read exported m3u8");
    assert!(raw_m3u8.starts_with("#EXTM3U\n"));
    assert!(raw_m3u8.contains("#PLAYLIST:Roadtrip Mix\n"));
    assert!(raw_m3u8.contains("#EXTINF:"));
    // Exported from outside music_dir should contain canonical paths usable directly by VLC/mpv.
    assert!(raw_m3u8.contains("01 Intro.flac"));
    assert!(raw_m3u8.contains("02 Finale.mp3"));

    // Re-import the exported file and confirm exact order & metadata resolution.
    let imported = service
        .import_playlist_m3u8(&exported_path)
        .expect("import exported m3u8");
    assert_eq!(imported.name, "Roadtrip Mix");
    assert_eq!(imported.tracks.len(), 2);
    let resolved = imported.resolve_tracks(&tracks);
    assert_eq!(resolved[0].unwrap().track.id, tracks[1].track.id);
    assert_eq!(resolved[1].unwrap().track.id, tracks[0].track.id);

    // Also import an external-player-authored M3U8 with UTF-8 BOM, CRLF, and file:// URLs.
    let canonical_f1 = fs::canonicalize(&file1).unwrap();
    let vlc_url = format!(
        "file://{}",
        canonical_f1.to_string_lossy().replace(' ', "%20")
    );
    let external_m3u = format!(
        "\u{FEFF}#EXTM3U\r\n#PLAYLIST:VLC Export\r\n#EXTINF:1,The xx - Intro\r\n{vlc_url}\r\n"
    );
    let vlc_path = export_dir.path().join("vlc.m3u8");
    fs::write(&vlc_path, external_m3u).expect("write vlc m3u8");

    let vlc_imported = service
        .import_playlist_m3u8(&vlc_path)
        .expect("import vlc m3u8");
    assert_eq!(vlc_imported.name, "VLC Export");
    assert_eq!(vlc_imported.tracks.len(), 1);
    assert_eq!(vlc_imported.tracks[0].relative_path, "rock/01 Intro.flac");

    // Delete playlist leaves audio files untouched.
    assert!(service.delete_playlist(pl.id).expect("delete playlist"));
    assert!(file1.exists() && file2.exists());
}

/// Exit criterion:
/// "Search filters a 10,000-track library in under 50 ms on desktop."
#[test]
fn search_filters_ten_thousand_tracks_under_50ms() {
    let formats = [
        AudioFormat::Flac,
        AudioFormat::Mp3,
        AudioFormat::Wav,
        AudioFormat::Ogg,
        AudioFormat::Aac,
        AudioFormat::Opus,
    ];
    let genres = ["Ambient", "Electronic", "Acoustic", "Post-Rock", "Jazz", "Synthwave"];

    let mut tracks = Vec::with_capacity(10_000);
    let mut indexed = Vec::with_capacity(10_000);
    for i in 0..10_000usize {
        let fmt = formats[i % formats.len()];
        let artist = if i % 250 == 0 {
            "Daft Punk".to_string()
        } else {
            format!("Artist {:03}", i % 400)
        };
        let album = format!("{} Sessions Vol {}", genres[i % genres.len()], i % 120);
        let title = if i % 500 == 0 {
            format!("Around the World Mix #{i}")
        } else {
            format!("Track {:05} Horizon", i)
        };
        let duration = 90 + ((i as u64 * 17) % 420);
        let rel = format!("lib/{}/{:05}.bin", i % 50, i);
        let track = Track::new(rel.clone(), title, artist, album, duration, fmt);
        indexed.push(IndexedTrack {
            track: track.clone(),
            root_path: PathBuf::from("/music"),
            absolute_path: PathBuf::from(format!("/music/{rel}")),
            file_size: 4096,
            modified_ms: 0,
            artwork_path: None,
        });
        tracks.push(track);
    }

    let playlists: Vec<Playlist> = (0..50)
        .map(|i| Playlist::new(if i == 7 { "Daft Classics".into() } else { format!("Mix {i}") }))
        .collect();

    let filter = SearchFilter {
        lossless_only: true,
        min_duration_secs: Some(180),
        max_duration_secs: Some(360),
    };

    // 1. Prebuilt SearchIndex (used by live Search tab on every keystroke)
    let index = SearchIndex::build(1, &indexed);
    let start_indexed = Instant::now();
    let indexed_results = index.search("daft", &indexed, &playlists, &filter);
    let elapsed_indexed = start_indexed.elapsed();

    assert!(
        elapsed_indexed < Duration::from_millis(50),
        "SearchIndex took {:?} on 10,000 tracks (budget: < 50 ms)",
        elapsed_indexed
    );
    assert!(!indexed_results.song_indices.is_empty());
    assert_eq!(indexed_results.artists.len(), 1);
    assert_eq!(indexed_results.artists[0].artist, "Daft Punk");
    assert_eq!(indexed_results.playlists.len(), 1);
    assert!(indexed_results.song_indices.iter().all(|&i| {
        let t = &indexed[i].track;
        t.format.is_lossless() && t.duration_secs >= 180 && t.duration_secs <= 360
    }));

    // 2. Cold standalone search_library (no prebuilt index)
    let start_cold = Instant::now();
    let cold_results = search_library("daft", &tracks, &playlists, &filter);
    let elapsed_cold = start_cold.elapsed();

    assert!(
        elapsed_cold < Duration::from_millis(50),
        "Cold search_library took {:?} on 10,000 tracks (budget: < 50 ms)",
        elapsed_cold
    );
    assert_eq!(cold_results.songs.len(), indexed_results.song_indices.len());
    assert_eq!(cold_results.artists, vec!["Daft Punk"]);
    assert_eq!(cold_results.playlists.len(), 1);
}

/// Exit criterion:
/// "Queue priority, Smart Shuffle, and true random shuffle pass both headless tests and interactive UI checks."
#[test]
fn smart_shuffle_guarantees_no_repeat_and_no_adjacent_same_artist_when_feasible() {
    // 5 tracks by Artist A, 3 by Artist B, 2 by Artist C -> 10 tracks total (max_count = 5 <= ceil(10/2)).
    let mut tracks = Vec::new();
    for i in 0..5 {
        tracks.push(Track::new(
            format!("a{i}.flac"),
            format!("A{i}"),
            "Artist A",
            "Alb A",
            200,
            AudioFormat::Flac,
        ));
    }
    for i in 0..3 {
        tracks.push(Track::new(
            format!("b{i}.flac"),
            format!("B{i}"),
            "Artist B",
            "Alb B",
            200,
            AudioFormat::Flac,
        ));
    }
    for i in 0..2 {
        tracks.push(Track::new(
            format!("c{i}.flac"),
            format!("C{i}"),
            "Artist C",
            "Alb C",
            200,
            AudioFormat::Flac,
        ));
    }

    let ids: Vec<_> = tracks.iter().map(|t| t.id).collect();

    for seed in 1..=10u64 {
        let mut queue = PlaybackQueue::with_seed(seed);
        queue.set_shuffle(ShuffleMode::Smart);
        queue.set_repeat(RepeatMode::Off);
        queue.set_source_tracks(ids.clone());

        let mut played = vec![queue.current().expect("current")];
        while let Some(next) = queue.advance(&tracks) {
            played.push(next);
        }

        // Every track played exactly once before cycle ends.
        assert_eq!(played.len(), tracks.len(), "seed {seed}");
        let unique: HashSet<_> = played.iter().copied().collect();
        assert_eq!(unique.len(), tracks.len(), "seed {seed}");

        // Zero back-to-back tracks by the same artist.
        for pair in played.windows(2) {
            let a1 = &tracks.iter().find(|t| t.id == pair[0]).unwrap().artist;
            let a2 = &tracks.iter().find(|t| t.id == pair[1]).unwrap().artist;
            assert_ne!(a1, a2, "seed {seed}: adjacent tracks by same artist {a1}");
        }
    }
}

#[test]
fn queue_up_next_priority_repeat_all_and_history_navigation() {
    let t1 = Track::new("1.flac", "One", "A", "Alb", 180, AudioFormat::Flac);
    let t2 = Track::new("2.flac", "Two", "B", "Alb", 180, AudioFormat::Flac);
    let t3 = Track::new("3.flac", "Three", "C", "Alb", 180, AudioFormat::Flac);
    let t4 = Track::new("4.flac", "Four", "D", "Alb", 180, AudioFormat::Flac);
    let lib = vec![t1.clone(), t2.clone(), t3.clone(), t4.clone()];

    let mut q = PlaybackQueue::with_seed(99);
    q.set_source_tracks_at(vec![t1.id, t2.id, t3.id], 1); // starts at t2
    assert_eq!(q.current(), Some(t2.id));

    // Up Next overrides source order without mutating source_tracks.
    q.add_to_queue(t4.id);
    q.play_next(t1.id);
    assert_eq!(q.source_tracks(), &[t1.id, t2.id, t3.id]);

    assert_eq!(q.advance(&lib), Some(t1.id));
    assert_eq!(q.advance(&lib), Some(t4.id));

    // Stepping back through history visits t1 then t2, and stepping forward returns cleanly.
    assert_eq!(q.previous(), Some(t1.id));
    assert_eq!(q.previous(), Some(t2.id));
    assert_eq!(q.skip_next(&lib), Some(t1.id));
    assert_eq!(q.skip_next(&lib), Some(t4.id));

    // Preview upcoming matches actual playback order under RepeatAll + Random.
    q.set_repeat(RepeatMode::All);
    q.set_shuffle(ShuffleMode::Random);
    let preview = q.preview_upcoming(&lib, 2);
    assert!(!preview.is_empty());
    let first_actual = q.advance(&lib).expect("advance");
    assert_eq!(first_actual, preview[0]);
}
