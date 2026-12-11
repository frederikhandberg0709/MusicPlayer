# Repository Architecture & Folder Structure

MusicPlayer shares a single pure-Rust core across three strictly separated native frontend applications:

```text
MusicPlayer/
├── Cargo.toml                     # Rust workspace: crates/* + apps/desktop
├── crates/
│   ├── music-core/                # Platform-agnostic Rust core + AppController
│   └── music-ffi/                 # UniFFI facade generating Swift & Kotlin bindings
├── apps/
│   ├── desktop/                   # Qt / QML desktop app (macOS, Linux, Windows)
│   │   ├── platform/              # macOS menu/NowPlaying, Linux MPRIS, Windows SMTC
│   │   ├── qml/                   # Desktop QML UI
│   │   └── src/                   # Thin cxx-qt wrapper over music_core::AppController
│   ├── ios/                       # Native iOS UIKit app (Xcode project)
│   │   ├── MusicPlayer.xcodeproj
│   │   ├── Sources/
│   │   │   ├── Generated/         # Auto-generated UniFFI MusicFFI.swift
│   │   │   ├── Core/              # PlayerStore, NowPlayingBridge, BookmarkManager
│   │   │   └── UI/                # Pure UIKit view controllers & CoreGraphics views
│   │   └── Frameworks/            # Gitignored MusicFFI.xcframework
│   └── android/                   # Native Android Jetpack Compose app (Gradle project)
│       ├── app/src/main/java/org/musicplayer/
│       │   ├── ffi/               # Auto-generated UniFFI music_ffi.kt
│       │   ├── service/           # MediaPlaybackService (foreground MediaSession)
│       │   └── ui/                # Jetpack Compose Material 3 screens
│       └── app/src/main/jniLibs/  # Gitignored libmusic_ffi.so per ABI
├── scripts/
│   ├── build-ffi-apple.sh         # Builds MusicFFI.xcframework + Swift bindings
│   └── build-ffi-android.sh       # Builds Android .so libs + Kotlin bindings
└── docs/
    ├── AGENT.md
    ├── DESIGN.md
    └── architecture.md
```

## Ownership Boundaries

- **`crates/music-core`**: Owns all audio decoding, DSP/EQ, SQLite library indexing, artwork cache/colors, virtual playlists, M3U import/export, queue/shuffle/repeat, instant search, and top-level orchestration (`AppController`). Zero UI toolkit dependencies.
- **`crates/music-ffi`**: Exposes `MusicPlayerController` and strongly-typed records/enums via UniFFI for iOS (Swift) and Android (Kotlin). No business logic lives here.
- **`apps/desktop`**: Desktop-only Qt/QML shell (`cxx-qt`) for macOS, Linux, and Windows. Contains zero iOS or Android code.
- **`apps/ios`**: Pure UIKit iOS application (no SwiftUI) backed by `MusicFFI.xcframework`, `AVAudioSession`, `MPNowPlayingInfoCenter`, `MPRemoteCommandCenter`, and `UIDocumentPickerViewController` security-scoped bookmarks.
- **`apps/android`**: Jetpack Compose + Material 3 Android application backed by `libmusic_ffi.so` and a foreground `MediaPlaybackService`.

## Common Build Commands

```bash
# Run all Rust core, FFI, and desktop tests
cargo test --workspace

# Run desktop app (Qt/QML)
cargo run -p music-desktop

# Rebuild Apple XCFramework + Swift bindings for iOS
./scripts/build-ffi-apple.sh
open apps/ios/MusicPlayer.xcodeproj

# Rebuild Kotlin bindings + Android JNI libraries (requires cargo-ndk for .so)
./scripts/build-ffi-android.sh
```
