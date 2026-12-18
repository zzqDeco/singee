//! STFT chroma-based musical key analyzer using Krumhansl-Kessler profiles.

use std::f64::consts::TAU;

use crate::domain::{KeyEstimate, MusicAnalyzerPort, PitchError, correlate_krumhansl_kessler};

use super::fft::Radix2Fft;

const FFT_LEN: usize = 4096;
const HOP_LEN: usize = 2048;
const MIN_FREQ_HZ: f64 = 80.0;
const MAX_FREQ_HZ: f64 = 2000.0;

/// Estimates musical key from mono audio using a `4096`-point Hann STFT (`hop = 2048`)
/// folded into 12 pitch-class chroma bins over `80..=2000 Hz`.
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
