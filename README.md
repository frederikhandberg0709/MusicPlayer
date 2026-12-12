# MusicPlayer

A lightweight, high-performance, privacy-focused offline music player built on a shared **Rust** core with strictly separated native frontends:

- **Desktop (macOS, Linux, Windows):** Qt / QML (`apps/desktop`)
- **iOS/iPadOS:** Native UIKit (`apps/ios`)
- **Android:** Native Jetpack Compose (`apps/android`)

See [docs/architecture.md](docs/architecture.md) and [docs/AGENT.md](docs/AGENT.md) for the full folder layout, ownership boundaries, and roadmap.

## Workspace layout

- `crates/music-core` — Platform-agnostic Rust core (audio decoding, 10-band EQ DSP, SQLite library, virtual playlists + M3U import/export, queue/smart shuffle, instant search, and `AppController`).
- `crates/music-ffi` — UniFFI facade generating strongly-typed Swift and Kotlin bindings from `music-core`.
- `apps/desktop` — Desktop-only Qt Quick / QML app (`cxx-qt`).
- `apps/ios` — Standalone native UIKit Xcode project (`MusicPlayer.xcodeproj`).
- `apps/android` — Standalone native Jetpack Compose Gradle project.
- `scripts/` — Build scripts for Apple `MusicFFI.xcframework` + Swift bindings and Android `.so` + Kotlin bindings.
- `docs/` — Project specs (`AGENT.md`), visual guide (`DESIGN.md`), and architecture (`architecture.md`).

## Run locally

```sh
# Rust core + UniFFI tests (no Qt required)
cargo test

# Full workspace tests (including desktop Qt bridge)
cargo test --workspace

# Launch the Qt/QML desktop app (requires Qt 6.5+)
cargo run -p music-desktop

# Build Apple XCFramework + Swift bindings and open the UIKit iOS app
./scripts/build-ffi-apple.sh
open apps/ios/MusicPlayer.xcodeproj

# Generate Kotlin bindings (+ Android .so libraries when cargo-ndk is installed)
./scripts/build-ffi-android.sh
```
