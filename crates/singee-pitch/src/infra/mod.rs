//! Outbound driven implementations for pitch estimation, key analysis, FFT, and pitch shifting.

mod chroma;
pub mod fcpe;
mod fft;
mod shifter;
pub mod voxtune;
pub(crate) mod yin;

use crate::domain::{KeyEstimate, MusicAnalyzerPort, PitchError, PitchEstimatorPort, PitchFrame};

pub use chroma::ChromaKeyAnalyzer;
pub use fcpe::{
    FCPE_MEL_BINS, FCPE_OUT_BINS, FCPE_OVERLAP_FRAMES, FCPE_SAMPLE_RATE_HZ, FCPE_STRIDE_FRAMES,
    FCPE_VOICED_THRESHOLD, FCPE_WINDOW_FRAMES, FcpeMelWindows, decode_fcpe_windows,
    extract_fcpe_mel_windows,
};
pub use fft::Radix2Fft;
pub use shifter::FormantPreservingPitchShifter;
pub use voxtune::{
    VOXTUNE_CONTROLS_DIM, VOXTUNE_FEATURE_DIM, VOXTUNE_HOP_SIZE, VOXTUNE_OVERLAP_FRAMES,
    VOXTUNE_REF_CONF_THRESHOLD, VOXTUNE_SAMPLE_RATE_HZ, VOXTUNE_STRIDE_FRAMES,
    VOXTUNE_V12_FEATURE_DIM, VOXTUNE_VOICING_CONF_THRESHOLD, VOXTUNE_WINDOW_FRAMES,
    VoxTuneFeatureWindows, VoxTuneStitchedCurves, build_voxtune_pitch_curve_v2,
    compute_voxtune_window_starts, extract_voxtune_feature_windows,
    extract_voxtune_feature_windows_with_dim, stitch_voxtune_windows, voxtune_controls_from_polish,
};
pub use yin::{YinViterbiPitchEstimator, compute_sibilant_mask};

/// Phase 0 stub pitch estimator reporting the engine as unavailable.
#[derive(Debug, Default, Clone, Copy)]
pub struct NoopPitchEstimator;

impl PitchEstimatorPort for NoopPitchEstimator {
    fn estimate_f0(
        &self,
        _samples: &[f32],
        _sample_rate_hz: u32,
    ) -> Result<Vec<PitchFrame>, PitchError> {
        Err(PitchError::EngineUnavailable)
    }
}

/// Phase 0 stub music analyzer reporting the engine as unavailable.
#[derive(Debug, Default, Clone, Copy)]
pub struct NoopMusicAnalyzer;

impl MusicAnalyzerPort for NoopMusicAnalyzer {
    fn estimate_key(
        &self,
        _samples: &[f32],
        _sample_rate_hz: u32,
    ) -> Result<KeyEstimate, PitchError> {
        Err(PitchError::EngineUnavailable)
    }
}
