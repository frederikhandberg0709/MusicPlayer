use std::fs::File;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

use symphonia::core::audio::sample::Sample;
use symphonia::core::codecs::audio::well_known::{
    CODEC_ID_AAC, CODEC_ID_ADPCM_IMA_WAV, CODEC_ID_ADPCM_MS, CODEC_ID_ALAC, CODEC_ID_FLAC,
    CODEC_ID_MP1, CODEC_ID_MP2, CODEC_ID_MP3, CODEC_ID_OPUS, CODEC_ID_PCM_F32BE,
    CODEC_ID_PCM_F32LE, CODEC_ID_PCM_F64BE, CODEC_ID_PCM_F64LE, CODEC_ID_PCM_S16BE,
    CODEC_ID_PCM_S16LE, CODEC_ID_PCM_S24BE, CODEC_ID_PCM_S24LE, CODEC_ID_PCM_S32BE,
    CODEC_ID_PCM_S32LE, CODEC_ID_PCM_S8, CODEC_ID_PCM_U16BE, CODEC_ID_PCM_U16LE,
    CODEC_ID_PCM_U24BE, CODEC_ID_PCM_U24LE, CODEC_ID_PCM_U32BE, CODEC_ID_PCM_U32LE,
    CODEC_ID_PCM_U8, CODEC_ID_VORBIS,
};
use symphonia::core::codecs::audio::{AudioCodecId, AudioDecoder as SymphoniaAudioDecoder, AudioDecoderOptions};
use symphonia::core::codecs::registry::CodecRegistry;
use symphonia::core::common::Tier;
use symphonia::core::errors::Error as SymphoniaError;
use symphonia::core::formats::probe::Hint;
use symphonia::core::formats::{FormatOptions, FormatReader, SeekMode, SeekTo, TrackType};
use symphonia::core::io::{MediaSource, MediaSourceStream};
use symphonia::core::meta::{MetadataOptions, StandardTag};
use symphonia::core::units::{Duration, Time, TimeBase, Timestamp};
use symphonia_opus::OpusDecoder;

use crate::audio::AudioError;
use crate::track::AudioFormat;

/// Shared codec registry with Symphonia's built-in decoders plus pure-Rust Opus.
fn codec_registry() -> &'static CodecRegistry {
    static REGISTRY: OnceLock<CodecRegistry> = OnceLock::new();
    REGISTRY.get_or_init(|| {
        let mut codecs = CodecRegistry::new();
        symphonia::default::register_enabled_codecs(&mut codecs);
        codecs.register_audio_decoder_at_tier::<OpusDecoder>(Tier::Fallback);
        codecs
    })
}

/// Probed audio stream properties and basic embedded metadata.
#[derive(Debug, Clone, PartialEq)]
pub struct TrackAudioInfo {
    pub path: Option<PathBuf>,
    pub format: Option<AudioFormat>,
    pub codec_name: String,
    pub sample_rate: u32,
    pub channels: usize,
    pub duration_secs: Option<f64>,
    pub total_frames: Option<u64>,
    pub title: Option<String>,
    pub artist: Option<String>,
    pub album: Option<String>,
}

/// Interleaved `f32` PCM samples decoded from a single container packet.
#[derive(Debug, Clone)]
pub struct DecodedPacket {
    /// Interleaved `f32` samples in `[-1.0, 1.0]` (length = `frames * channels`).
    pub samples: Vec<f32>,
    pub channels: usize,
    pub sample_rate: u32,
    /// Starting frame index relative to track start.
    pub start_frame: u64,
    /// Starting timestamp in seconds relative to track start.
    pub position_secs: f64,
}

impl DecodedPacket {
    pub fn frames(&self) -> usize {
        if self.channels == 0 {
            0
        } else {
            self.samples.len() / self.channels
        }
    }
}

/// Native Rust multi-format audio decoder backed by Symphonia + `symphonia-opus`.
pub struct AudioDecoder {
    format: Box<dyn FormatReader>,
    decoder: Box<dyn SymphoniaAudioDecoder>,
    track_id: u32,
    time_base: Option<TimeBase>,
    start_ts: Timestamp,
    info: TrackAudioInfo,
    /// Reusable conversion scratch buffer.
    sample_scratch: Vec<f32>,
    /// Target timestamp for sample-accurate pre-roll trimming after a seek.
    seek_target_ts: Option<Timestamp>,
    /// Cumulative decoded frame counter relative to track start.
    current_frame: u64,
    /// Optional buffered first packet if probing needed to decode a packet to infer spec.
    buffered_packet: Option<DecodedPacket>,
}

impl AudioDecoder {
    /// Open and probe a local audio file from disk.
    pub fn open_path(path: impl AsRef<Path>) -> Result<Self, AudioError> {
        let path_ref = path.as_ref();
        let file = File::open(path_ref).map_err(|source| AudioError::Io {
            path: Some(path_ref.to_path_buf()),
            source,
        })?;
        let ext = path_ref
            .extension()
            .and_then(|e| e.to_str())
            .map(str::to_ascii_lowercase);
        Self::open_media_source(Box::new(file), ext.as_deref(), Some(path_ref.to_path_buf()))
    }

    /// Open and probe any Symphonia `MediaSource` (useful for in-memory fixtures and tests).
    pub fn open_media_source(
        source: Box<dyn MediaSource>,
        hint_ext: Option<&str>,
        path: Option<PathBuf>,
    ) -> Result<Self, AudioError> {
        let mss = MediaSourceStream::new(source, Default::default());
        let mut hint = Hint::new();
        if let Some(ext) = hint_ext {
            hint.with_extension(ext);
        }

        let fmt_opts = FormatOptions::default()
            .prebuild_seek_index(true)
            .seek_index_fill_period_ms(250);
        let meta_opts = MetadataOptions::default();

        let mut format = symphonia::default::get_probe()
            .probe(&hint, mss, fmt_opts, meta_opts)
            .map_err(|err| AudioError::Probe(err.to_string()))?;

        let track = format
            .default_track(TrackType::Audio)
            .ok_or(AudioError::NoAudioTrack)?;

        let track_id = track.id;
        let time_base = track.time_base;
        let start_ts = track.start_ts;
        let num_frames = track.num_frames;
        let track_duration = track.duration;

        let audio_params = track
            .codec_params
            .as_ref()
            .and_then(|cp| cp.audio())
            .ok_or(AudioError::NoAudioTrack)?
            .clone();

        let decoder = codec_registry()
            .make_audio_decoder(&audio_params, &AudioDecoderOptions::default())
            .map_err(|err| AudioError::UnsupportedCodec(err.to_string()))?;

        let detected_format = codec_to_audio_format(audio_params.codec)
            .or_else(|| hint_ext.and_then(AudioFormat::from_extension));
        let codec_name = codec_display_name(audio_params.codec, detected_format);

        let (title, artist, album) = extract_metadata_from_log(&mut format.metadata());

        let header_rate = audio_params.sample_rate;
        let header_channels = audio_params.channels.as_ref().map(|c| c.count());

        let duration_secs = compute_duration_secs(track_duration, time_base, num_frames, header_rate);
        let total_frames = num_frames.or_else(|| {
            match (duration_secs, header_rate) {
                (Some(secs), Some(rate)) if rate > 0 => Some((secs * rate as f64).round() as u64),
                _ => None,
            }
        });

        let info = TrackAudioInfo {
            path,
            format: detected_format,
            codec_name,
            sample_rate: header_rate.unwrap_or(0),
            channels: header_channels.unwrap_or(0),
            duration_secs,
            total_frames,
            title,
            artist,
            album,
        };

        let mut this = Self {
            format,
            decoder,
            track_id,
            time_base,
            start_ts,
            info,
            sample_scratch: Vec::new(),
            seek_target_ts: None,
            current_frame: 0,
            buffered_packet: None,
        };

        // Some formats (e.g. raw Opus/AAC headers) populate exact sample rate/channels on first packet.
        if this.info.sample_rate == 0 || this.info.channels == 0 {
            if let Some(first) = this.decode_next_internal()? {
                this.info.sample_rate = first.sample_rate;
                this.info.channels = first.channels;
                if this.info.duration_secs.is_none() {
                    this.info.duration_secs = compute_duration_secs(
                        track_duration,
                        time_base,
                        num_frames,
                        Some(first.sample_rate),
                    );
                }
                if this.info.total_frames.is_none() {
                    if let Some(secs) = this.info.duration_secs {
                        this.info.total_frames =
                            Some((secs * first.sample_rate as f64).round() as u64);
                    }
                }
                this.buffered_packet = Some(first);
            } else {
                return Err(AudioError::Decode(
                    "audio stream contains no decodable audio frames".to_string(),
                ));
            }
        }

        Ok(this)
    }

    pub fn info(&self) -> &TrackAudioInfo {
        &self.info
    }

    /// Decode the next audio packet into interleaved `f32` samples.
    /// Returns `Ok(None)` when the stream reaches EOF.
    pub fn next_packet(&mut self) -> Result<Option<DecodedPacket>, AudioError> {
        if let Some(buffered) = self.buffered_packet.take() {
            return Ok(Some(buffered));
        }
        self.decode_next_internal()
    }

    /// Seek accurately to `target_secs` (in seconds from track start).
    /// Returns the clamped target position in seconds.
    pub fn seek(&mut self, target_secs: f64) -> Result<f64, AudioError> {
        let mut clamped = if target_secs.is_finite() {
            target_secs.max(0.0)
        } else {
            0.0
        };
        if let Some(duration) = self.info.duration_secs {
            clamped = clamped.min(duration);
        }

        let time = Time::try_from_secs_f64(clamped).unwrap_or(Time::ZERO);
        let seek_to = SeekTo::Time {
            time,
            track_id: Some(self.track_id),
        };

        let seeked = match self.format.seek(SeekMode::Accurate, seek_to) {
            Ok(res) => res,
            Err(SymphoniaError::Unsupported(_)) => self
                .format
                .seek(
                    SeekMode::Coarse,
                    SeekTo::Time {
                        time,
                        track_id: Some(self.track_id),
                    },
                )
                .map_err(|err| AudioError::Seek(err.to_string()))?,
            Err(err) => return Err(AudioError::Seek(err.to_string())),
        };

        self.decoder.reset();
        self.buffered_packet = None;

        // If the demuxer landed before the requested timestamp, trim pre-roll decoded frames
        // until we reach `required_ts` so seeking lands accurately across VBR MP3, FLAC, OGG, Opus.
        if seeked.actual_ts < seeked.required_ts {
            self.seek_target_ts = Some(seeked.required_ts);
        } else {
            self.seek_target_ts = None;
        }

        let resolved_secs = self
            .timestamp_to_secs(seeked.required_ts)
            .unwrap_or(clamped);

        if self.info.sample_rate > 0 {
            self.current_frame = (resolved_secs * self.info.sample_rate as f64).round() as u64;
        }

        Ok(resolved_secs)
    }

    fn decode_next_internal(&mut self) -> Result<Option<DecodedPacket>, AudioError> {
        loop {
            let packet = match self.format.next_packet() {
                Ok(Some(packet)) => packet,
                Ok(None) => return Ok(None),
                Err(SymphoniaError::IoError(err))
                    if err.kind() == std::io::ErrorKind::UnexpectedEof =>
                {
                    return Ok(None);
                }
                Err(SymphoniaError::ResetRequired) => {
                    // Chained Ogg stream reset: rebuild decoder for current track if available.
                    if let Some(track) = self.format.default_track(TrackType::Audio) {
                        if let Some(audio_params) =
                            track.codec_params.as_ref().and_then(|cp| cp.audio())
                        {
                            self.track_id = track.id;
                            self.time_base = track.time_base;
                            self.decoder = codec_registry()
                                .make_audio_decoder(audio_params, &AudioDecoderOptions::default())
                                .map_err(|err| AudioError::UnsupportedCodec(err.to_string()))?;
                            continue;
                        }
                    }
                    return Ok(None);
                }
                Err(err) => return Err(AudioError::Decode(err.to_string())),
            };

            if packet.track_id != self.track_id {
                continue;
            }

            let decoded = match self.decoder.decode(&packet) {
                Ok(buf) => buf,
                Err(SymphoniaError::DecodeError(_)) => {
                    // Skip transient corrupt packets without crashing playback.
                    continue;
                }
                Err(SymphoniaError::IoError(err))
                    if err.kind() == std::io::ErrorKind::UnexpectedEof =>
                {
                    return Ok(None);
                }
                Err(err) => return Err(AudioError::Decode(err.to_string())),
            };

            let spec = decoded.spec();
            let channels = spec.channels().count();
            let sample_rate = spec.rate();
            let total_decoded_frames = decoded.frames();
            if channels == 0 || total_decoded_frames == 0 {
                continue;
            }

            let sample_count = decoded.samples_interleaved();
            self.sample_scratch.resize(sample_count, f32::MID);
            decoded.copy_to_slice_interleaved(&mut self.sample_scratch);

            // Apply container-signaled encoder delay / padding trim.
            let mut trim_start = (packet.trim_start.get() as usize).min(total_decoded_frames);
            let trim_end = (packet.trim_end.get() as usize).min(total_decoded_frames - trim_start);
            let mut usable_frames = total_decoded_frames - trim_start - trim_end;

            // Compute packet start timestamp in seconds.
            let mut pkt_pos_secs = self
                .timestamp_to_secs(packet.pts)
                .unwrap_or_else(|| {
                    if sample_rate > 0 {
                        self.current_frame as f64 / sample_rate as f64
                    } else {
                        0.0
                    }
                });

            // Sample-accurate post-seek pre-roll trimming.
            if let Some(target_ts) = self.seek_target_ts {
                let pkt_start = packet.pts.get();
                let pkt_dur = packet.dur.get() as i64;
                let pkt_end = pkt_start.saturating_add(pkt_dur);

                if pkt_dur > 0 && pkt_end <= target_ts.get() {
                    // Entire packet precedes the seek target; discard and continue decoding.
                    continue;
                }

                if pkt_start < target_ts.get() {
                    let delta_ticks = (target_ts.get() - pkt_start) as u64;
                    let extra_skip = self
                        .ticks_to_frames(delta_ticks, sample_rate)
                        .min(usable_frames);
                    trim_start += extra_skip;
                    usable_frames -= extra_skip;
                    if sample_rate > 0 {
                        pkt_pos_secs += extra_skip as f64 / sample_rate as f64;
                    }
                }
                self.seek_target_ts = None;
            }

            if usable_frames == 0 {
                continue;
            }

            let start_sample = trim_start * channels;
            let end_sample = start_sample + usable_frames * channels;
            let samples = self.sample_scratch[start_sample..end_sample].to_vec();

            let start_frame = if sample_rate > 0 {
                (pkt_pos_secs * sample_rate as f64).round() as u64
            } else {
                self.current_frame
            };
            self.current_frame = start_frame + usable_frames as u64;

            return Ok(Some(DecodedPacket {
                samples,
                channels,
                sample_rate,
                start_frame,
                position_secs: pkt_pos_secs,
            }));
        }
    }

    fn timestamp_to_secs(&self, ts: Timestamp) -> Option<f64> {
        let tb = self.time_base?;
        let rel = ts.get().saturating_sub(self.start_ts.get()).max(0);
        tb.calc_time(Timestamp::new(rel)).map(|t| t.as_secs_f64())
    }

    fn ticks_to_frames(&self, ticks: u64, sample_rate: u32) -> usize {
        if let Some(tb) = self.time_base {
            if let Some(time) = tb.calc_duration(Duration::from(ticks)) {
                return (time.as_secs_f64() * sample_rate as f64).round() as usize;
            }
        }
        ticks as usize
    }
}

fn compute_duration_secs(
    track_duration: Option<Duration>,
    time_base: Option<TimeBase>,
    num_frames: Option<u64>,
    sample_rate: Option<u32>,
) -> Option<f64> {
    if let (Some(dur), Some(tb)) = (track_duration, time_base) {
        if let Some(t) = tb.calc_duration(dur) {
            let secs = t.as_secs_f64();
            if secs.is_finite() && secs >= 0.0 {
                return Some(secs);
            }
        }
    }
    if let (Some(frames), Some(rate)) = (num_frames, sample_rate) {
        if rate > 0 {
            return Some(frames as f64 / rate as f64);
        }
    }
    None
}

fn extract_metadata_from_log(
    log: &mut symphonia::core::meta::Metadata<'_>,
) -> (Option<String>, Option<String>, Option<String>) {
    let mut title = None;
    let mut artist = None;
    let mut album = None;

    let mut inspect_rev = |rev: &symphonia::core::meta::MetadataRevision| {
        let all_tags = rev
            .media
            .tags
            .iter()
            .chain(rev.per_track.iter().flat_map(|pt| pt.metadata.tags.iter()));
        for tag in all_tags {
            if let Some(std_tag) = &tag.std {
                match std_tag {
                    StandardTag::TrackTitle(v) if title.is_none() && !v.trim().is_empty() => {
                        title = Some(v.trim().to_string());
                    }
                    StandardTag::Artist(v) if artist.is_none() && !v.trim().is_empty() => {
                        artist = Some(v.trim().to_string());
                    }
                    StandardTag::AlbumArtist(v) if artist.is_none() && !v.trim().is_empty() => {
                        artist = Some(v.trim().to_string());
                    }
                    StandardTag::Album(v) if album.is_none() && !v.trim().is_empty() => {
                        album = Some(v.trim().to_string());
                    }
                    _ => {}
                }
            }
        }
    };

    if let Some(rev) = log.current() {
        inspect_rev(rev);
    }
    while !log.is_latest() {
        if let Some(rev) = log.pop() {
            inspect_rev(&rev);
        }
        if let Some(rev) = log.current() {
            inspect_rev(rev);
        }
    }

    (title, artist, album)
}

fn codec_to_audio_format(codec: AudioCodecId) -> Option<AudioFormat> {
    if codec == CODEC_ID_MP1 || codec == CODEC_ID_MP2 || codec == CODEC_ID_MP3 {
        Some(AudioFormat::Mp3)
    } else if codec == CODEC_ID_FLAC {
        Some(AudioFormat::Flac)
    } else if codec == CODEC_ID_VORBIS {
        Some(AudioFormat::Ogg)
    } else if codec == CODEC_ID_AAC {
        Some(AudioFormat::Aac)
    } else if codec == CODEC_ID_OPUS {
        Some(AudioFormat::Opus)
    } else if is_pcm_or_adpcm(codec) {
        Some(AudioFormat::Wav)
    } else {
        None
    }
}

fn is_pcm_or_adpcm(codec: AudioCodecId) -> bool {
    matches!(
        codec,
        CODEC_ID_PCM_S8
            | CODEC_ID_PCM_U8
            | CODEC_ID_PCM_S16LE
            | CODEC_ID_PCM_S16BE
            | CODEC_ID_PCM_U16LE
            | CODEC_ID_PCM_U16BE
            | CODEC_ID_PCM_S24LE
            | CODEC_ID_PCM_S24BE
            | CODEC_ID_PCM_U24LE
            | CODEC_ID_PCM_U24BE
            | CODEC_ID_PCM_S32LE
            | CODEC_ID_PCM_S32BE
            | CODEC_ID_PCM_U32LE
            | CODEC_ID_PCM_U32BE
            | CODEC_ID_PCM_F32LE
            | CODEC_ID_PCM_F32BE
            | CODEC_ID_PCM_F64LE
            | CODEC_ID_PCM_F64BE
            | CODEC_ID_ADPCM_MS
            | CODEC_ID_ADPCM_IMA_WAV
    )
}

fn codec_display_name(codec: AudioCodecId, format: Option<AudioFormat>) -> String {
    if codec == CODEC_ID_ALAC {
        return "ALAC".to_string();
    }
    match format {
        Some(AudioFormat::Mp3) => "MP3".to_string(),
        Some(AudioFormat::Flac) => "FLAC".to_string(),
        Some(AudioFormat::Wav) => "WAV".to_string(),
        Some(AudioFormat::Ogg) => "OGG".to_string(),
        Some(AudioFormat::Aac) => "AAC".to_string(),
        Some(AudioFormat::Opus) => "OPUS".to_string(),
        None => codec.to_string(),
    }
}
