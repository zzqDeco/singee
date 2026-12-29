//! Disposable JSON F0 and accompaniment reference-melody cache persistence (v2 with tracker tag).

use std::path::Path;

use serde::{Deserialize, Serialize};
use singee_mix::adapter as mix_adapter;
use singee_pitch::adapter as pitch_adapter;
use singee_pitch::infra::YinViterbiPitchEstimator;
use singee_project::infra::fs::{PITCH_REF_F0_CACHE_FILE, write_bytes_atomic};

use super::wav_io::{file_stamp, read_wav_mono};

pub(crate) const F0_CACHE_VERSION: u32 = 2;
pub(crate) const REF_F0_CACHE_VERSION: u32 = 2;
pub(crate) const TRACKER_YIN: &str = "yin";
pub(crate) const TRACKER_FCPE: &str = "fcpe";
pub(crate) const MIN_REF_VOCAL_ACTIVE_RMS: f64 = 0.003_981_071_7; // -48 dBFS

#[derive(Debug, Clone, Serialize, Deserialize)]
struct F0CacheFile {
    version: u32,
    #[serde(default = "default_tracker_yin")]
    tracker: String,
    source_kind: String,
    sample_rate_hz: u32,
    total_frames: u64,
    source_len_bytes: u64,
    source_mtime_secs: u64,
    source_mtime_nanos: u32,
    frames: Vec<[f32; 2]>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct RefF0CacheFile {
    version: u32,
    #[serde(default = "default_tracker_yin")]
    tracker: String,
    sample_rate_hz: u32,
    bgm_raw_len_bytes: u64,
    bgm_raw_mtime_secs: u64,
    bgm_raw_mtime_nanos: u32,
    bgm_inst_len_bytes: u64,
    bgm_inst_mtime_secs: u64,
    bgm_inst_mtime_nanos: u32,
    hop_ms: f64,
    frames: Vec<[f32; 2]>,
}

fn default_tracker_yin() -> String {
    TRACKER_YIN.to_owned()
}

pub(crate) fn analysis_hop_for_rate(sample_rate_hz: u32) -> usize {
    if sample_rate_hz == 48_000 {
        480
    } else {
        (480.0 * f64::from(sample_rate_hz) / 48_000.0)
            .round()
            .max(1.0) as usize
    }
}

pub(crate) fn has_fresh_fcpe_cache(
    cache_path: &Path,
    source_kind: &str,
    sample_rate_hz: u32,
    total_frames: u64,
    stamp: (u64, u64, u32),
) -> bool {
    let Ok(bytes) = std::fs::read(cache_path) else {
        return false;
    };
    let Ok(parsed) = serde_json::from_slice::<F0CacheFile>(&bytes) else {
        return false;
    };
    let expected = (total_frames as usize).div_ceil(analysis_hop_for_rate(sample_rate_hz));
    parsed.version == F0_CACHE_VERSION
        && parsed.tracker == TRACKER_FCPE
        && parsed.source_kind == source_kind
        && parsed.sample_rate_hz == sample_rate_hz
        && parsed.total_frames == total_frames
        && parsed.source_len_bytes == stamp.0
        && parsed.source_mtime_secs == stamp.1
        && parsed.source_mtime_nanos == stamp.2
        && parsed.frames.len() == expected
}

pub(crate) fn has_fresh_fcpe_ref_cache(
    cache_path: &Path,
    raw_stamp: (u64, u64, u32),
    inst_stamp: (u64, u64, u32),
) -> bool {
    if raw_stamp.0 == 0 || inst_stamp.0 == 0 {
        return false;
    }
    let Ok(bytes) = std::fs::read(cache_path) else {
        return false;
    };
    let Ok(parsed) = serde_json::from_slice::<RefF0CacheFile>(&bytes) else {
        return false;
    };
    parsed.version == REF_F0_CACHE_VERSION
        && parsed.tracker == TRACKER_FCPE
        && parsed.bgm_raw_len_bytes == raw_stamp.0
        && parsed.bgm_raw_mtime_secs == raw_stamp.1
        && parsed.bgm_raw_mtime_nanos == raw_stamp.2
        && parsed.bgm_inst_len_bytes == inst_stamp.0
        && parsed.bgm_inst_mtime_secs == inst_stamp.1
        && parsed.bgm_inst_mtime_nanos == inst_stamp.2
        && parsed.hop_ms.is_finite()
        && parsed.hop_ms > 0.0
        && !parsed.frames.is_empty()
}

pub(crate) fn try_load_f0_cache(
    cache_path: &Path,
    source_kind: &str,
    sample_rate_hz: u32,
    total_frames: u64,
    stamp: (u64, u64, u32),
    hop_ms: f64,
) -> Option<Vec<pitch_adapter::PitchFrame>> {
    let bytes = std::fs::read(cache_path).ok()?;
    let parsed: F0CacheFile = serde_json::from_slice(&bytes).ok()?;
    if parsed.version != F0_CACHE_VERSION
        || parsed.source_kind != source_kind
        || parsed.sample_rate_hz != sample_rate_hz
        || parsed.total_frames != total_frames
        || parsed.source_len_bytes != stamp.0
        || parsed.source_mtime_secs != stamp.1
        || parsed.source_mtime_nanos != stamp.2
    {
        return None;
    }
    let expected = (total_frames as usize).div_ceil(analysis_hop_for_rate(sample_rate_hz));
    if parsed.frames.len() != expected {
        return None;
    }
    Some(
        parsed
            .frames
            .into_iter()
            .enumerate()
            .map(|(k, pair)| pitch_adapter::PitchFrame {
                time_ms: k as f64 * hop_ms,
                frequency_hz: if pair[0].is_finite() { pair[0] } else { 0.0 },
                confidence: if pair[1].is_finite() {
                    pair[1].clamp(0.0, 1.0)
                } else {
                    0.0
                },
            })
            .collect(),
    )
}

pub(crate) fn save_f0_cache(
    cache_path: &Path,
    source_kind: &str,
    sample_rate_hz: u32,
    total_frames: u64,
    stamp: (u64, u64, u32),
    frames: &[pitch_adapter::PitchFrame],
) {
    save_f0_cache_with_tracker(
        cache_path,
        TRACKER_YIN,
        source_kind,
        sample_rate_hz,
        total_frames,
        stamp,
        frames,
    );
}

pub(crate) fn save_f0_cache_with_tracker(
    cache_path: &Path,
    tracker: &str,
    source_kind: &str,
    sample_rate_hz: u32,
    total_frames: u64,
    stamp: (u64, u64, u32),
    frames: &[pitch_adapter::PitchFrame],
) {
    let payload = F0CacheFile {
        version: F0_CACHE_VERSION,
        tracker: tracker.to_owned(),
        source_kind: source_kind.to_owned(),
        sample_rate_hz,
        total_frames,
        source_len_bytes: stamp.0,
        source_mtime_secs: stamp.1,
        source_mtime_nanos: stamp.2,
        frames: frames
            .iter()
            .map(|f| [f.frequency_hz, f.confidence])
            .collect(),
    };
    if let Ok(bytes) = serde_json::to_vec(&payload) {
        let _ = write_bytes_atomic(cache_path, &bytes);
    }
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn save_ref_f0_cache_with_tracker(
    cache_path: &Path,
    tracker: &str,
    sample_rate_hz: u32,
    raw_stamp: (u64, u64, u32),
    inst_stamp: (u64, u64, u32),
    hop_ms: f64,
    frames: &[pitch_adapter::PitchFrame],
) {
    let payload = RefF0CacheFile {
        version: REF_F0_CACHE_VERSION,
        tracker: tracker.to_owned(),
        sample_rate_hz,
        bgm_raw_len_bytes: raw_stamp.0,
        bgm_raw_mtime_secs: raw_stamp.1,
        bgm_raw_mtime_nanos: raw_stamp.2,
        bgm_inst_len_bytes: inst_stamp.0,
        bgm_inst_mtime_secs: inst_stamp.1,
        bgm_inst_mtime_nanos: inst_stamp.2,
        hop_ms,
        frames: frames
            .iter()
            .map(|f| [f.frequency_hz, f.confidence])
            .collect(),
    };
    if let Ok(bytes) = serde_json::to_vec(&payload) {
        let _ = write_bytes_atomic(cache_path, &bytes);
    }
}

pub(crate) fn load_or_extract_reference_vocal_f0(
    bundle_dir: &Path,
    bgm_raw_path: &Path,
    bgm_inst_path: &Path,
) -> Option<(Vec<pitch_adapter::PitchFrame>, f64)> {
    let raw_stamp = file_stamp(bgm_raw_path);
    let inst_stamp = file_stamp(bgm_inst_path);
    if raw_stamp.0 == 0 || inst_stamp.0 == 0 {
        return None;
    }

    let cache_path = bundle_dir.join(PITCH_REF_F0_CACHE_FILE);
    if let Ok(bytes) = std::fs::read(&cache_path)
        && let Ok(parsed) = serde_json::from_slice::<RefF0CacheFile>(&bytes)
        && parsed.version == REF_F0_CACHE_VERSION
        && parsed.bgm_raw_len_bytes == raw_stamp.0
        && parsed.bgm_raw_mtime_secs == raw_stamp.1
        && parsed.bgm_raw_mtime_nanos == raw_stamp.2
        && parsed.bgm_inst_len_bytes == inst_stamp.0
        && parsed.bgm_inst_mtime_secs == inst_stamp.1
        && parsed.bgm_inst_mtime_nanos == inst_stamp.2
        && parsed.hop_ms.is_finite()
        && parsed.hop_ms > 0.0
        && !parsed.frames.is_empty()
    {
        let hop_ms = parsed.hop_ms;
        let frames = parsed
            .frames
            .into_iter()
            .enumerate()
            .map(|(k, pair)| pitch_adapter::PitchFrame {
                time_ms: k as f64 * hop_ms,
                frequency_hz: if pair[0].is_finite() { pair[0] } else { 0.0 },
                confidence: if pair[1].is_finite() {
                    pair[1].clamp(0.0, 1.0)
                } else {
                    0.0
                },
            })
            .collect();
        return Some((frames, hop_ms));
    }

    let (bgm_raw, raw_sr, _) = read_wav_mono(bgm_raw_path).ok()?;
    let (bgm_inst, inst_sr, _) = read_wav_mono(bgm_inst_path).ok()?;
    if raw_sr == 0 || raw_sr != inst_sr {
        return None;
    }
    let min_len = bgm_raw.len().min(bgm_inst.len());
    if min_len == 0 {
        return None;
    }

    let mut orig_vocal = Vec::with_capacity(min_len);
    for i in 0..min_len {
        let diff = bgm_raw[i] - bgm_inst[i];
        orig_vocal.push(if diff.is_finite() { diff } else { 0.0 });
    }

    let ref_hop = analysis_hop_for_rate(raw_sr);
    let ref_hop_ms = ref_hop as f64 * 1000.0 / f64::from(raw_sr);
    let ref_rms = mix_adapter::measure_active_rms(&orig_vocal, raw_sr).ok()?;

    let frames = if ref_rms > MIN_REF_VOCAL_ACTIVE_RMS {
        let estimator = YinViterbiPitchEstimator::new();
        let estimated = pitch_adapter::estimate_f0(&estimator, &orig_vocal, raw_sr).ok()?;
        if !estimated.is_empty() {
            save_ref_f0_cache_with_tracker(
                &cache_path,
                TRACKER_YIN,
                raw_sr,
                raw_stamp,
                inst_stamp,
                ref_hop_ms,
                &estimated,
            );
        }
        estimated
    } else {
        Vec::new()
    };

    Some((frames, ref_hop_ms))
}
