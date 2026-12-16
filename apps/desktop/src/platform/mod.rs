use music_core::{MediaControlsBackend, NoopMediaControlsBackend};

pub use file_reveal::reveal_in_file_manager;

mod file_reveal;

#[cfg(all(not(test), target_os = "macos"))]
mod apple_media;
#[cfg(all(not(test), target_os = "linux"))]
mod linux_media;
#[cfg(all(not(test), target_os = "windows"))]
mod windows_media;

/// Instantiates the native desktop OS media-control backend for the current platform:
/// - macOS: `MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`
/// - Linux: MPRIS2 over session D-Bus (`org.mpris.MediaPlayer2.musicplayer`)
/// - Windows: System Media Transport Controls (SMTC)
///
/// Falls back to [`NoopMediaControlsBackend`] in unit tests or headless environments.
pub fn create_platform_media_backend() -> Box<dyn MediaControlsBackend> {
    #[cfg(test)]
    {
        Box::new(NoopMediaControlsBackend)
    }

    #[cfg(all(not(test), target_os = "macos"))]
    {
        match apple_media::AppleMediaBackend::new() {
            Some(backend) => Box::new(backend),
            None => Box::new(NoopMediaControlsBackend),
        }
    }

    #[cfg(all(not(test), target_os = "linux"))]
    {
        match linux_media::LinuxMprisBackend::new() {
            Some(backend) => Box::new(backend),
            None => Box::new(NoopMediaControlsBackend),
        }
    }

    #[cfg(all(not(test), target_os = "windows"))]
    {
        match windows_media::WindowsSmtcBackend::new() {
            Some(backend) => Box::new(backend),
            None => Box::new(NoopMediaControlsBackend),
        }
    }

    #[cfg(all(
        not(test),
        not(any(target_os = "macos", target_os = "linux", target_os = "windows"))
    ))]
    {
        Box::new(NoopMediaControlsBackend)
    }
}
