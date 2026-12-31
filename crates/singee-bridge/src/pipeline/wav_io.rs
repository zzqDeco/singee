//! Non-RT WAV loading, atomic WAV writing, and aligned BGM blending helpers.

use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::UNIX_EPOCH;

use singee_project::adapter as project_adapter;
use singee_project::infra::fs::BGM_INSTRUMENTAL_CACHE_FILE;
use singee_project::infra::wav::{WavFloatReader, WavFloatWriter};

use crate::BridgeError;

pub(crate) const MAX_POLISH_FRAMES: u64 = 48_000 * 60 * 30;
static POLISH_TMP_COUNTER: AtomicU64 = AtomicU64::new(0);

pub(crate) fn file_stamp(path: &Path) -> (u64, u64, u32) {
    let Ok(meta) = std::fs::metadata(path) else {
        return (0, 0, 0);
    };
    let len = meta.len();
    let (secs, nanos) = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map_or((0, 0), |d| (d.as_secs(), d.subsec_nanos()));
    (len, secs, nanos)
}

pub(crate) fn read_wav_mono(path: &Path) -> Result<(Vec<f32>, u32, u64), BridgeError> {
    let mut reader = WavFloatReader::open(path).map_err(|_| BridgeError::IoFailure)?;
    let meta = reader.metadata();
    if meta.total_frames == 0 || meta.total_frames > MAX_POLISH_FRAMES || meta.sample_rate_hz == 0 {
        return Err(BridgeError::InvalidArgument);
    }
    let total_frames = meta.total_frames as usize;
    let channels = usize::from(meta.channels);
    let mut mono = Vec::with_capacity(total_frames);
    let mut chunk_buf = Vec::new();
    let mut raw_buf = Vec::new();
    let mut cursor = 0_u64;
    const BLOCK: usize = 16_384;
    while cursor < meta.total_frames {
        let read = reader
            .read_frames_into(cursor, BLOCK, &mut chunk_buf, &mut raw_buf)
            .map_err(|_| BridgeError::IoFailure)?;
        if read == 0 {
            break;
        }
        if channels == 1 {
            mono.extend_from_slice(&chunk_buf[..read]);
        } else {
            for frame in chunk_buf[..read * 2].as_chunks::<2>().0 {
                mono.push(0.5 * (frame[0] + frame[1]));
            }
        }
        cursor += read as u64;
    }
    Ok((mono, meta.sample_rate_hz, meta.total_frames))
}

pub(crate) fn read_wav_interleaved_stereo(
    path: &Path,
) -> Result<(Vec<f32>, u32, u64), BridgeError> {
    let mut reader = WavFloatReader::open(path).map_err(|_| BridgeError::IoFailure)?;
    let meta = reader.metadata();
    if meta.total_frames == 0 || meta.total_frames > MAX_POLISH_FRAMES || meta.sample_rate_hz == 0 {
        return Err(BridgeError::InvalidArgument);
    }
    let total_frames = meta.total_frames as usize;
    let channels = usize::from(meta.channels);
    let mut stereo = Vec::with_capacity(total_frames * 2);
    let mut chunk_buf = Vec::new();
    let mut raw_buf = Vec::new();
    let mut cursor = 0_u64;
    const BLOCK: usize = 16_384;
    while cursor < meta.total_frames {
        let read = reader
            .read_frames_into(cursor, BLOCK, &mut chunk_buf, &mut raw_buf)
            .map_err(|_| BridgeError::IoFailure)?;
        if read == 0 {
            break;
        }
        if channels == 2 {
            stereo.extend_from_slice(&chunk_buf[..read * 2]);
        } else {
            for &sample in &chunk_buf[..read] {
                stereo.push(sample);
                stereo.push(sample);
            }
        }
        cursor += read as u64;
    }
    Ok((stereo, meta.sample_rate_hz, meta.total_frames))
}

pub(crate) fn write_stereo_wav_atomic(
    final_path: &Path,
    sample_rate_hz: u32,
    interleaved_stereo: &[f32],
) -> Result<(), BridgeError> {
    if let Some(parent) = final_path.parent() {
        std::fs::create_dir_all(parent).map_err(|_| BridgeError::IoFailure)?;
    }
    let seq = POLISH_TMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    let file_name = final_path
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("vocal_polished.wav");
    let tmp_path =
        final_path.with_file_name(format!("{file_name}.{}.{seq}.tmp", std::process::id()));
    let write_res = (|| -> Result<(), BridgeError> {
        let mut writer = WavFloatWriter::create(&tmp_path, 2, sample_rate_hz)
            .map_err(|_| BridgeError::IoFailure)?;
        writer
            .write_samples(interleaved_stereo)
            .map_err(|_| BridgeError::IoFailure)?;
        writer.finish().map_err(|_| BridgeError::IoFailure)?;
        std::fs::rename(&tmp_path, final_path).map_err(|_| BridgeError::IoFailure)?;
        Ok(())
    })();
    if write_res.is_err() {
        let _ = std::fs::remove_file(&tmp_path);
    }
    write_res
}

pub(crate) fn load_aligned_effective_bgm_stereo(
    bundle_dir: &Path,
    record: &project_adapter::ProjectRecord,
    vocal_len: usize,
    sample_rate_hz: u32,
    offset_frames: i64,
) -> Result<Vec<f32>, BridgeError> {
    let (bgm_raw_stereo, raw_sr, _) = read_wav_interleaved_stereo(&bundle_dir.join("bgm_raw.wav"))?;
    if raw_sr != sample_rate_hz {
        return Err(BridgeError::InvalidArgument);
    }
    let alpha = if record.original_vocal_mix.is_finite() {
        record.original_vocal_mix.clamp(0.0, 1.0) as f32
    } else {
        1.0
    };
    let bgm_inst_opt = if record.has_bgm_instrumental && alpha < 0.999 {
        read_wav_interleaved_stereo(&bundle_dir.join(BGM_INSTRUMENTAL_CACHE_FILE))
            .ok()
            .filter(|(_, sr, _)| *sr == sample_rate_hz)
            .map(|(s, _, _)| s)
    } else {
        None
    };

    let raw_frames = bgm_raw_stereo.len() / 2;
    let inst_frames = bgm_inst_opt.as_ref().map_or(0, |s| s.len() / 2);
    let mut aligned = vec![0.0_f32; vocal_len * 2];
    for v_idx in 0..vocal_len {
        let b_idx = v_idx as i64 + offset_frames;
        if b_idx < 0 || (b_idx as usize) >= raw_frames {
            continue;
        }
        let bi = b_idx as usize;
        let rl = bgm_raw_stereo[2 * bi];
        let rr = bgm_raw_stereo[2 * bi + 1];
        if let Some(inst) = bgm_inst_opt.as_ref()
            && bi < inst_frames
        {
            aligned[2 * v_idx] = (1.0 - alpha) * inst[2 * bi] + alpha * rl;
            aligned[2 * v_idx + 1] = (1.0 - alpha) * inst[2 * bi + 1] + alpha * rr;
        } else {
            aligned[2 * v_idx] = rl;
            aligned[2 * v_idx + 1] = rr;
        }
    }
    Ok(aligned)
}
