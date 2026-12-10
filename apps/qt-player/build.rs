use cxx_qt_build::{CxxQtBuilder, QmlModule};

fn main() {
    CxxQtBuilder::new_qml_module(
        QmlModule::new("Music.Player")
            .qml_file("qml/Main.qml")
            .qml_file("qml/PlaylistsView.qml")
            .qml_file("qml/SearchView.qml")
            .qml_file("qml/QueuePanel.qml"),
    )
    .qt_module("Quick")
    .files(["src/player_bridge.rs"])
    .build();
}
