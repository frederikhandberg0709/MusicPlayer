# Milestones

Build the Rust audio engine and local library foundation first, keeping `crates/music-core` headless-testable without Qt. Each milestone ends in a runnable, verifiable slice, with dates left open until earlier milestones establish implementation effort.

See [AGENT.md](AGENT.md) for the full feature specification and playlist storage architecture.

## Current baseline (Scaffold)

The repository already contains the initial workspace layout and pure-Rust domain models:

- `crates/music-core`: Track metadata and `TrackFingerprint`, virtual `Playlist` with JSON serialization, fingerprint relinking, and M3U8 import/export, `PlaybackQueue` with Up Next and Smart Shuffle logic, 7 built-in 10-band `EqProfile` presets, and in-memory fuzzy `search_library` with lossless/duration filters.
- `apps/qt-player`: Adaptive Qt Quick / QML shell (desktop sidebar and mobile bottom navigation) wired to a starter `PlayerController` via CXX-Qt.

Real audio decoding/output, filesystem scanning and persistence, DSP processing, and interactive library/playlist/search views start in Milestone 1.

## Core milestones (1.0)

| Milestone | Deliverable | Exit criteria |
| --- | --- | --- |
| 1. Audio engine & playback proof | Native Rust decoding (`symphonia`) for MP3, FLAC, WAV, OGG, AAC/M4A, and OPUS connected to a dedicated low-latency audio output thread. Wire play, pause, stop, accurate seeking/scrubbing, progress reporting, volume, and playback speed through `PlayerController` so a user can open and play a local file in Qt. | All six formats decode and play cleanly on desktop with no audible glitches or UI thread stalls. Seeking across CBR/VBR MP3 and lossless FLAC lands accurately and updates the progress UI. Headless Rust tests verify decoder probing, sample conversion, and transport state transitions on fixture audio. |
| 2. Local library & persistence | Multi-folder recursive scanning and automatic directory watching for added, modified, moved, and deleted files. Extract ID3/Vorbis/MP4 metadata and embedded album artwork (`lofty`) with cached thumbnails. Persist the library index, playlists, and settings locally (SQLite + JSON) and surface a browsable Library view (Songs, Albums, Artists) in QML. | Scanning a multi-thousand-track folder runs off the UI thread, persists across restarts without rescanning unchanged files, and reflects on-disk edits/moves/deletes automatically. Headless tests cover incremental indexing, untagged file fallbacks, and storage round-trips. |
| 3. Playlists, queue & instant search | Expose full virtual playlist management (create, rename, delete, drag-and-drop reorder, `.m3u`/`.m3u8` import/export) backed by automatic fingerprint relinking when watched files move. Complete `PlaybackQueue` (previous/next, repeat Off/All/One, true randomized shuffle alongside Smart Shuffle, interactive Up Next queue). Connect the live Search tab with categorized results (Songs, Playlists, Artists, Albums) and filter chips (lossless, duration). | Moving a track between watched folders repairs saved playlist references without duplicating audio files. M3U8 export/import round-trips cleanly with external players. Search filters a 10,000-track library in under 50 ms on desktop. Queue priority, Smart Shuffle, and true random shuffle pass both headless tests and interactive UI checks. |
| 4. 10-band EQ & real-time DSP | Implement a real-time 10-band parametric/graphic biquad EQ with preamp gain and clipping protection directly in the Rust audio pipeline, with parameter smoothing to prevent clicks. Connect all 7 built-in presets, add custom profile creation/editing/renaming/deletion with persistence, and build the interactive 10-band EQ UI with bypass toggle. | Dragging sliders or switching presets updates live audio smoothly with zero clicks, pops, or buffer underruns. DSP unit tests verify biquad frequency response and confirm Flat/bypass output is transparent within floating-point tolerance. Custom profiles persist across restarts without modifying built-in presets. |
| 5. Adaptive cross-platform shell & OS integration | Complete desktop layouts (multi-pane sidebar, dense track tables, waveform/progress scrubber, keyboard shortcuts such as `Space` and `Ctrl/Cmd+F`) and mobile layouts (touch-friendly bottom bar, swipe-to-skip mini-player, pull-up full-screen player). Integrate OS media controls (Linux MPRIS, macOS Now Playing, Windows SMTC, Android MediaSession, iOS lock-screen & background audio), Light/Dark/OLED Black themes, and accessibility labels. | The app builds and plays reliably on Linux, macOS, Windows, Android, and iOS. Background playback continues uninterrupted on locked physical iOS and Android devices with synchronized lock-screen controls. Desktop media keys, keyboard navigation, and screen-reader basics (VoiceOver, TalkBack) work on the shipping UI. |
| 6. Packaging & 1.0 release | Set up reproducible build and packaging pipelines for Linux, macOS, Windows, Android, and iOS (source-build or signed distribution path). Complete open-source license and Qt 6 module compliance checks, corrupt-file resilience testing, and clean-install verification. | A clean checkout builds and passes `cargo test --workspace` on all target platforms. Fresh-install packages scan local music, play all supported formats, persist user state, and make zero network requests. |

## Post-1.0 roadmap milestones

These enhancements build on the stable 1.0 engine and shell without expanding initial release scope:

| Milestone | Deliverable | Exit criteria |
| --- | --- | --- |
| 7. Audiophile playback | Add gapless playback for continuous albums and mixes, configurable crossfade (1–12 s), ReplayGain tag loudness normalization, and optional Auto-EQ profiles bound to specific audio output devices (e.g., Bluetooth headphones vs. speakers). | Gapless transitions between consecutive FLAC/MP3 tracks produce no audible silence or click. Crossfade ramps smoothly without clipping. ReplayGain normalizes loudness when enabled, and switching output devices activates the assigned EQ profile. |
| 8. Rich Now Playing & library utilities | Add dynamic album-art color tinting, synchronized `.lrc` lyrics (sidecar files and embedded tags), a sleep timer with gradual fade-out, and 100% offline listening stats (play counts, skip counts, total listening time) powering "Most Played" and "Recently Added" smart playlists. | Time-synced `.lrc` lines track playback and seeks accurately. The sleep timer fades out and pauses cleanly on desktop and mobile. Listening stats update locally and persist across restarts with no external telemetry. |
| 9. Local Wi-Fi sync | Peer-to-peer local-network discovery and transfer between desktop and mobile instances to sync audio files and virtual JSON playlists directly over LAN without cables or cloud accounts. | Two devices on the same local network discover and pair explicitly, transfer selected tracks and virtual playlists with integrity verification, and re-link imported playlists on the receiving device. |

## Cross-platform constraints & verification notes

- **Headless core first:** Keep decoding, DSP, indexing, search, queue, and playlist logic inside `crates/music-core` (or dedicated Rust backend crates) so core behavior is verified by `cargo test` without requiring a Qt runtime.
- **No silent file duplication:** Playlists remain virtual references (relative path + `TrackFingerprint`) across all milestones, including local Wi-Fi sync.
- **Licensing before binaries:** Confirm the repository's open-source license alongside Qt 6 LGPL/GPL module requirements and third-party Rust audio crate licenses before publishing Milestone 6 release packages.
