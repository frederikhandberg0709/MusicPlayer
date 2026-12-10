use music_core::{MediaControlsBackend, NoopMediaControlsBackend};

#[cfg(all(not(test), any(target_os = "macos", target_os = "ios")))]
mod apple_media;
#[cfg(all(not(test), target_os = "linux"))]
mod linux_media;
#[cfg(all(not(test), target_os = "windows"))]
mod windows_media;
#[cfg(all(not(test), target_os = "android"))]
mod android_media;

/// Instantiates the native OS media-control backend for the current target platform:
/// - macOS: `MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`
/// - iOS: `AVAudioSession` background playback + Lock Screen `MPNowPlayingInfoCenter`
/// - Linux: MPRIS2 over session D-Bus (`org.mpris.MediaPlayer2.musicplayer`)
/// - Windows: System Media Transport Controls (SMTC)
/// - Android: `MediaSession` + Foreground `MediaPlaybackService` via JNI
///
/// Falls back to [`NoopMediaControlsBackend`] in unit tests or if OS media services
/// are unavailable in the current session (e.g. headless CI without D-Bus).
pub fn create_platform_media_backend() -> Box<dyn MediaControlsBackend> {
    #[cfg(test)]
    {
        Box::new(NoopMediaControlsBackend)
    }

    #[cfg(all(not(test), any(target_os = "macos", target_os = "ios")))]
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

    #[cfg(all(not(test), target_os = "android"))]
    {
        Box::new(android_media::AndroidMediaSessionBackend::new())
    }

    #[cfg(all(
        not(test),
        not(any(
            target_os = "macos",
            target_os = "ios",
            target_os = "linux",
            target_os = "windows",
            target_os = "android"
        ))
    ))]
    {
        Box::new(NoopMediaControlsBackend)
    }
}
