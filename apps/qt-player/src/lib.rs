mod platform;
mod player_bridge;
mod scroll_physics;
mod tooltip_controller;

use std::{
    process::ExitCode,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
};

use cxx_qt_lib::{QGuiApplication, QQmlApplicationEngine, QString, QUrl};

#[cfg(target_os = "macos")]
extern "C" {
    fn macos_install_window_menu();
}

#[cfg(target_os = "ios")]
extern "C" {
    fn ios_restore_security_scoped_bookmarks();
}

pub fn run() -> ExitCode {
    #[cfg(target_os = "ios")]
    unsafe {
        ios_restore_security_scoped_bookmarks();
    }

    if let Some(arg) = std::env::args().nth(1) {
        if !arg.starts_with('-') {
            player_bridge::set_initial_file_arg(arg);
        }
    }

    let mut app = QGuiApplication::new();
    app.pin_mut()
        .set_application_name(&QString::from("MusicPlayer"));
    app.pin_mut()
        .set_application_version(&QString::from(env!("CARGO_PKG_VERSION")));

    let mut engine = QQmlApplicationEngine::new();
    let failed = Arc::new(AtomicBool::new(false));
    let _connection = engine.pin_mut().on_object_creation_failed({
        let failed = Arc::clone(&failed);
        move |_, _| failed.store(true, Ordering::Relaxed)
    });

    engine
        .pin_mut()
        .load(&QUrl::from("qrc:/qt/qml/Music/Player/qml/Main.qml"));

    #[cfg(target_os = "macos")]
    unsafe {
        macos_install_window_menu();
    }

    if failed.load(Ordering::Relaxed) || app.pin_mut().exec() != 0 {
        return ExitCode::FAILURE;
    }
    ExitCode::SUCCESS
}

/// C entry point invoked by the iOS CMake/Xcode wrapper's `main()`.
#[no_mangle]
pub extern "C" fn music_player_run() -> i32 {
    if run() == ExitCode::SUCCESS {
        0
    } else {
        1
    }
}
