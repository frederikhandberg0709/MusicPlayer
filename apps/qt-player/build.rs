use cxx_qt_build::{CxxQtBuilder, QmlModule};

fn main() {
    let target_os = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    if target_os == "macos" || target_os == "ios" {
        println!("cargo:rerun-if-changed=platform/apple/apple_media_bridge.h");
        println!("cargo:rerun-if-changed=platform/apple/apple_media_bridge.mm");
        println!("cargo:rerun-if-changed=platform/apple/macos_window_menu.h");
        println!("cargo:rerun-if-changed=platform/apple/macos_window_menu.mm");
        println!("cargo:rerun-if-changed=platform/apple/ios_document_picker.h");
        println!("cargo:rerun-if-changed=platform/apple/ios_document_picker.mm");

        let mut build = cc::Build::new();
        build
            .cpp(true)
            .file("platform/apple/apple_media_bridge.mm")
            .include("platform/apple")
            .flag("-fobjc-arc")
            .flag("-std=c++17");
        if target_os == "macos" {
            build.file("platform/apple/macos_window_menu.mm");
        }
        if target_os == "ios" {
            build.file("platform/apple/ios_document_picker.mm");
        }
        build.compile("apple_media_bridge");

        println!("cargo:rustc-link-lib=framework=Foundation");
        println!("cargo:rustc-link-lib=framework=MediaPlayer");
        if target_os == "ios" {
            println!("cargo:rustc-link-lib=framework=AVFoundation");
            println!("cargo:rustc-link-lib=framework=UIKit");
            println!("cargo:rustc-link-lib=framework=UniformTypeIdentifiers");
        } else {
            println!("cargo:rustc-link-lib=framework=AppKit");
        }
    }

    CxxQtBuilder::new_qml_module(
        QmlModule::new("Music.Player")
            .qml_file("qml/Main.qml")
            .qml_file("qml/ThemePalette.qml")
            .qml_file("qml/WaveformScrubber.qml")
            .qml_file("qml/TrackTableView.qml")
            .qml_file("qml/MobileMiniPlayer.qml")
            .qml_file("qml/FullScreenPlayer.qml")
            .qml_file("qml/ShortcutsDialog.qml")
            .qml_file("qml/SettingsView.qml")
            .qml_file("qml/BackButton.qml")
            .qml_file("qml/PlaylistsView.qml")
            .qml_file("qml/SearchView.qml")
            .qml_file("qml/QueuePanel.qml")
            .qml_file("qml/EqualizerView.qml")
            .qml_file("qml/OverlayScrollBar.qml")
            .qml_file("qml/Glyph.qml")
            .qml_file("qml/IconButton.qml")
            .qml_file("qml/ArtworkImage.qml")
            .qml_file("qml/EqBars.qml")
            .qml_file("qml/NowPlayingCard.qml")
            .qml_file("qml/SidebarNavItem.qml")
            .qml_file("qml/SegmentedTabs.qml")
            .qml_file("qml/VolumeControl.qml")
            .qml_file("qml/AmbientBackdrop.qml")
            .qml_file("qml/CrossfadeImage.qml")
            .qml_file("qml/PillToolTip.qml")
            .qml_file("qml/SheetPopup.qml")
            .qml_file("qml/AddToPlaylistDialog.qml")
            .qml_file("qml/PlaylistNameSheet.qml")
            .qml_file("qml/AddSongsSheet.qml")
            .qml_file("qml/ListReorder.qml")
            .qml_file("qml/ActionMenu.qml"),
    )
    .qt_module("Quick")
    .include_dir("src")
    .cpp_files(["src/scroll_physics.cpp"])
    .files([
        "src/player_bridge.rs",
        "src/scroll_physics.rs",
        "src/tooltip_controller.rs",
    ])
    .build();
}
