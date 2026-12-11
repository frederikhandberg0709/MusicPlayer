> **UI work:** read [DESIGN.md](DESIGN.md) first. It defines the look we want (clean, modern, pretty, playful, with blur and glow) and the theme tokens.
> **Folder structure & boundaries:** read [architecture.md](architecture.md).

## Project Overview

A lightweight, high-performance, privacy-focused offline music player built for **Desktop** (Windows, macOS, Linux) and **Mobile** (iOS, Android). The application prioritizes local file playback, low resource consumption, and audiophile-grade customization without relying on cloud services or internet connectivity.

### Tech Stack

- **Shared Core (`crates/music-core` + `crates/music-ffi`):** Pure Rust handling audio decoding, DSP/EQ processing, file indexing, playlists, queue, search, and `AppController` orchestration.
- **Desktop (`apps/desktop`):** Qt / QML (`cxx-qt`) for macOS, Linux, and Windows.
- **iOS (`apps/ios`):** Native UIKit + CoreGraphics over UniFFI (`MusicFFI.xcframework`).
- **Android (`apps/android`):** Native Jetpack Compose (Material 3) over UniFFI (`libmusic_ffi.so`).

---

## 2. Core Features

### 2.1 Local Music Playback & Library Management

- **Format Support:** Native decoding in Rust (using crates like `symphonia`) supporting MP3, FLAC, WAV, OGG, AAC, and OPUS.
- **Directory Watching:** Ability to select multiple local folders to scan and automatically watch for newly added, modified, or deleted audio files.
- **Metadata Parsing:** Automatic extraction of ID3 tags, Vorbis comments, and embedded album artwork (using crates like `lofty`).
- **Playback Controls:** Standard play/pause, next/previous, scrubbing with waveform or progress bar, and playback speed control.

### 2.2 Equalizer (EQ) & Audio DSP

- **Multi-Band Parametric/Graphic EQ:** A 10-band (or customizable) equalizer processed directly in the Rust audio pipeline.
- **Premade Profiles:** Built-in presets tailored for various genres and hardware (e.g., *Flat, Bass Boost, Acoustic, Rock, Electronic, Vocal, Headphones*).
- **Custom Profiles:** Users can tweak frequency bands, preamp gain, and save, rename, or delete their own custom EQ profiles.
- **Auto-EQ / Device Profiles (Bonus Idea):** Option to assign specific EQ profiles to automatically activate when specific output devices (e.g., Bluetooth headphones vs. desktop speakers) are connected.

### 2.3 Playlists & Queue Management

- **Playlist Creation & Editing:** Create, rename, delete, and reorder tracks within playlists via drag-and-drop.
- **Smart Shuffle:**
  - Standard true-random shuffle.
  - *Weighted/Smart Shuffle:* Ensures songs aren't repeated until the entire playlist has been played, and avoids playing the same artist back-to-back.
- **Up Next Queue:** Dynamic playback queue allowing users to "Play Next" or "Add to Queue" on the fly without altering the underlying playlist.

### 2.4 Fast Search & Filtering

- **Instant Fuzzy Search:** Powered by Rust in-memory indexing for near-zero latency results as the user types.
- **Categorized Results:** Search queries simultaneously filter and display matching **Songs**, **Playlists**, **Artists**, and **Albums**.
- **Filter Tags:** Quick filters to narrow down searches (e.g., filter by lossless formats like FLAC, or by duration).

---

## 3. Architectural Decision: Playlist Storage

### The Dilemma

Should playlists be physical folders containing copied audio files, or virtual references stored in a structured data file (like JSON or M3U)?

### Recommendation: Virtual Playlists (JSON / SQLite + M3U Export)

**Playlists should NOT be physical folders.** Duplicating audio files across folders wastes significant storage space (especially with lossless formats like FLAC) and creates synchronization headaches when editing metadata.

#### Recommended Hybrid Approach:

1. **Primary Storage (JSON or SQLite):**
   - Store playlists as lightweight metadata files (e.g., `playlists.json` or within a local SQLite database).
   - Each playlist simply stores a list of **references** (file paths and/or unique file hashes) pointing to the master audio files on the device.
   - **Pros:** Zero file duplication, instant playlist creation, easy reordering, and cross-platform portability.

2. **Handling Moved/Renamed Files:**
   - Store both the *relative file path* and a lightweight *audio fingerprint/metadata hash* (title + artist + duration). If a user moves a file on their hard drive, the Rust backend can automatically re-link the broken path in the JSON file.

3. **Interoperability (`.m3u` / `.m3u8` Support):**
   - Include an **Import/Export to M3U** feature. M3U is the industry-standard plain-text playlist format. This allows users to back up their playlists or use them in other desktop/mobile players without locking their data into a proprietary JSON schema.

---

## 4. Additional Feature Ideas (Future Roadmap)

### Audio & Playback Enhancements

- **Gapless Playback:** Essential for live albums, DJ mixes, and concept albums where tracks transition seamlessly into one another.
- **Crossfade:** Configurable smooth volume transition (e.g., 1 to 12 seconds) between the end of one track and the beginning of the next.
- **ReplayGain Support:** Reads ReplayGain tags to normalize perceived loudness across tracks from different albums/eras so the user doesn't have to constantly adjust the volume.

### UI / UX & Cross-Platform Synergy

- **Adaptive QML Interface:**
  - *Desktop:* Multi-pane layout with a persistent sidebar, dense table views for tracks, and keyboard shortcuts (Media keys, `Ctrl+F` to search).
  - *Mobile:* Bottom navigation bar, gesture-based mini-player (swipe to skip, pull up for full-screen view), and lock-screen media controls.
- **Dynamic Theming:** Extract dominant colors from the currently playing track's album art to subtly tint the player UI, alongside standard Light, Dark, and OLED Black modes.
- **Synchronized Lyrics (`.lrc`):** Automatically detect and display time-synced lyrics alongside the track if a matching `.lrc` file exists in the same folder or is embedded in the metadata.

### Library Utilities

- **Sleep Timer:** Automatically pause playback and fade out audio after a set duration (useful for mobile).
- **Listening Stats (100% Offline):** Track play counts, skip counts, and total listening time locally to generate "Most Played" or "Recently Added" smart playlists.
- **Local Wi-Fi Sync (Desktop $\leftrightarrow$ Mobile):** A peer-to-peer local network transfer tool allowing users to send music files and JSON playlists directly from their desktop app to their mobile app over local Wi-Fi without cables or cloud accounts.
