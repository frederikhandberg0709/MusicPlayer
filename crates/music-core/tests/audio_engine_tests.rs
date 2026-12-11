use std::f32::consts::PI;
use std::io::Cursor;
use std::path::PathBuf;
use std::thread;
use std::time::{Duration, Instant};

use music_core::audio::{
    remix_interleaved_to_channels, AudioDecoder, AudioEngine, AudioError, HeadlessSinkHandle,
    OutputSpec, PlaybackState, StreamingResampler,
};
use music_core::AudioFormat;

fn fixture_path(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests")
        .join("fixtures")
        .join(name)
}

/// Computes Goertzel DFT magnitude for `target_freq_hz` on channel 0 of interleaved PCM.
fn frequency_magnitude(interleaved: &[f32], channels: usize, sample_rate: u32, target_freq_hz: f32) -> f32 {
    let frames = interleaved.len() / channels.max(1);
    if frames == 0 || sample_rate == 0 {
        return 0.0;
    }
    let omega = 2.0 * PI * target_freq_hz / sample_rate as f32;
    let coeff = 2.0 * omega.cos();
    let mut s_prev = 0.0_f32;
    let mut s_prev2 = 0.0_f32;

    for frame in 0..frames {
        let sample = interleaved[frame * channels];
        let s = sample + coeff * s_prev - s_prev2;
        s_prev2 = s_prev;
        s_prev = s;
    }

    let power = (s_prev2 * s_prev2 + s_prev * s_prev - coeff * s_prev * s_prev2).max(0.0);
    power.sqrt() / frames as f32
}

fn rms(samples: &[f32]) -> f32 {
    if samples.is_empty() {
        return 0.0;
    }
    let sum_sq: f64 = samples.iter().map(|&s| (s as f64) * (s as f64)).sum();
    (sum_sq / samples.len() as f64).sqrt() as f32
}

/// Largest jump between consecutive samples on channel 0. A click is a jump far larger than
/// a smooth tone ever makes (440 Hz at full scale moves < 0.06 per sample at 48 kHz).
fn max_step(interleaved: &[f32], channels: usize) -> f32 {
    interleaved
        .iter()
        .step_by(channels.max(1))
        .zip(interleaved.iter().step_by(channels.max(1)).skip(1))
        .map(|(a, b)| (b - a).abs())
        .fold(0.0, f32::max)
}

/// Pulls output the way a device would until the engine stops the sink after its fade-out.
fn render_until_sink_stops(sink: &HeadlessSinkHandle) -> Vec<f32> {
    let deadline = Instant::now() + Duration::from_secs(2);
    let mut rendered = Vec::new();
    while sink.is_running() {
        assert!(Instant::now() < deadline, "sink never stopped after the fade-out");
        rendered.extend_from_slice(&sink.pull_frames(480));
        thread::sleep(Duration::from_millis(1));
    }
    rendered
}

fn collect_decoded_window(decoder: &mut AudioDecoder, target_secs: f64) -> (Vec<f32>, f64, u32, usize) {
    let mut samples = Vec::new();
    let mut first_pos = None;
    let mut rate = decoder.info().sample_rate;
    let mut channels = decoder.info().channels;

    while let Some(pkt) = decoder.next_packet().expect("decode packet") {
        if first_pos.is_none() {
            first_pos = Some(pkt.position_secs);
            rate = pkt.sample_rate;
            channels = pkt.channels;
        }
        samples.extend_from_slice(&pkt.samples);
        let decoded_secs = (samples.len() / channels.max(1)) as f64 / rate.max(1) as f64;
        if decoded_secs >= target_secs {
            break;
        }
    }

    (samples, first_pos.unwrap_or(0.0), rate, channels)
}

#[test]
fn probes_and_decodes_all_six_supported_formats() {
    let cases = [
        ("tone_cbr.mp3", AudioFormat::Mp3, 44_100, 2, Some("Test Tone CBR MP3")),
        ("tone_vbr.mp3", AudioFormat::Mp3, 44_100, 2, Some("Test Tone VBR MP3")),
        ("tone.flac", AudioFormat::Flac, 44_100, 2, Some("Test Tone FLAC")),
        ("tone.wav", AudioFormat::Wav, 16_000, 1, None),
        ("tone.ogg", AudioFormat::Ogg, 44_100, 2, Some("Test Tone OGG")),
        ("tone.m4a", AudioFormat::Aac, 44_100, 2, Some("Test Tone AAC")),
        ("tone.opus", AudioFormat::Opus, 48_000, 2, Some("Test Tone OPUS")),
    ];

    for (file, expected_format, expected_rate, expected_channels, expected_title) in cases {
        let mut decoder =
            AudioDecoder::open_path(fixture_path(file)).unwrap_or_else(|e| panic!("open {file}: {e}"));
        let info = decoder.info().clone();

        assert_eq!(info.format, Some(expected_format), "format mismatch for {file}");
        assert_eq!(info.sample_rate, expected_rate, "sample rate mismatch for {file}");
        assert_eq!(info.channels, expected_channels, "channel mismatch for {file}");
        if let Some(title) = expected_title {
            assert_eq!(
                info.title.as_deref(),
                Some(title),
                "title metadata mismatch for {file}"
            );
            assert_eq!(
                info.artist.as_deref(),
                Some("Signal Lab"),
                "artist metadata mismatch for {file}"
            );
        }

        let mut total_frames = 0usize;
        let mut energy_samples = Vec::new();
        while let Some(pkt) = decoder
            .next_packet()
            .unwrap_or_else(|e| panic!("decode {file}: {e}"))
        {
            assert_eq!(pkt.channels, expected_channels);
            assert_eq!(pkt.sample_rate, expected_rate);
            total_frames += pkt.frames();
            if energy_samples.len() < 4096 {
                energy_samples.extend_from_slice(&pkt.samples);
            }
        }

        let decoded_secs = total_frames as f64 / expected_rate as f64;
        assert!(
            (1.75..=2.25).contains(&decoded_secs),
            "{file}: unexpected decoded duration {decoded_secs:.3}s"
        );
        assert!(
            rms(&energy_samples) > 0.1,
            "{file}: decoded audio appears silent (rms={})",
            rms(&energy_samples)
        );
    }
}

#[test]
fn accurate_seeking_across_cbr_vbr_mp3_flac_and_other_formats() {
    // All fixtures contain 440 Hz during [0.0s, 1.0s) and 880 Hz during [1.0s, 2.0s).
    let seek_files = [
        "tone_cbr.mp3",
        "tone_vbr.mp3",
        "tone.flac",
        "tone.wav",
        "tone.ogg",
        "tone.m4a",
        "tone.opus",
    ];

    for file in seek_files {
        let mut decoder =
            AudioDecoder::open_path(fixture_path(file)).unwrap_or_else(|e| panic!("open {file}: {e}"));

        // Seek forward into the 880 Hz segment.
        let resolved_fwd = decoder
            .seek(1.25)
            .unwrap_or_else(|e| panic!("forward seek {file}: {e}"));
        assert!(
            (resolved_fwd - 1.25).abs() < 0.1,
            "{file}: forward seek resolved to {resolved_fwd:.3}s"
        );

        let (fwd_samples, fwd_pos, rate, ch) = collect_decoded_window(&mut decoder, 0.25);
        assert!(
            (fwd_pos - 1.25).abs() < 0.15,
            "{file}: first decoded packet after forward seek at {fwd_pos:.3}s"
        );
        let mag_440 = frequency_magnitude(&fwd_samples, ch, rate, 440.0);
        let mag_880 = frequency_magnitude(&fwd_samples, ch, rate, 880.0);
        assert!(
            mag_880 > mag_440 * 3.0 && mag_880 > 0.1,
            "{file}: expected 880 Hz after seeking to 1.25s (mag_440={mag_440:.4}, mag_880={mag_880:.4})"
        );

        // Seek backward into the 440 Hz segment.
        let resolved_back = decoder
            .seek(0.25)
            .unwrap_or_else(|e| panic!("backward seek {file}: {e}"));
        assert!(
            (resolved_back - 0.25).abs() < 0.1,
            "{file}: backward seek resolved to {resolved_back:.3}s"
        );

        let (back_samples, back_pos, rate, ch) = collect_decoded_window(&mut decoder, 0.25);
        assert!(
            (back_pos - 0.25).abs() < 0.15,
            "{file}: first decoded packet after backward seek at {back_pos:.3}s"
        );
        let mag_440 = frequency_magnitude(&back_samples, ch, rate, 440.0);
        let mag_880 = frequency_magnitude(&back_samples, ch, rate, 880.0);
        assert!(
            mag_440 > mag_880 * 3.0 && mag_440 > 0.1,
            "{file}: expected 440 Hz after seeking back to 0.25s (mag_440={mag_440:.4}, mag_880={mag_880:.4})"
        );
    }
}

#[test]
fn channel_remix_and_resampler_preserve_signal_and_speed_ratio() {
    // Mono -> stereo remix.
    let mono = [0.25_f32, -0.5, 0.75];
    let mut stereo = Vec::new();
    remix_interleaved_to_channels(&mono, 1, 2, &mut stereo);
    assert_eq!(stereo, vec![0.25, 0.25, -0.5, -0.5, 0.75, 0.75]);

    // Stereo -> mono remix.
    let mut back_mono = Vec::new();
    remix_interleaved_to_channels(&[1.0, 0.0, 0.5, 0.5], 2, 1, &mut back_mono);
    assert_eq!(back_mono, vec![0.5, 0.5]);

    // Resample 16 kHz stereo 440 Hz sine -> 48 kHz stereo at 1.0x and verify 440 Hz is preserved.
    let src_rate = 16_000u32;
    let dst_rate = 48_000u32;
    let src_frames = src_rate as usize / 2; // 0.5s
    let mut input = Vec::with_capacity(src_frames * 2);
    for i in 0..src_frames {
        let s = (2.0 * PI * 440.0 * i as f32 / src_rate as f32).sin() * 0.5;
        input.push(s);
        input.push(s);
    }

    let mut resampler = StreamingResampler::new(2);
    let mut out_1x = Vec::new();
    resampler.process(&input, src_rate, dst_rate, 1.0, &mut out_1x);
    resampler.flush(src_rate, dst_rate, 1.0, &mut out_1x);

    let out_1x_frames = out_1x.len() / 2;
    assert!(
        (out_1x_frames as isize - (dst_rate as isize / 2)).abs() <= 4,
        "unexpected resampled frame count: {out_1x_frames}"
    );
    let mag_440 = frequency_magnitude(&out_1x, 2, dst_rate, 440.0);
    let mag_880 = frequency_magnitude(&out_1x, 2, dst_rate, 880.0);
    assert!(mag_440 > 0.2 && mag_440 > mag_880 * 10.0);

    // At 2.0x playback speed, output frame count halves and tone frequency doubles to 880 Hz.
    resampler.reset(0);
    let mut out_2x = Vec::new();
    resampler.process(&input, src_rate, dst_rate, 2.0, &mut out_2x);
    resampler.flush(src_rate, dst_rate, 2.0, &mut out_2x);

    let out_2x_frames = out_2x.len() / 2;
    assert!(
        (out_2x_frames as isize - (dst_rate as isize / 4)).abs() <= 4,
        "unexpected 2x speed frame count: {out_2x_frames}"
    );
    let mag_880_2x = frequency_magnitude(&out_2x, 2, dst_rate, 880.0);
    assert!(mag_880_2x > 0.2, "2x playback speed should shift 440 Hz to 880 Hz");
}

#[test]
fn headless_engine_transport_transitions_seek_volume_speed_and_eof() {
    let spec = OutputSpec {
        sample_rate: 48_000,
        channels: 2,
    };
    let (engine, sink) = AudioEngine::with_headless_sink(spec);

    // Initial state: no track loaded.
    assert_eq!(engine.state(), PlaybackState::Stopped);
    assert!(matches!(engine.play(), Err(AudioError::NoTrackLoaded)));
    assert!(matches!(engine.seek(0.5), Err(AudioError::NoTrackLoaded)));

    // Load lossless FLAC fixture (44.1 kHz stereo -> resampled to 48 kHz stereo).
    let info = engine.load_file(fixture_path("tone.flac")).expect("load flac");
    assert_eq!(info.format, Some(AudioFormat::Flac));
    assert_eq!(engine.state(), PlaybackState::Stopped);

    // Start playback and pull ~0.35s of audio.
    engine.play().expect("play");
    assert_eq!(engine.state(), PlaybackState::Playing);
    assert!(sink.is_running());

    let mut played_initial = Vec::new();
    for _ in 0..35 {
        let block = sink.pull_frames(480); // 10 ms
        played_initial.extend_from_slice(&block);
        thread::sleep(Duration::from_millis(2));
    }
    let rms_full = rms(&played_initial[4800..]); // skip initial 50ms fade-in
    assert!(rms_full > 0.15, "expected audible output at volume 1.0, got rms={rms_full}");

    let snap_playing = engine.snapshot();
    assert_eq!(snap_playing.state, PlaybackState::Playing);
    assert!(
        snap_playing.position_secs > 0.15 && snap_playing.position_secs < 0.7,
        "expected progress to advance, got {:.3}s",
        snap_playing.position_secs
    );

    // Pause fades out instead of cutting off, stops the device once silent, then stays silent.
    engine.pause().expect("pause");
    assert_eq!(engine.state(), PlaybackState::Paused);
    let fade_out = render_until_sink_stops(&sink);
    assert!(
        rms(&fade_out[..960]) > 0.05,
        "pause must fade out rather than cut straight to silence"
    );
    assert_eq!(
        rms(&fade_out[fade_out.len() - 960..]),
        0.0,
        "output must be silent before the device is stopped"
    );
    let mut around_pause = played_initial.clone();
    around_pause.extend_from_slice(&fade_out);
    let step = max_step(&around_pause, 2);
    assert!(step < 0.03, "fade-in and pause must be click-free, max step {step:.4}");
    let paused_block = sink.pull_frames(480);
    assert_eq!(rms(&paused_block), 0.0, "paused output must be silent");

    // Seek while paused updates position immediately and resumes into the 880 Hz region.
    let resolved = engine.seek(1.25).expect("seek while paused");
    assert!((resolved - 1.25).abs() < 0.05);
    assert_eq!(engine.state(), PlaybackState::Paused);
    assert!((engine.snapshot().position_secs - 1.25).abs() < 0.05);

    // Lower volume to 0.25 and resume playback.
    engine.set_volume(0.25);
    engine.play().expect("resume");
    let mut played_quiet = Vec::new();
    for _ in 0..25 {
        let block = sink.pull_frames(480);
        played_quiet.extend_from_slice(&block);
        thread::sleep(Duration::from_millis(2));
    }
    let steady_quiet = &played_quiet[4800..];
    let rms_quiet = rms(steady_quiet);
    assert!(
        rms_quiet > 0.02 && rms_quiet < rms_full * 0.45,
        "expected volume 0.25 to attenuate output (full={rms_full:.4}, quiet={rms_quiet:.4})"
    );
    let mag_440 = frequency_magnitude(steady_quiet, 2, 48_000, 440.0);
    let mag_880 = frequency_magnitude(steady_quiet, 2, 48_000, 880.0);
    assert!(
        mag_880 > mag_440 * 3.0,
        "resumed playback after seek(1.25) must be 880 Hz (440={mag_440:.4}, 880={mag_880:.4})"
    );

    // Speed up to 2.0x and drain to EOF to verify automatic Stopped transition.
    engine.set_volume(1.0);
    engine.set_playback_speed(2.0);
    let deadline = Instant::now() + Duration::from_secs(3);
    while engine.state() == PlaybackState::Playing && Instant::now() < deadline {
        let _ = sink.pull_frames(960);
        thread::sleep(Duration::from_millis(2));
    }
    assert_eq!(
        engine.state(),
        PlaybackState::Stopped,
        "engine should transition to Stopped automatically at EOF"
    );

    // Pressing Play after EOF rewinds and replays cleanly at 1.0x speed.
    engine.set_playback_speed(1.0);
    engine.play().expect("replay after eof");
    assert_eq!(engine.state(), PlaybackState::Playing);
    let mut replay_buf = Vec::new();
    for _ in 0..20 {
        replay_buf.extend_from_slice(&sink.pull_frames(480));
        thread::sleep(Duration::from_millis(2));
    }
    let mag_440_replay = frequency_magnitude(&replay_buf[2400..], 2, 48_000, 440.0);
    let mag_880_replay = frequency_magnitude(&replay_buf[2400..], 2, 48_000, 880.0);
    assert!(
        mag_440_replay > 0.1 && mag_440_replay > mag_880_replay * 3.0,
        "replay after EOF should restart at 0.0s (440 Hz), got 440={mag_440_replay:.4}, 880={mag_880_replay:.4}"
    );

    // Stop resets position to 0.0 and pauses sink after fading out.
    engine.stop().expect("stop");
    assert_eq!(engine.state(), PlaybackState::Stopped);
    assert_eq!(engine.snapshot().position_secs, 0.0);
    let mut around_stop = replay_buf.clone();
    around_stop.extend_from_slice(&render_until_sink_stops(&sink));
    let step = max_step(&around_stop, 2);
    assert!(step < 0.03, "stop must be click-free, max step {step:.4}");
    assert!(!sink.is_running());
}

#[test]
fn live_seek_while_playing_discards_stale_chunks_immediately() {
    let spec = OutputSpec {
        sample_rate: 48_000,
        channels: 2,
    };
    let (engine, sink) = AudioEngine::with_headless_sink(spec);

    for file in ["tone_vbr.mp3", "tone.flac"] {
        engine.load_file(fixture_path(file)).expect("load track");
        engine.play().expect("start playback");

        // Let the ring buffer fill with initial 440 Hz audio and pull a small slice the way a
        // device does (the previous track's leftover audio fades out first).
        thread::sleep(Duration::from_millis(20));
        let mut pre_seek = Vec::new();
        for _ in 0..10 {
            pre_seek.extend_from_slice(&sink.pull_frames(480));
            thread::sleep(Duration::from_millis(2));
        }
        assert!(
            rms(&pre_seek[4800..]) > 0.1,
            "{file}: pre-seek playback should be audible"
        );

        // Seek live while still playing to 1.35s (880 Hz region).
        let target = engine.seek(1.35).expect("live seek");
        assert!((target - 1.35).abs() < 0.1, "{file}: target={target}");
        assert_eq!(engine.state(), PlaybackState::Playing);

        let mut post_seek = Vec::new();
        for _ in 0..25 {
            post_seek.extend_from_slice(&sink.pull_frames(480));
            thread::sleep(Duration::from_millis(2));
        }

        let mut around_seek = pre_seek.clone();
        around_seek.extend_from_slice(&post_seek);
        let step = max_step(&around_seek, 2);
        assert!(step < 0.06, "{file}: live seek must fade, not click (max step {step:.4})");

        let steady = &post_seek[4800..];
        let mag_440 = frequency_magnitude(steady, 2, 48_000, 440.0);
        let mag_880 = frequency_magnitude(steady, 2, 48_000, 880.0);
        assert!(
            mag_880 > mag_440 * 3.0 && mag_880 > 0.1,
            "{file}: live seek while playing must switch immediately to 880 Hz (440={mag_440:.4}, 880={mag_880:.4})"
        );

        let snap = engine.snapshot();
        assert!(
            snap.position_secs >= 1.30 && snap.position_secs <= 1.90,
            "{file}: live seek progress should track near 1.35s+, got {:.3}s",
            snap.position_secs
        );

        engine.stop().expect("stop");
        render_until_sink_stops(&sink);
    }
}

#[test]
fn rejects_corrupt_audio_stream_cleanly() {
    let garbage = Box::new(Cursor::new(vec![0xDE, 0xAD, 0xBE, 0xEF, 0x00, 0x11, 0x22]));
    let res = AudioDecoder::open_media_source(garbage, Some("mp3"), None);
    assert!(res.is_err(), "corrupt bytes must fail cleanly with AudioError");
}

fn wait_for_completed_load(engine: &AudioEngine, id: u64) -> music_core::audio::PlaybackSnapshot {
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let snap = engine.snapshot();
        if snap.completed_load_id == id {
            return snap;
        }
        assert!(Instant::now() < deadline, "load {id} did not complete");
        thread::sleep(Duration::from_millis(2));
    }
}

#[test]
fn async_load_returns_immediately_and_autoplays_once_opened() {
    let spec = OutputSpec {
        sample_rate: 48_000,
        channels: 2,
    };
    let (engine, sink) = AudioEngine::with_headless_sink(spec);

    let id = engine
        .load_file_async(fixture_path("tone.flac"), true)
        .expect("request load");
    let snap = wait_for_completed_load(&engine, id);
    assert!(!snap.loading);
    assert!(snap.completed_load_error.is_none());
    assert_eq!(snap.state, PlaybackState::Playing);
    assert!(snap.track_info.is_some());
    assert!(sink.is_running());

    // A missing file reports its error against the request id and leaves playback stopped.
    let missing = engine
        .load_file_async(fixture_path("does-not-exist.flac"), true)
        .expect("request load");
    let snap = wait_for_completed_load(&engine, missing);
    assert!(snap.completed_load_error.is_some());
    assert_eq!(snap.state, PlaybackState::Stopped);
    render_until_sink_stops(&sink);
}

#[test]
fn rapid_async_loads_only_install_the_latest_request() {
    let spec = OutputSpec {
        sample_rate: 48_000,
        channels: 2,
    };
    let (engine, _sink) = AudioEngine::with_headless_sink(spec);

    let files = ["tone.flac", "tone.wav", "tone_cbr.mp3", "tone.ogg", "tone.opus"];
    let mut last = 0;
    for round in 0..20 {
        last = engine
            .load_file_async(fixture_path(files[round % files.len()]), true)
            .expect("request load");
    }
    let snap = wait_for_completed_load(&engine, last);
    assert_eq!(snap.state, PlaybackState::Playing);
    assert_eq!(
        snap.track_info.as_ref().and_then(|info| info.format),
        Some(AudioFormat::Opus)
    );

    // Pausing while a load is in flight cancels its autoplay.
    let id = engine
        .load_file_async(fixture_path("tone.flac"), true)
        .expect("request load");
    engine.pause().expect("pause while loading");
    let snap = wait_for_completed_load(&engine, id);
    assert_ne!(snap.state, PlaybackState::Playing);
}

/// A file whose open blocks (like an iCloud Drive file that is still downloading) must not
/// hold up the track the user skips to next.
#[cfg(unix)]
#[test]
fn stalled_file_open_does_not_block_the_next_load() {
    let dir = std::env::temp_dir().join(format!("music-core-stall-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let fifo = dir.join("stalled.flac");
    let _ = std::fs::remove_file(&fifo);
    // Opening a FIFO for reading blocks until a writer appears.
    let status = std::process::Command::new("mkfifo").arg(&fifo).status().unwrap();
    assert!(status.success());

    let spec = OutputSpec {
        sample_rate: 48_000,
        channels: 2,
    };
    let (engine, _sink) = AudioEngine::with_headless_sink(spec);

    let stalled = engine.load_file_async(&fifo, true).expect("request stalled load");
    thread::sleep(Duration::from_millis(50));
    assert!(engine.snapshot().loading);

    let started = Instant::now();
    let id = engine
        .load_file_async(fixture_path("tone.flac"), true)
        .expect("request load");
    let snap = wait_for_completed_load(&engine, id);
    assert!(
        started.elapsed() < Duration::from_secs(2),
        "next load waited behind the stalled one: {:?}",
        started.elapsed()
    );
    assert_eq!(snap.state, PlaybackState::Playing);
    assert!(snap.completed_load_error.is_none());

    // Release the stalled open; its late result must not replace the playing track.
    drop(std::fs::OpenOptions::new().write(true).open(&fifo).unwrap());
    thread::sleep(Duration::from_millis(100));
    let snap = engine.snapshot();
    assert_eq!(snap.completed_load_id, id);
    assert_ne!(snap.completed_load_id, stalled);
    assert_eq!(snap.state, PlaybackState::Playing);
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn nonblocking_transport_reports_intended_state_and_settles() {
    let spec = OutputSpec {
        sample_rate: 48_000,
        channels: 2,
    };
    let (engine, sink) = AudioEngine::with_headless_sink(spec);

    // Without a track, the intent shows briefly and the failure lands in `last_error`.
    engine.play_nonblocking().expect("send play");
    let deadline = Instant::now() + Duration::from_secs(5);
    while engine.snapshot().last_error.is_none() {
        assert!(Instant::now() < deadline, "play without a track reported no error");
        thread::sleep(Duration::from_millis(2));
    }
    assert_eq!(engine.state(), PlaybackState::Stopped);

    engine.load_file(fixture_path("tone.flac")).expect("load");
    // Rapid toggles alternate on the intended state, not on what the worker has caught up to.
    assert_eq!(engine.toggle_play_pause_nonblocking().unwrap(), PlaybackState::Playing);
    assert_eq!(engine.state(), PlaybackState::Playing);
    assert_eq!(engine.toggle_play_pause_nonblocking().unwrap(), PlaybackState::Paused);
    assert_eq!(engine.toggle_play_pause_nonblocking().unwrap(), PlaybackState::Playing);

    let deadline = Instant::now() + Duration::from_secs(5);
    while !sink.is_running() {
        assert!(Instant::now() < deadline, "playback never started");
        thread::sleep(Duration::from_millis(2));
    }
    assert_eq!(engine.snapshot().state, PlaybackState::Playing);

    engine.pause_nonblocking().expect("send pause");
    assert_eq!(engine.state(), PlaybackState::Paused);
    let deadline = Instant::now() + Duration::from_secs(5);
    while sink.is_running() {
        assert!(Instant::now() < deadline, "pause never applied");
        let _ = sink.pull_frames(480);
        thread::sleep(Duration::from_millis(2));
    }
    assert_eq!(engine.snapshot().state, PlaybackState::Paused);
}
