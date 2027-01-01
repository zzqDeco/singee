//! Optional `pitch-fcpe` neural F0 staging and cache-commit bridge pipeline.

use std::path::Path;

use singee_mix::adapter as mix_adapter;
use singee_pitch::infra::{
    FCPE_MEL_BINS, FCPE_OUT_BINS, FCPE_VOICED_THRESHOLD, FCPE_WINDOW_FRAMES,
    decode_fcpe_windows_with_aux, extract_fcpe_mel_windows,
};
use singee_project::adapter as project_adapter;
use singee_project::infra::fs::{
    BGM_INSTRUMENTAL_CACHE_FILE, FsProjectRepository, PITCH_F0_CACHE_FILE, PITCH_REF_F0_CACHE_FILE,
    VOCAL_CLEAN_CACHE_FILE,
};

use super::f0_cache::{
    MIN_REF_VOCAL_ACTIVE_RMS, TRACKER_FCPE, analysis_hop_for_rate, has_fresh_fcpe_cache,
    has_fresh_fcpe_ref_cache, save_f0_cache_with_tracker_and_aux,
    save_ref_f0_cache_with_tracker_and_aux,
};
use super::voxglue::clear_stage_cache;
use super::wav_io::{file_stamp, read_wav_mono};
use crate::le_bytes::{decode_f32_vec_le, encode_f32_slice_le};
use crate::{BridgeError, FcpePreparedJobBytes};

pub(crate) fn prepare_project_fcpe_job_bytes_impl(
    bundle_path: String,
    use_clean_vocal: bool,
) -> Result<FcpePreparedJobBytes, BridgeError> {
    let (_, record) = project_adapter::load_manifest(&FsProjectRepository, &bundle_path)?;
    let bundle_dir = Path::new(&bundle_path);
    let used_clean = use_clean_vocal && record.has_clean_vocal;
    let (vocal_path, source_kind) = if used_clean {
        (bundle_dir.join(VOCAL_CLEAN_CACHE_FILE), "clean")
    } else {
        (bundle_dir.join("vocal_raw.wav"), "raw")
    };

    let (vocal_mono, sample_rate_hz, total_frames) = read_wav_mono(&vocal_path)?;
    let vocal_stamp = file_stamp(&vocal_path);
    let f0_cache_path = bundle_dir.join(PITCH_F0_CACHE_FILE);

    let (vocal_window_count, vocal_mel_f32_le) = if has_fresh_fcpe_cache(
        &f0_cache_path,
        source_kind,
        sample_rate_hz,
        total_frames,
        vocal_stamp,
    ) {
        (0_u32, Vec::new())
    } else {
        let target_frames = (total_frames as usize).div_ceil(analysis_hop_for_rate(sample_rate_hz));
        let wins = extract_fcpe_mel_windows(&vocal_mono, sample_rate_hz, target_frames);
        (wins.window_count as u32, encode_f32_slice_le(&wins.data))
    };

    let mut ref_window_count = 0_u32;
    let mut ref_mel_f32_le = Vec::new();
    if record.has_bgm && record.has_bgm_instrumental {
        let bgm_raw_path = bundle_dir.join("bgm_raw.wav");
        let bgm_inst_path = bundle_dir.join(BGM_INSTRUMENTAL_CACHE_FILE);
        let raw_stamp = file_stamp(&bgm_raw_path);
        let inst_stamp = file_stamp(&bgm_inst_path);
        let ref_cache_path = bundle_dir.join(PITCH_REF_F0_CACHE_FILE);
        if raw_stamp.0 > 0
            && inst_stamp.0 > 0
            && !has_fresh_fcpe_ref_cache(&ref_cache_path, raw_stamp, inst_stamp)
            && let (Ok((bgm_raw, raw_sr, _)), Ok((bgm_inst, inst_sr, _))) =
                (read_wav_mono(&bgm_raw_path), read_wav_mono(&bgm_inst_path))
            && raw_sr > 0
            && raw_sr == inst_sr
        {
            let min_len = bgm_raw.len().min(bgm_inst.len());
            if min_len > 0 {
                let mut orig_vocal = Vec::with_capacity(min_len);
                for i in 0..min_len {
                    let diff = bgm_raw[i] - bgm_inst[i];
                    orig_vocal.push(if diff.is_finite() { diff } else { 0.0 });
                }
                if let Ok(rms) = mix_adapter::measure_active_rms(&orig_vocal, raw_sr)
                    && rms > MIN_REF_VOCAL_ACTIVE_RMS
                {
                    let ref_target = min_len.div_ceil(analysis_hop_for_rate(raw_sr));
                    let wins = extract_fcpe_mel_windows(&orig_vocal, raw_sr, ref_target);
                    ref_window_count = wins.window_count as u32;
                    ref_mel_f32_le = encode_f32_slice_le(&wins.data);
                }
            }
        }
    }

    Ok(FcpePreparedJobBytes {
        vocal_window_count,
        ref_window_count,
        window_frames: FCPE_WINDOW_FRAMES as u32,
        mel_bins: FCPE_MEL_BINS as u32,
        out_bins: FCPE_OUT_BINS as u32,
        vocal_mel_f32_le,
        ref_mel_f32_le,
        used_clean_vocal_source: used_clean,
    })
}

pub(crate) fn commit_project_fcpe_f0_bytes_impl(
    bundle_path: String,
    use_clean_vocal: bool,
    vocal_window_count: u32,
    vocal_probs_f32_le: Vec<u8>,
    ref_window_count: u32,
    ref_probs_f32_le: Vec<u8>,
) -> Result<(), BridgeError> {
    let (_, record) = project_adapter::load_manifest(&FsProjectRepository, &bundle_path)?;
    let bundle_dir = Path::new(&bundle_path);
    let mut updated_any = false;

    if vocal_window_count > 0 {
        let used_clean = use_clean_vocal && record.has_clean_vocal;
        let (vocal_path, source_kind) = if used_clean {
            (bundle_dir.join(VOCAL_CLEAN_CACHE_FILE), "clean")
        } else {
            (bundle_dir.join("vocal_raw.wav"), "raw")
        };
        let (_, sample_rate_hz, total_frames) = read_wav_mono(&vocal_path)?;
        let hop = analysis_hop_for_rate(sample_rate_hz);
        let hop_ms = hop as f64 * 1000.0 / f64::from(sample_rate_hz);
        let target_frames = (total_frames as usize).div_ceil(hop);
        let probs = decode_f32_vec_le(&vocal_probs_f32_le)?;
        let (frames, aux) = decode_fcpe_windows_with_aux(
            &probs,
            vocal_window_count as usize,
            target_frames,
            hop_ms,
            FCPE_VOICED_THRESHOLD,
        )
        .ok_or(BridgeError::InvalidArgument)?;
        save_f0_cache_with_tracker_and_aux(
            &bundle_dir.join(PITCH_F0_CACHE_FILE),
            TRACKER_FCPE,
            source_kind,
            sample_rate_hz,
            total_frames,
            file_stamp(&vocal_path),
            &frames,
            &aux,
        );
        updated_any = true;
    }

    if ref_window_count > 0 && record.has_bgm && record.has_bgm_instrumental {
        let bgm_raw_path = bundle_dir.join("bgm_raw.wav");
        let bgm_inst_path = bundle_dir.join(BGM_INSTRUMENTAL_CACHE_FILE);
        let raw_stamp = file_stamp(&bgm_raw_path);
        let inst_stamp = file_stamp(&bgm_inst_path);
        if raw_stamp.0 > 0 && inst_stamp.0 > 0 {
            let (_, raw_sr, raw_frames) = read_wav_mono(&bgm_raw_path)?;
            let (_, inst_sr, inst_frames) = read_wav_mono(&bgm_inst_path)?;
            if raw_sr == 0 || raw_sr != inst_sr {
                return Err(BridgeError::InvalidState);
            }
            let min_frames = raw_frames.min(inst_frames) as usize;
            let hop = analysis_hop_for_rate(raw_sr);
            let hop_ms = hop as f64 * 1000.0 / f64::from(raw_sr);
            let target_frames = min_frames.div_ceil(hop);
            let probs = decode_f32_vec_le(&ref_probs_f32_le)?;
            let (frames, aux) = decode_fcpe_windows_with_aux(
                &probs,
                ref_window_count as usize,
                target_frames,
                hop_ms,
                FCPE_VOICED_THRESHOLD,
            )
            .ok_or(BridgeError::InvalidArgument)?;
            save_ref_f0_cache_with_tracker_and_aux(
                &bundle_dir.join(PITCH_REF_F0_CACHE_FILE),
                TRACKER_FCPE,
                raw_sr,
                raw_stamp,
                inst_stamp,
                hop_ms,
                &frames,
                &aux,
            );
            updated_any = true;
        }
    }

    if updated_any {
        super::voxtune::clear_voxtune_cache();
        clear_stage_cache();
    }
    Ok(())
}
