//! Zero-dependency streaming IEEE-754 float32 WAV (format tag 3) reader and writer.

use std::fs::{File, OpenOptions};
use std::io::{self, BufWriter, Read, Seek, SeekFrom, Write};
use std::path::Path;

const WAVE_FORMAT_IEEE_FLOAT: u16 = 3;
const BITS_PER_SAMPLE_F32: u16 = 32;
const BYTES_PER_SAMPLE_F32: u16 = 4;
const RIFF_HEADER_OVERHEAD: u64 = 36;
const MAX_WAV_DATA_BYTES: u64 = (u32::MAX as u64) - RIFF_HEADER_OVERHEAD;
const WRITER_BUF_CAPACITY: usize = 64 * 1024;
const STACK_ENCODE_SAMPLES: usize = 1024;

/// Parsed header metadata for an IEEE-754 float32 WAV file.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct WavMetadata {
    pub channels: u16,
    pub sample_rate_hz: u32,
    pub total_frames: u64,
    pub data_offset: u64,
}

/// Converts a frame count and sample rate into rounded milliseconds without overflow.
#[inline]
pub fn frames_to_duration_ms(frames: u64, sample_rate_hz: u32) -> u64 {
    if sample_rate_hz == 0 {
        return 0;
    }
    let sr = u128::from(sample_rate_hz);
    ((u128::from(frames) * 1000 + sr / 2) / sr) as u64
}

/// Streaming writer for standard 44-byte-header IEEE-754 float32 WAV files.
pub struct WavFloatWriter {
    writer: BufWriter<File>,
    channels: u16,
    data_bytes: u64,
    frames_written: u64,
}

impl WavFloatWriter {
    /// Creates a new mono or stereo float32 WAV file and writes a placeholder header.
    pub fn create<P: AsRef<Path>>(path: P, channels: u16, sample_rate_hz: u32) -> io::Result<Self> {
        let file = File::create(path)?;
        Self::from_file(file, channels, sample_rate_hz)
    }

    /// Wraps an already-opened writable `File` (e.g. exclusively created via `create_new(true)`)
    /// and writes a placeholder 44-byte IEEE-754 float32 WAV header.
    pub fn from_file(file: File, channels: u16, sample_rate_hz: u32) -> io::Result<Self> {
        if !(channels == 1 || channels == 2) || sample_rate_hz == 0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "unsupported WAV channels or sample rate",
            ));
        }
        let block_align = channels * BYTES_PER_SAMPLE_F32;
        let byte_rate = sample_rate_hz
            .checked_mul(u32::from(block_align))
            .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "WAV byte rate overflow"))?;

        let mut writer = BufWriter::with_capacity(WRITER_BUF_CAPACITY, file);

        let mut header = [0u8; 44];
        header[0..4].copy_from_slice(b"RIFF");
        header[4..8].copy_from_slice(&36_u32.to_le_bytes());
        header[8..12].copy_from_slice(b"WAVE");
        header[12..16].copy_from_slice(b"fmt ");
        header[16..20].copy_from_slice(&16_u32.to_le_bytes());
        header[20..22].copy_from_slice(&WAVE_FORMAT_IEEE_FLOAT.to_le_bytes());
        header[22..24].copy_from_slice(&channels.to_le_bytes());
        header[24..28].copy_from_slice(&sample_rate_hz.to_le_bytes());
        header[28..32].copy_from_slice(&byte_rate.to_le_bytes());
        header[32..34].copy_from_slice(&block_align.to_le_bytes());
        header[34..36].copy_from_slice(&BITS_PER_SAMPLE_F32.to_le_bytes());
        header[36..40].copy_from_slice(b"data");
        header[40..44].copy_from_slice(&0_u32.to_le_bytes());
        writer.write_all(&header)?;

        Ok(Self {
            writer,
            channels,
            data_bytes: 0,
            frames_written: 0,
        })
    }

    /// Appends interleaved `f32` samples (sanitizing non-finite values to `0.0`).
    pub fn write_samples(&mut self, samples: &[f32]) -> io::Result<()> {
        let ch = usize::from(self.channels);
        if !samples.len().is_multiple_of(ch) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "WAV sample count is not aligned to channel count",
            ));
        }
        let add_bytes = (samples.len() as u64)
            .checked_mul(u64::from(BYTES_PER_SAMPLE_F32))
            .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "WAV size overflow"))?;
        let new_total = self
            .data_bytes
            .checked_add(add_bytes)
            .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "WAV size overflow"))?;
        if new_total > MAX_WAV_DATA_BYTES {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "WAV exceeds 32-bit RIFF size limit",
            ));
        }

        let mut scratch = [0u8; STACK_ENCODE_SAMPLES * 4];
        for chunk in samples.chunks(STACK_ENCODE_SAMPLES) {
            for (idx, &sample) in chunk.iter().enumerate() {
                let clean = if sample.is_finite() { sample } else { 0.0 };
                let off = idx * 4;
                scratch[off..off + 4].copy_from_slice(&clean.to_le_bytes());
            }
            self.writer.write_all(&scratch[..chunk.len() * 4])?;
        }

        self.data_bytes = new_total;
        self.frames_written += (samples.len() / ch) as u64;
        Ok(())
    }

    /// Appends interleaved `f32` samples encoded as packed little-endian IEEE-754 bytes.
    ///
    /// Uses a direct pass-through write fast path when all samples in a chunk are finite,
    /// sanitizing non-finite values (`NaN`/`±Inf`) to `0.0` otherwise.
    pub fn write_f32_le_bytes(&mut self, pcm_f32_le: &[u8]) -> io::Result<()> {
        let block_align = usize::from(self.channels) * usize::from(BYTES_PER_SAMPLE_F32);
        if !pcm_f32_le.len().is_multiple_of(block_align) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "WAV byte buffer length is not aligned to channel frame size",
            ));
        }
        let add_bytes = pcm_f32_le.len() as u64;
        let new_total = self
            .data_bytes
            .checked_add(add_bytes)
            .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "WAV size overflow"))?;
        if new_total > MAX_WAV_DATA_BYTES {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "WAV exceeds 32-bit RIFF size limit",
            ));
        }

        const CHUNK_BYTES: usize = STACK_ENCODE_SAMPLES * 4;
        let mut scratch = [0u8; CHUNK_BYTES];
        for chunk in pcm_f32_le.chunks(CHUNK_BYTES) {
            let (words, _) = chunk.as_chunks::<4>();
            if words.iter().all(|&b| f32::from_le_bytes(b).is_finite()) {
                self.writer.write_all(chunk)?;
            } else {
                for (idx, &word) in words.iter().enumerate() {
                    let sample = f32::from_le_bytes(word);
                    let clean = if sample.is_finite() {
                        word
                    } else {
                        0.0_f32.to_le_bytes()
                    };
                    let off = idx * 4;
                    scratch[off..off + 4].copy_from_slice(&clean);
                }
                self.writer.write_all(&scratch[..chunk.len()])?;
            }
        }

        self.data_bytes = new_total;
        self.frames_written += (pcm_f32_le.len() / block_align) as u64;
        Ok(())
    }

    /// Flushes buffered audio, patches RIFF and `data` chunk sizes, calls `sync_all`,
    /// and returns total frames written.
    pub fn finish(mut self) -> io::Result<u64> {
        self.writer.flush()?;
        let mut file = self
            .writer
            .into_inner()
            .map_err(io::IntoInnerError::into_error)?;

        let data_bytes = u32::try_from(self.data_bytes)
            .map_err(|_| io::Error::new(io::ErrorKind::InvalidData, "WAV data size exceeds u32"))?;
        let riff_size = data_bytes.checked_add(36).ok_or_else(|| {
            io::Error::new(io::ErrorKind::InvalidData, "WAV RIFF size exceeds u32")
        })?;

        file.seek(SeekFrom::Start(4))?;
        file.write_all(&riff_size.to_le_bytes())?;
        file.seek(SeekFrom::Start(40))?;
        file.write_all(&data_bytes.to_le_bytes())?;
        file.sync_all()?;

        Ok(self.frames_written)
    }
}

/// Seekable, streaming reader for IEEE-754 float32 WAV files (skips unknown chunks).
pub struct WavFloatReader {
    file: File,
    meta: WavMetadata,
    cursor_frame: u64,
    cursor_valid: bool,
}

impl WavFloatReader {
    /// Opens and validates an IEEE-754 float32 mono or stereo WAV file.
    pub fn open<P: AsRef<Path>>(path: P) -> io::Result<Self> {
        let mut file = File::open(path)?;
        let file_len = file.metadata()?.len();
        if file_len < 12 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "WAV file shorter than RIFF header",
            ));
        }

        let mut riff = [0u8; 12];
        file.read_exact(&mut riff)?;
        if &riff[0..4] != b"RIFF" || &riff[8..12] != b"WAVE" {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "missing RIFF/WAVE header",
            ));
        }

        let mut pos: u64 = 12;
        let mut fmt_info: Option<(u16, u32, u16)> = None;
        let mut data_info: Option<(u64, u64)> = None;

        while pos.saturating_add(8) <= file_len {
            file.seek(SeekFrom::Start(pos))?;
            let mut chunk_hdr = [0u8; 8];
            file.read_exact(&mut chunk_hdr)?;
            let chunk_id = &chunk_hdr[0..4];
            let chunk_size = u64::from(u32::from_le_bytes([
                chunk_hdr[4],
                chunk_hdr[5],
                chunk_hdr[6],
                chunk_hdr[7],
            ]));
            let payload_start = pos + 8;
            let payload_end = payload_start.checked_add(chunk_size).ok_or_else(|| {
                io::Error::new(io::ErrorKind::InvalidData, "WAV chunk size overflow")
            })?;
            if payload_end > file_len {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    "WAV chunk extends past end of file",
                ));
            }

            if chunk_id == b"fmt " {
                if chunk_size < 16 {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidData,
                        "WAV fmt chunk shorter than 16 bytes",
                    ));
                }
                let mut fmt = [0u8; 16];
                file.read_exact(&mut fmt)?;
                let audio_format = u16::from_le_bytes([fmt[0], fmt[1]]);
                let channels = u16::from_le_bytes([fmt[2], fmt[3]]);
                let sample_rate_hz = u32::from_le_bytes([fmt[4], fmt[5], fmt[6], fmt[7]]);
                let block_align = u16::from_le_bytes([fmt[12], fmt[13]]);
                let bits_per_sample = u16::from_le_bytes([fmt[14], fmt[15]]);

                if audio_format != WAVE_FORMAT_IEEE_FLOAT
                    || bits_per_sample != BITS_PER_SAMPLE_F32
                    || !(channels == 1 || channels == 2)
                    || sample_rate_hz == 0
                    || block_align != channels * BYTES_PER_SAMPLE_F32
                {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidData,
                        "unsupported WAV format (expected IEEE float32 mono/stereo)",
                    ));
                }
                fmt_info = Some((channels, sample_rate_hz, block_align));
            } else if chunk_id == b"data" {
                data_info = Some((payload_start, chunk_size));
            }

            if fmt_info.is_some() && data_info.is_some() {
                break;
            }

            let pad = chunk_size & 1;
            pos = payload_end.saturating_add(pad);
        }

        let (channels, sample_rate_hz, block_align) = fmt_info
            .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "WAV missing fmt chunk"))?;
        let (data_offset, data_size) = data_info
            .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "WAV missing data chunk"))?;

        let block_align_u64 = u64::from(block_align);
        if !data_size.is_multiple_of(block_align_u64) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "WAV data size is not aligned to block_align",
            ));
        }

        Ok(Self {
            file,
            meta: WavMetadata {
                channels,
                sample_rate_hz,
                total_frames: data_size / block_align_u64,
                data_offset,
            },
            cursor_frame: 0,
            cursor_valid: false,
        })
    }

    /// Returns parsed metadata for the opened WAV file.
    #[inline]
    pub fn metadata(&self) -> WavMetadata {
        self.meta
    }

    /// Reads up to `max_frames` starting at `start_frame` into `out` (reusing `out` and `raw_buf`).
    ///
    /// Returns the number of frames read; non-finite samples are sanitized to `0.0`.
    pub fn read_frames_into(
        &mut self,
        start_frame: u64,
        max_frames: usize,
        out: &mut Vec<f32>,
        raw_buf: &mut Vec<u8>,
    ) -> io::Result<usize> {
        out.clear();
        if start_frame >= self.meta.total_frames || max_frames == 0 {
            return Ok(0);
        }
        let frames = (max_frames as u64).min(self.meta.total_frames - start_frame) as usize;
        let block_align = usize::from(self.meta.channels) * usize::from(BYTES_PER_SAMPLE_F32);
        let byte_len = frames * block_align;

        if !self.cursor_valid || self.cursor_frame != start_frame {
            let byte_offset =
                self.meta
                    .data_offset
                    .checked_add(start_frame.checked_mul(block_align as u64).ok_or_else(|| {
                        io::Error::new(io::ErrorKind::InvalidData, "seek overflow")
                    })?)
                    .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "seek overflow"))?;
            self.file.seek(SeekFrom::Start(byte_offset))?;
            self.cursor_frame = start_frame;
            self.cursor_valid = true;
        }

        raw_buf.resize(byte_len, 0);
        self.file.read_exact(&mut raw_buf[..byte_len])?;
        self.cursor_frame += frames as u64;

        let sample_count = frames * usize::from(self.meta.channels);
        out.reserve(sample_count);
        let (chunks, _) = raw_buf[..byte_len].as_chunks::<4>();
        for &chunk in chunks {
            let sample = f32::from_le_bytes(chunk);
            out.push(if sample.is_finite() { sample } else { 0.0 });
        }
        Ok(frames)
    }

    /// Reads up to `max_frames` starting at `start_frame` into a freshly allocated buffer.
    pub fn read_frame_chunk(
        &mut self,
        start_frame: u64,
        max_frames: usize,
    ) -> io::Result<Vec<f32>> {
        let mut out = Vec::new();
        let mut raw = Vec::new();
        self.read_frames_into(start_frame, max_frames, &mut out, &mut raw)?;
        Ok(out)
    }
}

/// Inspects an IEEE-754 float32 WAV file header and returns its rounded duration in milliseconds.
pub fn inspect_wav_duration_ms<P: AsRef<Path>>(path: P) -> io::Result<u64> {
    let reader = WavFloatReader::open(path)?;
    let meta = reader.metadata();
    Ok(frames_to_duration_ms(
        meta.total_frames,
        meta.sample_rate_hz,
    ))
}

/// Repairs a standard 44-byte Singee float32 WAV header left unpatched after an abrupt crash
/// (when the placeholder `data` chunk size is still `0` while PCM payload bytes exist after byte 44).
///
/// Never modifies PCM sample bytes; only patches bytes `4..8` (RIFF size) and `40..44` (`data` size).
/// Returns `Ok(true)` if the header was repaired, or `Ok(false)` if no repair was needed/applicable.
pub fn repair_unfinalized_f32_wav_header<P: AsRef<Path>>(
    path: P,
    expected_channels: u16,
    expected_sample_rate_hz: u32,
) -> io::Result<bool> {
    let mut file = OpenOptions::new().read(true).write(true).open(path)?;
    let file_len = file.metadata()?.len();
    if file_len <= 44 {
        return Ok(false);
    }

    let mut header = [0u8; 44];
    file.read_exact(&mut header)?;
    if &header[0..4] != b"RIFF"
        || &header[8..12] != b"WAVE"
        || &header[12..16] != b"fmt "
        || &header[36..40] != b"data"
    {
        return Ok(false);
    }

    let fmt_size = u32::from_le_bytes([header[16], header[17], header[18], header[19]]);
    let audio_format = u16::from_le_bytes([header[20], header[21]]);
    let channels = u16::from_le_bytes([header[22], header[23]]);
    let sample_rate_hz = u32::from_le_bytes([header[24], header[25], header[26], header[27]]);
    let block_align = u16::from_le_bytes([header[32], header[33]]);
    let bits_per_sample = u16::from_le_bytes([header[34], header[35]]);
    let recorded_data_size = u32::from_le_bytes([header[40], header[41], header[42], header[43]]);

    if fmt_size != 16
        || audio_format != WAVE_FORMAT_IEEE_FLOAT
        || bits_per_sample != BITS_PER_SAMPLE_F32
        || channels != expected_channels
        || sample_rate_hz != expected_sample_rate_hz
        || block_align != expected_channels * BYTES_PER_SAMPLE_F32
        || recorded_data_size != 0
    {
        return Ok(false);
    }

    let payload_bytes = file_len - 44;
    let align_u64 = u64::from(block_align);
    let aligned_bytes = (payload_bytes / align_u64) * align_u64;
    if aligned_bytes == 0 || aligned_bytes > MAX_WAV_DATA_BYTES {
        return Ok(false);
    }
    let data_bytes = u32::try_from(aligned_bytes)
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidData, "WAV data size exceeds u32"))?;
    let riff_size = data_bytes
        .checked_add(36)
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "WAV RIFF size exceeds u32"))?;

    file.seek(SeekFrom::Start(4))?;
    file.write_all(&riff_size.to_le_bytes())?;
    file.seek(SeekFrom::Start(40))?;
    file.write_all(&data_bytes.to_le_bytes())?;
    file.sync_all()?;
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;
    use std::sync::atomic::{AtomicU64, Ordering};

    static COUNTER: AtomicU64 = AtomicU64::new(0);

    fn temp_wav_path(label: &str) -> PathBuf {
        let id = COUNTER.fetch_add(1, Ordering::Relaxed);
        std::env::temp_dir().join(format!(
            "singee-wav-test-{}-{id}-{label}.wav",
            std::process::id()
        ))
    }

    #[test]
    fn writer_and_reader_round_trip_and_sanitize_non_finite() {
        let path = temp_wav_path("roundtrip");
        let mut writer = WavFloatWriter::create(&path, 2, 48_000).unwrap();
        writer
            .write_samples(&[0.25, -0.5, f32::NAN, f32::INFINITY, -0.75, 0.5])
            .unwrap();
        assert_eq!(writer.finish().unwrap(), 3);

        let mut reader = WavFloatReader::open(&path).unwrap();
        let meta = reader.metadata();
        assert_eq!(meta.channels, 2);
        assert_eq!(meta.sample_rate_hz, 48_000);
        assert_eq!(meta.total_frames, 3);
        assert_eq!(meta.data_offset, 44);

        let chunk = reader.read_frame_chunk(0, 10).unwrap();
        assert_eq!(chunk, vec![0.25, -0.5, 0.0, 0.0, -0.75, 0.5]);

        let sub = reader.read_frame_chunk(2, 1).unwrap();
        assert_eq!(sub, vec![-0.75, 0.5]);
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn reader_skips_unknown_and_odd_padded_chunks() {
        let path = temp_wav_path("junk");
        let mut bytes = Vec::new();
        bytes.extend_from_slice(b"RIFF");
        bytes.extend_from_slice(&0_u32.to_le_bytes()); // patched below
        bytes.extend_from_slice(b"WAVE");
        // Odd-sized JUNK chunk (3 bytes + 1 pad byte).
        bytes.extend_from_slice(b"JUNK");
        bytes.extend_from_slice(&3_u32.to_le_bytes());
        bytes.extend_from_slice(&[1, 2, 3, 0]);
        // fmt chunk (18 bytes with cbSize=0).
        bytes.extend_from_slice(b"fmt ");
        bytes.extend_from_slice(&18_u32.to_le_bytes());
        bytes.extend_from_slice(&3_u16.to_le_bytes());
        bytes.extend_from_slice(&1_u16.to_le_bytes());
        bytes.extend_from_slice(&48_000_u32.to_le_bytes());
        bytes.extend_from_slice(&(48_000_u32 * 4).to_le_bytes());
        bytes.extend_from_slice(&4_u16.to_le_bytes());
        bytes.extend_from_slice(&32_u16.to_le_bytes());
        bytes.extend_from_slice(&0_u16.to_le_bytes());
        // fact chunk.
        bytes.extend_from_slice(b"fact");
        bytes.extend_from_slice(&4_u32.to_le_bytes());
        bytes.extend_from_slice(&1_u32.to_le_bytes());
        // data chunk (1 sample).
        bytes.extend_from_slice(b"data");
        bytes.extend_from_slice(&4_u32.to_le_bytes());
        bytes.extend_from_slice(&0.5_f32.to_le_bytes());

        let riff_size = (bytes.len() - 8) as u32;
        bytes[4..8].copy_from_slice(&riff_size.to_le_bytes());
        std::fs::write(&path, &bytes).unwrap();

        let mut reader = WavFloatReader::open(&path).unwrap();
        assert_eq!(reader.metadata().total_frames, 1);
        assert_eq!(reader.read_frame_chunk(0, 1).unwrap(), vec![0.5]);
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn reader_rejects_pcm_int_wav() {
        let path = temp_wav_path("pcm");
        let mut header = [0u8; 44];
        header[0..4].copy_from_slice(b"RIFF");
        header[4..8].copy_from_slice(&36_u32.to_le_bytes());
        header[8..12].copy_from_slice(b"WAVE");
        header[12..16].copy_from_slice(b"fmt ");
        header[16..20].copy_from_slice(&16_u32.to_le_bytes());
        header[20..22].copy_from_slice(&1_u16.to_le_bytes()); // PCM, not IEEE float
        header[22..24].copy_from_slice(&1_u16.to_le_bytes());
        header[24..28].copy_from_slice(&48_000_u32.to_le_bytes());
        header[28..32].copy_from_slice(&(48_000_u32 * 2).to_le_bytes());
        header[32..34].copy_from_slice(&2_u16.to_le_bytes());
        header[34..36].copy_from_slice(&16_u16.to_le_bytes());
        header[36..40].copy_from_slice(b"data");
        std::fs::write(&path, header).unwrap();

        assert!(WavFloatReader::open(&path).is_err());
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn writer_le_bytes_round_trip_sanitizes_non_finite_and_rejects_unaligned() {
        let path = temp_wav_path("le-bytes");
        let mut writer = WavFloatWriter::create(&path, 2, 48_000).unwrap();

        // Reject byte counts not aligned to stereo f32 frame size (8 bytes).
        assert_eq!(
            writer.write_f32_le_bytes(&[0u8; 4]).unwrap_err().kind(),
            io::ErrorKind::InvalidInput
        );
        assert_eq!(
            writer.write_f32_le_bytes(&[0u8; 6]).unwrap_err().kind(),
            io::ErrorKind::InvalidInput
        );

        let finite_samples: Vec<f32> = (0..2_048)
            .map(|i| ((i as f32) * 0.01).sin() * 0.5)
            .collect();
        let mut finite_bytes = Vec::with_capacity(finite_samples.len() * 4);
        for &s in &finite_samples {
            finite_bytes.extend_from_slice(&s.to_le_bytes());
        }
        writer.write_f32_le_bytes(&finite_bytes).unwrap();

        let dirty_samples = [
            0.25_f32,
            f32::NAN,
            f32::INFINITY,
            -0.5_f32,
            f32::NEG_INFINITY,
            0.75_f32,
        ];
        let mut dirty_bytes = Vec::with_capacity(dirty_samples.len() * 4);
        for &s in &dirty_samples {
            dirty_bytes.extend_from_slice(&s.to_le_bytes());
        }
        writer.write_f32_le_bytes(&dirty_bytes).unwrap();

        let expected_frames = (finite_samples.len() + dirty_samples.len()) as u64 / 2;
        assert_eq!(writer.finish().unwrap(), expected_frames);

        let mut reader = WavFloatReader::open(&path).unwrap();
        let meta = reader.metadata();
        assert_eq!(meta.channels, 2);
        assert_eq!(meta.total_frames, expected_frames);

        let read_all = reader
            .read_frame_chunk(0, expected_frames as usize)
            .unwrap();
        assert_eq!(&read_all[..finite_samples.len()], &finite_samples[..]);
        assert_eq!(
            &read_all[finite_samples.len()..],
            &[0.25, 0.0, 0.0, -0.5, 0.0, 0.75]
        );
        let _ = std::fs::remove_file(&path);
    }
}
