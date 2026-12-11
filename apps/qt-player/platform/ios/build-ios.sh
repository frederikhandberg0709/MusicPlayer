#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../../.." && pwd)"

PROFILE="debug"
TARGET="aarch64-apple-ios"
QT_IOS_DIR="${QT_IOS_DIR:-$HOME/Qt/6.12.0/ios}"
QT_HOST_DIR="${QT_HOST_PATH:-$(dirname "$QT_IOS_DIR")/macos}"
BUNDLE_ID="${IOS_BUNDLE_ID:-org.musicplayer.app}"
TEAM_ID="${IOS_DEVELOPMENT_TEAM:-}"
BUILD_DIR="$REPO_ROOT/target/ios-xcode"

for arg in "$@"; do
    case "$arg" in
        --release) PROFILE="release" ;;
        --sim)     TARGET="aarch64-apple-ios-sim" ;;
        --bundle-id=*) BUNDLE_ID="${arg#*=}" ;;
        --team=*)      TEAM_ID="${arg#*=}" ;;
        --qt-ios=*)    QT_IOS_DIR="${arg#*=}" ;;
        --qt-host=*)   QT_HOST_DIR="${arg#*=}" ;;
        -h|--help)
            echo "Usage: $0 [--release] [--sim] [--bundle-id=com.example.musicplayer] [--team=TEAMID] [--qt-ios=/path/to/Qt/6.x/ios] [--qt-host=/path/to/Qt/6.x/macos]"
            exit 0
            ;;
        *)
            echo "Unknown option: $arg" >&2
            exit 1
            ;;
    esac
done

if [ ! -x "$QT_IOS_DIR/bin/qmake" ] || [ ! -x "$QT_IOS_DIR/bin/qt-cmake" ]; then
    echo "Error: Qt for iOS not found at $QT_IOS_DIR" >&2
    echo "Set QT_IOS_DIR or pass --qt-ios=/path/to/Qt/<version>/ios" >&2
    exit 1
fi

CARGO_FLAGS=(-p music-qt-player --lib --target "$TARGET")
if [ "$PROFILE" = "release" ]; then
    CARGO_FLAGS+=(--release)
fi

echo "==> Building Rust static library ($TARGET, $PROFILE)..."
(
    cd "$REPO_ROOT"
    IPHONEOS_DEPLOYMENT_TARGET=18.0 QMAKE="$QT_IOS_DIR/bin/qmake" cargo build "${CARGO_FLAGS[@]}"
)

RUST_LIB="$REPO_ROOT/target/$TARGET/$PROFILE/libmusic_qt_player.a"
if [ ! -f "$RUST_LIB" ]; then
    echo "Error: Expected static library at $RUST_LIB" >&2
    exit 1
fi

CMAKE_ARGS=(
    -S "$REPO_ROOT/apps/qt-player"
    -B "$BUILD_DIR"
    -DQT_HOST_PATH="$QT_HOST_DIR"
    -DRUST_STATIC_LIB="$RUST_LIB"
    -DIOS_BUNDLE_ID="$BUNDLE_ID"
)
if [ -n "$TEAM_ID" ]; then
    CMAKE_ARGS+=(-DIOS_DEVELOPMENT_TEAM="$TEAM_ID")
fi

echo "==> Generating Xcode project in $BUILD_DIR..."
"$QT_IOS_DIR/bin/qt-cmake" "${CMAKE_ARGS[@]}"

echo ""
echo "Done! Open the Xcode project to sign and run on your iPhone:"
echo "  open \"$BUILD_DIR/MusicPlayer.xcodeproj\""
