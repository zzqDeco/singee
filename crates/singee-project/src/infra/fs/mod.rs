//! Atomic, non-destructive filesystem persistence and streaming WAV mixdown export.

use std::fs::{self, File};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::Instant;

use serde::{Deserialize, Serialize};
use singee_core_shared::limits::{
    INTERNAL_SAMPLE_RATE_HZ, MAX_ALIGNMENT_OFFSET_MS, MAX_GAIN_DB, MIN_ALIGNMENT_OFFSET_MS,
    MIN_GAIN_DB, db_to_linear, soft_limit_export,
};
use singee_core_shared::observability::{LogLevel, log_event};
use singee_core_shared::schema::PROJECT_SCHEMA_V1;
use singee_core_shared::timebase::ms_to_frames;

use crate::domain::{
    AccompanimentModeKind, ExportConfig, ExportStats, ProjectError, ProjectId, ProjectRecord,
    ProjectRepositoryPort,
};
use crate::infra::wav::{
    WavFloatReader, WavFloatWriter, frames_to_duration_ms, inspect_wav_duration_ms,
};

const MANIFEST_FILE: &str = "project.json";
const MANIFEST_TMP_FILE: &str = "project.json.tmp";
const VOCAL_RAW_FILE: &str = "vocal_raw.wav";
const BGM_RAW_FILE: &str = "bgm_raw.wav";
const EXPORT_BLOCK_FRAMES: usize = 4096;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ProjectManifestV1 {
    schema_version: u32,
    project_id: String,
    created_at: String,
    sample_rate_hz: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    accompaniment_mode: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    alignment_offset_ms: Option<f64>,
    tracks: TracksManifestV1,
    mix: MixManifestV1,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct TracksManifestV1 {
    vocal_raw: String,
    #[serde(default)]
    bgm_raw: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct MixManifestV1 {
    vocal_gain_db: f64,
    bgm_gain_db: f64,
}

#[inline]
fn normalize_zero(value: f64) -> f64 {
    if value == 0.0 { 0.0 } else { value }
}

fn validate_offset(offset_ms: f64) -> Result<f64, ProjectError> {
    if !offset_ms.is_finite()
        || !(MIN_ALIGNMENT_OFFSET_MS..=MAX_ALIGNMENT_OFFSET_MS).contains(&offset_ms)
    {
        return Err(ProjectError::InvalidArgument);
    }
    Ok(normalize_zero(offset_ms))
}

fn validate_gain(gain_db: f64) -> Result<f64, ProjectError> {
    if !gain_db.is_finite() || !(MIN_GAIN_DB..=MAX_GAIN_DB).contains(&gain_db) {
        return Err(ProjectError::InvalidArgument);
    }
    Ok(normalize_zero(gain_db))
}

fn map_io_err(err: io::Error) -> ProjectError {
    match err.kind() {
        io::ErrorKind::NotFound => ProjectError::NotFound,
        io::ErrorKind::InvalidInput => ProjectError::InvalidArgument,
        io::ErrorKind::AlreadyExists => ProjectError::InvalidState,
        _ => ProjectError::IoFailure,
    }
}

fn write_manifest_atomic(bundle_dir: &Path, manifest: &ProjectManifestV1) -> Result<(), ProjectError> {
    let mut bytes = serde_json::to_vec_pretty(manifest).map_err(|_| ProjectError::InvalidArgument)?;
    bytes.push(b'\n');

    let tmp_path = bundle_dir.join(MANIFEST_TMP_FILE);
    let final_path = bundle_dir.join(MANIFEST_FILE);

    let write_res = (|| -> io::Result<()> {
        let mut file = File::create(&tmp_path)?;
        file.write_all(&bytes)?;
        file.sync_all()?;
        Ok(())
    })();

    if let Err(err) = write_res {
        let _ = fs::remove_file(&tmp_path);
        return Err(map_io_err(err));
    }

    if let Err(err) = fs::rename(&tmp_path, &final_path) {
        let _ = fs::remove_file(&tmp_path);
        return Err(map_io_err(err));
    }

    Ok(())
}

fn parse_and_validate_manifest(bundle_path: &Path) -> Result<(ProjectManifestV1, AccompanimentModeKind, bool), ProjectError> {
    let raw = fs::read(bundle_path.join(MANIFEST_FILE)).map_err(map_io_err)?;
    let value: serde_json::Value =
        serde_json::from_slice(&raw).map_err(|_| ProjectError::UnsupportedSchema)?;

    let schema_version = value
        .as_object()
        .and_then(|obj| obj.get("schemaVersion"))
        .and_then(serde_json::Value::as_u64)
        .ok_or(ProjectError::UnsupportedSchema)?;
    if schema_version != u64::from(PROJECT_SCHEMA_V1) {
        return Err(ProjectError::UnsupportedSchema);
    }

    let manifest: ProjectManifestV1 =
        serde_json::from_value(value).map_err(|_| ProjectError::UnsupportedSchema)?;

    if manifest.sample_rate_hz != INTERNAL_SAMPLE_RATE_HZ
        || ProjectId::parse(&manifest.project_id).is_err()
        || manifest.created_at.is_empty()
        || manifest.created_at.len() > 128
        || manifest.tracks.vocal_raw != VOCAL_RAW_FILE
    {
        return Err(ProjectError::UnsupportedSchema);
    }

    let has_bgm = match manifest.tracks.bgm_raw.as_deref() {
        Some(BGM_RAW_FILE) => true,
        None => false,
        Some(_) => return Err(ProjectError::UnsupportedSchema),
    };

    let mode = match manifest.accompaniment_mode.as_deref() {
        Some(raw_mode) => {
            AccompanimentModeKind::parse(raw_mode).map_err(|_| ProjectError::UnsupportedSchema)?
        }
        None if has_bgm => AccompanimentModeKind::FilePlayback,
        None => AccompanimentModeKind::ExternalMixVocalOnly,
    };

    let offset = manifest.alignment_offset_ms.unwrap_or(0.0);
    if validate_offset(offset).is_err()
        || validate_gain(manifest.mix.vocal_gain_db).is_err()
        || validate_gain(manifest.mix.bgm_gain_db).is_err()
    {
        return Err(ProjectError::UnsupportedSchema);
    }

    Ok((manifest, mode, has_bgm))
}

fn inspect_bundle_durations(bundle_path: &Path, has_bgm: bool) -> Result<(u64, u64), ProjectError> {
    let vocal_path = bundle_path.join(VOCAL_RAW_FILE);
    let vocal_reader = WavFloatReader::open(&vocal_path).map_err(map_io_err)?;
    let vocal_meta = vocal_reader.metadata();
    if vocal_meta.channels != 1 || vocal_meta.sample_rate_hz != INTERNAL_SAMPLE_RATE_HZ {
        return Err(ProjectError::UnsupportedSchema);
    }
    let vocal_duration_ms = inspect_wav_duration_ms(&vocal_path).map_err(map_io_err)?;

    let bgm_duration_ms = if has_bgm {
        let bgm_path = bundle_path.join(BGM_RAW_FILE);
        let bgm_reader = WavFloatReader::open(&bgm_path).map_err(map_io_err)?;
        let bgm_meta = bgm_reader.metadata();
        if bgm_meta.channels != 2 || bgm_meta.sample_rate_hz != INTERNAL_SAMPLE_RATE_HZ {
            return Err(ProjectError::UnsupportedSchema);
        }
        frames_to_duration_ms(bgm_meta.total_frames, bgm_meta.sample_rate_hz)
    } else {
        0
    };

    Ok((vocal_duration_ms, bgm_duration_ms))
}

fn build_record(
    manifest: &ProjectManifestV1,
    mode: AccompanimentModeKind,
    has_bgm: bool,
    vocal_duration_ms: u64,
    bgm_duration_ms: u64,
) -> ProjectRecord {
    ProjectRecord {
        schema_version: manifest.schema_version,
        project_id: manifest.project_id.clone(),
        created_at: manifest.created_at.clone(),
        sample_rate_hz: manifest.sample_rate_hz,
        accompaniment_mode: mode,
        alignment_offset_ms: normalize_zero(manifest.alignment_offset_ms.unwrap_or(0.0)),
        has_bgm,
        vocal_gain_db: normalize_zero(manifest.mix.vocal_gain_db),
        bgm_gain_db: normalize_zero(manifest.mix.bgm_gain_db),
        vocal_duration_ms,
        bgm_duration_ms,
    }
}

fn same_target_file(candidate: &Path, protected: &Path) -> bool {
    if candidate == protected {
        return true;
    }
    let (Some(cand_name), Some(prot_name)) = (candidate.file_name(), protected.file_name()) else {
        return false;
    };
    if cand_name != prot_name {
        return false;
    }
    let (Some(cand_parent), Some(prot_parent)) = (candidate.parent(), protected.parent()) else {
        return false;
    };
    match (fs::canonicalize(cand_parent), fs::canonicalize(prot_parent)) {
        (Ok(a), Ok(b)) => a == b,
        _ => false,
    }
}

struct ActiveTake {
    bundle_dir: PathBuf,
    project_id: String,
    created_at: String,
    mode: AccompanimentModeKind,
    vocal_writer: WavFloatWriter,
    bgm_writer: Option<WavFloatWriter>,
}

/// Non-RT writer producing a new split-track `.singee` bundle on disk.
pub struct FsTakeRecorder {
    bundle_path: PathBuf,
    state: Mutex<Option<ActiveTake>>,
}

impl FsTakeRecorder {
    /// Creates `<parent_dir>/<project_id>.singee` and opens its raw float32 WAV tracks.
    ///
    /// Never overwrites an existing bundle directory.
    pub fn start(
        parent_dir: &Path,
        project_id: &ProjectId,
        created_at: &str,
        mode: AccompanimentModeKind,
        has_bgm: bool,
    ) -> Result<Self, ProjectError> {
        if parent_dir.as_os_str().is_empty()
            || created_at.is_empty()
            || created_at.len() > 128
            || created_at.bytes().any(|b| b.is_ascii_control())
        {
            return Err(ProjectError::InvalidArgument);
        }

        fs::create_dir_all(parent_dir).map_err(map_io_err)?;
        let bundle_dir = parent_dir.join(format!("{}.singee", project_id.as_str()));
        if bundle_dir.join(VOCAL_RAW_FILE).exists() || bundle_dir.join(MANIFEST_FILE).exists() {
            return Err(ProjectError::InvalidState);
        }
        fs::create_dir(&bundle_dir).map_err(|err| {
            if err.kind() == io::ErrorKind::AlreadyExists {
                ProjectError::InvalidState
            } else {
                map_io_err(err)
            }
        })?;

        let vocal_writer = match WavFloatWriter::create(
            bundle_dir.join(VOCAL_RAW_FILE),
            1,
            INTERNAL_SAMPLE_RATE_HZ,
        ) {
            Ok(writer) => writer,
            Err(err) => {
                let _ = fs::remove_dir_all(&bundle_dir);
                return Err(map_io_err(err));
            }
        };

        let bgm_writer = if has_bgm {
            match WavFloatWriter::create(
                bundle_dir.join(BGM_RAW_FILE),
                2,
                INTERNAL_SAMPLE_RATE_HZ,
            ) {
                Ok(writer) => Some(writer),
                Err(err) => {
                    drop(vocal_writer);
                    let _ = fs::remove_dir_all(&bundle_dir);
                    return Err(map_io_err(err));
                }
            }
        } else {
            None
        };

        let active = ActiveTake {
            bundle_dir: bundle_dir.clone(),
            project_id: project_id.as_str().to_owned(),
            created_at: created_at.to_owned(),
            mode,
            vocal_writer,
            bgm_writer,
        };

        Ok(Self {
            bundle_path: bundle_dir,
            state: Mutex::new(Some(active)),
        })
    }

    /// Returns the path of the `.singee` bundle directory owned by this recorder.
    pub fn bundle_path(&self) -> &Path {
        &self.bundle_path
    }

    /// Appends mono 48 kHz dry vocal PCM samples (non-RT thread only).
    pub fn append_vocal(&self, samples: &[f32]) -> Result<(), ProjectError> {
        let mut guard = self.state.lock().map_err(|_| ProjectError::InvalidState)?;
        let active = guard.as_mut().ok_or(ProjectError::InvalidState)?;
        active.vocal_writer.write_samples(samples).map_err(map_io_err)
    }

    /// Appends interleaved stereo 48 kHz accompaniment PCM samples (non-RT thread only).
    pub fn append_bgm(&self, interleaved_stereo: &[f32]) -> Result<(), ProjectError> {
        if !interleaved_stereo.len().is_multiple_of(2) {
            return Err(ProjectError::InvalidArgument);
        }
        let mut guard = self.state.lock().map_err(|_| ProjectError::InvalidState)?;
        let active = guard.as_mut().ok_or(ProjectError::InvalidState)?;
        let writer = active.bgm_writer.as_mut().ok_or(ProjectError::InvalidState)?;
        writer.write_samples(interleaved_stereo).map_err(map_io_err)
    }

    /// Finalizes and syncs raw WAV files, then atomically writes `project.json`.
    pub fn finish(&self, alignment_offset_ms: f64) -> Result<ProjectRecord, ProjectError> {
        let offset = validate_offset(alignment_offset_ms)?;
        let started = Instant::now();

        let active = {
            let mut guard = self.state.lock().map_err(|_| ProjectError::InvalidState)?;
            guard.take().ok_or(ProjectError::InvalidState)?
        };

        let vocal_frames = active.vocal_writer.finish().map_err(map_io_err)?;
        let (has_bgm, bgm_frames) = match active.bgm_writer {
            Some(writer) => (true, writer.finish().map_err(map_io_err)?),
            None => (false, 0),
        };

        let manifest = ProjectManifestV1 {
            schema_version: PROJECT_SCHEMA_V1,
            project_id: active.project_id,
            created_at: active.created_at,
            sample_rate_hz: INTERNAL_SAMPLE_RATE_HZ,
            accompaniment_mode: Some(active.mode.as_str().to_owned()),
            alignment_offset_ms: Some(offset),
            tracks: TracksManifestV1 {
                vocal_raw: VOCAL_RAW_FILE.to_owned(),
                bgm_raw: has_bgm.then(|| BGM_RAW_FILE.to_owned()),
            },
            mix: MixManifestV1 {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
            },
        };

        write_manifest_atomic(&active.bundle_dir, &manifest)?;

        let duration_ns = started.elapsed().as_nanos().min(u128::from(u64::MAX)) as u64;
        log_event(LogLevel::Info, "singee-project", "take_finished", "ok", duration_ns);

        let vocal_duration_ms = frames_to_duration_ms(vocal_frames, INTERNAL_SAMPLE_RATE_HZ);
        let bgm_duration_ms = frames_to_duration_ms(bgm_frames, INTERNAL_SAMPLE_RATE_HZ);
        Ok(build_record(
            &manifest,
            active.mode,
            has_bgm,
            vocal_duration_ms,
            bgm_duration_ms,
        ))
    }

    /// Closes open handles and removes the incomplete bundle directory if not finished.
    pub fn cancel(&self) {
        let taken = match self.state.lock() {
            Ok(mut guard) => guard.take(),
            Err(_) => None,
        };
        if let Some(active) = taken {
            drop(active.vocal_writer);
            drop(active.bgm_writer);
            let _ = fs::remove_dir_all(&active.bundle_dir);
            log_event(LogLevel::Info, "singee-project", "take_canceled", "ok", 0);
        }
    }
}

/// Loads and validates a `.singee` bundle manifest and raw track durations.
pub fn load_project_bundle(bundle_path: &Path) -> Result<(String, ProjectRecord), ProjectError> {
    let (manifest, mode, has_bgm) = parse_and_validate_manifest(bundle_path)?;
    let (vocal_duration_ms, bgm_duration_ms) = inspect_bundle_durations(bundle_path, has_bgm)?;
    let record = build_record(&manifest, mode, has_bgm, vocal_duration_ms, bgm_duration_ms);
    Ok((bundle_path.to_string_lossy().into_owned(), record))
}

/// Atomically updates only `mix` gains and `alignmentOffsetMs` in `project.json`.
///
/// Never modifies `vocal_raw.wav` or `bgm_raw.wav`.
pub fn save_project_mix(
    bundle_path: &Path,
    vocal_gain_db: f64,
    bgm_gain_db: f64,
    alignment_offset_ms: f64,
) -> Result<ProjectRecord, ProjectError> {
    let vocal_gain = validate_gain(vocal_gain_db)?;
    let bgm_gain = validate_gain(bgm_gain_db)?;
    let offset = validate_offset(alignment_offset_ms)?;
    let started = Instant::now();

    let (mut manifest, mode, has_bgm) = parse_and_validate_manifest(bundle_path)?;
    let (vocal_duration_ms, bgm_duration_ms) = inspect_bundle_durations(bundle_path, has_bgm)?;

    manifest.mix.vocal_gain_db = vocal_gain;
    manifest.mix.bgm_gain_db = bgm_gain;
    manifest.alignment_offset_ms = Some(offset);

    write_manifest_atomic(bundle_path, &manifest)?;

    let duration_ns = started.elapsed().as_nanos().min(u128::from(u64::MAX)) as u64;
    log_event(LogLevel::Info, "singee-project", "mix_saved", "ok", duration_ns);

    Ok(build_record(&manifest, mode, has_bgm, vocal_duration_ms, bgm_duration_ms))
}

/// Lists valid `.singee` bundles under `parent_dir`, sorted descending by `created_at` then `project_id`.
pub fn list_project_bundles(parent_dir: &Path) -> Result<Vec<(String, ProjectRecord)>, ProjectError> {
    let entries = match fs::read_dir(parent_dir) {
        Ok(iter) => iter,
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(err) => return Err(map_io_err(err)),
    };

    let mut bundles = Vec::new();
    for entry in entries.flatten() {
        let path = entry.path();
        let is_singee_dir = path.is_dir()
            && path.extension().and_then(|ext| ext.to_str()) == Some("singee");
        if !is_singee_dir {
            continue;
        }
        if let Ok(loaded) = load_project_bundle(&path) {
            bundles.push(loaded);
        }
    }

    bundles.sort_by(|a, b| {
        b.1.created_at
            .cmp(&a.1.created_at)
            .then_with(|| b.1.project_id.cmp(&a.1.project_id))
    });

    Ok(bundles)
}

/// Streams a non-destructive stereo 48 kHz IEEE-float32 WAV mixdown to `output_wav_path`.
///
/// Alignment follows `vocal[m]` aligned with `bgm[m + offset_frames]` (`vocal_idx = t - offset_frames`).
/// Output is written to `<output_wav_path>.tmp`, synced, and atomically renamed into place.
pub fn export_mix_wav(
    bundle_path: &Path,
    output_wav_path: &Path,
    config: ExportConfig,
) -> Result<ExportStats, ProjectError> {
    let vocal_gain = validate_gain(config.vocal_gain_db)?;
    let bgm_gain = validate_gain(config.bgm_gain_db)?;
    let offset_ms = validate_offset(config.alignment_offset_ms)?;

    if output_wav_path.as_os_str().is_empty() || output_wav_path.file_name().is_none() {
        return Err(ProjectError::InvalidArgument);
    }

    if let Some(parent) = output_wav_path.parent()
        && !parent.as_os_str().is_empty()
    {
        fs::create_dir_all(parent).map_err(map_io_err)?;
    }

    for protected in [VOCAL_RAW_FILE, BGM_RAW_FILE, MANIFEST_FILE] {
        if same_target_file(output_wav_path, &bundle_path.join(protected)) {
            return Err(ProjectError::InvalidArgument);
        }
    }

    let started = Instant::now();
    let (_, record) = load_project_bundle(bundle_path)?;

    let mut vocal_reader =
        WavFloatReader::open(bundle_path.join(VOCAL_RAW_FILE)).map_err(map_io_err)?;
    let vocal_frames = vocal_reader.metadata().total_frames;

    let mut bgm_reader = if config.include_bgm && record.has_bgm {
        Some(WavFloatReader::open(bundle_path.join(BGM_RAW_FILE)).map_err(map_io_err)?)
    } else {
        None
    };
    let bgm_frames = bgm_reader
        .as_ref()
        .map_or(0, |reader| reader.metadata().total_frames);

    let offset_frames = ms_to_frames(offset_ms, INTERNAL_SAMPLE_RATE_HZ);
    let total_frames = if offset_frames < 0 {
        bgm_frames.max(vocal_frames.saturating_sub(offset_frames.unsigned_abs()))
    } else {
        bgm_frames.max(vocal_frames.saturating_add(offset_frames as u64))
    };

    let vocal_lin = db_to_linear(vocal_gain);
    let bgm_lin = db_to_linear(bgm_gain);

    let mut tmp_os = output_wav_path.as_os_str().to_os_string();
    tmp_os.push(".tmp");
    let tmp_path = PathBuf::from(tmp_os);

    let mut writer =
        WavFloatWriter::create(&tmp_path, 2, INTERNAL_SAMPLE_RATE_HZ).map_err(map_io_err)?;

    let mut vocal_block = vec![0.0_f32; EXPORT_BLOCK_FRAMES];
    let mut vocal_read = Vec::with_capacity(EXPORT_BLOCK_FRAMES);
    let mut vocal_raw = Vec::with_capacity(EXPORT_BLOCK_FRAMES * 4);
    let mut bgm_read = Vec::with_capacity(EXPORT_BLOCK_FRAMES * 2);
    let mut bgm_raw = Vec::with_capacity(EXPORT_BLOCK_FRAMES * 8);
    let mut mix_block = Vec::with_capacity(EXPORT_BLOCK_FRAMES * 2);
    let mut peak_linear = 0.0_f32;

    let stream_res = (|| -> io::Result<()> {
        let mut block_start: u64 = 0;
        let offset_i128 = i128::from(offset_frames);
        let vocal_total_i128 = i128::from(vocal_frames);

        while block_start < total_frames {
            let block_len = (total_frames - block_start).min(EXPORT_BLOCK_FRAMES as u64) as usize;
            vocal_block[..block_len].fill(0.0);

            let req_start = i128::from(block_start) - offset_i128;
            let req_end = req_start + (block_len as i128);
            let clamped_start = req_start.max(0);
            let clamped_end = req_end.min(vocal_total_i128);
            if clamped_start < clamped_end {
                let dest_offset = (clamped_start - req_start) as usize;
                let count = (clamped_end - clamped_start) as usize;
                let read = vocal_reader.read_frames_into(
                    clamped_start as u64,
                    count,
                    &mut vocal_read,
                    &mut vocal_raw,
                )?;
                vocal_block[dest_offset..dest_offset + read].copy_from_slice(&vocal_read[..read]);
            }

            let bgm_read_frames = match bgm_reader.as_mut() {
                Some(reader) => {
                    reader.read_frames_into(block_start, block_len, &mut bgm_read, &mut bgm_raw)?
                }
                None => 0,
            };

            mix_block.clear();
            for (idx, &vocal_sample) in vocal_block[..block_len].iter().enumerate() {
                let v = vocal_sample * vocal_lin;
                let (bgm_l, bgm_r) = if idx < bgm_read_frames {
                    (bgm_read[idx * 2] * bgm_lin, bgm_read[idx * 2 + 1] * bgm_lin)
                } else {
                    (0.0, 0.0)
                };
                let left = soft_limit_export(v + bgm_l);
                let right = soft_limit_export(v + bgm_r);
                peak_linear = peak_linear.max(left.abs()).max(right.abs());
                mix_block.push(left);
                mix_block.push(right);
            }

            writer.write_samples(&mix_block)?;
            block_start += block_len as u64;
        }
        Ok(())
    })();

    if let Err(err) = stream_res {
        drop(writer);
        let _ = fs::remove_file(&tmp_path);
        return Err(map_io_err(err));
    }

    let output_frames = match writer.finish() {
        Ok(frames) => frames,
        Err(err) => {
            let _ = fs::remove_file(&tmp_path);
            return Err(map_io_err(err));
        }
    };

    if let Err(err) = fs::rename(&tmp_path, output_wav_path) {
        let _ = fs::remove_file(&tmp_path);
        return Err(map_io_err(err));
    }

    let duration_ns = started.elapsed().as_nanos().min(u128::from(u64::MAX)) as u64;
    log_event(LogLevel::Info, "singee-project", "mix_exported", "ok", duration_ns);

    Ok(ExportStats {
        output_frames,
        duration_ms: frames_to_duration_ms(output_frames, INTERNAL_SAMPLE_RATE_HZ),
        peak_linear,
        sample_rate_hz: INTERNAL_SAMPLE_RATE_HZ,
    })
}

/// Filesystem-backed implementation of [`ProjectRepositoryPort`].
#[derive(Debug, Default, Clone, Copy)]
pub struct FsProjectRepository;

impl ProjectRepositoryPort for FsProjectRepository {
    fn load_manifest(&self, bundle_path: &str) -> Result<(String, ProjectRecord), ProjectError> {
        load_project_bundle(Path::new(bundle_path))
    }

    fn save_manifest(
        &self,
        bundle_path: &str,
        vocal_gain_db: f64,
        bgm_gain_db: f64,
        alignment_offset_ms: f64,
    ) -> Result<ProjectRecord, ProjectError> {
        save_project_mix(
            Path::new(bundle_path),
            vocal_gain_db,
            bgm_gain_db,
            alignment_offset_ms,
        )
    }

    fn list_manifests(&self, parent_dir: &str) -> Result<Vec<(String, ProjectRecord)>, ProjectError> {
        list_project_bundles(Path::new(parent_dir))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use singee_core_shared::limits::EXPORT_LIMITER_LINEAR;
    use std::sync::atomic::{AtomicU64, Ordering};

    static DIR_COUNTER: AtomicU64 = AtomicU64::new(0);

    struct TempDir(PathBuf);

    impl TempDir {
        fn new(label: &str) -> Self {
            let id = DIR_COUNTER.fetch_add(1, Ordering::Relaxed);
            let path = std::env::temp_dir().join(format!(
                "singee-fs-test-{}-{id}-{label}",
                std::process::id()
            ));
            fs::create_dir_all(&path).unwrap();
            Self(path)
        }

        fn path(&self) -> &Path {
            &self.0
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn impulse_alignment_negative_and_positive_offsets() {
        let dir = TempDir::new("align");

        // Negative offset (-10 ms = -480 frames): vocal impulse at 480 aligns with BGM impulse at 0.
        let id_neg = ProjectId::parse("align_neg").unwrap();
        let rec = FsTakeRecorder::start(
            dir.path(),
            &id_neg,
            "2026-12-18T10:00:00Z",
            AccompanimentModeKind::SystemManagedMix,
            true,
        )
        .unwrap();
        let mut vocal = vec![0.0_f32; 960];
        vocal[480] = 0.25;
        let mut bgm = vec![0.0_f32; 960 * 2];
        bgm[0] = 0.2;
        bgm[1] = 0.3;
        rec.append_vocal(&vocal).unwrap();
        rec.append_bgm(&bgm).unwrap();
        let record = rec.finish(-10.0).unwrap();
        assert_eq!(record.vocal_duration_ms, 20);
        assert_eq!(record.bgm_duration_ms, 20);

        let bundle = rec.bundle_path().to_path_buf();
        assert!(!bundle.join(MANIFEST_TMP_FILE).exists());

        let out_neg = dir.path().join("mix_neg.wav");
        let stats = export_mix_wav(
            &bundle,
            &out_neg,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: -10.0,
                include_bgm: true,
            },
        )
        .unwrap();
        assert_eq!(stats.output_frames, 960);
        assert!(!dir.path().join("mix_neg.wav.tmp").exists());

        let mut reader = WavFloatReader::open(&out_neg).unwrap();
        let samples = reader.read_frame_chunk(0, 960).unwrap();
        assert!((samples[0] - 0.45).abs() < 1e-6);
        assert!((samples[1] - 0.55).abs() < 1e-6);
        assert_eq!(samples[480 * 2], 0.0);
        assert_eq!(samples[480 * 2 + 1], 0.0);

        // Positive offset (+10 ms = +480 frames): vocal impulse at 0 aligns with BGM impulse at 480.
        let id_pos = ProjectId::parse("align_pos").unwrap();
        let rec_pos = FsTakeRecorder::start(
            dir.path(),
            &id_pos,
            "2026-12-18T10:01:00Z",
            AccompanimentModeKind::FilePlayback,
            true,
        )
        .unwrap();
        let mut vocal_p = vec![0.0_f32; 480];
        vocal_p[0] = 0.25;
        let mut bgm_p = vec![0.0_f32; 960 * 2];
        bgm_p[480 * 2] = 0.2;
        bgm_p[480 * 2 + 1] = 0.3;
        rec_pos.append_vocal(&vocal_p).unwrap();
        rec_pos.append_bgm(&bgm_p).unwrap();
        rec_pos.finish(10.0).unwrap();

        let out_pos = dir.path().join("mix_pos.wav");
        let stats_pos = export_mix_wav(
            rec_pos.bundle_path(),
            &out_pos,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 10.0,
                include_bgm: true,
            },
        )
        .unwrap();
        assert_eq!(stats_pos.output_frames, 960);

        let mut reader_pos = WavFloatReader::open(&out_pos).unwrap();
        let samples_pos = reader_pos.read_frame_chunk(0, 960).unwrap();
        assert_eq!(samples_pos[0], 0.0);
        assert!((samples_pos[480 * 2] - 0.45).abs() < 1e-6);
        assert!((samples_pos[480 * 2 + 1] - 0.55).abs() < 1e-6);
    }

    #[test]
    fn export_limits_peaks_and_streams_across_multiple_blocks() {
        let dir = TempDir::new("limit");
        let id = ProjectId::parse("loud_take").unwrap();
        let rec = FsTakeRecorder::start(
            dir.path(),
            &id,
            "2026-12-18T10:02:00Z",
            AccompanimentModeKind::SystemPassthrough,
            true,
        )
        .unwrap();

        let total = 10_000usize;
        let mut vocal = vec![0.0_f32; total];
        let mut bgm = vec![0.0_f32; total * 2];
        // Straddle the 4096-frame block boundary with +50 ms (2400 frames) offset.
        vocal[4095] = 0.9;
        bgm[(4095 + 2400) * 2] = 0.9;
        bgm[(4095 + 2400) * 2 + 1] = -0.9;
        rec.append_vocal(&vocal).unwrap();
        rec.append_bgm(&bgm).unwrap();
        rec.finish(50.0).unwrap();

        let out = dir.path().join("loud.wav");
        let stats = export_mix_wav(
            rec.bundle_path(),
            &out,
            ExportConfig {
                vocal_gain_db: 12.0,
                bgm_gain_db: 12.0,
                alignment_offset_ms: 50.0,
                include_bgm: true,
            },
        )
        .unwrap();
        assert_eq!(stats.output_frames, (total + 2400) as u64);
        assert!(stats.peak_linear <= EXPORT_LIMITER_LINEAR);
        assert!(stats.peak_linear > 0.8);

        let mut reader = WavFloatReader::open(&out).unwrap();
        let decoded = reader.read_frame_chunk(0, total + 2400).unwrap();
        assert!(decoded.iter().all(|s| s.is_finite() && s.abs() <= EXPORT_LIMITER_LINEAR));
    }

    #[test]
    fn save_mix_is_non_destructive_and_atomic() {
        let dir = TempDir::new("mix");
        let id = ProjectId::parse("keep_raw").unwrap();
        let rec = FsTakeRecorder::start(
            dir.path(),
            &id,
            "2026-12-18T10:03:00Z",
            AccompanimentModeKind::FilePlayback,
            true,
        )
        .unwrap();
        rec.append_vocal(&[0.1, -0.2, 0.3, -0.4]).unwrap();
        rec.append_bgm(&[0.5, 0.5, -0.5, -0.5]).unwrap();
        rec.finish(0.0).unwrap();

        let bundle = rec.bundle_path();
        let vocal_before = fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap();
        let bgm_before = fs::read(bundle.join(BGM_RAW_FILE)).unwrap();

        let updated = save_project_mix(bundle, -3.5, 2.0, -12.5).unwrap();
        assert_eq!(updated.vocal_gain_db, -3.5);
        assert_eq!(updated.bgm_gain_db, 2.0);
        assert_eq!(updated.alignment_offset_ms, -12.5);
        assert!(!bundle.join(MANIFEST_TMP_FILE).exists());

        assert_eq!(fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap(), vocal_before);
        assert_eq!(fs::read(bundle.join(BGM_RAW_FILE)).unwrap(), bgm_before);

        let wide = save_project_mix(bundle, -3.5, 2.0, -4750.0).unwrap();
        assert_eq!(wide.alignment_offset_ms, -4750.0);

        assert_eq!(
            save_project_mix(bundle, -61.0, 0.0, 0.0),
            Err(ProjectError::InvalidArgument)
        );
        assert_eq!(
            save_project_mix(bundle, 0.0, 25.0, 0.0),
            Err(ProjectError::InvalidArgument)
        );
        assert_eq!(
            save_project_mix(bundle, 0.0, 0.0, 10_000.1),
            Err(ProjectError::InvalidArgument)
        );
        assert_eq!(
            save_project_mix(bundle, 0.0, 0.0, -10_000.1),
            Err(ProjectError::InvalidArgument)
        );
        assert_eq!(
            save_project_mix(bundle, f64::NAN, 0.0, 0.0),
            Err(ProjectError::InvalidArgument)
        );

        // Export refuses overwriting protected bundle files.
        assert_eq!(
            export_mix_wav(
                bundle,
                &bundle.join(VOCAL_RAW_FILE),
                ExportConfig {
                    vocal_gain_db: 0.0,
                    bgm_gain_db: 0.0,
                    alignment_offset_ms: 0.0,
                    include_bgm: false,
                },
            ),
            Err(ProjectError::InvalidArgument)
        );
        assert_eq!(fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap(), vocal_before);
    }

    #[test]
    fn start_refuses_overwrite_and_cancel_cleans_incomplete_bundle() {
        let dir = TempDir::new("lifecycle");
        let id = ProjectId::parse("take_1").unwrap();
        let rec = FsTakeRecorder::start(
            dir.path(),
            &id,
            "2026-12-18T10:04:00Z",
            AccompanimentModeKind::ExternalMixVocalOnly,
            false,
        )
        .unwrap();
        assert_eq!(rec.append_bgm(&[0.1]), Err(ProjectError::InvalidArgument));
        assert_eq!(rec.append_bgm(&[0.1, 0.2]), Err(ProjectError::InvalidState));
        rec.append_vocal(&[0.2, 0.4]).unwrap();
        let bundle = rec.bundle_path().to_path_buf();
        assert!(bundle.exists());

        rec.cancel();
        assert!(!bundle.exists());

        // Now record and finish properly; cancel after finish is a no-op.
        let rec2 = FsTakeRecorder::start(
            dir.path(),
            &id,
            "2026-12-18T10:05:00Z",
            AccompanimentModeKind::ExternalMixVocalOnly,
            false,
        )
        .unwrap();
        rec2.append_vocal(&[0.2, 0.4]).unwrap();
        rec2.finish(0.0).unwrap();
        rec2.cancel();
        assert!(bundle.exists());
        let original = fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap();

        // Starting with the same project ID must fail without overwriting.
        let dup = FsTakeRecorder::start(
            dir.path(),
            &id,
            "2026-12-18T10:06:00Z",
            AccompanimentModeKind::ExternalMixVocalOnly,
            false,
        );
        assert!(matches!(dup, Err(ProjectError::InvalidState)));
        assert_eq!(fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap(), original);
    }

    #[test]
    fn list_sorts_descending_and_skips_corrupt_entries_and_rejects_bad_schema() {
        let dir = TempDir::new("list");
        let missing = dir.path().join("does-not-exist");
        assert!(list_project_bundles(&missing).unwrap().is_empty());

        for (id_str, ts) in [
            ("take_a", "2026-12-18T09:00:00Z"),
            ("take_b", "2026-12-18T11:00:00Z"),
            ("take_c", "2026-12-18T11:00:00Z"),
        ] {
            let id = ProjectId::parse(id_str).unwrap();
            let rec = FsTakeRecorder::start(
                dir.path(),
                &id,
                ts,
                AccompanimentModeKind::ExternalMixVocalOnly,
                false,
            )
            .unwrap();
            rec.finish(0.0).unwrap();
        }

        // Add corrupt bundle, v2 bundle, and unrelated directory.
        let corrupt = dir.path().join("broken.singee");
        fs::create_dir_all(&corrupt).unwrap();
        fs::write(corrupt.join(MANIFEST_FILE), b"{not-json").unwrap();

        let future = dir.path().join("future.singee");
        fs::create_dir_all(&future).unwrap();
        fs::write(
            future.join(MANIFEST_FILE),
            br#"{"schemaVersion":2,"projectId":"future","createdAt":"2026-12-18T12:00:00Z","sampleRateHz":48000,"extraField":true,"tracks":{"vocalRaw":"vocal_raw.wav"},"mix":{"vocalGainDb":0,"bgmGainDb":0}}"#,
        )
        .unwrap();
        assert_eq!(
            load_project_bundle(&future),
            Err(ProjectError::UnsupportedSchema)
        );

        let unknown_field = dir.path().join("unknown.singee");
        fs::create_dir_all(&unknown_field).unwrap();
        fs::write(
            unknown_field.join(MANIFEST_FILE),
            br#"{"schemaVersion":1,"projectId":"unknown","createdAt":"2026-12-18T12:00:00Z","sampleRateHz":48000,"bogus":1,"tracks":{"vocalRaw":"vocal_raw.wav"},"mix":{"vocalGainDb":0,"bgmGainDb":0}}"#,
        )
        .unwrap();
        assert_eq!(
            load_project_bundle(&unknown_field),
            Err(ProjectError::UnsupportedSchema)
        );

        fs::create_dir_all(dir.path().join("not_a_bundle")).unwrap();

        let listed = list_project_bundles(dir.path()).unwrap();
        let ids: Vec<&str> = listed.iter().map(|(_, r)| r.project_id.as_str()).collect();
        assert_eq!(ids, vec!["take_c", "take_b", "take_a"]);
    }
}
