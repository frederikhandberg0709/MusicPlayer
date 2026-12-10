use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use image::codecs::jpeg::JpegEncoder;
use image::imageops::FilterType;
use image::ImageFormat;
use lofty::file::{AudioFile, TaggedFileExt};
use lofty::picture::PictureType;
use lofty::probe::Probe;
use lofty::tag::{Accessor, ItemKey};

use crate::audio::AudioDecoder;
use crate::library::LibraryError;
use crate::track::AudioFormat;

static ARTWORK_TMP_SEQ: AtomicU64 = AtomicU64::new(0);

/// Returns true on macOS if `meta` refers to a dataless (cloud-only / evicted) FileProvider
/// item (e.g., an undownloaded iCloud Drive file) whose contents are not present locally.
#[cfg(target_os = "macos")]
pub(crate) fn is_dataless_cloud_file(meta: &fs::Metadata) -> bool {
    use std::os::macos::fs::MetadataExt;
    const SF_DATALESS: u32 = 0x4000_0000;
    (meta.st_flags() & SF_DATALESS) != 0
}

#[cfg(not(target_os = "macos"))]
pub(crate) fn is_dataless_cloud_file(_meta: &fs::Metadata) -> bool {
    false
}

/// Builds fast filename-only fallback metadata without opening the file on disk.
/// Used for cloud-only (dataless) placeholders so background scans never stall downloading GBs.
pub(crate) fn fallback_metadata_from_path(path: &Path) -> Result<ExtractedMetadata, LibraryError> {
    let format = AudioFormat::from_path(path)
        .ok_or_else(|| LibraryError::UnsupportedFile(path.to_path_buf()))?;
    let (track_number, title) = fallback_title_from_path(path);
    Ok(ExtractedMetadata {
        title,
        artist: "Unknown Artist".to_string(),
        album: "Unknown Album".to_string(),
        album_artist: None,
        track_number,
        disc_number: None,
        year: None,
        duration_secs: 0,
        format,
        artwork: None,
    })
}

/// Maximum width/height (px) of cached album artwork thumbnails.
pub const ARTWORK_THUMBNAIL_SIZE: u32 = 256;

/// Maximum width/height (px) of the high-resolution artwork shown for the playing track
/// (full-screen player and sidebar card on high-DPI screens).
pub const ARTWORK_LARGE_SIZE: u32 = 1200;

/// JPEG quality for the high-resolution artwork (thumbnails use the encoder default).
const ARTWORK_LARGE_JPEG_QUALITY: u8 = 90;

/// Raw embedded album art bytes extracted from an audio file.
#[derive(Debug, Clone)]
pub struct EmbeddedArtwork {
    pub data: Vec<u8>,
}

/// Metadata extracted from a local audio file via `lofty` with deterministic untagged fallbacks.
#[derive(Debug, Clone)]
pub struct ExtractedMetadata {
    pub title: String,
    pub artist: String,
    pub album: String,
    pub album_artist: Option<String>,
    pub track_number: Option<u32>,
    pub disc_number: Option<u32>,
    pub year: Option<u32>,
    pub duration_secs: u64,
    pub format: AudioFormat,
    pub artwork: Option<EmbeddedArtwork>,
}

/// Extracts ID3 / Vorbis / MP4 / FLAC / Opus / WAV metadata and embedded album artwork
/// using `lofty`, falling back cleanly for untagged audio files.
pub fn extract_track_metadata(path: &Path) -> Result<ExtractedMetadata, LibraryError> {
    let format = AudioFormat::from_path(path).ok_or_else(|| {
        LibraryError::UnsupportedFile(path.to_path_buf())
    })?;

    let mut title: Option<String> = None;
    let mut artist: Option<String> = None;
    let mut album: Option<String> = None;
    let mut album_artist: Option<String> = None;
    let mut track_number: Option<u32> = None;
    let mut disc_number: Option<u32> = None;
    let mut year: Option<u32> = None;
    let mut duration_secs: u64 = 0;
    let mut artwork: Option<EmbeddedArtwork> = None;

    if let Ok(probe) = Probe::open(path) {
        if let Ok(guessed) = probe.guess_file_type() {
            if let Ok(tagged) = guessed.read() {
                duration_secs = tagged.properties().duration().as_secs();

                // Prefer primary tag, then inspect all tags to fill any missing fields or artwork.
                let mut ordered_tags = Vec::new();
                if let Some(primary) = tagged.primary_tag() {
                    ordered_tags.push(primary);
                }
                for tag in tagged.tags() {
                    if !ordered_tags
                        .iter()
                        .any(|existing| std::ptr::eq(*existing, tag))
                    {
                        ordered_tags.push(tag);
                    }
                }

                for tag in &ordered_tags {
                    if title.is_none() {
                        title = tag
                            .title()
                            .as_deref()
                            .map(str::trim)
                            .filter(|s| !s.is_empty())
                            .map(str::to_string);
                    }
                    if artist.is_none() {
                        artist = tag
                            .artist()
                            .as_deref()
                            .map(str::trim)
                            .filter(|s| !s.is_empty())
                            .map(str::to_string);
                    }
                    if album.is_none() {
                        album = tag
                            .album()
                            .as_deref()
                            .map(str::trim)
                            .filter(|s| !s.is_empty())
                            .map(str::to_string);
                    }
                    if album_artist.is_none() {
                        album_artist = tag
                            .get_string(ItemKey::AlbumArtist)
                            .map(str::trim)
                            .filter(|s| !s.is_empty())
                            .map(str::to_string);
                    }
                    if track_number.is_none() {
                        track_number = tag.track();
                    }
                    if disc_number.is_none() {
                        disc_number = tag.disk();
                    }
                    if year.is_none() {
                        year = tag.date().map(|ts| u32::from(ts.year)).filter(|&y| y > 0);
                    }
                }

                // Prefer Front Cover across any tag, otherwise take first non-empty embedded picture.
                let mut fallback_pic: Option<&[u8]> = None;
                for tag in &ordered_tags {
                    for pic in tag.pictures() {
                        let bytes = pic.data();
                        if bytes.is_empty() {
                            continue;
                        }
                        if pic.pic_type() == PictureType::CoverFront {
                            artwork = Some(EmbeddedArtwork {
                                data: bytes.to_vec(),
                            });
                            break;
                        }
                        if fallback_pic.is_none() {
                            fallback_pic = Some(bytes);
                        }
                    }
                    if artwork.is_some() {
                        break;
                    }
                }
                if artwork.is_none() {
                    if let Some(bytes) = fallback_pic {
                        artwork = Some(EmbeddedArtwork {
                            data: bytes.to_vec(),
                        });
                    }
                }
            }
        }
    }

    // Fallback duration probe via Symphonia if lofty returned 0 (e.g., headerless/unusual container).
    if duration_secs == 0 {
        if let Ok(decoder) = AudioDecoder::open_path(path) {
            if let Some(secs) = decoder.info().duration_secs {
                duration_secs = secs.round().max(0.0) as u64;
            }
            if title.is_none() {
                title = decoder.info().title.clone();
            }
            if artist.is_none() {
                artist = decoder.info().artist.clone();
            }
            if album.is_none() {
                album = decoder.info().album.clone();
            }
        }
    }

    // Deterministic untagged fallbacks.
    let (parsed_track_no, fallback_title) = fallback_title_from_path(path);
    if track_number.is_none() {
        track_number = parsed_track_no;
    }

    let final_title = title.unwrap_or(fallback_title);
    let final_artist = artist
        .or_else(|| album_artist.clone())
        .unwrap_or_else(|| "Unknown Artist".to_string());
    let final_album = album.unwrap_or_else(|| "Unknown Album".to_string());

    Ok(ExtractedMetadata {
        title: final_title,
        artist: final_artist,
        album: final_album,
        album_artist,
        track_number,
        disc_number,
        year,
        duration_secs,
        format,
        artwork,
    })
}

/// Parses a clean fallback track title (and optional leading track number) from a filename.
/// Examples:
/// - `"01 - Midnight City.flac"` -> `(Some(1), "Midnight City")`
/// - `"03. Teardrop.mp3"` -> `(Some(3), "Teardrop")`
/// - `"raw_recording.wav"` -> `(None, "raw_recording")`
pub fn fallback_title_from_path(path: &Path) -> (Option<u32>, String) {
    let raw_stem = path
        .file_stem()
        .and_then(|s| s.to_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("Untitled Track");

    let digit_len = raw_stem.bytes().take_while(|b| b.is_ascii_digit()).count();
    if digit_len > 0 && digit_len <= 3 {
        let num = raw_stem[..digit_len].parse::<u32>().ok();
        let rest = &raw_stem[digit_len..];
        let trimmed = rest
            .trim_start_matches(|c: char| c.is_whitespace() || c == '-' || c == '.' || c == '_')
            .trim();
        if !trimmed.is_empty() && rest.len() != trimmed.len() {
            return (num, trimmed.to_string());
        }
    }

    (None, raw_stem.to_string())
}

/// Content-addressed on-disk album artwork thumbnail cache (`<cache_dir>/<blake3>.jpg`).
#[derive(Debug, Clone)]
pub struct ArtworkCache {
    dir: PathBuf,
    max_size: u32,
}

/// Result of caching an embedded artwork image.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CachedArtwork {
    pub hash: String,
    pub path: PathBuf,
}

impl ArtworkCache {
    pub fn new(dir: PathBuf) -> Result<Self, LibraryError> {
        fs::create_dir_all(&dir).map_err(|source| LibraryError::Io {
            path: Some(dir.clone()),
            source,
        })?;
        Ok(Self {
            dir,
            max_size: ARTWORK_THUMBNAIL_SIZE,
        })
    }

    pub fn dir(&self) -> &Path {
        &self.dir
    }

    /// Resolves the on-disk thumbnail path for a stored `artwork_hash` if present on disk.
    pub fn resolve(&self, hash: &str) -> Option<PathBuf> {
        if hash.is_empty() {
            return None;
        }
        let path = self.path_for_hash(hash);
        if path.is_file() {
            Some(path)
        } else {
            None
        }
    }

    pub fn path_for_hash(&self, hash: &str) -> PathBuf {
        self.dir.join(format!("{hash}.jpg"))
    }

    /// Hashes, resizes (up to 256x256), and atomically caches `raw_bytes` as JPEG.
    /// Reuses an existing cached thumbnail without re-encoding if already present.
    pub fn store_thumbnail(&self, raw_bytes: &[u8]) -> Result<CachedArtwork, LibraryError> {
        let hash = Self::hash_bytes(raw_bytes);
        let target_path = self.path_for_hash(&hash);
        self.store_resized(raw_bytes, &target_path, self.max_size, FilterType::Triangle, None)?;
        Ok(CachedArtwork {
            hash,
            path: target_path,
        })
    }

    /// Directory holding the high-resolution copies (`<cache_dir>/large/<blake3>.jpg`).
    pub fn large_dir(&self) -> PathBuf {
        self.dir.join("large")
    }

    /// Path of the high-resolution copy for `hash`; it shares the thumbnail's hash.
    pub fn large_path_for_hash(&self, hash: &str) -> PathBuf {
        self.large_dir().join(format!("{hash}.jpg"))
    }

    /// Resolves the high-resolution copy for `hash` if it has been generated already.
    pub fn resolve_large(&self, hash: &str) -> Option<PathBuf> {
        if hash.is_empty() {
            return None;
        }
        let path = self.large_path_for_hash(hash);
        path.is_file().then_some(path)
    }

    /// Caches a high-resolution copy (up to `ARTWORK_LARGE_SIZE`) of `raw_bytes`, keyed by the
    /// same hash as its thumbnail. Generated lazily for the playing track only, so list views
    /// keep using the small thumbnails.
    pub fn store_large(&self, raw_bytes: &[u8]) -> Result<CachedArtwork, LibraryError> {
        let hash = Self::hash_bytes(raw_bytes);
        let large_dir = self.large_dir();
        fs::create_dir_all(&large_dir).map_err(|source| LibraryError::Io {
            path: Some(large_dir.clone()),
            source,
        })?;
        let target_path = self.large_path_for_hash(&hash);
        self.store_resized(
            raw_bytes,
            &target_path,
            ARTWORK_LARGE_SIZE,
            FilterType::CatmullRom,
            Some(ARTWORK_LARGE_JPEG_QUALITY),
        )?;
        Ok(CachedArtwork {
            hash,
            path: target_path,
        })
    }

    fn hash_bytes(raw_bytes: &[u8]) -> String {
        blake3::hash(raw_bytes).to_hex()[..32].to_string()
    }

    /// Decodes, shrinks to fit `max_size` and atomically writes `raw_bytes` as JPEG to
    /// `target_path`. Does nothing if the file already exists.
    fn store_resized(
        &self,
        raw_bytes: &[u8],
        target_path: &Path,
        max_size: u32,
        filter: FilterType,
        jpeg_quality: Option<u8>,
    ) -> Result<(), LibraryError> {
        if target_path.is_file() {
            return Ok(());
        }

        let decoded = image::load_from_memory(raw_bytes)
            .map_err(|err| LibraryError::Artwork(err.to_string()))?;

        let resized = if decoded.width() > max_size || decoded.height() > max_size {
            decoded.resize(max_size, max_size, filter)
        } else {
            decoded
        };

        let rgb = resized.to_rgb8();
        let seq = ARTWORK_TMP_SEQ.fetch_add(1, Ordering::Relaxed);
        let parent = target_path.parent().unwrap_or(&self.dir);
        let stem = target_path
            .file_stem()
            .map(|s| s.to_string_lossy().into_owned())
            .unwrap_or_default();
        let tmp_path = parent.join(format!(".{stem}.{}.{seq}.tmp.jpg", std::process::id()));

        let written = match jpeg_quality {
            Some(quality) => fs::File::create(&tmp_path)
                .map_err(|err| err.to_string())
                .and_then(|file| {
                    let mut writer = std::io::BufWriter::new(file);
                    JpegEncoder::new_with_quality(&mut writer, quality)
                        .encode_image(&rgb)
                        .map_err(|err| err.to_string())
                }),
            None => rgb
                .save_with_format(&tmp_path, ImageFormat::Jpeg)
                .map_err(|err| err.to_string()),
        };
        if let Err(err) = written {
            let _ = fs::remove_file(&tmp_path);
            return Err(LibraryError::Artwork(err));
        }

        if let Err(source) = fs::rename(&tmp_path, target_path) {
            let _ = fs::remove_file(&tmp_path);
            if !target_path.is_file() {
                return Err(LibraryError::Io {
                    path: Some(target_path.to_path_buf()),
                    source,
                });
            }
        }
        Ok(())
    }
}
