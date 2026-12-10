use std::f64::consts::PI;
use std::path::PathBuf;
use std::thread;
use std::time::Duration;

use tempfile::TempDir;

use music_core::{
    profile_frequency_response_db, AudioEngine, BiquadCoeffs, EqProfile, LibraryError,
    LibraryService, OutputSpec, StoragePaths, TenBandEqProcessor, TEN_BAND_FREQUENCIES_HZ,
};

fn fixture_path(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests")
        .join("fixtures")
        .join(name)
}

fn generate_stereo_sine(freq_hz: f64, sample_rate: u32, frames: usize, amplitude: f32) -> Vec<f32> {
    let mut out = Vec::with_capacity(frames * 2);
    for i in 0..frames {
        let phase = 2.0 * PI * freq_hz * (i as f64) / (sample_rate as f64);
        let s = (phase.sin() as f32) * amplitude;
        out.push(s);
        out.push(s);
    }
    out
}

fn measure_rms_left(interleaved_stereo: &[f32], skip_frames: usize) -> f64 {
    let mut sum_sq = 0.0_f64;
    let mut count = 0usize;
    for chunk in interleaved_stereo.chunks_exact(2).skip(skip_frames) {
        let s = f64::from(chunk[0]);
        sum_sq += s * s;
        count += 1;
    }
    (sum_sq / (count.max(1) as f64)).sqrt()
}

/// Exit criterion:
/// "DSP unit tests verify biquad frequency response"
#[test]
fn biquad_peaking_eq_matches_expected_frequency_response() {
    let sample_rate = 48_000.0;

    // Analytical checks across multiple bands.
    let boost_1k = BiquadCoeffs::peaking_eq(1000.0, 6.0, 1.41, sample_rate);
    assert!(
        (boost_1k.magnitude_db(1000.0, sample_rate) - 6.0).abs() < 0.05,
        "1 kHz +6 dB peaking filter should gain +6 dB at center frequency"
    );
    assert!(
        boost_1k.magnitude_db(62.5, sample_rate).abs() < 0.15,
        "1 kHz peaking filter should leave distant bass frequency near 0 dB"
    );
    assert!(
        boost_1k.magnitude_db(16_000.0, sample_rate).abs() < 0.25,
        "1 kHz peaking filter should leave distant treble frequency near 0 dB"
    );

    let cut_250 = BiquadCoeffs::peaking_eq(250.0, -6.0, 1.41, sample_rate);
    assert!(
        (cut_250.magnitude_db(250.0, sample_rate) + 6.0).abs() < 0.05,
        "250 Hz -6 dB peaking filter should cut -6 dB at center frequency"
    );

    // Time-domain sine-wave verification through the full 10-band processor.
    let sr_u32 = 48_000u32;
    let frames = 16_384;
    let settle_frames = 4_096;

    // Band 5 = 1000 Hz boosted by +6 dB, Band 3 = 250 Hz cut by -6 dB.
    let mut gains = [0.0_f32; 10];
    gains[3] = -6.0; // 250 Hz
    gains[5] = 6.0; // 1000 Hz
    let profile = EqProfile::from_ten_band_gains("Test Curve", 0.0, gains, false);

    let mut eq = TenBandEqProcessor::new(sr_u32, 2);
    eq.apply_profile(&profile, false);
    eq.snap_parameters();

    // Measure 1000 Hz boost
    let dry_1k = generate_stereo_sine(1000.0, sr_u32, frames, 0.2);
    let mut wet_1k = dry_1k.clone();
    eq.process_interleaved(&mut wet_1k);
    let gain_1k_db = 20.0
        * (measure_rms_left(&wet_1k, settle_frames) / measure_rms_left(&dry_1k, settle_frames))
            .log10();
    let expected_1k = profile_frequency_response_db(&profile, 1000.0, sample_rate);
    assert!(
        (gain_1k_db - expected_1k).abs() < 0.15,
        "measured 1 kHz gain {gain_1k_db:.3} dB vs expected {expected_1k:.3} dB"
    );

    // Measure 250 Hz cut
    eq.reset_state();
    let dry_250 = generate_stereo_sine(250.0, sr_u32, frames, 0.2);
    let mut wet_250 = dry_250.clone();
    eq.process_interleaved(&mut wet_250);
    let gain_250_db = 20.0
        * (measure_rms_left(&wet_250, settle_frames) / measure_rms_left(&dry_250, settle_frames))
            .log10();
    let expected_250 = profile_frequency_response_db(&profile, 250.0, sample_rate);
    assert!(
        (gain_250_db - expected_250).abs() < 0.15,
        "measured 250 Hz gain {gain_250_db:.3} dB vs expected {expected_250:.3} dB"
    );

    // Verify preamp gain scales broadband level accurately (-3 dB).
    let preamp_profile = EqProfile::from_ten_band_gains("Preamp Only", -3.0, [0.0; 10], false);
    eq.reset_state();
    eq.apply_profile(&preamp_profile, false);
    eq.snap_parameters();
    let mut wet_preamp = dry_1k.clone();
    eq.process_interleaved(&mut wet_preamp);
    let gain_preamp_db = 20.0
        * (measure_rms_left(&wet_preamp, settle_frames) / measure_rms_left(&dry_1k, settle_frames))
            .log10();
    assert!(
        (gain_preamp_db + 3.0).abs() < 0.05,
        "preamp -3 dB measured {gain_preamp_db:.3} dB"
    );
}

/// Exit criterion:
/// "confirm Flat/bypass output is transparent within floating-point tolerance."
#[test]
fn flat_preset_and_bypass_mode_are_transparent_within_floating_point_tolerance() {
    let sr = 48_000u32;
    let frames = 4096;
    let mut input = Vec::with_capacity(frames * 2);
    for i in 0..frames {
        let t = i as f64 / sr as f64;
        // Broadband multi-tone signal spanning bass, mids, and treble below limiter threshold.
        let l = (0.3 * (2.0 * PI * 62.5 * t).sin()
            + 0.25 * (2.0 * PI * 1000.0 * t).sin()
            + 0.2 * (2.0 * PI * 8000.0 * t).sin()) as f32;
        let r = (0.25 * (2.0 * PI * 125.0 * t).sin()
            + 0.3 * (2.0 * PI * 2000.0 * t).sin()
            + 0.15 * (2.0 * PI * 12000.0 * t).sin()) as f32;
        input.push(l);
        input.push(r);
    }

    // 1. Flat preset active (bypassed = false)
    let flat = EqProfile::built_in_by_name("Flat").expect("Flat preset");
    let mut eq = TenBandEqProcessor::new(sr, 2);
    eq.apply_profile(&flat, false);
    eq.snap_parameters();

    let mut flat_out = input.clone();
    eq.process_interleaved(&mut flat_out);
    let max_flat_diff = input
        .iter()
        .zip(flat_out.iter())
        .map(|(a, b)| (a - b).abs())
        .fold(0.0_f32, f32::max);
    assert!(
        max_flat_diff < 1e-6,
        "Flat preset output deviated by {max_flat_diff}"
    );

    // 2. Bypassed with extreme +12 dB preset configured
    let extreme = EqProfile::from_ten_band_gains("Extreme", 12.0, [12.0; 10], false);
    eq.apply_profile(&extreme, true);
    eq.snap_parameters();

    let mut bypass_out = input.clone();
    eq.process_interleaved(&mut bypass_out);
    let max_bypass_diff = input
        .iter()
        .zip(bypass_out.iter())
        .map(|(a, b)| (a - b).abs())
        .fold(0.0_f32, f32::max);
    assert!(
        max_bypass_diff < 1e-6,
        "Bypass output deviated by {max_bypass_diff}"
    );
}

/// Exit criterion:
/// "Dragging sliders or switching presets updates live audio smoothly with zero clicks, pops, or buffer underruns."
#[test]
fn live_slider_drags_preset_switches_and_bypass_toggles_are_click_free_and_clip_protected() {
    let sr = 48_000u32;
    let total_frames = 9_600; // 200 ms
    let dry = generate_stereo_sine(440.0, sr, total_frames, 0.25);

    let mut eq = TenBandEqProcessor::new(sr, 2);
    let flat = EqProfile::built_in_by_name("Flat").unwrap();
    let bass_boost = EqProfile::built_in_by_name("Bass Boost").unwrap();
    let rock = EqProfile::built_in_by_name("Rock").unwrap();

    eq.apply_profile(&flat, false);
    eq.snap_parameters();

    let mut out = dry.clone();
    // Process in 128-frame blocks, abruptly switching presets, dragging bands, and toggling bypass mid-stream.
    for (block_idx, block) in out.chunks_mut(128 * 2).enumerate() {
        match block_idx {
            10 => eq.apply_profile(&bass_boost, false),
            20 => {
                // Rapid slider drag on 500 Hz band (+12 dB -> -12 dB)
                let mut gains = bass_boost.ten_band_gains();
                gains[4] = 12.0;
                eq.set_targets(0.0, &TEN_BAND_FREQUENCIES_HZ, &gains, &[1.41; 10], false);
            }
            30 => eq.apply_profile(&rock, true),  // Toggle bypass ON mid-wave
            45 => eq.apply_profile(&rock, false), // Toggle bypass OFF mid-wave
            _ => {}
        }
        eq.process_interleaved(block);
    }

    // Measure max sample-to-sample jump on left channel.
    // For a 440 Hz sine even boosted by ~4x (amplitude ~0.95), max natural slope per sample is
    // 2*pi*440/48000 * 0.95 ≈ 0.055. A hard step/click would jump by 0.25–0.8+ in a single sample!
    let mut max_delta = 0.0_f32;
    let mut prev = out[0];
    for frame in out.chunks_exact(2).skip(1) {
        let s = frame[0];
        assert!(s.is_finite(), "DSP produced non-finite sample");
        assert!(s.abs() < 1.0, "DSP exceeded clipping ceiling: {s}");
        max_delta = max_delta.max((s - prev).abs());
        prev = s;
    }
    assert!(
        max_delta < 0.12,
        "detected abrupt discontinuity / click during live EQ transitions: max sample delta = {max_delta:.4}"
    );

    // Clipping protection test: drive hot 0.85 amplitude bass signal with +12 dB preamp + +12 dB bass boost.
    let hot = generate_stereo_sine(62.5, sr, 4_096, 0.85);
    let mut hot_out = hot.clone();
    let extreme = EqProfile::from_ten_band_gains("Overdrive", 12.0, [12.0; 10], false);
    let mut lim_eq = TenBandEqProcessor::new(sr, 2);
    lim_eq.apply_profile(&extreme, false);
    lim_eq.snap_parameters();
    lim_eq.process_interleaved(&mut hot_out);

    let peak = hot_out
        .iter()
        .map(|s| s.abs())
        .fold(0.0_f32, f32::max);
    assert!(
        peak > 0.90 && peak < 1.0,
        "clipping protection should limit hot boosted output cleanly below 1.0 (peak={peak:.4})"
    );
    assert!(
        lim_eq.limiter_gain() < 0.5,
        "limiter envelope should engage under +24 dB overdrive (limiter_gain={})",
        lim_eq.limiter_gain()
    );
}

#[test]
fn headless_audio_engine_applies_live_eq_presets_and_bypass_cleanly() {
    let spec = OutputSpec {
        sample_rate: 48_000,
        channels: 2,
    };
    let (engine, sink) = AudioEngine::with_headless_sink(spec);
    engine
        .load_file(fixture_path("tone.flac"))
        .expect("load fixture flac");
    engine.set_volume(1.0);
    engine.play().expect("play");

    // Wait briefly for ring buffer fill
    thread::sleep(Duration::from_millis(30));

    // Render with Flat
    let flat = EqProfile::built_in_by_name("Flat").unwrap();
    engine.set_eq_profile(&flat);
    engine.set_eq_bypass(false);
    let block_flat = sink.pull_frames(1024);
    assert!(block_flat.iter().all(|s| s.is_finite() && s.abs() <= 1.0));

    // Switch live to Bass Boost + preamp cut while playing
    let bass = EqProfile::built_in_by_name("Bass Boost").unwrap();
    engine.set_eq_profile(&bass);
    let block_eq = sink.pull_frames(2048);
    assert!(block_eq.iter().all(|s| s.is_finite() && s.abs() <= 1.0));
    assert!(measure_rms_left(&block_eq, 256) > 0.01);

    // Drag individual band & toggle bypass live
    engine.set_eq_band_gain_db(4, 9.0);
    engine.set_eq_preamp_db(-2.0);
    let _ = sink.pull_frames(1024);
    engine.set_eq_bypass(true);
    assert!(engine.eq_bypass());
    assert!(engine.snapshot().eq_bypassed);
    let block_bypass = sink.pull_frames(1024);
    assert!(block_bypass.iter().all(|s| s.is_finite() && s.abs() <= 1.0));
}

/// Exit criterion:
/// "Custom profiles persist across restarts without modifying built-in presets."
#[test]
fn custom_eq_profiles_and_bypass_persist_across_restarts_without_modifying_builtins() {
    let storage_dir = TempDir::new().expect("storage dir");
    let paths = StoragePaths::in_dir(storage_dir.path());

    {
        let service = LibraryService::open(paths.clone()).expect("open service");
        assert_eq!(service.all_eq_profiles().len(), 7);

        // Built-in presets cannot be edited, renamed, or deleted.
        assert!(matches!(
            service.update_custom_eq_profile("Rock", 5.0, [5.0; 10]),
            Err(LibraryError::EqProfile(_))
        ));
        assert!(matches!(
            service.rename_custom_eq_profile("Flat", "Not Flat"),
            Err(LibraryError::EqProfile(_))
        ));
        assert!(matches!(
            service.delete_custom_eq_profile("Bass Boost"),
            Err(LibraryError::EqProfile(_))
        ));

        // Create, edit, and rename a custom profile.
        let gains = [3.5, 2.5, 1.0, 0.0, -0.5, 1.5, 2.5, 3.0, 2.0, 1.0];
        let created = service
            .create_custom_eq_profile("Desk Speakers", -1.0, gains)
            .expect("create custom profile");
        assert!(!created.built_in);
        assert_eq!(service.settings().active_eq_preset, "Desk Speakers");

        let edited_gains = [4.0, 3.0, 1.0, 0.0, 0.0, 2.0, 3.0, 3.5, 2.5, 1.5];
        service
            .update_custom_eq_profile("Desk Speakers", -1.5, edited_gains)
            .expect("update custom");

        let renamed = service
            .rename_custom_eq_profile("Desk Speakers", "Nearfield Monitors")
            .expect("rename custom");
        assert_eq!(renamed.name, "Nearfield Monitors");
        assert_eq!(service.settings().active_eq_preset, "Nearfield Monitors");

        // Also persist bypass state.
        let mut settings = service.settings();
        settings.eq_bypassed = true;
        service
            .update_settings_blocking(settings)
            .expect("persist bypass");
    }

    // Reopen fresh LibraryService (simulating full app restart).
    let reopened = LibraryService::open(paths).expect("reopen service");
    let all = reopened.all_eq_profiles();
    assert_eq!(all.len(), 8);

    // Confirm all 7 built-in presets are completely unchanged.
    assert_eq!(&all[..7], EqProfile::built_in_presets().as_slice());

    // Confirm custom profile & bypass state persisted accurately.
    let custom = &all[7];
    assert_eq!(custom.name, "Nearfield Monitors");
    assert!(!custom.built_in);
    assert_eq!(custom.preamp_db, -1.5);
    assert_eq!(custom.bands[0].gain_db, 4.0);
    assert_eq!(reopened.settings().active_eq_preset, "Nearfield Monitors");
    assert!(reopened.settings().eq_bypassed);

    // Deleting active custom profile falls back cleanly to "Flat".
    reopened
        .delete_custom_eq_profile("Nearfield Monitors")
        .expect("delete custom");
    assert_eq!(reopened.all_eq_profiles().len(), 7);
    assert_eq!(reopened.settings().active_eq_preset, "Flat");
}
