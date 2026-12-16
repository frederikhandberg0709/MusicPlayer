//! "Reveal in Finder" / "Show in Explorer" / "Show in File Manager": opens the
//! platform file browser with a library file selected.

use std::path::Path;

/// Opens the system file browser with `path` selected. Returns `false` when the
/// file does not exist or no file browser could be launched.
pub fn reveal_in_file_manager(path: &Path) -> bool {
    if !path.exists() {
        return false;
    }
    reveal(path)
}

#[cfg(target_os = "macos")]
fn reveal(path: &Path) -> bool {
    use std::ffi::CString;
    use std::os::raw::c_char;

    unsafe extern "C" {
        fn macos_reveal_in_finder(utf8_path: *const c_char) -> bool;
    }

    let Some(utf8) = path.to_str() else {
        return false;
    };
    let Ok(c_path) = CString::new(utf8) else {
        return false;
    };
    unsafe { macos_reveal_in_finder(c_path.as_ptr()) }
}

#[cfg(target_os = "windows")]
fn reveal(path: &Path) -> bool {
    use std::os::windows::process::CommandExt;
    use std::process::Command;

    // Explorer parses its own command line, so `/select,"<path>"` has to be
    // passed verbatim rather than through Rust's argument quoting.
    let quoted = format!("/select,\"{}\"", path.display());
    Command::new("explorer.exe").raw_arg(quoted).spawn().is_ok()
}

#[cfg(all(unix, not(target_os = "macos")))]
fn reveal(path: &Path) -> bool {
    use std::process::{Command, Stdio};

    // Preferred: org.freedesktop.FileManager1.ShowItems, which Nautilus,
    // Dolphin, Nemo, Thunar, etc. implement and which selects the file.
    let uri = file_uri(path);
    let shown = Command::new("dbus-send")
        .args([
            "--session",
            "--print-reply",
            "--dest=org.freedesktop.FileManager1",
            "--type=method_call",
            "/org/freedesktop/FileManager1",
            "org.freedesktop.FileManager1.ShowItems",
            &format!("array:string:{uri}"),
            "string:",
        ])
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .map(|status| status.success())
        .unwrap_or(false);
    if shown {
        return true;
    }

    // Fallback: open the containing folder (no selection).
    let Some(parent) = path.parent() else {
        return false;
    };
    Command::new("xdg-open")
        .arg(parent)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .is_ok()
}

#[cfg(not(any(unix, target_os = "windows")))]
fn reveal(_path: &Path) -> bool {
    false
}

#[cfg(all(unix, not(target_os = "macos")))]
fn file_uri(path: &Path) -> String {
    use std::os::unix::ffi::OsStrExt;

    let mut uri = String::from("file://");
    for &byte in path.as_os_str().as_bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'/' | b'-' | b'_' | b'.' | b'~' => {
                uri.push(byte as char)
            }
            _ => uri.push_str(&format!("%{byte:02X}")),
        }
    }
    uri
}
