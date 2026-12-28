//! Little-endian IEEE-754 `f32` byte-buffer encoding/decoding for zero-boxing UniFFI paths.

use crate::BridgeError;

/// Encodes a slice of `f32` samples into packed little-endian IEEE-754 bytes.
pub(crate) fn encode_f32_slice_le(samples: &[f32]) -> Vec<u8> {
    let mut out = Vec::with_capacity(samples.len().saturating_mul(4));
    for &sample in samples {
        out.extend_from_slice(&sample.to_le_bytes());
    }
    out
}

/// Decodes packed little-endian IEEE-754 `f32` bytes into a `Vec<f32>`.
///
/// Rejects byte buffers whose length is not a multiple of 4 with [`BridgeError::InvalidArgument`].
pub(crate) fn decode_f32_vec_le(bytes: &[u8]) -> Result<Vec<f32>, BridgeError> {
    if !bytes.len().is_multiple_of(4) {
        return Err(BridgeError::InvalidArgument);
    }
    let (chunks, _) = bytes.as_chunks::<4>();
    let mut out = Vec::with_capacity(chunks.len());
    for &chunk in chunks {
        out.push(f32::from_le_bytes(chunk));
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn le_bytes_round_trip_is_bit_exact() {
        let samples = [
            0.0_f32,
            -0.0_f32,
            1.0_f32,
            -1.0_f32,
            0.123_456_79_f32,
            f32::MIN_POSITIVE,
            f32::MAX,
            f32::MIN,
            f32::from_bits(0x0000_0001), // subnormal
            f32::INFINITY,
            f32::NEG_INFINITY,
            f32::NAN,
        ];
        let encoded = encode_f32_slice_le(&samples);
        assert_eq!(encoded.len(), samples.len() * 4);
        let decoded = decode_f32_vec_le(&encoded).unwrap();
        assert_eq!(decoded.len(), samples.len());
        for (a, b) in samples.iter().zip(decoded.iter()) {
            assert_eq!(a.to_bits(), b.to_bits());
        }
    }

    #[test]
    fn le_bytes_rejects_unaligned_lengths() {
        for bad_len in [1usize, 2, 3, 5, 7] {
            let buf = vec![0u8; bad_len];
            assert_eq!(decode_f32_vec_le(&buf), Err(BridgeError::InvalidArgument));
        }
        assert_eq!(decode_f32_vec_le(&[]).unwrap(), Vec::<f32>::new());
    }
}
