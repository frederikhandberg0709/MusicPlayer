# MusicPlayer

A lightweight, high-performance, privacy-focused offline music player built for **Desktop** (Windows, macOS, Linux) and **Mobile** (iOS, Android) using **Qt / QML** and **Rust** via **CXX-Qt**.

See [docs/AGENT.md](docs/AGENT.md) for the full project specification, architecture decisions, and roadmap.

## Workspace layout

- `crates/music-core` — Toolkit-independent Rust backend (tracks, virtual playlists + M3U import/export, 10-band EQ profiles, queue/smart shuffle, and in-memory search). Runs headless tests without Qt.
- `apps/qt-player` — Qt Quick / QML frontend and CXX-Qt bridge (`Music.Player` QML module) with an adaptive desktop/mobile shell.
- `docs/AGENT.md` — Project overview, feature specs, playlist storage architecture, and roadmap.
- `docs/DESIGN.md` — UI design guide: visual direction, blur/glow effects, theme tokens, and shared QML components.

## Run locally

Requires a current stable Rust toolchain. Running the Qt app also requires a C++ toolchain and Qt 6.5 or later with Qt Quick and Qt Quick Controls. Set `QMAKE` to the Qt 6 `qmake` executable if it is missing from `PATH`.

```sh
cargo test                       # Run Rust core tests (no Qt required)
cargo test --workspace           # Include Qt bridge tests
cargo run -p music-qt-player     # Launch the Qt/QML app
```
