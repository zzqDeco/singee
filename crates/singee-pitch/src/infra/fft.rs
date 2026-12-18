//! In-place iterative radix-2 Cooley-Tukey FFT with precomputed twiddles and bit-reversal.

use std::f64::consts::TAU;

/// Precomputed power-of-two radix-2 FFT supporting both `f32` (STFT) and `f64` (YIN) paths.
#[derive(Debug, Clone)]
pub struct Radix2Fft {
    len: usize,
    bit_rev: Vec<usize>,
    tw_re_f64: Vec<f64>,
    tw_im_f64: Vec<f64>,
    tw_re_f32: Vec<f32>,
    tw_im_f32: Vec<f32>,
}

impl Radix2Fft {
    /// Creates an FFT plan for `len` (rounded up to the next power of two if needed).
    pub fn new(len: usize) -> Self {
        let n = len.max(1).checked_next_power_of_two().unwrap_or(1);
        let bits = n.trailing_zeros();

        let mut bit_rev = vec![0_usize; n];
        if bits > 0 {
            for (i, slot) in bit_rev.iter_mut().enumerate() {
                *slot = i.reverse_bits() >> (usize::BITS - bits);
            }
        }

        let half = n / 2;
        let mut tw_re_f64 = Vec::with_capacity(half);
        let mut tw_im_f64 = Vec::with_capacity(half);
        let mut tw_re_f32 = Vec::with_capacity(half);
        let mut tw_im_f32 = Vec::with_capacity(half);

        for k in 0..half {
            let angle = -TAU * (k as f64) / (n as f64);
            let (s, c) = angle.sin_cos();
            tw_re_f64.push(c);
            tw_im_f64.push(s);
            tw_re_f32.push(c as f32);
            tw_im_f32.push(s as f32);
        }

        Self {
            len: n,
            bit_rev,
            tw_re_f64,
            tw_im_f64,
            tw_re_f32,
            tw_im_f32,
        }
    }

    /// Returns the transform length (always a power of two).
    #[inline]
    pub const fn len(&self) -> usize {
        self.len
    }

    /// Returns `true` only if the transform length is zero (always `false`).
    #[inline]
    pub const fn is_empty(&self) -> bool {
        self.len == 0
    }

    /// Computes an unnormalized forward complex FFT in-place in `f32`.
    pub fn forward_f32(&self, re: &mut [f32], im: &mut [f32]) {
        self.transform_f32(re, im, false);
    }

    /// Computes a `1 / N`-normalized inverse complex FFT in-place in `f32`.
    pub fn inverse_f32(&self, re: &mut [f32], im: &mut [f32]) {
        self.transform_f32(re, im, true);
    }

    /// Computes an unnormalized forward complex FFT in-place in `f64`.
    pub fn forward_f64(&self, re: &mut [f64], im: &mut [f64]) {
        self.transform_f64(re, im, false);
    }

    /// Computes a `1 / N`-normalized inverse complex FFT in-place in `f64`.
    pub fn inverse_f64(&self, re: &mut [f64], im: &mut [f64]) {
        self.transform_f64(re, im, true);
    }

    fn transform_f32(&self, re: &mut [f32], im: &mut [f32], inverse: bool) {
        let n = self.len;
        if n <= 1 || re.len() != n || im.len() != n {
            return;
        }

        for (i, &j) in self.bit_rev.iter().enumerate() {
            if i < j {
                re.swap(i, j);
                im.swap(i, j);
            }
        }

        let mut size = 2;
        while size <= n {
            let half = size / 2;
            let step = n / size;
            let mut start = 0;
            while start < n {
                for j in 0..half {
                    let tw = j * step;
                    let wr = self.tw_re_f32[tw];
                    let wi = if inverse {
                        -self.tw_im_f32[tw]
                    } else {
                        self.tw_im_f32[tw]
                    };
                    let u_idx = start + j;
                    let v_idx = u_idx + half;
                    let ur = re[u_idx];
                    let ui = im[u_idx];
                    let vr = re[v_idx];
                    let vi = im[v_idx];
                    let tr = wr * vr - wi * vi;
                    let ti = wr * vi + wi * vr;
                    re[u_idx] = ur + tr;
                    im[u_idx] = ui + ti;
                    re[v_idx] = ur - tr;
                    im[v_idx] = ui - ti;
                }
                start += size;
            }
            size <<= 1;
        }

        if inverse {
            let scale = 1.0_f32 / (n as f32);
            for (r, i) in re.iter_mut().zip(im.iter_mut()) {
                *r *= scale;
                *i *= scale;
            }
        }
    }

    fn transform_f64(&self, re: &mut [f64], im: &mut [f64], inverse: bool) {
        let n = self.len;
        if n <= 1 || re.len() != n || im.len() != n {
            return;
        }

        for (i, &j) in self.bit_rev.iter().enumerate() {
            if i < j {
                re.swap(i, j);
                im.swap(i, j);
            }
        }

        let mut size = 2;
        while size <= n {
            let half = size / 2;
            let step = n / size;
            let mut start = 0;
            while start < n {
                for j in 0..half {
                    let tw = j * step;
                    let wr = self.tw_re_f64[tw];
                    let wi = if inverse {
                        -self.tw_im_f64[tw]
                    } else {
                        self.tw_im_f64[tw]
                    };
                    let u_idx = start + j;
                    let v_idx = u_idx + half;
                    let ur = re[u_idx];
                    let ui = im[u_idx];
                    let vr = re[v_idx];
                    let vi = im[v_idx];
                    let tr = wr * vr - wi * vi;
                    let ti = wr * vi + wi * vr;
                    re[u_idx] = ur + tr;
                    im[u_idx] = ui + ti;
                    re[v_idx] = ur - tr;
                    im[v_idx] = ui - ti;
                }
                start += size;
            }
            size <<= 1;
        }

        if inverse {
            let scale = 1.0_f64 / (n as f64);
            for (r, i) in re.iter_mut().zip(im.iter_mut()) {
                *r *= scale;
                *i *= scale;
            }
        }
    }
}
