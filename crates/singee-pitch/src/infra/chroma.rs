//! STFT chroma-based musical key analyzer, sliding-window chord chroma, and key-modulation
//! timeline extractor using Krumhansl-Kessler profiles.

use std::f64::consts::TAU;

use crate::domain::{
    ChordFrame, KeyEstimate, KeySegment, MusicAnalyzerPort, PitchError,
    correlate_krumhansl_kessler, decode_key_segments_viterbi,
};

use super::fft::Radix2Fft;

const FFT_LEN: usize = 4096;
const HOP_LEN: usize = 2048;
const MIN_FREQ_HZ: f64 = 80.0;
const MAX_FREQ_HZ: f64 = 2000.0;
const TIMELINE_MAX_FREQ_HZ: f64 = 2400.0;
const TIMELINE_WIN_MS: f64 = 2000.0;
const TIMELINE_HOP_MS: f64 = 500.0;
const TIMELINE_MIN_TAIL_MS: f64 = 250.0;

/// Estimates musical key and sliding-window chord/key timelines from mono audio using a
/// `4096`-point Hann STFT (`hop = 2048`) folded into 12 pitch-class chroma bins.
#[derive(Debug, Clone)]
pub struct ChromaKeyAnalyzer {
    fft: Radix2Fft,
    window: Vec<f32>,
}

impl Default for ChromaKeyAnalyzer {
    fn default() -> Self {
        Self::new()
    }
}

impl ChromaKeyAnalyzer {
    /// Creates a new analyzer with a precomputed `4096`-point FFT and periodic Hann window.
    pub fn new() -> Self {
        let window = (0..FFT_LEN)
            .map(|n| (0.5 * (1.0 - (TAU * n as f64 / FFT_LEN as f64).cos())) as f32)
            .collect();
        Self {
            fft: Radix2Fft::new(FFT_LEN),
            window,
        }
    }

    /// Computes a `2.0 s` window / `0.5 s` hop harmonic-weighted 12-bin chroma timeline over
    /// `80..=2400 Hz`, returning Viterbi-decoded [`KeySegment`] modulation boundaries and
    /// max-normalized `[0.0, 1.0]` [`ChordFrame`]s centered at each analysis window.
    pub fn analyze_timeline(
        &self,
        samples: &[f32],
        sample_rate_hz: u32,
    ) -> Result<(Vec<KeySegment>, Vec<ChordFrame>), PitchError> {
        if samples.is_empty() {
            return Err(PitchError::EmptyInput);
        }
        if sample_rate_hz == 0 {
            return Err(PitchError::EngineUnavailable);
        }

        let sr = f64::from(sample_rate_hz);
        let total_duration_ms = (samples.len() as f64 * 1000.0 / sr).max(1.0);
        let bins = FFT_LEN / 2 + 1;
        let mut re = vec![0.0_f32; FFT_LEN];
        let mut im = vec![0.0_f32; FFT_LEN];

        let mut frame_times_ms: Vec<f64> = Vec::new();
        let mut frame_chromas: Vec<[f64; 12]> = Vec::new();

        let mut start = 0_usize;
        while start < samples.len() {
            let mut has_energy = false;
            for i in 0..FFT_LEN {
                let raw = samples.get(start + i).copied().unwrap_or(0.0);
                let s = if raw.is_finite() { raw } else { 0.0 };
                let windowed = s * self.window[i];
                re[i] = windowed;
                im[i] = 0.0;
                if windowed != 0.0 {
                    has_energy = true;
                }
            }

            let mut chroma = [0.0_f64; 12];
            if has_energy {
                self.fft.forward_f32(&mut re, &mut im);
                for k in 1..bins {
                    let hz = (k as f64) * sr / (FFT_LEN as f64);
                    if !(MIN_FREQ_HZ..=TIMELINE_MAX_FREQ_HZ).contains(&hz) {
                        continue;
                    }
                    let rk = f64::from(re[k]);
                    let ik = f64::from(im[k]);
                    let power = rk * rk + ik * ik;
                    if !power.is_finite() || power <= 0.0 {
                        continue;
                    }
                    // Harmonic rolloff gently favors fundamental & lower-harmonic clarity over
                    // high-order overtone bleed.
                    let harm_weight = 1.0 / (1.0 + (hz / 1200.0).powi(2));
                    let weighted = power * harm_weight;
                    let midi = 69.0 + 12.0 * (hz / 440.0).log2();
                    if midi.is_finite() {
                        let pc_f = midi.rem_euclid(12.0);
                        let pc0 = (pc_f.floor() as usize) % 12;
                        let pc1 = (pc0 + 1) % 12;
                        let frac = (pc_f - pc_f.floor()).clamp(0.0, 1.0);
                        chroma[pc0] += weighted * (1.0 - frac);
                        chroma[pc1] += weighted * frac;
                    }
                }
            }

            let center_ms = (start as f64 + 0.5 * FFT_LEN as f64) * 1000.0 / sr;
            frame_times_ms.push(center_ms);
            frame_chromas.push(chroma);

            if start + FFT_LEN >= samples.len() && start == 0 {
                break;
            }
            start += HOP_LEN;
        }

        let mut window_chromas: Vec<(f64, f64, [f64; 12])> = Vec::new();
        let mut chord_frames: Vec<ChordFrame> = Vec::new();

        let mut win_start_ms = 0.0_f64;
        let mut lo_idx = 0_usize;
        let mut hi_idx = 0_usize;
        let num_stft = frame_times_ms.len();

        loop {
            let win_end_ms = (win_start_ms + TIMELINE_WIN_MS).min(total_duration_ms);
            while lo_idx < num_stft && frame_times_ms[lo_idx] < win_start_ms {
                lo_idx += 1;
            }
            if hi_idx < lo_idx {
                hi_idx = lo_idx;
            }
            while hi_idx < num_stft && frame_times_ms[hi_idx] <= win_end_ms {
                hi_idx += 1;
            }

            let mut acc_chroma = [0.0_f64; 12];
            if lo_idx < hi_idx {
                for fc in &frame_chromas[lo_idx..hi_idx] {
                    for bin in 0..12 {
                        acc_chroma[bin] += fc[bin];
                    }
                }
            } else if num_stft > 0 && window_chromas.is_empty() {
                for fc in &frame_chromas {
                    for bin in 0..12 {
                        acc_chroma[bin] += fc[bin];
                    }
                }
            }

            let max_val = acc_chroma.iter().copied().fold(0.0_f64, f64::max);
            let mut salience = [0.0_f32; 12];
            if max_val > 1e-12 && max_val.is_finite() {
                for bin in 0..12 {
                    salience[bin] = (acc_chroma[bin] / max_val).clamp(0.0, 1.0) as f32;
                }
            }

            window_chromas.push((win_start_ms, win_end_ms, acc_chroma));
            chord_frames.push(ChordFrame {
                time_ms: 0.5 * (win_start_ms + win_end_ms),
                chroma_salience: salience,
            });

            if win_start_ms + TIMELINE_HOP_MS >= total_duration_ms {
                break;
            }
            win_start_ms += TIMELINE_HOP_MS;
            if total_duration_ms - win_start_ms < TIMELINE_MIN_TAIL_MS {
                break;
            }
        }

        let key_segments = decode_key_segments_viterbi(&window_chromas);
        Ok((key_segments, chord_frames))
    }
}

impl MusicAnalyzerPort for ChromaKeyAnalyzer {
    fn estimate_key(
        &self,
        samples: &[f32],
        sample_rate_hz: u32,
    ) -> Result<KeyEstimate, PitchError> {
        if samples.is_empty() {
            return Err(PitchError::EmptyInput);
        }
        if sample_rate_hz == 0 {
            return Err(PitchError::EngineUnavailable);
        }

        let sr = f64::from(sample_rate_hz);
        let bins = FFT_LEN / 2 + 1;
        let mut re = vec![0.0_f32; FFT_LEN];
        let mut im = vec![0.0_f32; FFT_LEN];
        let mut chroma = [0.0_f64; 12];

        let mut start = 0_usize;
        while start < samples.len() {
            let mut has_energy = false;
            for i in 0..FFT_LEN {
                let raw = samples.get(start + i).copied().unwrap_or(0.0);
                let s = if raw.is_finite() { raw } else { 0.0 };
                let windowed = s * self.window[i];
                re[i] = windowed;
                im[i] = 0.0;
                if windowed != 0.0 {
                    has_energy = true;
                }
            }

            if has_energy {
                self.fft.forward_f32(&mut re, &mut im);
                for k in 1..bins {
                    let hz = (k as f64) * sr / (FFT_LEN as f64);
                    if !(MIN_FREQ_HZ..=MAX_FREQ_HZ).contains(&hz) {
                        continue;
                    }
                    let rk = f64::from(re[k]);
                    let ik = f64::from(im[k]);
                    let power = rk * rk + ik * ik;
                    if !power.is_finite() || power <= 0.0 {
                        continue;
                    }
                    let midi = 69.0 + 12.0 * (hz / 440.0).log2();
                    if midi.is_finite() {
                        let pc = (midi.round() as i32).rem_euclid(12) as usize;
                        chroma[pc] += power;
                    }
                }
            }

            if start + FFT_LEN >= samples.len() && start == 0 {
                break;
            }
            start += HOP_LEN;
        }

        Ok(correlate_krumhansl_kessler(&chroma))
    }
}
