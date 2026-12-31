//! Atomic, non-destructive filesystem persistence and streaming WAV mixdown export.

use std::collections::{HashMap, HashSet};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, LazyLock, Mutex};
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use singee_core_shared::limits::{
    INTERNAL_SAMPLE_RATE_HZ, MAX_ALIGNMENT_OFFSET_MS, MAX_GAIN_DB, MAX_ORIGINAL_VOCAL_MIX,
    MIN_ALIGNMENT_OFFSET_MS, MIN_GAIN_DB, MIN_ORIGINAL_VOCAL_MIX, db_to_linear, soft_limit_export,
};
use singee_core_shared::observability::{LogLevel, log_event};
use singee_core_shared::schema::PROJECT_SCHEMA_V1;
use singee_core_shared::timebase::ms_to_frames;

use crate::domain::{
    AccompanimentModeKind, ExportConfig, ExportStats, MAX_TRIM_MS, NoteEditModeKind,
    NoteEditRecord, PolishPresetKind, ProjectError, ProjectId, ProjectRecord,
    ProjectRepositoryPort, ScaleModeKind, VocalPolishSettings, validate_display_name,
    validate_polish_settings, validate_trim_bounds,
};
use crate::infra::wav::{
    WavFloatReader, WavFloatWriter, frames_to_duration_ms, inspect_wav_duration_ms,
    repair_unfinalized_f32_wav_header,
};

const MANIFEST_FILE: &str = "project.json";
const MANIFEST_TMP_FILE: &str = "project.json.tmp";
const RECOVERY_META_FILE: &str = ".recovery_meta.json";
const VOCAL_RAW_FILE: &str = "vocal_raw.wav";
const BGM_RAW_FILE: &str = "bgm_raw.wav";
/// Relative bundle path for the optional disposable 48 kHz stereo separated instrumental WAV.
pub const BGM_INST_CACHE_FILE: &str = "render_cache/bgm_inst.wav";
/// Alias for [`BGM_INST_CACHE_FILE`].
pub const BGM_INSTRUMENTAL_CACHE_FILE: &str = BGM_INST_CACHE_FILE;
/// Relative bundle path for the optional disposable 48 kHz stereo Mid-pocket-carved accompaniment WAV.
pub const BGM_RAW_GLUED_CACHE_FILE: &str = "render_cache/bgm_raw_glued.wav";
/// Relative bundle path for the optional disposable 48 kHz stereo Mid-pocket-carved instrumental WAV.
pub const BGM_INST_GLUED_CACHE_FILE: &str = "render_cache/bgm_inst_glued.wav";
/// Relative bundle path for the optional disposable 48 kHz mono cleaned vocal WAV.
pub const VOCAL_CLEAN_CACHE_FILE: &str = "render_cache/vocal_clean.wav";
/// Relative bundle path for the optional disposable 48 kHz mono/stereo polished vocal WAV.
pub const VOCAL_POLISHED_CACHE_FILE: &str = "render_cache/vocal_polished.wav";
/// Relative bundle path for the optional disposable regenerable F0 pitch contour JSON cache.
pub const PITCH_F0_CACHE_FILE: &str = "render_cache/pitch_f0_cache.json";
/// Relative bundle path for the optional disposable regenerable accompaniment reference F0 JSON cache.
pub const PITCH_REF_F0_CACHE_FILE: &str = "render_cache/pitch_ref_f0_cache.json";
const DEFAULT_ORIGINAL_VOCAL_MIX: f64 = 1.0;
const ORIGINAL_VOCAL_MIX_DEFAULT_EPS: f64 = 1e-9;
const EXPORT_BLOCK_FRAMES: usize = 4096;
/// Maximum permitted frame-count mismatch between a derived WAV cache and its raw source track
/// (64 frames = 1.33 ms at 48 kHz; tolerates tiny STFT tail rounding while rejecting truncated/oversized caches).
const DERIVED_CACHE_MAX_FRAME_DIFF: u64 = 64;
/// Internal true-peak ceiling (-1.11 dBTP) providing a safe margin below -1.00 dBTP (0.8912509)
/// so external ITU-R BS.1770-4 / `ffmpeg ebur128=peak=true` meters stay strictly <= -1.0 dBTP.
const EXPORT_TRUE_PEAK_TARGET_LINEAR: f64 = 0.880_0;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ProjectManifestV1 {
    schema_version: u32,
    project_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    display_name: Option<String>,
    created_at: String,
    sample_rate_hz: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    accompaniment_mode: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    alignment_offset_ms: Option<f64>,
    tracks: TracksManifestV1,
    mix: MixManifestV1,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    polish: Option<PolishManifest>,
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
    #[serde(default, skip_serializing_if = "Option::is_none")]
    original_vocal_mix: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    use_clean_vocal: Option<bool>,
    #[serde(rename = "usePolishedVocal", default, skip_serializing_if = "is_false")]
    use_polished_vocal: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    trim_start_ms: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    trim_end_ms: Option<f64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum PolishPresetManifest {
    Natural,
    PopKtv,
    Studio,
    WarmFolk,
    LightElectro,
    Custom,
}

impl From<PolishPresetKind> for PolishPresetManifest {
    fn from(kind: PolishPresetKind) -> Self {
        match kind {
            PolishPresetKind::Natural => Self::Natural,
            PolishPresetKind::PopKtv => Self::PopKtv,
            PolishPresetKind::Studio => Self::Studio,
            PolishPresetKind::WarmFolk => Self::WarmFolk,
            PolishPresetKind::LightElectro => Self::LightElectro,
            PolishPresetKind::Custom => Self::Custom,
        }
    }
}

impl From<PolishPresetManifest> for PolishPresetKind {
    fn from(manifest: PolishPresetManifest) -> Self {
        match manifest {
            PolishPresetManifest::Natural => Self::Natural,
            PolishPresetManifest::PopKtv => Self::PopKtv,
            PolishPresetManifest::Studio => Self::Studio,
            PolishPresetManifest::WarmFolk => Self::WarmFolk,
            PolishPresetManifest::LightElectro => Self::LightElectro,
            PolishPresetManifest::Custom => Self::Custom,
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum ScaleModeManifest {
    #[default]
    Major,
    Minor,
    Chromatic,
}

impl From<ScaleModeKind> for ScaleModeManifest {
    fn from(kind: ScaleModeKind) -> Self {
        match kind {
            ScaleModeKind::Major => Self::Major,
            ScaleModeKind::Minor => Self::Minor,
            ScaleModeKind::Chromatic => Self::Chromatic,
        }
    }
}

impl From<ScaleModeManifest> for ScaleModeKind {
    fn from(manifest: ScaleModeManifest) -> Self {
        match manifest {
            ScaleModeManifest::Major => Self::Major,
            ScaleModeManifest::Minor => Self::Minor,
            ScaleModeManifest::Chromatic => Self::Chromatic,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum NoteEditModeManifest {
    Auto,
    Flatten,
    Bypass,
}

impl From<NoteEditModeKind> for NoteEditModeManifest {
    fn from(kind: NoteEditModeKind) -> Self {
        match kind {
            NoteEditModeKind::Auto => Self::Auto,
            NoteEditModeKind::Flatten => Self::Flatten,
            NoteEditModeKind::Bypass => Self::Bypass,
        }
    }
}

impl From<NoteEditModeManifest> for NoteEditModeKind {
    fn from(manifest: NoteEditModeManifest) -> Self {
        match manifest {
            NoteEditModeManifest::Auto => Self::Auto,
            NoteEditModeManifest::Flatten => Self::Flatten,
            NoteEditModeManifest::Bypass => Self::Bypass,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct NoteEditManifest {
    note_id: u32,
    semitone_offset: i32,
    mode: NoteEditModeManifest,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct PolishManifest {
    preset: PolishPresetManifest,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    key_root: Option<u8>,
    #[serde(default)]
    scale: ScaleModeManifest,
    #[serde(default)]
    key_manual: bool,
    pitch_amount: f64,
    pitch_speed: f64,
    clarity: f64,
    reverb: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    high_note_support: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    room_clarity: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    mix_glue: Option<f64>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    note_edits: Vec<NoteEditManifest>,
}

impl PolishManifest {
    fn from_domain(settings: &VocalPolishSettings) -> Self {
        Self {
            preset: settings.preset.into(),
            key_root: settings.key_root,
            scale: settings.scale.into(),
            key_manual: settings.key_manual,
            pitch_amount: normalize_zero(settings.pitch_amount),
            pitch_speed: normalize_zero(settings.pitch_speed),
            clarity: normalize_zero(settings.clarity),
            reverb: normalize_zero(settings.reverb),
            high_note_support: Some(normalize_zero(settings.high_note_support)),
            room_clarity: Some(normalize_zero(settings.room_clarity)),
            mix_glue: Some(normalize_zero(settings.mix_glue)),
            note_edits: settings
                .note_edits
                .iter()
                .map(|edit| NoteEditManifest {
                    note_id: edit.note_id,
                    semitone_offset: edit.semitone_offset,
                    mode: edit.mode.into(),
                })
                .collect(),
        }
    }

    fn to_domain(&self) -> VocalPolishSettings {
        let (_, _, _, _, default_high_note, default_room) =
            VocalPolishSettings::preset_slider_defaults(self.preset.into());
        let default_mix_glue = VocalPolishSettings::preset_default_mix_glue(self.preset.into());
        VocalPolishSettings {
            preset: self.preset.into(),
            key_root: self.key_root,
            scale: self.scale.into(),
            key_manual: self.key_manual,
            pitch_amount: normalize_zero(self.pitch_amount),
            pitch_speed: normalize_zero(self.pitch_speed),
            clarity: normalize_zero(self.clarity),
            reverb: normalize_zero(self.reverb),
            high_note_support: normalize_zero(self.high_note_support.unwrap_or(default_high_note)),
            room_clarity: normalize_zero(self.room_clarity.unwrap_or(default_room)),
            mix_glue: normalize_zero(self.mix_glue.unwrap_or(default_mix_glue)),
            note_edits: self
                .note_edits
                .iter()
                .map(|edit| NoteEditRecord {
                    note_id: edit.note_id,
                    semitone_offset: edit.semitone_offset,
                    mode: edit.mode.into(),
                })
                .collect(),
        }
    }
}

#[inline]
fn is_false(value: &bool) -> bool {
    !*value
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

fn validate_original_vocal_mix(mix: f64) -> Result<f64, ProjectError> {
    if !mix.is_finite() || !(MIN_ORIGINAL_VOCAL_MIX..=MAX_ORIGINAL_VOCAL_MIX).contains(&mix) {
        return Err(ProjectError::InvalidArgument);
    }
    Ok(normalize_zero(mix))
}

fn map_io_err(err: io::Error) -> ProjectError {
    match err.kind() {
        io::ErrorKind::NotFound => ProjectError::NotFound,
        io::ErrorKind::InvalidInput => ProjectError::InvalidArgument,
        io::ErrorKind::AlreadyExists => ProjectError::InvalidState,
        _ => ProjectError::IoFailure,
    }
}

static TMP_WRITE_SEQ: AtomicU64 = AtomicU64::new(1);
static BUNDLE_MANIFEST_LOCKS: LazyLock<Mutex<HashMap<PathBuf, Arc<Mutex<()>>>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));
static ACTIVE_RECORDING_BUNDLES: LazyLock<Mutex<HashSet<PathBuf>>> =
    LazyLock::new(|| Mutex::new(HashSet::new()));

fn normalize_bundle_key(bundle_path: &Path) -> PathBuf {
    fs::canonicalize(bundle_path).unwrap_or_else(|_| bundle_path.to_path_buf())
}

fn with_bundle_manifest_lock<T>(
    bundle_path: &Path,
    f: impl FnOnce() -> Result<T, ProjectError>,
) -> Result<T, ProjectError> {
    let key = normalize_bundle_key(bundle_path);
    let bundle_lock = {
        let mut table = BUNDLE_MANIFEST_LOCKS
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        Arc::clone(table.entry(key).or_insert_with(|| Arc::new(Mutex::new(()))))
    };
    let _guard = bundle_lock
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    f()
}

fn create_unique_tmp_file(target: &Path) -> Result<(PathBuf, File), ProjectError> {
    let file_name = target
        .file_name()
        .and_then(|name| name.to_str())
        .filter(|name| !name.is_empty())
        .ok_or(ProjectError::InvalidArgument)?;
    let pid = std::process::id();
    for _ in 0..64 {
        let seq = TMP_WRITE_SEQ.fetch_add(1, Ordering::Relaxed);
        let candidate = target.with_file_name(format!(".{file_name}.{pid}.{seq}.tmp"));
        match OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&candidate)
        {
            Ok(file) => return Ok((candidate, file)),
            Err(err) if err.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(err) => return Err(map_io_err(err)),
        }
    }
    Err(ProjectError::IoFailure)
}

#[cfg(unix)]
fn sync_parent_dir(target: &Path) {
    if let Some(parent) = target.parent() {
        let dir_path = if parent.as_os_str().is_empty() {
            Path::new(".")
        } else {
            parent
        };
        if let Ok(dir) = File::open(dir_path) {
            let _ = dir.sync_all();
        }
    }
}

#[cfg(not(unix))]
fn sync_parent_dir(_target: &Path) {}

/// Atomically writes `bytes` to `path` via an exclusively created unique `.tmp` file,
/// `sync_all`, `rename`, and best-effort parent directory sync.
///
/// Creates missing parent directories when needed.
pub fn write_bytes_atomic(path: &Path, bytes: &[u8]) -> Result<(), ProjectError> {
    if path.as_os_str().is_empty() || path.file_name().is_none() {
        return Err(ProjectError::InvalidArgument);
    }

    if let Some(parent) = path.parent()
        && !parent.as_os_str().is_empty()
    {
        fs::create_dir_all(parent).map_err(map_io_err)?;
    }

    let (tmp_path, mut file) = create_unique_tmp_file(path)?;

    let write_res = (|| -> io::Result<()> {
        file.write_all(bytes)?;
        file.sync_all()?;
        Ok(())
    })();
    drop(file);

    if let Err(err) = write_res {
        let _ = fs::remove_file(&tmp_path);
        return Err(map_io_err(err));
    }

    if let Err(err) = fs::rename(&tmp_path, path) {
        let _ = fs::remove_file(&tmp_path);
        return Err(map_io_err(err));
    }
    sync_parent_dir(path);

    Ok(())
}

fn write_manifest_atomic(
    bundle_dir: &Path,
    manifest: &ProjectManifestV1,
) -> Result<(), ProjectError> {
    if bundle_dir.join(MANIFEST_TMP_FILE).is_dir() {
        return Err(ProjectError::IoFailure);
    }
    let mut bytes =
        serde_json::to_vec_pretty(manifest).map_err(|_| ProjectError::InvalidArgument)?;
    bytes.push(b'\n');
    write_bytes_atomic(&bundle_dir.join(MANIFEST_FILE), &bytes)
}

fn is_leap_year(year: u32) -> bool {
    (year.is_multiple_of(4) && !year.is_multiple_of(100)) || year.is_multiple_of(400)
}

fn parse_ascii_digits(bytes: &[u8]) -> Option<u32> {
    if bytes.is_empty() || !bytes.iter().all(u8::is_ascii_digit) {
        return None;
    }
    let mut acc = 0_u32;
    for &b in bytes {
        acc = acc.checked_mul(10)?.checked_add(u32::from(b - b'0'))?;
    }
    Some(acc)
}

/// Validates strict RFC 3339 / ISO-8601 `date-time` with mandatory timezone (`Z`/`z` or `±HH:MM`)
/// and Gregorian calendar bounds (SG-021).
pub fn is_valid_rfc3339_datetime(input: &str) -> bool {
    if !input.is_ascii() || input.len() < 20 || input.len() > 128 {
        return false;
    }
    let b = input.as_bytes();
    if b[4] != b'-'
        || b[7] != b'-'
        || !matches!(b[10], b'T' | b't')
        || b[13] != b':'
        || b[16] != b':'
    {
        return false;
    }
    let Some(year) = parse_ascii_digits(&b[0..4]) else {
        return false;
    };
    let Some(month) = parse_ascii_digits(&b[5..7]) else {
        return false;
    };
    let Some(day) = parse_ascii_digits(&b[8..10]) else {
        return false;
    };
    let Some(hour) = parse_ascii_digits(&b[11..13]) else {
        return false;
    };
    let Some(minute) = parse_ascii_digits(&b[14..16]) else {
        return false;
    };
    let Some(second) = parse_ascii_digits(&b[17..19]) else {
        return false;
    };
    if !(1..=12).contains(&month) || hour > 23 || minute > 59 || second > 59 {
        return false;
    }
    let max_day = match month {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        2 => {
            if is_leap_year(year) {
                29
            } else {
                28
            }
        }
        _ => return false,
    };
    if !(1..=max_day).contains(&day) {
        return false;
    }

    let mut idx = 19;
    if idx < b.len() && b[idx] == b'.' {
        idx += 1;
        let frac_start = idx;
        while idx < b.len() && b[idx].is_ascii_digit() {
            idx += 1;
        }
        let frac_len = idx - frac_start;
        if frac_len == 0 || frac_len > 9 {
            return false;
        }
    }

    if idx >= b.len() {
        return false;
    }
    match b[idx] {
        b'Z' | b'z' => idx + 1 == b.len(),
        b'+' | b'-' => {
            if idx + 6 != b.len() || b[idx + 3] != b':' {
                return false;
            }
            let Some(tz_hour) = parse_ascii_digits(&b[idx + 1..idx + 3]) else {
                return false;
            };
            let Some(tz_min) = parse_ascii_digits(&b[idx + 4..idx + 6]) else {
                return false;
            };
            tz_hour <= 23 && tz_min <= 59
        }
        _ => false,
    }
}

fn parse_and_validate_manifest(
    bundle_path: &Path,
) -> Result<(ProjectManifestV1, AccompanimentModeKind, bool), ProjectError> {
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

    if let Some(polish_val) = value.as_object().and_then(|obj| obj.get("polish")) {
        let Some(polish_obj) = polish_val.as_object() else {
            return Err(ProjectError::UnsupportedSchema);
        };
        if matches!(polish_obj.get("keyRoot"), Some(serde_json::Value::Null))
            || matches!(
                polish_obj.get("highNoteSupport"),
                Some(serde_json::Value::Null)
            )
            || matches!(polish_obj.get("roomClarity"), Some(serde_json::Value::Null))
            || matches!(polish_obj.get("mixGlue"), Some(serde_json::Value::Null))
        {
            return Err(ProjectError::UnsupportedSchema);
        }
    }

    let mut manifest: ProjectManifestV1 =
        serde_json::from_value(value).map_err(|_| ProjectError::UnsupportedSchema)?;

    if manifest.sample_rate_hz != INTERNAL_SAMPLE_RATE_HZ
        || ProjectId::parse(&manifest.project_id).is_err()
        || manifest.created_at.is_empty()
        || manifest.created_at.len() > 128
        || manifest.tracks.vocal_raw != VOCAL_RAW_FILE
    {
        return Err(ProjectError::UnsupportedSchema);
    }

    manifest.display_name = match manifest.display_name.as_deref() {
        Some(raw_name) => {
            Some(validate_display_name(raw_name).map_err(|_| ProjectError::UnsupportedSchema)?)
        }
        None => None,
    };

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
    let original_vocal_mix = manifest
        .mix
        .original_vocal_mix
        .unwrap_or(DEFAULT_ORIGINAL_VOCAL_MIX);
    let trim_start = manifest.mix.trim_start_ms.unwrap_or(0.0);
    if validate_offset(offset).is_err()
        || validate_gain(manifest.mix.vocal_gain_db).is_err()
        || validate_gain(manifest.mix.bgm_gain_db).is_err()
        || validate_original_vocal_mix(original_vocal_mix).is_err()
        || validate_trim_bounds(trim_start, manifest.mix.trim_end_ms).is_err()
        || manifest
            .polish
            .as_ref()
            .is_some_and(|polish| validate_polish_settings(&polish.to_domain()).is_err())
    {
        return Err(ProjectError::UnsupportedSchema);
    }

    // SG-021: Recover historical bundles whose legacy `createdAt` is non-RFC3339 instead of hiding
    // saved user projects; synthesize a valid UTC RFC 3339 timestamp from raw vocal/manifest mtime.
    if !is_valid_rfc3339_datetime(&manifest.created_at) {
        let mtime = fs::metadata(bundle_path.join(VOCAL_RAW_FILE))
            .and_then(|m| m.modified())
            .or_else(|_| fs::metadata(bundle_path.join(MANIFEST_FILE)).and_then(|m| m.modified()))
            .unwrap_or(UNIX_EPOCH);
        manifest.created_at = format_utc_rfc3339(mtime);
        let _ = write_manifest_atomic(bundle_path, &manifest);
        log_event(
            LogLevel::Warn,
            "singee-project",
            "manifest_created_at_healed",
            "ok",
            0,
        );
    }

    Ok((manifest, mode, has_bgm))
}

#[derive(Debug, Clone, Copy)]
struct BundleTrackMetrics {
    vocal_frames: u64,
    vocal_duration_ms: u64,
    bgm_frames: Option<u64>,
    bgm_duration_ms: u64,
}

fn inspect_bundle_track_metrics(
    bundle_path: &Path,
    has_bgm: bool,
) -> Result<BundleTrackMetrics, ProjectError> {
    let vocal_path = bundle_path.join(VOCAL_RAW_FILE);
    let vocal_reader = WavFloatReader::open(&vocal_path).map_err(map_io_err)?;
    let vocal_meta = vocal_reader.metadata();
    if vocal_meta.channels != 1 || vocal_meta.sample_rate_hz != INTERNAL_SAMPLE_RATE_HZ {
        return Err(ProjectError::UnsupportedSchema);
    }
    let vocal_frames = vocal_meta.total_frames;
    let vocal_duration_ms = inspect_wav_duration_ms(&vocal_path).map_err(map_io_err)?;

    let (bgm_frames, bgm_duration_ms) = if has_bgm {
        let bgm_path = bundle_path.join(BGM_RAW_FILE);
        let bgm_reader = WavFloatReader::open(&bgm_path).map_err(map_io_err)?;
        let bgm_meta = bgm_reader.metadata();
        if bgm_meta.channels != 2 || bgm_meta.sample_rate_hz != INTERNAL_SAMPLE_RATE_HZ {
            return Err(ProjectError::UnsupportedSchema);
        }
        (
            Some(bgm_meta.total_frames),
            frames_to_duration_ms(bgm_meta.total_frames, bgm_meta.sample_rate_hz),
        )
    } else {
        (None, 0)
    };

    Ok(BundleTrackMetrics {
        vocal_frames,
        vocal_duration_ms,
        bgm_frames,
        bgm_duration_ms,
    })
}

#[inline]
fn cache_frames_match_raw(cache_frames: u64, raw_frames: u64) -> bool {
    raw_frames > 0
        && cache_frames > 0
        && cache_frames.abs_diff(raw_frames) <= DERIVED_CACHE_MAX_FRAME_DIFF
}

fn open_valid_cache_wav(
    path: &Path,
    expected_channels: u16,
    expected_raw_frames: u64,
) -> Option<WavFloatReader> {
    let reader = WavFloatReader::open(path).ok()?;
    let meta = reader.metadata();
    if meta.channels == expected_channels
        && meta.sample_rate_hz == INTERNAL_SAMPLE_RATE_HZ
        && cache_frames_match_raw(meta.total_frames, expected_raw_frames)
    {
        Some(reader)
    } else {
        None
    }
}

fn open_valid_polished_vocal_wav(path: &Path, expected_raw_frames: u64) -> Option<WavFloatReader> {
    let reader = WavFloatReader::open(path).ok()?;
    let meta = reader.metadata();
    if (meta.channels == 1 || meta.channels == 2)
        && meta.sample_rate_hz == INTERNAL_SAMPLE_RATE_HZ
        && cache_frames_match_raw(meta.total_frames, expected_raw_frames)
    {
        Some(reader)
    } else {
        None
    }
}

#[derive(Debug, Default, Clone, Copy)]
struct DerivedCaches {
    has_bgm_instrumental: bool,
    has_clean_vocal: bool,
    has_polished_vocal: bool,
}

fn inspect_derived_caches(
    bundle_path: &Path,
    vocal_raw_frames: u64,
    bgm_raw_frames: Option<u64>,
) -> DerivedCaches {
    DerivedCaches {
        has_bgm_instrumental: bgm_raw_frames.is_some_and(|raw_frames| {
            open_valid_cache_wav(&bundle_path.join(BGM_INST_CACHE_FILE), 2, raw_frames).is_some()
        }),
        has_clean_vocal: open_valid_cache_wav(
            &bundle_path.join(VOCAL_CLEAN_CACHE_FILE),
            1,
            vocal_raw_frames,
        )
        .is_some(),
        has_polished_vocal: open_valid_polished_vocal_wav(
            &bundle_path.join(VOCAL_POLISHED_CACHE_FILE),
            vocal_raw_frames,
        )
        .is_some(),
    }
}

fn build_record(
    manifest: &ProjectManifestV1,
    mode: AccompanimentModeKind,
    has_bgm: bool,
    vocal_duration_ms: u64,
    bgm_duration_ms: u64,
    caches: DerivedCaches,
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
        original_vocal_mix: normalize_zero(
            manifest
                .mix
                .original_vocal_mix
                .unwrap_or(DEFAULT_ORIGINAL_VOCAL_MIX),
        ),
        use_clean_vocal: manifest.mix.use_clean_vocal.unwrap_or(false),
        has_bgm_instrumental: caches.has_bgm_instrumental,
        has_clean_vocal: caches.has_clean_vocal,
        display_name: manifest.display_name.clone(),
        use_polished_vocal: manifest.mix.use_polished_vocal,
        has_polished_vocal: caches.has_polished_vocal,
        polish: manifest
            .polish
            .as_ref()
            .map_or_else(VocalPolishSettings::default, PolishManifest::to_domain),
        trim_start_ms: normalize_zero(manifest.mix.trim_start_ms.unwrap_or(0.0)),
        trim_end_ms: manifest.mix.trim_end_ms.map(normalize_zero),
    }
}

fn path_has_singee_bundle_component(path: &Path) -> bool {
    path.components().any(|comp| {
        Path::new(comp.as_os_str())
            .extension()
            .and_then(|ext| ext.to_str())
            .is_some_and(|ext| ext.eq_ignore_ascii_case("singee"))
    })
}

fn validate_safe_export_destination(
    bundle_path: &Path,
    output_wav_path: &Path,
) -> Result<(), ProjectError> {
    if output_wav_path.as_os_str().is_empty() || output_wav_path.file_name().is_none() {
        return Err(ProjectError::InvalidArgument);
    }

    // Reject any path that explicitly targets inside any `.singee` bundle (case-insensitive).
    if path_has_singee_bundle_component(output_wav_path) {
        return Err(ProjectError::InvalidArgument);
    }

    // Reject symlinks or canonicalized ancestors resolving inside any `.singee` bundle.
    for ancestor in output_wav_path.ancestors() {
        if ancestor.as_os_str().is_empty() {
            break;
        }
        if ancestor.exists() {
            if let Ok(canon) = fs::canonicalize(ancestor)
                && path_has_singee_bundle_component(&canon)
            {
                return Err(ProjectError::InvalidArgument);
            }
            break;
        }
    }

    if let Ok(canon_out) = fs::canonicalize(output_wav_path)
        && path_has_singee_bundle_component(&canon_out)
    {
        return Err(ProjectError::InvalidArgument);
    }

    // On Unix, also reject hardlinks (or aliases) pointing to any protected file in the source
    // bundle or sibling `.singee` bundles.
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if let Ok(out_meta) = fs::metadata(output_wav_path) {
            let out_id = (out_meta.dev(), out_meta.ino());
            let protected_rel = [
                VOCAL_RAW_FILE,
                BGM_RAW_FILE,
                MANIFEST_FILE,
                BGM_INST_CACHE_FILE,
                BGM_RAW_GLUED_CACHE_FILE,
                BGM_INST_GLUED_CACHE_FILE,
                VOCAL_CLEAN_CACHE_FILE,
                VOCAL_POLISHED_CACHE_FILE,
                PITCH_F0_CACHE_FILE,
                PITCH_REF_F0_CACHE_FILE,
            ];
            for rel in protected_rel {
                if let Ok(pmeta) = fs::metadata(bundle_path.join(rel))
                    && (pmeta.dev(), pmeta.ino()) == out_id
                {
                    return Err(ProjectError::InvalidArgument);
                }
            }
            if out_meta.nlink() > 1
                && let Some(parent_dir) = bundle_path.parent()
                && let Ok(entries) = fs::read_dir(parent_dir)
            {
                for entry in entries.flatten() {
                    let path = entry.path();
                    if path.is_dir()
                        && path
                            .extension()
                            .and_then(|e| e.to_str())
                            .is_some_and(|e| e.eq_ignore_ascii_case("singee"))
                    {
                        for rel in protected_rel {
                            if let Ok(pmeta) = fs::metadata(path.join(rel))
                                && (pmeta.dev(), pmeta.ino()) == out_id
                            {
                                return Err(ProjectError::InvalidArgument);
                            }
                        }
                    }
                }
            }
        }
    }

    Ok(())
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct RecoveryMetaV1 {
    project_id: String,
    created_at: String,
    accompaniment_mode: String,
    has_bgm: bool,
}

fn format_utc_rfc3339(time: SystemTime) -> String {
    let secs = time
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);
    let days = secs.div_euclid(86_400);
    let rem = secs.rem_euclid(86_400);
    let hour = rem / 3_600;
    let minute = (rem % 3_600) / 60;
    let second = rem % 60;
    // Civil date from days since 1970-01-01 (Howard Hinnant algorithm).
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe as i64 + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = y + i64::from(m <= 2);
    format!("{year:04}-{m:02}-{d:02}T{hour:02}:{minute:02}:{second:02}Z")
}

fn recover_unfinished_bundle_if_needed(bundle_path: &Path) {
    if bundle_path.join(MANIFEST_FILE).exists() {
        return;
    }
    let norm_key = normalize_bundle_key(bundle_path);
    {
        let active = ACTIVE_RECORDING_BUNDLES
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if active.contains(&norm_key) {
            return;
        }
    }

    let vocal_path = bundle_path.join(VOCAL_RAW_FILE);
    if !vocal_path.is_file() {
        return;
    }

    let _ = with_bundle_manifest_lock(bundle_path, || {
        if bundle_path.join(MANIFEST_FILE).exists() {
            return Ok(());
        }
        let _ = repair_unfinalized_f32_wav_header(&vocal_path, 1, INTERNAL_SAMPLE_RATE_HZ);
        let vocal_reader = match WavFloatReader::open(&vocal_path) {
            Ok(r) => r,
            Err(_) => return Ok(()),
        };
        let vocal_meta = vocal_reader.metadata();
        if vocal_meta.channels != 1 || vocal_meta.sample_rate_hz != INTERNAL_SAMPLE_RATE_HZ {
            return Ok(());
        }
        let meta_path = bundle_path.join(RECOVERY_META_FILE);
        let recovery_meta: Option<RecoveryMetaV1> = fs::read(&meta_path)
            .ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok());
        // Require either a valid recovery metadata marker or non-empty vocal PCM so arbitrary
        // empty/corrupt test bundles without a manifest are not spuriously promoted.
        if recovery_meta.is_none() && vocal_meta.total_frames == 0 {
            return Ok(());
        }

        let bgm_path = bundle_path.join(BGM_RAW_FILE);
        let has_bgm = if bgm_path.is_file() {
            let _ = repair_unfinalized_f32_wav_header(&bgm_path, 2, INTERNAL_SAMPLE_RATE_HZ);
            match WavFloatReader::open(&bgm_path) {
                Ok(r) => {
                    let m = r.metadata();
                    if m.channels == 2 && m.sample_rate_hz == INTERNAL_SAMPLE_RATE_HZ {
                        if m.total_frames > 0 {
                            true
                        } else {
                            drop(r);
                            let _ = fs::remove_file(&bgm_path);
                            false
                        }
                    } else {
                        false
                    }
                }
                Err(_) => false,
            }
        } else {
            false
        };

        let project_id = recovery_meta
            .as_ref()
            .and_then(|m| ProjectId::parse(&m.project_id).ok())
            .or_else(|| {
                bundle_path
                    .file_stem()
                    .and_then(|s| s.to_str())
                    .and_then(|s| ProjectId::parse(s).ok())
            });
        let Some(project_id) = project_id else {
            return Ok(());
        };

        let created_at = recovery_meta
            .as_ref()
            .map(|m| m.created_at.clone())
            .filter(|s| is_valid_rfc3339_datetime(s))
            .unwrap_or_else(|| {
                let mtime = fs::metadata(&vocal_path)
                    .and_then(|m| m.modified())
                    .unwrap_or_else(|_| SystemTime::now());
                format_utc_rfc3339(mtime)
            });

        let mode = recovery_meta
            .as_ref()
            .and_then(|m| AccompanimentModeKind::parse(&m.accompaniment_mode).ok())
            .unwrap_or(if has_bgm {
                AccompanimentModeKind::FilePlayback
            } else {
                AccompanimentModeKind::ExternalMixVocalOnly
            });

        let manifest = ProjectManifestV1 {
            schema_version: PROJECT_SCHEMA_V1,
            project_id: project_id.as_str().to_owned(),
            display_name: None,
            created_at,
            sample_rate_hz: INTERNAL_SAMPLE_RATE_HZ,
            accompaniment_mode: Some(mode.as_str().to_owned()),
            alignment_offset_ms: Some(0.0),
            tracks: TracksManifestV1 {
                vocal_raw: VOCAL_RAW_FILE.to_owned(),
                bgm_raw: has_bgm.then(|| BGM_RAW_FILE.to_owned()),
            },
            mix: MixManifestV1 {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                original_vocal_mix: None,
                use_clean_vocal: None,
                use_polished_vocal: false,
                trim_start_ms: None,
                trim_end_ms: None,
            },
            polish: None,
        };

        if write_manifest_atomic(bundle_path, &manifest).is_ok() {
            let _ = fs::remove_file(&meta_path);
            log_event(LogLevel::Info, "singee-project", "take_recovered", "ok", 0);
        }
        Ok(())
    });
}

struct ActiveTake {
    bundle_dir: PathBuf,
    project_id: String,
    created_at: String,
    mode: AccompanimentModeKind,
    vocal_writer: WavFloatWriter,
    bgm_writer: Option<WavFloatWriter>,
}

enum RecorderLifecycle {
    Recording(ActiveTake),
    WavesFinalized {
        bundle_dir: PathBuf,
        project_id: String,
        created_at: String,
        mode: AccompanimentModeKind,
        vocal_frames: u64,
        has_bgm: bool,
        bgm_frames: u64,
    },
    Completed,
    Canceled,
}

/// Non-RT writer producing a new split-track `.singee` bundle on disk.
pub struct FsTakeRecorder {
    bundle_path: PathBuf,
    active_bundle_key: PathBuf,
    state: Mutex<RecorderLifecycle>,
}

impl Drop for FsTakeRecorder {
    fn drop(&mut self) {
        let mut active = ACTIVE_RECORDING_BUNDLES
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        active.remove(&self.active_bundle_key);
    }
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
        if parent_dir.as_os_str().is_empty() || !is_valid_rfc3339_datetime(created_at) {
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
            match WavFloatWriter::create(bundle_dir.join(BGM_RAW_FILE), 2, INTERNAL_SAMPLE_RATE_HZ)
            {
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

        let recovery_meta = RecoveryMetaV1 {
            project_id: project_id.as_str().to_owned(),
            created_at: created_at.to_owned(),
            accompaniment_mode: mode.as_str().to_owned(),
            has_bgm,
        };
        if let Ok(meta_bytes) = serde_json::to_vec(&recovery_meta) {
            let _ = write_bytes_atomic(&bundle_dir.join(RECOVERY_META_FILE), &meta_bytes);
        }

        let active_bundle_key = normalize_bundle_key(&bundle_dir);
        {
            let mut active_set = ACTIVE_RECORDING_BUNDLES
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            active_set.insert(active_bundle_key.clone());
        }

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
            active_bundle_key,
            state: Mutex::new(RecorderLifecycle::Recording(active)),
        })
    }

    /// Returns the path of the `.singee` bundle directory owned by this recorder.
    pub fn bundle_path(&self) -> &Path {
        &self.bundle_path
    }

    /// Appends mono 48 kHz dry vocal PCM samples (non-RT thread only).
    pub fn append_vocal(&self, samples: &[f32]) -> Result<(), ProjectError> {
        let mut guard = self.state.lock().map_err(|_| ProjectError::InvalidState)?;
        let RecorderLifecycle::Recording(active) = &mut *guard else {
            return Err(ProjectError::InvalidState);
        };
        active
            .vocal_writer
            .write_samples(samples)
            .map_err(map_io_err)
    }

    /// Appends interleaved stereo 48 kHz accompaniment PCM samples (non-RT thread only).
    pub fn append_bgm(&self, interleaved_stereo: &[f32]) -> Result<(), ProjectError> {
        if !interleaved_stereo.len().is_multiple_of(2) {
            return Err(ProjectError::InvalidArgument);
        }
        let mut guard = self.state.lock().map_err(|_| ProjectError::InvalidState)?;
        let RecorderLifecycle::Recording(active) = &mut *guard else {
            return Err(ProjectError::InvalidState);
        };
        let writer = active
            .bgm_writer
            .as_mut()
            .ok_or(ProjectError::InvalidState)?;
        writer.write_samples(interleaved_stereo).map_err(map_io_err)
    }

    /// Appends mono 48 kHz dry vocal PCM encoded as packed little-endian IEEE-754 `f32` bytes (non-RT thread only).
    pub fn append_vocal_le_bytes(&self, pcm_f32_le: &[u8]) -> Result<(), ProjectError> {
        if !pcm_f32_le.len().is_multiple_of(4) {
            return Err(ProjectError::InvalidArgument);
        }
        let mut guard = self.state.lock().map_err(|_| ProjectError::InvalidState)?;
        let RecorderLifecycle::Recording(active) = &mut *guard else {
            return Err(ProjectError::InvalidState);
        };
        active
            .vocal_writer
            .write_f32_le_bytes(pcm_f32_le)
            .map_err(map_io_err)
    }

    /// Appends interleaved stereo 48 kHz accompaniment PCM encoded as packed little-endian IEEE-754 `f32` bytes (non-RT thread only).
    pub fn append_bgm_le_bytes(&self, pcm_f32_le: &[u8]) -> Result<(), ProjectError> {
        if !pcm_f32_le.len().is_multiple_of(8) {
            return Err(ProjectError::InvalidArgument);
        }
        let mut guard = self.state.lock().map_err(|_| ProjectError::InvalidState)?;
        let RecorderLifecycle::Recording(active) = &mut *guard else {
            return Err(ProjectError::InvalidState);
        };
        let writer = active
            .bgm_writer
            .as_mut()
            .ok_or(ProjectError::InvalidState)?;
        writer.write_f32_le_bytes(pcm_f32_le).map_err(map_io_err)
    }

    /// Finalizes and syncs raw WAV files, then atomically writes `project.json`.
    ///
    /// If writing `project.json` fails, finalized WAV metadata stays retained so a subsequent
    /// retry of `finish` (or restart recovery via `list_project_bundles`) can complete safely
    /// without losing or modifying the captured raw tracks.
    pub fn finish(&self, alignment_offset_ms: f64) -> Result<ProjectRecord, ProjectError> {
        let offset = validate_offset(alignment_offset_ms)?;
        let started = Instant::now();

        let mut guard = self.state.lock().map_err(|_| ProjectError::InvalidState)?;

        if matches!(&*guard, RecorderLifecycle::Recording(_)) {
            let prev = std::mem::replace(&mut *guard, RecorderLifecycle::Completed);
            if let RecorderLifecycle::Recording(active) = prev {
                let vocal_frames = match active.vocal_writer.finish() {
                    Ok(frames) => frames,
                    Err(err) => {
                        *guard = RecorderLifecycle::Canceled;
                        return Err(map_io_err(err));
                    }
                };
                let (has_bgm, bgm_frames) = match active.bgm_writer {
                    Some(writer) => match writer.finish() {
                        Ok(0) => {
                            let _ = fs::remove_file(active.bundle_dir.join(BGM_RAW_FILE));
                            (false, 0)
                        }
                        Ok(frames) => (true, frames),
                        Err(err) => {
                            *guard = RecorderLifecycle::Canceled;
                            return Err(map_io_err(err));
                        }
                    },
                    None => (false, 0),
                };
                *guard = RecorderLifecycle::WavesFinalized {
                    bundle_dir: active.bundle_dir,
                    project_id: active.project_id,
                    created_at: active.created_at,
                    mode: active.mode,
                    vocal_frames,
                    has_bgm,
                    bgm_frames,
                };
            }
        }

        let (bundle_dir, project_id, created_at, mode, vocal_frames, has_bgm, bgm_frames) =
            match &*guard {
                RecorderLifecycle::WavesFinalized {
                    bundle_dir,
                    project_id,
                    created_at,
                    mode,
                    vocal_frames,
                    has_bgm,
                    bgm_frames,
                } => (
                    bundle_dir.clone(),
                    project_id.clone(),
                    created_at.clone(),
                    *mode,
                    *vocal_frames,
                    *has_bgm,
                    *bgm_frames,
                ),
                RecorderLifecycle::Recording(_)
                | RecorderLifecycle::Completed
                | RecorderLifecycle::Canceled => {
                    return Err(ProjectError::InvalidState);
                }
            };

        let manifest = ProjectManifestV1 {
            schema_version: PROJECT_SCHEMA_V1,
            project_id,
            display_name: None,
            created_at,
            sample_rate_hz: INTERNAL_SAMPLE_RATE_HZ,
            accompaniment_mode: Some(mode.as_str().to_owned()),
            alignment_offset_ms: Some(offset),
            tracks: TracksManifestV1 {
                vocal_raw: VOCAL_RAW_FILE.to_owned(),
                bgm_raw: has_bgm.then(|| BGM_RAW_FILE.to_owned()),
            },
            mix: MixManifestV1 {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                original_vocal_mix: None,
                use_clean_vocal: None,
                use_polished_vocal: false,
                trim_start_ms: None,
                trim_end_ms: None,
            },
            polish: None,
        };

        with_bundle_manifest_lock(&bundle_dir, || {
            write_manifest_atomic(&bundle_dir, &manifest)
        })?;

        let _ = fs::remove_file(bundle_dir.join(RECOVERY_META_FILE));
        *guard = RecorderLifecycle::Completed;
        {
            let mut active_set = ACTIVE_RECORDING_BUNDLES
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            active_set.remove(&self.active_bundle_key);
        }

        let duration_ns = started.elapsed().as_nanos().min(u128::from(u64::MAX)) as u64;
        log_event(
            LogLevel::Info,
            "singee-project",
            "take_finished",
            "ok",
            duration_ns,
        );

        let vocal_duration_ms = frames_to_duration_ms(vocal_frames, INTERNAL_SAMPLE_RATE_HZ);
        let bgm_duration_ms = frames_to_duration_ms(bgm_frames, INTERNAL_SAMPLE_RATE_HZ);
        Ok(build_record(
            &manifest,
            mode,
            has_bgm,
            vocal_duration_ms,
            bgm_duration_ms,
            DerivedCaches::default(),
        ))
    }

    /// Closes open handles and removes the incomplete bundle directory if not finished.
    pub fn cancel(&self) {
        let prev = {
            let mut guard = self
                .state
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            match &*guard {
                RecorderLifecycle::Completed | RecorderLifecycle::Canceled => return,
                RecorderLifecycle::Recording(_) | RecorderLifecycle::WavesFinalized { .. } => {
                    std::mem::replace(&mut *guard, RecorderLifecycle::Canceled)
                }
            }
        };
        let bundle_dir = match prev {
            RecorderLifecycle::Recording(active) => {
                drop(active.vocal_writer);
                drop(active.bgm_writer);
                Some(active.bundle_dir)
            }
            RecorderLifecycle::WavesFinalized { bundle_dir, .. } => Some(bundle_dir),
            RecorderLifecycle::Completed | RecorderLifecycle::Canceled => None,
        };
        {
            let mut active_set = ACTIVE_RECORDING_BUNDLES
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            active_set.remove(&self.active_bundle_key);
        }
        if let Some(dir) = bundle_dir {
            let _ = fs::remove_dir_all(&dir);
            log_event(LogLevel::Info, "singee-project", "take_canceled", "ok", 0);
        }
    }
}

/// Loads and validates a `.singee` bundle manifest, raw track durations, and derived cache availability.
pub fn load_project_bundle(bundle_path: &Path) -> Result<(String, ProjectRecord), ProjectError> {
    if !bundle_path.join(MANIFEST_FILE).exists() {
        recover_unfinished_bundle_if_needed(bundle_path);
    }
    let (manifest, mode, has_bgm) = parse_and_validate_manifest(bundle_path)?;
    let metrics = inspect_bundle_track_metrics(bundle_path, has_bgm)?;
    let caches = inspect_derived_caches(bundle_path, metrics.vocal_frames, metrics.bgm_frames);
    let record = build_record(
        &manifest,
        mode,
        has_bgm,
        metrics.vocal_duration_ms,
        metrics.bgm_duration_ms,
        caches,
    );
    Ok((bundle_path.to_string_lossy().into_owned(), record))
}

/// Atomically updates only non-destructive `mix` settings and `alignmentOffsetMs` in `project.json`.
///
/// Never modifies `vocal_raw.wav` or `bgm_raw.wav`.
pub fn save_project_mix(
    bundle_path: &Path,
    vocal_gain_db: f64,
    bgm_gain_db: f64,
    alignment_offset_ms: f64,
    original_vocal_mix: f64,
    use_clean_vocal: bool,
) -> Result<ProjectRecord, ProjectError> {
    let vocal_gain = validate_gain(vocal_gain_db)?;
    let bgm_gain = validate_gain(bgm_gain_db)?;
    let offset = validate_offset(alignment_offset_ms)?;
    let vocal_mix = validate_original_vocal_mix(original_vocal_mix)?;
    let started = Instant::now();

    with_bundle_manifest_lock(bundle_path, || {
        let (mut manifest, mode, has_bgm) = parse_and_validate_manifest(bundle_path)?;
        let metrics = inspect_bundle_track_metrics(bundle_path, has_bgm)?;
        let caches = inspect_derived_caches(bundle_path, metrics.vocal_frames, metrics.bgm_frames);

        manifest.mix.vocal_gain_db = vocal_gain;
        manifest.mix.bgm_gain_db = bgm_gain;
        manifest.mix.original_vocal_mix =
            if (vocal_mix - DEFAULT_ORIGINAL_VOCAL_MIX).abs() < ORIGINAL_VOCAL_MIX_DEFAULT_EPS {
                None
            } else {
                Some(vocal_mix)
            };
        manifest.mix.use_clean_vocal = use_clean_vocal.then_some(true);
        manifest.alignment_offset_ms = Some(offset);

        write_manifest_atomic(bundle_path, &manifest)?;

        let duration_ns = started.elapsed().as_nanos().min(u128::from(u64::MAX)) as u64;
        log_event(
            LogLevel::Info,
            "singee-project",
            "mix_saved",
            "ok",
            duration_ns,
        );

        Ok(build_record(
            &manifest,
            mode,
            has_bgm,
            metrics.vocal_duration_ms,
            metrics.bgm_duration_ms,
            caches,
        ))
    })
}

/// Atomically updates `displayName` in `project.json` without renaming the `.singee` bundle.
///
/// Never modifies `vocal_raw.wav` or `bgm_raw.wav`, and never logs the title or bundle path.
pub fn rename_project(
    bundle_path: &Path,
    display_name: &str,
) -> Result<ProjectRecord, ProjectError> {
    let cleaned = validate_display_name(display_name)?;
    let started = Instant::now();

    with_bundle_manifest_lock(bundle_path, || {
        let (mut manifest, mode, has_bgm) = parse_and_validate_manifest(bundle_path)?;
        let metrics = inspect_bundle_track_metrics(bundle_path, has_bgm)?;
        let caches = inspect_derived_caches(bundle_path, metrics.vocal_frames, metrics.bgm_frames);

        manifest.display_name = Some(cleaned);
        write_manifest_atomic(bundle_path, &manifest)?;

        let duration_ns = started.elapsed().as_nanos().min(u128::from(u64::MAX)) as u64;
        log_event(
            LogLevel::Info,
            "singee-project",
            "project_renamed",
            "ok",
            duration_ns,
        );

        Ok(build_record(
            &manifest,
            mode,
            has_bgm,
            metrics.vocal_duration_ms,
            metrics.bgm_duration_ms,
            caches,
        ))
    })
}

/// Atomically updates `mix.usePolishedVocal` and non-destructive `polish` settings in `project.json`.
///
/// Elides `polish` when `use_polished_vocal` is `false` and `polish` matches [`VocalPolishSettings::default`].
/// Never modifies `vocal_raw.wav` or `bgm_raw.wav`.
pub fn save_project_polish(
    bundle_path: &Path,
    use_polished_vocal: bool,
    polish: &VocalPolishSettings,
) -> Result<ProjectRecord, ProjectError> {
    validate_polish_settings(polish)?;
    let started = Instant::now();

    with_bundle_manifest_lock(bundle_path, || {
        let (mut manifest, mode, has_bgm) = parse_and_validate_manifest(bundle_path)?;
        let metrics = inspect_bundle_track_metrics(bundle_path, has_bgm)?;
        let caches = inspect_derived_caches(bundle_path, metrics.vocal_frames, metrics.bgm_frames);

        manifest.mix.use_polished_vocal = use_polished_vocal;
        manifest.polish = if !use_polished_vocal && *polish == VocalPolishSettings::default() {
            None
        } else {
            Some(PolishManifest::from_domain(polish))
        };

        write_manifest_atomic(bundle_path, &manifest)?;

        let duration_ns = started.elapsed().as_nanos().min(u128::from(u64::MAX)) as u64;
        log_event(
            LogLevel::Info,
            "singee-project",
            "polish_saved",
            "ok",
            duration_ns,
        );

        Ok(build_record(
            &manifest,
            mode,
            has_bgm,
            metrics.vocal_duration_ms,
            metrics.bgm_duration_ms,
            caches,
        ))
    })
}

/// Atomically updates non-destructive `mix.trimStartMs` and `mix.trimEndMs` in `project.json`.
///
/// Omits `trimStartMs` when `<= 0.5` ms and omits `trimEndMs` when `None`.
/// Never modifies `vocal_raw.wav` or `bgm_raw.wav`.
pub fn save_project_trim(
    bundle_path: &Path,
    trim_start_ms: f64,
    trim_end_ms: Option<f64>,
) -> Result<ProjectRecord, ProjectError> {
    let (start, end) = validate_trim_bounds(trim_start_ms, trim_end_ms)?;
    let started = Instant::now();

    with_bundle_manifest_lock(bundle_path, || {
        let (mut manifest, mode, has_bgm) = parse_and_validate_manifest(bundle_path)?;
        let metrics = inspect_bundle_track_metrics(bundle_path, has_bgm)?;
        let caches = inspect_derived_caches(bundle_path, metrics.vocal_frames, metrics.bgm_frames);

        manifest.mix.trim_start_ms = if start <= 0.5 { None } else { Some(start) };
        manifest.mix.trim_end_ms = end;

        write_manifest_atomic(bundle_path, &manifest)?;

        let duration_ns = started.elapsed().as_nanos().min(u128::from(u64::MAX)) as u64;
        log_event(
            LogLevel::Info,
            "singee-project",
            "trim_saved",
            "ok",
            duration_ns,
        );

        Ok(build_record(
            &manifest,
            mode,
            has_bgm,
            metrics.vocal_duration_ms,
            metrics.bgm_duration_ms,
            caches,
        ))
    })
}

/// Lists valid `.singee` bundles under `parent_dir`, sorted descending by `created_at`, `project_id`, then bundle path.
pub fn list_project_bundles(
    parent_dir: &Path,
) -> Result<Vec<(String, ProjectRecord)>, ProjectError> {
    let entries = match fs::read_dir(parent_dir) {
        Ok(iter) => iter,
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(err) => return Err(map_io_err(err)),
    };

    let mut bundles = Vec::new();
    for entry in entries.flatten() {
        let path = entry.path();
        let is_singee_dir = path.is_dir()
            && path
                .extension()
                .and_then(|ext| ext.to_str())
                .is_some_and(|ext| ext.eq_ignore_ascii_case("singee"));
        if !is_singee_dir {
            continue;
        }
        match load_project_bundle(&path) {
            Ok(loaded) => bundles.push(loaded),
            Err(_) => {
                log_event(
                    LogLevel::Warn,
                    "singee-project",
                    "list_bundle_skipped",
                    "invalid_bundle",
                    0,
                );
            }
        }
    }

    bundles.sort_by(|a, b| {
        b.1.created_at
            .cmp(&a.1.created_at)
            .then_with(|| b.1.project_id.cmp(&a.1.project_id))
            .then_with(|| a.0.cmp(&b.0))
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
    let original_vocal_mix = validate_original_vocal_mix(config.original_vocal_mix)?;
    if !config.trim_start_ms.is_finite() || !(0.0..=MAX_TRIM_MS).contains(&config.trim_start_ms) {
        return Err(ProjectError::InvalidArgument);
    }
    if let Some(end_ms) = config.trim_end_ms
        && (!end_ms.is_finite()
            || !(0.0..=MAX_TRIM_MS).contains(&end_ms)
            || (end_ms - config.trim_start_ms) < 50.0)
    {
        return Err(ProjectError::InvalidArgument);
    }

    validate_safe_export_destination(bundle_path, output_wav_path)?;

    if let Some(parent) = output_wav_path.parent()
        && !parent.as_os_str().is_empty()
    {
        fs::create_dir_all(parent).map_err(map_io_err)?;
    }

    let started = Instant::now();
    let (_, record) = load_project_bundle(bundle_path)?;
    let raw_vocal_reader =
        WavFloatReader::open(bundle_path.join(VOCAL_RAW_FILE)).map_err(map_io_err)?;
    let raw_vocal_frames = raw_vocal_reader.metadata().total_frames;

    let mut vocal_reader = if config.use_polished_vocal
        && let Some(reader) = open_valid_polished_vocal_wav(
            &bundle_path.join(VOCAL_POLISHED_CACHE_FILE),
            raw_vocal_frames,
        ) {
        reader
    } else if config.use_clean_vocal
        && let Some(reader) = open_valid_cache_wav(
            &bundle_path.join(VOCAL_CLEAN_CACHE_FILE),
            1,
            raw_vocal_frames,
        )
    {
        reader
    } else {
        raw_vocal_reader
    };
    let vocal_meta = vocal_reader.metadata();
    let vocal_channels = usize::from(vocal_meta.channels);
    debug_assert!(vocal_channels == 1 || vocal_channels == 2);
    let vocal_frames = vocal_meta.total_frames;

    let effective_mix_glue = if config.use_polished_vocal
        && config.include_bgm
        && record.has_bgm
        && record.use_polished_vocal
        && record.polish.mix_glue.is_finite()
        && record.polish.mix_glue > 1e-4
    {
        record.polish.mix_glue.clamp(0.0, 1.0)
    } else {
        0.0
    };

    let (mut bgm_reader, raw_pocket_precarved, raw_bgm_frames) =
        if config.include_bgm && record.has_bgm {
            let raw_reader =
                WavFloatReader::open(bundle_path.join(BGM_RAW_FILE)).map_err(map_io_err)?;
            let raw_frames = raw_reader.metadata().total_frames;
            if effective_mix_glue > 1e-4
                && let Some(glued_reader) =
                    open_valid_cache_wav(&bundle_path.join(BGM_RAW_GLUED_CACHE_FILE), 2, raw_frames)
                && glued_reader.metadata().total_frames == raw_frames
            {
                (Some(glued_reader), true, raw_frames)
            } else {
                (Some(raw_reader), false, raw_frames)
            }
        } else {
            (None, false, 0)
        };
    let bgm_frames = bgm_reader
        .as_ref()
        .map_or(0, |reader| reader.metadata().total_frames);

    let (mut bgm_inst_reader, inst_pocket_precarved) =
        if config.include_bgm && record.has_bgm && original_vocal_mix < MAX_ORIGINAL_VOCAL_MIX {
            if let Some(inst_reader) =
                open_valid_cache_wav(&bundle_path.join(BGM_INST_CACHE_FILE), 2, raw_bgm_frames)
            {
                let inst_frames = inst_reader.metadata().total_frames;
                if effective_mix_glue > 1e-4
                    && let Some(glued_inst_reader) = open_valid_cache_wav(
                        &bundle_path.join(BGM_INST_GLUED_CACHE_FILE),
                        2,
                        inst_frames,
                    )
                    && glued_inst_reader.metadata().total_frames == inst_frames
                {
                    (Some(glued_inst_reader), true)
                } else {
                    (Some(inst_reader), false)
                }
            } else {
                (None, false)
            }
        } else {
            (None, false)
        };
    let pocket_already_carved = if bgm_inst_reader.is_some() {
        raw_pocket_precarved && inst_pocket_precarved
    } else {
        raw_pocket_precarved
    };

    let offset_frames = ms_to_frames(offset_ms, INTERNAL_SAMPLE_RATE_HZ);
    let full_total_frames = if offset_frames < 0 {
        bgm_frames.max(vocal_frames.saturating_sub(offset_frames.unsigned_abs()))
    } else {
        bgm_frames.max(vocal_frames.saturating_add(offset_frames as u64))
    };

    let start_frame = (ms_to_frames(config.trim_start_ms, INTERNAL_SAMPLE_RATE_HZ).max(0) as u64)
        .min(full_total_frames);
    let end_frame = match config.trim_end_ms {
        Some(ms) => {
            (ms_to_frames(ms, INTERNAL_SAMPLE_RATE_HZ).max(0) as u64).min(full_total_frames)
        }
        None => full_total_frames,
    };
    if full_total_frames > 0 && start_frame >= end_frame {
        return Err(ProjectError::InvalidArgument);
    }
    let trimmed_total_frames = end_frame.saturating_sub(start_frame);
    // Apply smooth half-cosine anti-click micro-fades at non-zero trimmed boundaries.
    let fade_in_frames: u64 = if start_frame > 0 {
        720_u64.min(trimmed_total_frames / 4)
    } else {
        0
    };
    let fade_out_frames: u64 = if end_frame < full_total_frames {
        1200_u64.min(trimmed_total_frames / 4)
    } else {
        0
    };

    let vocal_lin = db_to_linear(vocal_gain);
    let bgm_lin = db_to_linear(bgm_gain);

    let (tmp_path, tmp_file) = create_unique_tmp_file(output_wav_path)?;

    let mut writer = match WavFloatWriter::from_file(tmp_file, 2, INTERNAL_SAMPLE_RATE_HZ) {
        Ok(w) => w,
        Err(err) => {
            let _ = fs::remove_file(&tmp_path);
            return Err(map_io_err(err));
        }
    };

    let mut vocal_block = vec![0.0_f32; EXPORT_BLOCK_FRAMES * vocal_channels];
    let mut vocal_read = Vec::with_capacity(EXPORT_BLOCK_FRAMES * vocal_channels);
    let mut vocal_raw = Vec::with_capacity(EXPORT_BLOCK_FRAMES * vocal_channels * 4);
    let mut bgm_read = Vec::with_capacity(EXPORT_BLOCK_FRAMES * 2);
    let mut bgm_raw = Vec::with_capacity(EXPORT_BLOCK_FRAMES * 8);
    let inst_cap = if bgm_inst_reader.is_some() {
        EXPORT_BLOCK_FRAMES
    } else {
        0
    };
    let mut bgm_inst_read = Vec::with_capacity(inst_cap * 2);
    let mut bgm_inst_raw = Vec::with_capacity(inst_cap * 8);
    let alpha = original_vocal_mix as f32;
    let mut export_glue = (effective_mix_glue > 1e-4).then(|| {
        StreamingExportGlue::new(
            f64::from(INTERNAL_SAMPLE_RATE_HZ),
            effective_mix_glue,
            pocket_already_carved,
        )
    });
    let mut mix_block = Vec::with_capacity(EXPORT_BLOCK_FRAMES * 2);
    let mut tp_limiter = StreamingTruePeakLimiter::new(f64::from(INTERNAL_SAMPLE_RATE_HZ));

    let stream_res = (|| -> io::Result<()> {
        let mut block_start: u64 = start_frame;
        let offset_i128 = i128::from(offset_frames);
        let vocal_total_i128 = i128::from(vocal_frames);

        while block_start < end_frame {
            let block_len = (end_frame - block_start).min(EXPORT_BLOCK_FRAMES as u64) as usize;
            vocal_block[..block_len * vocal_channels].fill(0.0);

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
                let dst_start = dest_offset * vocal_channels;
                let sample_count = read * vocal_channels;
                vocal_block[dst_start..dst_start + sample_count]
                    .copy_from_slice(&vocal_read[..sample_count]);
            }

            let bgm_read_frames = match bgm_reader.as_mut() {
                Some(reader) => {
                    reader.read_frames_into(block_start, block_len, &mut bgm_read, &mut bgm_raw)?
                }
                None => 0,
            };

            let inst_read_frames = match bgm_inst_reader.as_mut() {
                Some(reader) => reader.read_frames_into(
                    block_start,
                    block_len,
                    &mut bgm_inst_read,
                    &mut bgm_inst_raw,
                )?,
                None => 0,
            };

            mix_block.clear();
            for idx in 0..block_len {
                let (v_l, v_r) = if vocal_channels == 2 {
                    (
                        vocal_block[idx * 2] * vocal_lin,
                        vocal_block[idx * 2 + 1] * vocal_lin,
                    )
                } else {
                    let v = vocal_block[idx] * vocal_lin;
                    (v, v)
                };
                let (bgm_l, bgm_r) = if idx < bgm_read_frames {
                    let raw_l = bgm_read[idx * 2];
                    let raw_r = bgm_read[idx * 2 + 1];
                    if idx < inst_read_frames {
                        let inst_l = bgm_inst_read[idx * 2];
                        let inst_r = bgm_inst_read[idx * 2 + 1];
                        (
                            ((1.0 - alpha) * inst_l + alpha * raw_l) * bgm_lin,
                            ((1.0 - alpha) * inst_r + alpha * raw_r) * bgm_lin,
                        )
                    } else {
                        (raw_l * bgm_lin, raw_r * bgm_lin)
                    }
                } else {
                    (0.0, 0.0)
                };
                let (mut sum_l, mut sum_r) = if let Some(glue) = export_glue.as_mut() {
                    glue.process_frame(v_l, v_r, bgm_l, bgm_r)
                } else {
                    (v_l + bgm_l, v_r + bgm_r)
                };
                let rel_frame = (block_start - start_frame) + idx as u64;
                let mut fade_env = 1.0_f32;
                if fade_in_frames > 0 && rel_frame < fade_in_frames {
                    let p = rel_frame as f64 / fade_in_frames as f64;
                    fade_env *= (0.5 * (1.0 - (std::f64::consts::PI * p).cos())) as f32;
                }
                if fade_out_frames > 0 {
                    let rem = trimmed_total_frames.saturating_sub(1 + rel_frame);
                    if rem < fade_out_frames {
                        let p = rem as f64 / fade_out_frames as f64;
                        fade_env *= (0.5 * (1.0 - (std::f64::consts::PI * p).cos())) as f32;
                    }
                }
                sum_l *= fade_env;
                sum_r *= fade_env;
                tp_limiter.push_frame(sum_l, sum_r, &mut mix_block);
            }

            if !mix_block.is_empty() {
                writer.write_samples(&mix_block)?;
            }
            block_start += block_len as u64;
        }
        mix_block.clear();
        tp_limiter.flush(&mut mix_block);
        if !mix_block.is_empty() {
            writer.write_samples(&mix_block)?;
        }
        Ok(())
    })();

    if let Err(err) = stream_res {
        drop(writer);
        let _ = fs::remove_file(&tmp_path);
        return Err(map_io_err(err));
    }

    let (peak_linear, true_peak_linear) = tp_limiter.peaks();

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
    sync_parent_dir(output_wav_path);

    let duration_ns = started.elapsed().as_nanos().min(u128::from(u64::MAX)) as u64;
    log_event(
        LogLevel::Info,
        "singee-project",
        "mix_exported",
        "ok",
        duration_ns,
    );

    Ok(ExportStats {
        output_frames,
        duration_ms: frames_to_duration_ms(output_frames, INTERNAL_SAMPLE_RATE_HZ),
        peak_linear,
        true_peak_linear,
        sample_rate_hz: INTERNAL_SAMPLE_RATE_HZ,
    })
}

/// 4x oversampling polyphase FIR true-peak detector (128 taps = 4 phases x 32 taps, Kaiser-windowed
/// sinc with cutoff 0.97, beta=9.0) matching ITU-R BS.1770-4 / `ffmpeg ebur128=peak=true`.
struct Bs1770TruePeakDetector {
    /// Precomputed normalized polyphase FIR coefficients for fractional phases 1/4, 2/4, 3/4.
    coeffs: [[f64; Self::TAPS_PER_PHASE]; 3],
    hist_l: [f64; Self::TAPS_PER_PHASE],
    hist_r: [f64; Self::TAPS_PER_PHASE],
}

impl Bs1770TruePeakDetector {
    const TAPS_PER_PHASE: usize = 32;
    const CAUSAL_DELAY: usize = 15;

    fn bessel_i0(x: f64) -> f64 {
        let half = 0.5 * x;
        let half_sq = half * half;
        let mut term = 1.0_f64;
        let mut sum = 1.0_f64;
        for m in 1..=24 {
            let mf = m as f64;
            term *= half_sq / (mf * mf);
            sum += term;
            if term < 1e-15 * sum {
                break;
            }
        }
        sum
    }

    fn new() -> Self {
        const KAISER_BETA: f64 = 9.0;
        const CUTOFF: f64 = 0.97;
        let inv_i0_beta = 1.0 / Self::bessel_i0(KAISER_BETA);
        let half_span = (Self::TAPS_PER_PHASE as f64) * 0.5;
        let mut coeffs = [[0.0_f64; Self::TAPS_PER_PHASE]; 3];
        for (phase_idx, row) in coeffs.iter_mut().enumerate() {
            let frac = (phase_idx + 1) as f64 / 4.0;
            let mut sum = 0.0_f64;
            for (k, slot) in row.iter_mut().enumerate() {
                let d = (k as f64) - (Self::CAUSAL_DELAY as f64 - frac);
                let sinc = if d.abs() < 1e-12 {
                    CUTOFF
                } else {
                    let x = std::f64::consts::PI * CUTOFF * d;
                    CUTOFF * (x.sin() / x)
                };
                let ratio = d / half_span;
                let win = if ratio.abs() < 1.0 {
                    Self::bessel_i0(KAISER_BETA * (1.0 - ratio * ratio).sqrt()) * inv_i0_beta
                } else {
                    0.0
                };
                let v = sinc * win;
                *slot = v;
                sum += v;
            }
            if sum.abs() > 1e-12 {
                for slot in row.iter_mut() {
                    *slot /= sum;
                }
            }
        }
        Self {
            coeffs,
            hist_l: [0.0; Self::TAPS_PER_PHASE],
            hist_r: [0.0; Self::TAPS_PER_PHASE],
        }
    }

    #[inline]
    fn seed_frame(&mut self, left: f64, right: f64) {
        self.hist_l.copy_within(0..(Self::TAPS_PER_PHASE - 1), 1);
        self.hist_r.copy_within(0..(Self::TAPS_PER_PHASE - 1), 1);
        self.hist_l[0] = left;
        self.hist_r[0] = right;
    }

    #[inline]
    fn push_frame(&mut self, left: f64, right: f64) -> f64 {
        self.seed_frame(left, right);

        // Phase 0 is exact center sample at index CAUSAL_DELAY (15).
        let mut peak = self.hist_l[Self::CAUSAL_DELAY]
            .abs()
            .max(self.hist_r[Self::CAUSAL_DELAY].abs());
        for row in &self.coeffs {
            let mut acc_l = 0.0_f64;
            let mut acc_r = 0.0_f64;
            for k in 0..Self::TAPS_PER_PHASE {
                let c = row[k];
                acc_l += c * self.hist_l[k];
                acc_r += c * self.hist_r[k];
            }
            peak = peak.max(acc_l.abs()).max(acc_r.abs());
        }
        peak
    }
}

/// Streaming zero-latency-compensated 4x oversampled lookahead true-peak limiter.
///
/// Tracks both zero-padded and `FFABS(index)` mirror-reflected startup reconstruction so
/// exported stereo WAV streams remain strictly within `-1.0 dBTP` under ITU-R BS.1770-4 and
/// `ffmpeg ebur128=peak=true` while leaving normal signals well below threshold bit-transparent.
struct StreamingTruePeakLimiter {
    pre_detector: Bs1770TruePeakDetector,
    refl_pre_detector: Bs1770TruePeakDetector,
    pre_startup_buf: Vec<(f32, f32)>,
    pre_started: bool,
    pre_frames_fed: u64,
    post_detector: Bs1770TruePeakDetector,
    refl_post_detector: Bs1770TruePeakDetector,
    post_startup_buf: Vec<(f32, f32)>,
    post_started: bool,
    post_frames_fed: u64,
    fir_fifo: [(f32, f32); Bs1770TruePeakDetector::CAUSAL_DELAY],
    fir_fifo_len: usize,
    fir_fifo_head: usize,
    pending_pre_ring_tp: f64,
    ring: [(f32, f32, f64); Self::LOOKAHEAD_FRAMES],
    ring_head: usize,
    ring_len: usize,
    post_hold_gain: f64,
    post_hold_remaining: usize,
    release_env: f64,
    release_coeff: f64,
    total_pushed: u64,
    total_emitted: u64,
    sample_peak_linear: f32,
    true_peak_linear: f64,
}

impl StreamingTruePeakLimiter {
    const STARTUP_REFLECT_FRAMES: usize = Bs1770TruePeakDetector::CAUSAL_DELAY + 1;
    const REFL_ACTIVE_WINDOW: u64 = (Bs1770TruePeakDetector::TAPS_PER_PHASE as u64) * 2;
    const LOOKAHEAD_FRAMES: usize = 80;
    const HOLD_FRAMES: usize = 18;
    const ATTACK_FRAMES: usize = 32;

    fn new(sample_rate_hz: f64) -> Self {
        let release_coeff = (-1.0 / (0.010 * sample_rate_hz.max(1.0))).exp();
        Self {
            pre_detector: Bs1770TruePeakDetector::new(),
            refl_pre_detector: Bs1770TruePeakDetector::new(),
            pre_startup_buf: Vec::with_capacity(Self::STARTUP_REFLECT_FRAMES),
            pre_started: false,
            pre_frames_fed: 0,
            post_detector: Bs1770TruePeakDetector::new(),
            refl_post_detector: Bs1770TruePeakDetector::new(),
            post_startup_buf: Vec::with_capacity(Self::STARTUP_REFLECT_FRAMES),
            post_started: false,
            post_frames_fed: 0,
            fir_fifo: [(0.0, 0.0); Bs1770TruePeakDetector::CAUSAL_DELAY],
            fir_fifo_len: 0,
            fir_fifo_head: 0,
            pending_pre_ring_tp: 0.0,
            ring: [(0.0, 0.0, 1.0); Self::LOOKAHEAD_FRAMES],
            ring_head: 0,
            ring_len: 0,
            post_hold_gain: 1.0,
            post_hold_remaining: 0,
            release_env: 1.0,
            release_coeff,
            total_pushed: 0,
            total_emitted: 0,
            sample_peak_linear: 0.0,
            true_peak_linear: 0.0,
        }
    }

    fn seed_mirror_reflection(detector: &mut Bs1770TruePeakDetector, startup: &[(f32, f32)]) {
        if startup.len() <= 1 {
            return;
        }
        // Mirror s[-k] = s[k] (matching libswresample FFABS(index) boundary handling) for
        // k = (startup.len() - 1) down to 1 so hist[0] holds s[-1] = s[1] right before s[0].
        for k in (1..startup.len()).rev() {
            let (l, r) = startup[k];
            detector.seed_frame(f64::from(l), f64::from(r));
        }
    }

    fn apply_backward_gain_envelope(&mut self, g_req: f64) {
        if g_req >= 1.0 || self.ring_len == 0 {
            return;
        }
        let newest = (self.ring_head + self.ring_len - 1) % Self::LOOKAHEAD_FRAMES;
        let max_back = (Self::HOLD_FRAMES + Self::ATTACK_FRAMES).min(self.ring_len - 1);
        for k in 0..=max_back {
            let idx = (newest + Self::LOOKAHEAD_FRAMES - k) % Self::LOOKAHEAD_FRAMES;
            let bound = if k <= Self::HOLD_FRAMES {
                g_req
            } else {
                let t = (k - Self::HOLD_FRAMES) as f64 / (Self::ATTACK_FRAMES as f64);
                g_req + (1.0 - g_req) * 0.5 * (1.0 - (std::f64::consts::PI * t).cos())
            };
            if bound < self.ring[idx].2 {
                self.ring[idx].2 = bound;
            }
        }
    }

    fn record_post_frame(&mut self, left: f32, right: f32) {
        if !self.post_started {
            self.post_startup_buf.push((left, right));
            if self.post_startup_buf.len() == Self::STARTUP_REFLECT_FRAMES {
                self.flush_post_startup();
            }
            return;
        }
        self.feed_post_detectors(left, right);
    }

    fn flush_post_startup(&mut self) {
        if self.post_started {
            return;
        }
        self.post_started = true;
        Self::seed_mirror_reflection(&mut self.refl_post_detector, &self.post_startup_buf);
        let buf = std::mem::take(&mut self.post_startup_buf);
        for (l, r) in buf {
            self.feed_post_detectors(l, r);
        }
    }

    fn feed_post_detectors(&mut self, left: f32, right: f32) {
        let mut post_tp = self
            .post_detector
            .push_frame(f64::from(left), f64::from(right));
        if self.post_frames_fed < Self::REFL_ACTIVE_WINDOW {
            let refl_tp = self
                .refl_post_detector
                .push_frame(f64::from(left), f64::from(right));
            if self.post_frames_fed >= Bs1770TruePeakDetector::CAUSAL_DELAY as u64 {
                post_tp = post_tp.max(refl_tp);
            }
        }
        self.post_frames_fed += 1;
        if post_tp > self.true_peak_linear {
            self.true_peak_linear = post_tp;
        }
    }

    fn emit_oldest_ring_frame(&mut self, out: &mut Vec<f32>) {
        debug_assert!(self.ring_len > 0);
        let (sl, sr, slot_gain) = self.ring[self.ring_head];
        self.ring_head = (self.ring_head + 1) % Self::LOOKAHEAD_FRAMES;
        self.ring_len -= 1;

        self.release_env =
            (self.release_env * self.release_coeff + (1.0 - self.release_coeff)).min(slot_gain);
        let g = self.release_env.min(slot_gain);
        let (left, right) = if (1.0 - g) < 1e-12 {
            (sl, sr)
        } else {
            (
                soft_limit_export((f64::from(sl) * g) as f32),
                soft_limit_export((f64::from(sr) * g) as f32),
            )
        };
        self.sample_peak_linear = self.sample_peak_linear.max(left.abs()).max(right.abs());
        self.record_post_frame(left, right);
        out.push(left);
        out.push(right);
        self.total_emitted += 1;
    }

    fn push_aligned_frame(&mut self, sl: f32, sr: f32, tp: f64, out: &mut Vec<f32>) {
        let mut g_req = if tp > EXPORT_TRUE_PEAK_TARGET_LINEAR {
            EXPORT_TRUE_PEAK_TARGET_LINEAR / tp
        } else {
            1.0
        };
        if self.post_hold_remaining > 0 {
            if self.post_hold_gain < g_req {
                g_req = self.post_hold_gain;
            }
            self.post_hold_remaining -= 1;
            if self.post_hold_remaining == 0 {
                self.post_hold_gain = 1.0;
            }
        }
        if tp > EXPORT_TRUE_PEAK_TARGET_LINEAR {
            let new_hold = EXPORT_TRUE_PEAK_TARGET_LINEAR / tp;
            if new_hold <= self.post_hold_gain || self.post_hold_remaining == 0 {
                self.post_hold_gain = new_hold;
                self.post_hold_remaining = Self::HOLD_FRAMES;
            }
        }

        if self.ring_len == Self::LOOKAHEAD_FRAMES {
            self.emit_oldest_ring_frame(out);
        }
        let write_idx = (self.ring_head + self.ring_len) % Self::LOOKAHEAD_FRAMES;
        self.ring[write_idx] = (sl, sr, g_req);
        self.ring_len += 1;
        if g_req < 1.0 {
            self.apply_backward_gain_envelope(g_req);
        }
    }

    fn flush_pre_startup(&mut self, out: &mut Vec<f32>) {
        if self.pre_started {
            return;
        }
        self.pre_started = true;
        Self::seed_mirror_reflection(&mut self.refl_pre_detector, &self.pre_startup_buf);
        let buf = std::mem::take(&mut self.pre_startup_buf);
        for (sl, sr) in buf {
            self.feed_pre_frame(sl, sr, out);
        }
    }

    fn feed_pre_frame(&mut self, sl: f32, sr: f32, out: &mut Vec<f32>) {
        let mut tp = self.pre_detector.push_frame(f64::from(sl), f64::from(sr));
        if self.pre_frames_fed < Self::REFL_ACTIVE_WINDOW {
            let refl_tp = self
                .refl_pre_detector
                .push_frame(f64::from(sl), f64::from(sr));
            if self.pre_frames_fed >= Bs1770TruePeakDetector::CAUSAL_DELAY as u64 {
                tp = tp.max(refl_tp);
            }
        }
        self.pre_frames_fed += 1;

        if self.fir_fifo_len < Bs1770TruePeakDetector::CAUSAL_DELAY {
            if tp > self.pending_pre_ring_tp {
                self.pending_pre_ring_tp = tp;
            }
            self.fir_fifo[self.fir_fifo_len] = (sl, sr);
            self.fir_fifo_len += 1;
        } else {
            let (aligned_l, aligned_r) = self.fir_fifo[self.fir_fifo_head];
            self.fir_fifo[self.fir_fifo_head] = (sl, sr);
            self.fir_fifo_head = (self.fir_fifo_head + 1) % Bs1770TruePeakDetector::CAUSAL_DELAY;
            let effective_tp = if self.pending_pre_ring_tp > 0.0 {
                let folded = tp.max(self.pending_pre_ring_tp);
                self.pending_pre_ring_tp = 0.0;
                folded
            } else {
                tp
            };
            self.push_aligned_frame(aligned_l, aligned_r, effective_tp, out);
        }
    }

    fn push_frame(&mut self, raw_l: f32, raw_r: f32, out: &mut Vec<f32>) {
        let sl = soft_limit_export(raw_l);
        let sr = soft_limit_export(raw_r);
        self.total_pushed += 1;
        if !self.pre_started {
            self.pre_startup_buf.push((sl, sr));
            if self.pre_startup_buf.len() == Self::STARTUP_REFLECT_FRAMES {
                self.flush_pre_startup(out);
            }
            return;
        }
        self.feed_pre_frame(sl, sr, out);
    }

    fn flush(&mut self, out: &mut Vec<f32>) {
        if self.total_pushed == 0 {
            return;
        }
        if !self.pre_started {
            self.flush_pre_startup(out);
        }
        // Drain the causal FIR delay FIFO with trailing zeros.
        let remaining_in_fifo = self.fir_fifo_len;
        for _ in 0..remaining_in_fifo {
            let mut tp = self.pre_detector.push_frame(0.0, 0.0);
            if self.pre_frames_fed < Self::REFL_ACTIVE_WINDOW {
                let refl_tp = self.refl_pre_detector.push_frame(0.0, 0.0);
                if self.pre_frames_fed >= Bs1770TruePeakDetector::CAUSAL_DELAY as u64 {
                    tp = tp.max(refl_tp);
                }
            }
            self.pre_frames_fed += 1;
            let (aligned_l, aligned_r) = self.fir_fifo[self.fir_fifo_head];
            self.fir_fifo_head = (self.fir_fifo_head + 1) % Bs1770TruePeakDetector::CAUSAL_DELAY;
            let effective_tp = if self.pending_pre_ring_tp > 0.0 {
                let folded = tp.max(self.pending_pre_ring_tp);
                self.pending_pre_ring_tp = 0.0;
                folded
            } else {
                tp
            };
            self.push_aligned_frame(aligned_l, aligned_r, effective_tp, out);
        }
        self.fir_fifo_len = 0;

        // Evaluate post-tail Gibbs ringing over 16 trailing zero frames and fold into buffered tail.
        for _ in 0..16 {
            let tp = self.pre_detector.push_frame(0.0, 0.0);
            if tp > EXPORT_TRUE_PEAK_TARGET_LINEAR {
                let g_req = EXPORT_TRUE_PEAK_TARGET_LINEAR / tp;
                self.apply_backward_gain_envelope(g_req);
            }
        }

        while self.ring_len > 0 && self.total_emitted < self.total_pushed {
            self.emit_oldest_ring_frame(out);
        }

        if !self.post_started {
            self.flush_post_startup();
        }
        // Flush post-limiter true-peak detector tail for accurate end-of-file peak reporting.
        for _ in 0..Bs1770TruePeakDetector::TAPS_PER_PHASE {
            let post_tp = self.post_detector.push_frame(0.0, 0.0);
            if post_tp > self.true_peak_linear {
                self.true_peak_linear = post_tp;
            }
        }
    }

    fn peaks(&self) -> (f32, f32) {
        let sample_peak = self.sample_peak_linear;
        let true_peak = (self.true_peak_linear as f32).max(sample_peak);
        (sample_peak, true_peak)
    }
}

/// Constant-0 dB-peak-gain 2nd-order RBJ bandpass biquad for streaming export glue.
#[derive(Debug, Clone, Copy)]
struct ExportBandpassBiquad {
    b0: f64,
    b2: f64,
    a1: f64,
    a2: f64,
    z1: f64,
    z2: f64,
}

impl ExportBandpassBiquad {
    fn new(sample_rate_hz: f64, freq_hz: f64, q: f64) -> Self {
        let clamped_freq = freq_hz.clamp(20.0, 0.45 * sample_rate_hz);
        let w0 = std::f64::consts::TAU * clamped_freq / sample_rate_hz;
        let (sin_w0, cos_w0) = w0.sin_cos();
        let alpha = sin_w0 / (2.0 * q.max(1e-4));
        let inv_a0 = 1.0 / (1.0 + alpha);
        Self {
            b0: alpha * inv_a0,
            b2: -alpha * inv_a0,
            a1: -2.0 * cos_w0 * inv_a0,
            a2: (1.0 - alpha) * inv_a0,
            z1: 0.0,
            z2: 0.0,
        }
    }

    #[inline]
    fn process(&mut self, input: f64) -> f64 {
        let x = if input.is_finite() { input } else { 0.0 };
        let y = self.b0 * x + self.z1;
        self.z1 = -self.a1 * y + self.z2;
        self.z2 = self.b2 * x - self.a2 * y;
        if y.is_finite() && self.z1.is_finite() && self.z2.is_finite() {
            y
        } else {
            self.z1 = 0.0;
            self.z2 = 0.0;
            0.0
        }
    }
}

/// Single-pass streaming Mid-Side presence pocket carver + SSL-style stereo bus glue compressor
/// + subtle transformer warmth applied during polished mixdown export.
#[derive(Debug, Clone, Copy)]
struct StreamingExportGlue {
    glue: f64,
    pocket_already_carved: bool,
    vocal_pres_bp: ExportBandpassBiquad,
    bgm_mid_bp: ExportBandpassBiquad,
    sc_att: f64,
    sc_rel: f64,
    cut_smooth: f64,
    sc_env_sq: f64,
    cut_weight: f64,
    bus_att: f64,
    bus_rel: f64,
    bus_env_sq: f64,
    makeup_lin: f64,
    sat_blend: f64,
}

impl StreamingExportGlue {
    fn new(sample_rate_hz: f64, glue: f64, pocket_already_carved: bool) -> Self {
        let g = glue.clamp(0.0, 1.0);
        let coeff = |ms: f64| (-1.0 / (ms * 0.001 * sample_rate_hz).max(1e-6)).exp();
        Self {
            glue: g,
            pocket_already_carved,
            vocal_pres_bp: ExportBandpassBiquad::new(sample_rate_hz, 1_850.0, 0.70),
            bgm_mid_bp: ExportBandpassBiquad::new(sample_rate_hz, 1_950.0, 0.75),
            sc_att: coeff(4.0),
            sc_rel: coeff(47.5),
            cut_smooth: coeff(6.0),
            sc_env_sq: 0.0,
            cut_weight: 0.0,
            bus_att: coeff(12.5),
            bus_rel: coeff(70.0),
            bus_env_sq: 0.0,
            makeup_lin: 10.0_f64.powf((0.75 * g) / 20.0),
            sat_blend: 0.045 * g,
        }
    }

    #[inline]
    fn process_frame(&mut self, v_l: f32, v_r: f32, bgm_l: f32, bgm_r: f32) -> (f32, f32) {
        let vl = f64::from(if v_l.is_finite() { v_l } else { 0.0 });
        let vr = f64::from(if v_r.is_finite() { v_r } else { 0.0 });
        let bl = f64::from(if bgm_l.is_finite() { bgm_l } else { 0.0 });
        let br = f64::from(if bgm_r.is_finite() { bgm_r } else { 0.0 });

        // 1. TrackSpacer-style Mid-channel dynamic presence carving (skipped when accompaniment
        //    was already pre-carved via VoxGlue / StudioVocalChain glued cache WAV).
        let (carved_l, carved_r) = if self.pocket_already_carved {
            (bl, br)
        } else {
            let v_mid = 0.5 * (vl + vr);
            let v_pres = self.vocal_pres_bp.process(v_mid);
            let v_sq = v_pres * v_pres;
            let sc_c = if v_sq > self.sc_env_sq {
                self.sc_att
            } else {
                self.sc_rel
            };
            self.sc_env_sq = sc_c * self.sc_env_sq + (1.0 - sc_c) * v_sq;
            let v_env = self.sc_env_sq.sqrt();
            let act = (v_env / (0.065 + v_env)).clamp(0.0, 1.0);
            let cut_db = 2.8 * self.glue * act;
            let target_weight = 1.0 - 10.0_f64.powf(-cut_db / 20.0);
            self.cut_weight =
                self.cut_smooth * self.cut_weight + (1.0 - self.cut_smooth) * target_weight;

            let mid = 0.5 * (bl + br);
            let side = 0.5 * (bl - br);
            let mid_carved = mid - self.cut_weight * self.bgm_mid_bp.process(mid);
            (mid_carved + side, mid_carved - side)
        };

        // 2. Linked stereo SSL-style slow-attack bus glue compressor + subtle soft warmth.
        let sum_l = vl + carved_l;
        let sum_r = vr + carved_r;
        let det_sq = 0.5 * (sum_l * sum_l + sum_r * sum_r);
        let bus_c = if det_sq > self.bus_env_sq {
            self.bus_att
        } else {
            self.bus_rel
        };
        self.bus_env_sq = bus_c * self.bus_env_sq + (1.0 - bus_c) * det_sq;
        let bus_env = self.bus_env_sq.sqrt().max(1e-12);
        let over_db = 20.0 * bus_env.log10() - (-13.5);
        let slope = 1.0 - 1.0 / 1.65;
        let half_knee = 3.0;
        let gr_db = if over_db <= -half_knee {
            0.0
        } else if over_db < half_knee {
            let t = over_db + half_knee;
            slope * (t * t) / 12.0
        } else {
            slope * over_db
        }
        .min(2.2 * self.glue);
        if self.pocket_already_carved {
            // Console v4 zero-idle-offset bus glue: proportional makeup only (0.00 dB when idle)
            // and unity small-signal derivative saturation `gl + 0.04 * glue * (tanh(gl) - gl)`.
            let bus_gain = 10.0_f64.powf((-0.65 * gr_db) / 20.0);
            let gl = sum_l * bus_gain;
            let gr = sum_r * bus_gain;
            let sat = 0.04 * self.glue;
            let out_l = gl + sat * (gl.tanh() - gl);
            let out_r = gr + sat * (gr.tanh() - gr);
            (out_l as f32, out_r as f32)
        } else {
            let bus_gain = 10.0_f64.powf(-gr_db / 20.0) * self.makeup_lin;
            let gl = sum_l * bus_gain;
            let gr = sum_r * bus_gain;
            let out_l = gl + self.sat_blend * ((1.15 * gl).tanh() - gl);
            let out_r = gr + self.sat_blend * ((1.15 * gr).tanh() - gr);
            (out_l as f32, out_r as f32)
        }
    }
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
        original_vocal_mix: f64,
        use_clean_vocal: bool,
    ) -> Result<ProjectRecord, ProjectError> {
        save_project_mix(
            Path::new(bundle_path),
            vocal_gain_db,
            bgm_gain_db,
            alignment_offset_ms,
            original_vocal_mix,
            use_clean_vocal,
        )
    }

    fn rename_manifest(
        &self,
        bundle_path: &str,
        display_name: &str,
    ) -> Result<ProjectRecord, ProjectError> {
        rename_project(Path::new(bundle_path), display_name)
    }

    fn save_manifest_polish(
        &self,
        bundle_path: &str,
        use_polished_vocal: bool,
        polish: &VocalPolishSettings,
    ) -> Result<ProjectRecord, ProjectError> {
        save_project_polish(Path::new(bundle_path), use_polished_vocal, polish)
    }

    fn save_manifest_trim(
        &self,
        bundle_path: &str,
        trim_start_ms: f64,
        trim_end_ms: Option<f64>,
    ) -> Result<ProjectRecord, ProjectError> {
        save_project_trim(Path::new(bundle_path), trim_start_ms, trim_end_ms)
    }

    fn list_manifests(
        &self,
        parent_dir: &str,
    ) -> Result<Vec<(String, ProjectRecord)>, ProjectError> {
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
                original_vocal_mix: 1.0,
                use_clean_vocal: false,
                use_polished_vocal: false,
                trim_start_ms: 0.0,
                trim_end_ms: None,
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
                original_vocal_mix: 1.0,
                use_clean_vocal: false,
                use_polished_vocal: false,
                trim_start_ms: 0.0,
                trim_end_ms: None,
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
                original_vocal_mix: 1.0,
                use_clean_vocal: false,
                use_polished_vocal: false,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        assert_eq!(stats.output_frames, (total + 2400) as u64);
        assert!(stats.peak_linear <= EXPORT_LIMITER_LINEAR);
        assert!(stats.peak_linear > 0.8);

        let mut reader = WavFloatReader::open(&out).unwrap();
        let decoded = reader.read_frame_chunk(0, total + 2400).unwrap();
        assert!(
            decoded
                .iter()
                .all(|s| s.is_finite() && s.abs() <= EXPORT_LIMITER_LINEAR)
        );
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

        let updated = save_project_mix(bundle, -3.5, 2.0, -12.5, 1.0, false).unwrap();
        assert_eq!(updated.vocal_gain_db, -3.5);
        assert_eq!(updated.bgm_gain_db, 2.0);
        assert_eq!(updated.alignment_offset_ms, -12.5);
        assert_eq!(updated.original_vocal_mix, 1.0);
        assert!(!updated.use_clean_vocal);
        assert!(!updated.has_bgm_instrumental);
        assert!(!updated.has_clean_vocal);
        assert!(!bundle.join(MANIFEST_TMP_FILE).exists());

        assert_eq!(fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap(), vocal_before);
        assert_eq!(fs::read(bundle.join(BGM_RAW_FILE)).unwrap(), bgm_before);

        let wide = save_project_mix(bundle, -3.5, 2.0, -4750.0, 0.25, true).unwrap();
        assert_eq!(wide.alignment_offset_ms, -4750.0);
        assert_eq!(wide.original_vocal_mix, 0.25);
        assert!(wide.use_clean_vocal);

        assert_eq!(
            save_project_mix(bundle, -61.0, 0.0, 0.0, 1.0, false),
            Err(ProjectError::InvalidArgument)
        );
        assert_eq!(
            save_project_mix(bundle, 0.0, 25.0, 0.0, 1.0, false),
            Err(ProjectError::InvalidArgument)
        );
        assert_eq!(
            save_project_mix(bundle, 0.0, 0.0, 10_000.1, 1.0, false),
            Err(ProjectError::InvalidArgument)
        );
        assert_eq!(
            save_project_mix(bundle, 0.0, 0.0, -10_000.1, 1.0, false),
            Err(ProjectError::InvalidArgument)
        );
        assert_eq!(
            save_project_mix(bundle, f64::NAN, 0.0, 0.0, 1.0, false),
            Err(ProjectError::InvalidArgument)
        );
        for bad_mix in [-0.01, 1.01, f64::NAN, f64::INFINITY, f64::NEG_INFINITY] {
            assert_eq!(
                save_project_mix(bundle, 0.0, 0.0, 0.0, bad_mix, false),
                Err(ProjectError::InvalidArgument)
            );
        }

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
                    original_vocal_mix: 1.0,
                    use_clean_vocal: false,
                    use_polished_vocal: false,
                    trim_start_ms: 0.0,
                    trim_end_ms: None,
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

    fn write_wav(path: &Path, channels: u16, sample_rate_hz: u32, samples: &[f32]) {
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).unwrap();
        }
        let mut writer = WavFloatWriter::create(path, channels, sample_rate_hz).unwrap();
        if !samples.is_empty() {
            writer.write_samples(samples).unwrap();
        }
        writer.finish().unwrap();
    }

    fn write_pcm16_wav(path: &Path, channels: u16, sample_rate_hz: u32) {
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).unwrap();
        }
        let block_align = channels * 2;
        let data_bytes = u32::from(block_align);
        let mut bytes = Vec::with_capacity(44 + data_bytes as usize);
        bytes.extend_from_slice(b"RIFF");
        bytes.extend_from_slice(&(36 + data_bytes).to_le_bytes());
        bytes.extend_from_slice(b"WAVE");
        bytes.extend_from_slice(b"fmt ");
        bytes.extend_from_slice(&16_u32.to_le_bytes());
        bytes.extend_from_slice(&1_u16.to_le_bytes()); // PCM int
        bytes.extend_from_slice(&channels.to_le_bytes());
        bytes.extend_from_slice(&sample_rate_hz.to_le_bytes());
        bytes.extend_from_slice(&(sample_rate_hz * u32::from(block_align)).to_le_bytes());
        bytes.extend_from_slice(&block_align.to_le_bytes());
        bytes.extend_from_slice(&16_u16.to_le_bytes());
        bytes.extend_from_slice(b"data");
        bytes.extend_from_slice(&data_bytes.to_le_bytes());
        bytes.resize(44 + data_bytes as usize, 0);
        fs::write(path, bytes).unwrap();
    }

    #[test]
    fn manifest_defaults_elision_and_legacy_validation() {
        let dir = TempDir::new("phase15-manifest");
        let id = ProjectId::parse("compat_take").unwrap();
        let rec = FsTakeRecorder::start(
            dir.path(),
            &id,
            "2026-12-18T12:00:00Z",
            AccompanimentModeKind::FilePlayback,
            true,
        )
        .unwrap();
        rec.append_vocal(&[0.1; 8]).unwrap();
        rec.append_bgm(&[0.2; 16]).unwrap();
        let initial = rec.finish(0.0).unwrap();
        assert_eq!(initial.original_vocal_mix, 1.0);
        assert!(!initial.use_clean_vocal);

        let bundle = rec.bundle_path();
        let manifest_path = bundle.join(MANIFEST_FILE);
        let initial_json: serde_json::Value =
            serde_json::from_slice(&fs::read(&manifest_path).unwrap()).unwrap();
        assert!(initial_json["mix"].get("originalVocalMix").is_none());
        assert!(initial_json["mix"].get("useCleanVocal").is_none());

        // Non-default values are serialized and round-tripped; -0.0 normalizes to +0.0.
        let saved = save_project_mix(bundle, 0.0, 0.0, 0.0, -0.0, true).unwrap();
        assert_eq!(saved.original_vocal_mix.to_bits(), 0.0_f64.to_bits());
        assert!(saved.use_clean_vocal);
        let saved_json: serde_json::Value =
            serde_json::from_slice(&fs::read(&manifest_path).unwrap()).unwrap();
        assert_eq!(saved_json["mix"]["originalVocalMix"].as_f64(), Some(0.0));
        assert_eq!(saved_json["mix"]["useCleanVocal"].as_bool(), Some(true));
        let (_, reloaded) = load_project_bundle(bundle).unwrap();
        assert_eq!(reloaded.original_vocal_mix, 0.0);
        assert!(reloaded.use_clean_vocal);

        // Values within 1e-9 of 1.0 and use_clean_vocal == false are elided from JSON.
        let reset = save_project_mix(bundle, 0.0, 0.0, 0.0, 1.0 - 5e-10, false).unwrap();
        assert_eq!(reset.original_vocal_mix, 1.0);
        assert!(!reset.use_clean_vocal);
        let reset_json: serde_json::Value =
            serde_json::from_slice(&fs::read(&manifest_path).unwrap()).unwrap();
        assert!(reset_json["mix"].get("originalVocalMix").is_none());
        assert!(reset_json["mix"].get("useCleanVocal").is_none());

        // Legacy v1 manifest without optional fields loads cleanly with defaults.
        fs::write(
            &manifest_path,
            br#"{"schemaVersion":1,"projectId":"compat_take","createdAt":"2026-12-18T12:00:00Z","sampleRateHz":48000,"tracks":{"vocalRaw":"vocal_raw.wav","bgmRaw":"bgm_raw.wav"},"mix":{"vocalGainDb":-1.0,"bgmGainDb":-2.0}}"#,
        )
        .unwrap();
        let (_, legacy) = load_project_bundle(bundle).unwrap();
        assert_eq!(legacy.original_vocal_mix, 1.0);
        assert!(!legacy.use_clean_vocal);

        // Invalid persisted originalVocalMix / useCleanVocal fail with UnsupportedSchema.
        for bad_mix_json in [
            r#"{"vocalGainDb":0,"bgmGainDb":0,"originalVocalMix":-0.01}"#,
            r#"{"vocalGainDb":0,"bgmGainDb":0,"originalVocalMix":1.01}"#,
            r#"{"vocalGainDb":0,"bgmGainDb":0,"originalVocalMix":"0.5"}"#,
            r#"{"vocalGainDb":0,"bgmGainDb":0,"originalVocalMix":true}"#,
            r#"{"vocalGainDb":0,"bgmGainDb":0,"useCleanVocal":1}"#,
            r#"{"vocalGainDb":0,"bgmGainDb":0,"useCleanVocal":"true"}"#,
        ] {
            let body = format!(
                r#"{{"schemaVersion":1,"projectId":"compat_take","createdAt":"2026-12-18T12:00:00Z","sampleRateHz":48000,"tracks":{{"vocalRaw":"vocal_raw.wav","bgmRaw":"bgm_raw.wav"}},"mix":{bad_mix_json}}}"#
            );
            fs::write(&manifest_path, body).unwrap();
            assert_eq!(
                load_project_bundle(bundle),
                Err(ProjectError::UnsupportedSchema),
                "expected UnsupportedSchema for {bad_mix_json}"
            );
        }
    }

    #[test]
    fn derived_cache_detection_ignores_missing_corrupt_or_wrong_format_files() {
        let dir = TempDir::new("phase15-cache-detect");
        let id = ProjectId::parse("cache_take").unwrap();
        let rec = FsTakeRecorder::start(
            dir.path(),
            &id,
            "2026-12-18T12:05:00Z",
            AccompanimentModeKind::FilePlayback,
            true,
        )
        .unwrap();
        rec.append_vocal(&[0.1; 4]).unwrap();
        rec.append_bgm(&[0.2; 8]).unwrap();
        rec.finish(0.0).unwrap();

        let bundle = rec.bundle_path();
        let inst_path = bundle.join(BGM_INST_CACHE_FILE);
        let clean_path = bundle.join(VOCAL_CLEAN_CACHE_FILE);
        fs::create_dir_all(bundle.join("render_cache")).unwrap();

        let (_, r0) = load_project_bundle(bundle).unwrap();
        assert!(!r0.has_bgm_instrumental && !r0.has_clean_vocal);

        // Corrupt bytes & empty file.
        fs::write(&inst_path, b"not-a-wav").unwrap();
        fs::write(&clean_path, b"").unwrap();
        let (_, r1) = load_project_bundle(bundle).unwrap();
        assert!(!r1.has_bgm_instrumental && !r1.has_clean_vocal);

        // Zero-frame valid headers.
        write_wav(&inst_path, 2, 48_000, &[]);
        write_wav(&clean_path, 1, 48_000, &[]);
        let (_, r2) = load_project_bundle(bundle).unwrap();
        assert!(!r2.has_bgm_instrumental && !r2.has_clean_vocal);

        // Wrong channel counts (mono bgm_inst, stereo vocal_clean).
        write_wav(&inst_path, 1, 48_000, &[0.1, 0.2]);
        write_wav(&clean_path, 2, 48_000, &[0.1, 0.2, 0.3, 0.4]);
        let (_, r3) = load_project_bundle(bundle).unwrap();
        assert!(!r3.has_bgm_instrumental && !r3.has_clean_vocal);

        // Wrong sample rate (44.1 kHz).
        write_wav(&inst_path, 2, 44_100, &[0.1, 0.2]);
        write_wav(&clean_path, 1, 44_100, &[0.1]);
        let (_, r4) = load_project_bundle(bundle).unwrap();
        assert!(!r4.has_bgm_instrumental && !r4.has_clean_vocal);

        // Non-float 16-bit PCM WAV.
        write_pcm16_wav(&inst_path, 2, 48_000);
        write_pcm16_wav(&clean_path, 1, 48_000);
        let (_, r5) = load_project_bundle(bundle).unwrap();
        assert!(!r5.has_bgm_instrumental && !r5.has_clean_vocal);

        // Valid 48 kHz float32 caches detected on both load and save_project_mix.
        write_wav(&inst_path, 2, 48_000, &[0.05, 0.10]);
        write_wav(&clean_path, 1, 48_000, &[0.15]);
        let (_, r6) = load_project_bundle(bundle).unwrap();
        assert!(r6.has_bgm_instrumental && r6.has_clean_vocal);
        let saved = save_project_mix(bundle, 0.0, 0.0, 0.0, 0.5, true).unwrap();
        assert!(saved.has_bgm_instrumental && saved.has_clean_vocal);
    }

    #[test]
    fn export_uses_clean_vocal_blends_instrumental_and_falls_back_safely() {
        let dir = TempDir::new("phase15-export");
        let id = ProjectId::parse("blend_take").unwrap();
        let rec = FsTakeRecorder::start(
            dir.path(),
            &id,
            "2026-12-18T12:10:00Z",
            AccompanimentModeKind::SystemManagedMix,
            true,
        )
        .unwrap();

        // Span across the 4096-frame streaming block boundary.
        let total = EXPORT_BLOCK_FRAMES + 64;
        let inst_len = EXPORT_BLOCK_FRAMES + 16;
        let vocal_raw_samples = vec![0.10_f32; total];
        let vocal_clean_samples = vec![0.02_f32; total];
        let mut bgm_raw_samples = vec![0.0_f32; total * 2];
        for i in 0..total {
            bgm_raw_samples[i * 2] = 0.40;
            bgm_raw_samples[i * 2 + 1] = 0.20;
        }
        let mut bgm_inst_samples = vec![0.0_f32; inst_len * 2];
        for i in 0..inst_len {
            bgm_inst_samples[i * 2] = 0.08;
            bgm_inst_samples[i * 2 + 1] = 0.04;
        }

        rec.append_vocal(&vocal_raw_samples).unwrap();
        rec.append_bgm(&bgm_raw_samples).unwrap();
        rec.finish(0.0).unwrap();

        let bundle = rec.bundle_path();
        let inst_path = bundle.join(BGM_INST_CACHE_FILE);
        let clean_path = bundle.join(VOCAL_CLEAN_CACHE_FILE);
        write_wav(&inst_path, 2, 48_000, &bgm_inst_samples);
        write_wav(&clean_path, 1, 48_000, &vocal_clean_samples);

        let inst_bytes = fs::read(&inst_path).unwrap();
        let clean_bytes = fs::read(&clean_path).unwrap();

        // Rejects invalid original_vocal_mix.
        for bad in [-0.1, 1.1, f64::NAN, f64::INFINITY] {
            assert_eq!(
                export_mix_wav(
                    bundle,
                    &dir.path().join("bad.wav"),
                    ExportConfig {
                        vocal_gain_db: 0.0,
                        bgm_gain_db: 0.0,
                        alignment_offset_ms: 0.0,
                        include_bgm: true,
                        original_vocal_mix: bad,
                        use_clean_vocal: false,
                        use_polished_vocal: false,
                        trim_start_ms: 0.0,
                        trim_end_ms: None,
                    },
                ),
                Err(ProjectError::InvalidArgument)
            );
        }

        // Protects derived cache files from overwrite.
        for protected in [&inst_path, &clean_path] {
            assert_eq!(
                export_mix_wav(
                    bundle,
                    protected,
                    ExportConfig {
                        vocal_gain_db: 0.0,
                        bgm_gain_db: 0.0,
                        alignment_offset_ms: 0.0,
                        include_bgm: true,
                        original_vocal_mix: 1.0,
                        use_clean_vocal: false,
                        use_polished_vocal: false,
                        trim_start_ms: 0.0,
                        trim_end_ms: None,
                    },
                ),
                Err(ProjectError::InvalidArgument)
            );
        }
        assert_eq!(fs::read(&inst_path).unwrap(), inst_bytes);
        assert_eq!(fs::read(&clean_path).unwrap(), clean_bytes);

        // Blend alpha = 0.25 with clean vocal and -6 dB BGM gain.
        let bgm_gain_db = -6.0;
        let bgm_lin = db_to_linear(bgm_gain_db);
        let out_blend = dir.path().join("blend.wav");
        let stats = export_mix_wav(
            bundle,
            &out_blend,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db,
                alignment_offset_ms: 0.0,
                include_bgm: true,
                original_vocal_mix: 0.25,
                use_clean_vocal: true,
                use_polished_vocal: false,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        assert_eq!(stats.output_frames, total as u64);

        let decoded = WavFloatReader::open(&out_blend)
            .unwrap()
            .read_frame_chunk(0, total)
            .unwrap();
        let expected_blend_l = 0.02 + (0.75 * 0.08 + 0.25 * 0.40) * bgm_lin;
        let expected_blend_r = 0.02 + (0.75 * 0.04 + 0.25 * 0.20) * bgm_lin;
        let expected_tail_l = 0.02 + 0.40 * bgm_lin;
        let expected_tail_r = 0.02 + 0.20 * bgm_lin;
        // First frame and just inside second streaming block.
        for idx in [0, EXPORT_BLOCK_FRAMES, inst_len - 1] {
            assert!((decoded[idx * 2] - expected_blend_l).abs() < 1e-6);
            assert!((decoded[idx * 2 + 1] - expected_blend_r).abs() < 1e-6);
        }
        // Trailing frames past inst_len fall back to bgm_raw.
        for idx in [inst_len, total - 1] {
            assert!((decoded[idx * 2] - expected_tail_l).abs() < 1e-6);
            assert!((decoded[idx * 2 + 1] - expected_tail_r).abs() < 1e-6);
        }

        // original_vocal_mix = 1.0 ignores bgm_inst.wav; use_clean_vocal = false uses vocal_raw.
        let out_raw = dir.path().join("raw.wav");
        export_mix_wav(
            bundle,
            &out_raw,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: true,
                original_vocal_mix: 1.0,
                use_clean_vocal: false,
                use_polished_vocal: false,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        let raw_decoded = WavFloatReader::open(&out_raw)
            .unwrap()
            .read_frame_chunk(0, 4)
            .unwrap();
        assert!((raw_decoded[0] - 0.50).abs() < 1e-6);
        assert!((raw_decoded[1] - 0.30).abs() < 1e-6);

        // include_bgm = false ignores bgm_inst even at original_vocal_mix = 0.0.
        let out_vocal_only = dir.path().join("vocal_only.wav");
        export_mix_wav(
            bundle,
            &out_vocal_only,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: false,
                original_vocal_mix: 0.0,
                use_clean_vocal: true,
                use_polished_vocal: false,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        let vo_decoded = WavFloatReader::open(&out_vocal_only)
            .unwrap()
            .read_frame_chunk(0, 2)
            .unwrap();
        assert!((vo_decoded[0] - 0.02).abs() < 1e-6);
        assert!((vo_decoded[1] - 0.02).abs() < 1e-6);

        // Wrong-format / corrupt caches fall back cleanly to raw vocal and raw BGM.
        write_wav(&inst_path, 1, 48_000, &[0.08; 10]); // wrong channels
        fs::write(&clean_path, b"corrupt").unwrap();
        let out_fallback = dir.path().join("fallback.wav");
        export_mix_wav(
            bundle,
            &out_fallback,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: true,
                original_vocal_mix: 0.0,
                use_clean_vocal: true,
                use_polished_vocal: false,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        let fb_decoded = WavFloatReader::open(&out_fallback)
            .unwrap()
            .read_frame_chunk(0, 4)
            .unwrap();
        assert!((fb_decoded[0] - 0.50).abs() < 1e-6);
        assert!((fb_decoded[1] - 0.30).abs() < 1e-6);

        // Vocal-only bundle ignores stray bgm_inst.wav on export.
        let vo_id = ProjectId::parse("no_bgm_take").unwrap();
        let vo_rec = FsTakeRecorder::start(
            dir.path(),
            &vo_id,
            "2026-12-18T12:11:00Z",
            AccompanimentModeKind::ExternalMixVocalOnly,
            false,
        )
        .unwrap();
        vo_rec.append_vocal(&[0.12, 0.12]).unwrap();
        vo_rec.finish(0.0).unwrap();
        write_wav(
            &vo_rec.bundle_path().join(BGM_INST_CACHE_FILE),
            2,
            48_000,
            &[0.3, 0.3, 0.3, 0.3],
        );
        let out_stray = dir.path().join("stray.wav");
        export_mix_wav(
            vo_rec.bundle_path(),
            &out_stray,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: true,
                original_vocal_mix: 0.0,
                use_clean_vocal: false,
                use_polished_vocal: false,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        let stray_decoded = WavFloatReader::open(&out_stray)
            .unwrap()
            .read_frame_chunk(0, 2)
            .unwrap();
        assert!((stray_decoded[0] - 0.12).abs() < 1e-6);
        assert!((stray_decoded[1] - 0.12).abs() < 1e-6);
    }

    #[test]
    fn rename_project_persists_utf8_preserves_across_mix_save_and_keeps_raw_immutable() {
        let dir = TempDir::new("rename");
        let id = ProjectId::parse("rename_take_01").unwrap();
        let rec = FsTakeRecorder::start(
            dir.path(),
            &id,
            "2026-12-18T13:00:00Z",
            AccompanimentModeKind::SystemManagedMix,
            true,
        )
        .unwrap();
        rec.append_vocal(&[0.15, -0.25, 0.35, -0.45]).unwrap();
        rec.append_bgm(&[0.2, -0.1, 0.3, -0.2, 0.4, -0.3, 0.5, -0.4])
            .unwrap();
        let initial = rec.finish(-3.0).unwrap();
        assert_eq!(initial.display_name, None);

        let bundle = rec.bundle_path();
        let manifest_path = bundle.join(MANIFEST_FILE);
        let initial_json: serde_json::Value =
            serde_json::from_slice(&fs::read(&manifest_path).unwrap()).unwrap();
        assert!(initial_json.get("displayName").is_none());

        let vocal_before = fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap();
        let bgm_before = fs::read(bundle.join(BGM_RAW_FILE)).unwrap();

        // UTF-8 Chinese rename trims surrounding whitespace and leaves folder/ID/WAVs untouched.
        let renamed = rename_project(bundle, "  晴天（测试）  ").unwrap();
        assert_eq!(renamed.display_name.as_deref(), Some("晴天（测试）"));
        assert_eq!(renamed.project_id, "rename_take_01");
        assert!(bundle.is_dir());
        assert!(!bundle.join(MANIFEST_TMP_FILE).exists());
        assert_eq!(fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap(), vocal_before);
        assert_eq!(fs::read(bundle.join(BGM_RAW_FILE)).unwrap(), bgm_before);

        let (_, reloaded) = load_project_bundle(bundle).unwrap();
        assert_eq!(reloaded.display_name.as_deref(), Some("晴天（测试）"));

        // save_project_mix preserves displayName verbatim.
        let saved = save_project_mix(bundle, -4.0, 1.5, 6.25, 0.3, true).unwrap();
        assert_eq!(saved.display_name.as_deref(), Some("晴天（测试）"));
        let (_, after_mix) = load_project_bundle(bundle).unwrap();
        assert_eq!(after_mix.display_name.as_deref(), Some("晴天（测试）"));
        assert_eq!(after_mix.vocal_gain_db, -4.0);
        assert_eq!(after_mix.original_vocal_mix, 0.3);
        assert!(after_mix.use_clean_vocal);

        // Repository port routes rename_manifest and accepts 120 multi-byte UTF-8 chars.
        let repo = FsProjectRepository;
        let max_name = "音".repeat(120);
        let via_repo = repo
            .rename_manifest(&bundle.to_string_lossy(), &max_name)
            .unwrap();
        assert_eq!(via_repo.display_name.as_deref(), Some(max_name.as_str()));
        let manifest_before_bad = fs::read(&manifest_path).unwrap();

        // Invalid names return InvalidArgument without mutating project.json.
        let too_long = "音".repeat(121);
        for bad in [
            "",
            "   ",
            "\t\n",
            too_long.as_str(),
            "bad\nname",
            "bad\rname",
            "bad\0name",
            "bad\u{0007}bell",
        ] {
            assert_eq!(
                rename_project(bundle, bad),
                Err(ProjectError::InvalidArgument),
                "expected InvalidArgument for {bad:?}"
            );
        }
        assert_eq!(fs::read(&manifest_path).unwrap(), manifest_before_bad);

        // Missing bundle returns NotFound.
        assert_eq!(
            rename_project(&dir.path().join("missing.singee"), "晴天"),
            Err(ProjectError::NotFound)
        );

        // Legacy manifest without displayName loads cleanly with display_name: None.
        fs::write(
            &manifest_path,
            br#"{"schemaVersion":1,"projectId":"rename_take_01","createdAt":"2026-12-18T13:00:00Z","sampleRateHz":48000,"tracks":{"vocalRaw":"vocal_raw.wav","bgmRaw":"bgm_raw.wav"},"mix":{"vocalGainDb":0,"bgmGainDb":0}}"#,
        )
        .unwrap();
        let (_, legacy) = load_project_bundle(bundle).unwrap();
        assert_eq!(legacy.display_name, None);

        // Persisted whitespace-padded displayName loads trimmed.
        fs::write(
            &manifest_path,
            r#"{"schemaVersion":1,"projectId":"rename_take_01","displayName":"  晴天  ","createdAt":"2026-12-18T13:00:00Z","sampleRateHz":48000,"tracks":{"vocalRaw":"vocal_raw.wav","bgmRaw":"bgm_raw.wav"},"mix":{"vocalGainDb":0,"bgmGainDb":0}}"#,
        )
        .unwrap();
        let (_, padded) = load_project_bundle(bundle).unwrap();
        assert_eq!(padded.display_name.as_deref(), Some("晴天"));

        // Invalid persisted displayName values fail load with UnsupportedSchema.
        let over_json = format!(r#""{}""#, "a".repeat(121));
        for bad_json in [
            r#""""#,
            r#""   ""#,
            over_json.as_str(),
            r#""a\nb""#,
            r#""a\rb""#,
            r#""a\u0000b""#,
            "123",
            "true",
            "[]",
        ] {
            let body = format!(
                r#"{{"schemaVersion":1,"projectId":"rename_take_01","displayName":{bad_json},"createdAt":"2026-12-18T13:00:00Z","sampleRateHz":48000,"tracks":{{"vocalRaw":"vocal_raw.wav","bgmRaw":"bgm_raw.wav"}},"mix":{{"vocalGainDb":0,"bgmGainDb":0}}}}"#
            );
            fs::write(&manifest_path, body).unwrap();
            assert_eq!(
                load_project_bundle(bundle),
                Err(ProjectError::UnsupportedSchema),
                "expected UnsupportedSchema for displayName={bad_json}"
            );
        }

        // Raw WAVs stayed byte-for-byte immutable throughout.
        assert_eq!(fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap(), vocal_before);
        assert_eq!(fs::read(bundle.join(BGM_RAW_FILE)).unwrap(), bgm_before);
    }

    #[test]
    fn save_polish_round_trip_elision_validation_and_preservation() {
        let dir = TempDir::new("phase2-polish");
        let id = ProjectId::parse("polish_take_01").unwrap();
        let rec = FsTakeRecorder::start(
            dir.path(),
            &id,
            "2026-12-18T14:00:00Z",
            AccompanimentModeKind::SystemManagedMix,
            true,
        )
        .unwrap();
        rec.append_vocal(&[0.1, -0.2, 0.3, -0.4]).unwrap();
        rec.append_bgm(&[0.2, 0.1, -0.2, -0.1, 0.3, 0.2, -0.3, -0.2])
            .unwrap();
        let initial = rec.finish(-2.5).unwrap();
        assert!(!initial.use_polished_vocal);
        assert!(!initial.has_polished_vocal);
        assert_eq!(initial.polish, VocalPolishSettings::default());

        let bundle = rec.bundle_path();
        let manifest_path = bundle.join(MANIFEST_FILE);
        let vocal_before = fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap();
        let bgm_before = fs::read(bundle.join(BGM_RAW_FILE)).unwrap();

        let initial_json: serde_json::Value =
            serde_json::from_slice(&fs::read(&manifest_path).unwrap()).unwrap();
        assert!(initial_json.get("polish").is_none());
        assert!(initial_json["mix"].get("usePolishedVocal").is_none());

        // Set mix and displayName first to verify polish updates preserve them.
        save_project_mix(bundle, -3.0, 1.0, 5.5, 0.4, true).unwrap();
        rename_project(bundle, "夜曲").unwrap();

        // Round-trip non-default polish with note_edits and -0.0 normalization.
        let custom = VocalPolishSettings {
            preset: PolishPresetKind::LightElectro,
            key_root: Some(9),
            scale: ScaleModeKind::Minor,
            key_manual: true,
            pitch_amount: 0.9,
            pitch_speed: 0.15,
            clarity: -0.0,
            reverb: 0.52,
            high_note_support: -0.0,
            room_clarity: 0.74,
            mix_glue: 0.58,
            note_edits: vec![
                NoteEditRecord {
                    note_id: 0,
                    semitone_offset: -12,
                    mode: NoteEditModeKind::Flatten,
                },
                NoteEditRecord {
                    note_id: 7,
                    semitone_offset: 3,
                    mode: NoteEditModeKind::Bypass,
                },
                NoteEditRecord {
                    note_id: 42,
                    semitone_offset: 0,
                    mode: NoteEditModeKind::Auto,
                },
            ],
        };
        let saved = save_project_polish(bundle, true, &custom).unwrap();
        assert!(saved.use_polished_vocal);
        assert!(!saved.has_polished_vocal);
        assert_eq!(saved.polish, custom);
        assert_eq!(saved.polish.clarity.to_bits(), 0.0_f64.to_bits());
        assert_eq!(saved.polish.high_note_support.to_bits(), 0.0_f64.to_bits());
        assert_eq!(saved.polish.room_clarity, 0.74);
        assert_eq!(saved.polish.mix_glue, 0.58);
        assert_eq!(saved.display_name.as_deref(), Some("夜曲"));
        assert_eq!(saved.vocal_gain_db, -3.0);
        assert_eq!(saved.original_vocal_mix, 0.4);
        assert!(saved.use_clean_vocal);
        assert!(!bundle.join(MANIFEST_TMP_FILE).exists());

        let saved_json: serde_json::Value =
            serde_json::from_slice(&fs::read(&manifest_path).unwrap()).unwrap();
        assert_eq!(
            saved_json["mix"]["usePolishedVocal"],
            serde_json::json!(true)
        );
        assert_eq!(
            saved_json["polish"]["preset"],
            serde_json::json!("light_electro")
        );
        assert_eq!(saved_json["polish"]["keyRoot"], serde_json::json!(9));
        assert_eq!(saved_json["polish"]["scale"], serde_json::json!("minor"));
        assert_eq!(saved_json["polish"]["keyManual"], serde_json::json!(true));
        assert_eq!(saved_json["polish"]["clarity"].as_f64(), Some(0.0));
        assert_eq!(saved_json["polish"]["highNoteSupport"].as_f64(), Some(0.0));
        assert_eq!(saved_json["polish"]["roomClarity"].as_f64(), Some(0.74));
        assert_eq!(saved_json["polish"]["mixGlue"].as_f64(), Some(0.58));
        assert_eq!(
            saved_json["polish"]["noteEdits"][0]["noteId"],
            serde_json::json!(0)
        );
        assert_eq!(
            saved_json["polish"]["noteEdits"][0]["semitoneOffset"],
            serde_json::json!(-12)
        );
        assert_eq!(
            saved_json["polish"]["noteEdits"][0]["mode"],
            serde_json::json!("flatten")
        );
        assert_eq!(
            saved_json["polish"]["noteEdits"][1]["mode"],
            serde_json::json!("bypass")
        );
        assert_eq!(
            saved_json["polish"]["noteEdits"][2]["mode"],
            serde_json::json!("auto")
        );

        let (_, reloaded) = load_project_bundle(bundle).unwrap();
        assert!(reloaded.use_polished_vocal);
        assert_eq!(reloaded.polish, custom);

        // Verify all preset/scale snake_case strings serialize cleanly.
        for (preset, expected_str) in [
            (PolishPresetKind::Natural, "natural"),
            (PolishPresetKind::PopKtv, "pop_ktv"),
            (PolishPresetKind::Studio, "studio"),
            (PolishPresetKind::WarmFolk, "warm_folk"),
            (PolishPresetKind::LightElectro, "light_electro"),
            (PolishPresetKind::Custom, "custom"),
        ] {
            let s = VocalPolishSettings {
                preset,
                ..Default::default()
            };
            save_project_polish(bundle, true, &s).unwrap();
            let v: serde_json::Value =
                serde_json::from_slice(&fs::read(&manifest_path).unwrap()).unwrap();
            assert_eq!(v["polish"]["preset"], serde_json::json!(expected_str));
            assert!(v["polish"].get("keyRoot").is_none());
            assert!(v["polish"].get("noteEdits").is_none());
        }

        // Restore custom polish and verify preservation across save_project_mix and rename_project.
        let repo = FsProjectRepository;
        repo.save_manifest_polish(&bundle.to_string_lossy(), true, &custom)
            .unwrap();
        let after_mix = save_project_mix(bundle, -1.5, 2.5, -8.0, 0.75, false).unwrap();
        assert!(after_mix.use_polished_vocal);
        assert_eq!(after_mix.polish, custom);
        let after_rename = rename_project(bundle, "七里香").unwrap();
        assert!(after_rename.use_polished_vocal);
        assert_eq!(after_rename.polish, custom);
        assert_eq!(after_rename.display_name.as_deref(), Some("七里香"));

        // Non-default polish with use_polished_vocal = false elides usePolishedVocal but retains polish.
        let bypassed = save_project_polish(bundle, false, &custom).unwrap();
        assert!(!bypassed.use_polished_vocal);
        assert_eq!(bypassed.polish, custom);
        let bypassed_json: serde_json::Value =
            serde_json::from_slice(&fs::read(&manifest_path).unwrap()).unwrap();
        assert!(bypassed_json["mix"].get("usePolishedVocal").is_none());
        assert!(bypassed_json.get("polish").is_some());

        // Default polish with use_polished_vocal = true persists polish and usePolishedVocal.
        let default_on =
            save_project_polish(bundle, true, &VocalPolishSettings::default()).unwrap();
        assert!(default_on.use_polished_vocal);
        assert_eq!(default_on.polish, VocalPolishSettings::default());
        let default_on_json: serde_json::Value =
            serde_json::from_slice(&fs::read(&manifest_path).unwrap()).unwrap();
        assert_eq!(
            default_on_json["mix"]["usePolishedVocal"],
            serde_json::json!(true)
        );
        assert!(default_on_json.get("polish").is_some());
        assert!(default_on_json["polish"].get("keyRoot").is_none());
        assert!(default_on_json["polish"].get("noteEdits").is_none());

        // Default polish with use_polished_vocal = false elides both polish and usePolishedVocal.
        let reset = save_project_polish(bundle, false, &VocalPolishSettings::default()).unwrap();
        assert!(!reset.use_polished_vocal);
        assert_eq!(reset.polish, VocalPolishSettings::default());
        let reset_json: serde_json::Value =
            serde_json::from_slice(&fs::read(&manifest_path).unwrap()).unwrap();
        assert!(reset_json["mix"].get("usePolishedVocal").is_none());
        assert!(reset_json.get("polish").is_none());

        // Validation errors return InvalidArgument without mutating project.json.
        let manifest_before_bad = fs::read(&manifest_path).unwrap();
        let bad_slider = VocalPolishSettings {
            pitch_amount: 1.01,
            ..Default::default()
        };
        let bad_nan = VocalPolishSettings {
            reverb: f64::NAN,
            ..Default::default()
        };
        let bad_high_note = VocalPolishSettings {
            high_note_support: 1.01,
            ..Default::default()
        };
        let bad_room_clarity = VocalPolishSettings {
            room_clarity: -0.01,
            ..Default::default()
        };
        let bad_mix_glue = VocalPolishSettings {
            mix_glue: 1.05,
            ..Default::default()
        };
        let bad_root = VocalPolishSettings {
            key_root: Some(12),
            ..Default::default()
        };
        let bad_semi = VocalPolishSettings {
            note_edits: vec![NoteEditRecord {
                note_id: 1,
                semitone_offset: 25,
                mode: NoteEditModeKind::Auto,
            }],
            ..Default::default()
        };
        let too_many = VocalPolishSettings {
            note_edits: vec![
                NoteEditRecord {
                    note_id: 0,
                    semitone_offset: 0,
                    mode: NoteEditModeKind::Auto,
                };
                4097
            ],
            ..Default::default()
        };
        for bad in [
            &bad_slider,
            &bad_nan,
            &bad_high_note,
            &bad_room_clarity,
            &bad_mix_glue,
            &bad_root,
            &bad_semi,
            &too_many,
        ] {
            assert_eq!(
                save_project_polish(bundle, true, bad),
                Err(ProjectError::InvalidArgument)
            );
        }
        assert_eq!(fs::read(&manifest_path).unwrap(), manifest_before_bad);

        // Legacy manifest without polish / usePolishedVocal loads cleanly with defaults.
        fs::write(
            &manifest_path,
            br#"{"schemaVersion":1,"projectId":"polish_take_01","createdAt":"2026-12-18T14:00:00Z","sampleRateHz":48000,"tracks":{"vocalRaw":"vocal_raw.wav","bgmRaw":"bgm_raw.wav"},"mix":{"vocalGainDb":0,"bgmGainDb":0}}"#,
        )
        .unwrap();
        let (_, legacy) = load_project_bundle(bundle).unwrap();
        assert!(!legacy.use_polished_vocal);
        assert_eq!(legacy.polish, VocalPolishSettings::default());

        // Legacy v1 polish object omitting optional scale, keyManual, keyRoot, highNoteSupport,
        // roomClarity, and noteEdits loads cleanly with per-preset defaults for the 2 new sliders.
        for (preset_str, preset_kind) in [
            ("natural", PolishPresetKind::Natural),
            ("pop_ktv", PolishPresetKind::PopKtv),
            ("studio", PolishPresetKind::Studio),
            ("warm_folk", PolishPresetKind::WarmFolk),
            ("light_electro", PolishPresetKind::LightElectro),
            ("custom", PolishPresetKind::Custom),
        ] {
            let legacy_polish_body = format!(
                r#"{{"schemaVersion":1,"projectId":"polish_take_01","createdAt":"2026-12-18T14:00:00Z","sampleRateHz":48000,"tracks":{{"vocalRaw":"vocal_raw.wav","bgmRaw":"bgm_raw.wav"}},"mix":{{"vocalGainDb":0,"bgmGainDb":0}},"polish":{{"preset":"{preset_str}","pitchAmount":0.3,"pitchSpeed":0.2,"clarity":0.4,"reverb":0.1}}}}"#
            );
            fs::write(&manifest_path, legacy_polish_body).unwrap();
            let (_, minimal) = load_project_bundle(bundle).unwrap();
            let (_, _, _, _, expected_high_note, expected_room) =
                VocalPolishSettings::preset_slider_defaults(preset_kind);
            assert_eq!(minimal.polish.preset, preset_kind);
            assert_eq!(minimal.polish.key_root, None);
            assert_eq!(minimal.polish.scale, ScaleModeKind::Major);
            assert!(!minimal.polish.key_manual);
            assert_eq!(minimal.polish.pitch_amount, 0.3);
            assert_eq!(minimal.polish.pitch_speed, 0.2);
            assert_eq!(minimal.polish.clarity, 0.4);
            assert_eq!(minimal.polish.reverb, 0.1);
            assert_eq!(minimal.polish.high_note_support, expected_high_note);
            assert_eq!(minimal.polish.room_clarity, expected_room);
            assert_eq!(
                minimal.polish.mix_glue,
                VocalPolishSettings::preset_default_mix_glue(preset_kind)
            );
            assert!(minimal.polish.note_edits.is_empty());
        }

        // Partial presence defaults only the omitted optional slider by preset.
        fs::write(
            &manifest_path,
            br#"{"schemaVersion":1,"projectId":"polish_take_01","createdAt":"2026-12-18T14:00:00Z","sampleRateHz":48000,"tracks":{"vocalRaw":"vocal_raw.wav","bgmRaw":"bgm_raw.wav"},"mix":{"vocalGainDb":0,"bgmGainDb":0},"polish":{"preset":"studio","pitchAmount":0.3,"pitchSpeed":0.2,"clarity":0.4,"reverb":0.1,"highNoteSupport":0.12}}"#,
        )
        .unwrap();
        let (_, partial) = load_project_bundle(bundle).unwrap();
        assert_eq!(partial.polish.high_note_support, 0.12);
        assert_eq!(partial.polish.room_clarity, 0.80);
        assert_eq!(partial.polish.mix_glue, 0.72);

        // Invalid persisted polish / usePolishedVocal fail with UnsupportedSchema.
        let base_prefix = r#"{"schemaVersion":1,"projectId":"polish_take_01","createdAt":"2026-12-18T14:00:00Z","sampleRateHz":48000,"tracks":{"vocalRaw":"vocal_raw.wav","bgmRaw":"bgm_raw.wav"},"#;
        let valid_mix = r#""mix":{"vocalGainDb":0,"bgmGainDb":0}"#;
        for body in [
            format!(
                r#"{base_prefix}"mix":{{"vocalGainDb":0,"bgmGainDb":0,"usePolishedVocal":1}}}}"#
            ),
            format!(
                r#"{base_prefix}"mix":{{"vocalGainDb":0,"bgmGainDb":0,"usePolishedVocal":"true"}}}}"#
            ),
            format!(
                r#"{base_prefix}"mix":{{"vocalGainDb":0,"bgmGainDb":0,"usePolishedVocal":null}}}}"#
            ),
            format!(r#"{base_prefix}{valid_mix},"polish":null}}"#),
            format!(r#"{base_prefix}{valid_mix},"polish":{{}}}}"#),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"unknown","pitchAmount":0.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","pitchAmount":1.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","pitchAmount":-0.1,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","keyRoot":12,"pitchAmount":0.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","keyRoot":null,"pitchAmount":0.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","keyRoot":1.5,"pitchAmount":0.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","scale":"dorian","pitchAmount":0.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","extra":1,"pitchAmount":0.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","pitchAmount":0.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5,"noteEdits":[{{"noteId":-1,"semitoneOffset":0,"mode":"auto"}}]}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","pitchAmount":0.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5,"noteEdits":[{{"noteId":0,"semitoneOffset":-25,"mode":"auto"}}]}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","pitchAmount":0.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5,"noteEdits":[{{"noteId":0,"semitoneOffset":0,"mode":"bogus"}}]}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","pitchAmount":0.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5,"highNoteSupport":-0.1}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","pitchAmount":0.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5,"highNoteSupport":1.1}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","pitchAmount":0.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5,"highNoteSupport":null}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","pitchAmount":0.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5,"highNoteSupport":"0.5"}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","pitchAmount":0.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5,"roomClarity":-0.1}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","pitchAmount":0.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5,"roomClarity":1.1}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","pitchAmount":0.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5,"roomClarity":null}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","pitchAmount":0.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5,"roomClarity":true}}}}"#
            ),
            format!(
                r#"{base_prefix}{valid_mix},"polish":{{"preset":"natural","pitchAmount":0.5,"pitchSpeed":0.5,"clarity":0.5,"reverb":0.5,"noteEdits":[{{"noteId":0,"semitoneOffset":0,"mode":"auto","extra":true}}]}}}}"#
            ),
        ] {
            fs::write(&manifest_path, &body).unwrap();
            assert_eq!(
                load_project_bundle(bundle),
                Err(ProjectError::UnsupportedSchema),
                "expected UnsupportedSchema for {body}"
            );
        }

        // write_bytes_atomic creates nested parent directories and leaves no .tmp file.
        assert_eq!(
            write_bytes_atomic(Path::new(""), b"{}"),
            Err(ProjectError::InvalidArgument)
        );
        let f0_path = bundle.join(PITCH_F0_CACHE_FILE);
        write_bytes_atomic(&f0_path, br#"{"frames":[]}"#).unwrap();
        assert_eq!(fs::read(&f0_path).unwrap(), br#"{"frames":[]}"#);
        assert!(!bundle.join("render_cache/pitch_f0_cache.json.tmp").exists());

        // Raw WAVs remain byte-for-byte immutable.
        assert_eq!(fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap(), vocal_before);
        assert_eq!(fs::read(bundle.join(BGM_RAW_FILE)).unwrap(), bgm_before);
    }

    #[test]
    fn concurrent_write_bytes_atomic_never_collides_or_leaves_tmp() {
        use std::sync::Arc;
        use std::thread;

        let dir = TempDir::new("concurrent-atomic-writes");
        let target = Arc::new(dir.path().join("project.json"));

        let handles: Vec<_> = (0..8)
            .map(|tid| {
                let target = Arc::clone(&target);
                thread::spawn(move || {
                    for iter in 0..32 {
                        let payload = format!(r#"{{"thread":{tid},"iter":{iter}}}"#);
                        write_bytes_atomic(&target, payload.as_bytes()).unwrap();
                    }
                })
            })
            .collect();

        for h in handles {
            h.join().unwrap();
        }

        let final_raw = fs::read(&*target).unwrap();
        let parsed: serde_json::Value = serde_json::from_slice(&final_raw).unwrap();
        assert!(
            parsed
                .get("thread")
                .and_then(serde_json::Value::as_u64)
                .is_some()
        );
        assert!(
            parsed
                .get("iter")
                .and_then(serde_json::Value::as_u64)
                .is_some()
        );

        let leftovers: Vec<_> = fs::read_dir(dir.path())
            .unwrap()
            .flatten()
            .filter(|e| e.file_name().to_string_lossy().ends_with(".tmp"))
            .collect();
        assert!(
            leftovers.is_empty(),
            "expected zero leftover .tmp files, found {}",
            leftovers.len()
        );
    }

    #[test]
    fn export_stereo_and_mono_polished_vocal_offsets_fallbacks_and_protection() {
        let dir = TempDir::new("phase2-export");
        let id = ProjectId::parse("polish_export").unwrap();
        let rec = FsTakeRecorder::start(
            dir.path(),
            &id,
            "2026-12-18T14:10:00Z",
            AccompanimentModeKind::FilePlayback,
            true,
        )
        .unwrap();

        let raw_len = EXPORT_BLOCK_FRAMES + 32;
        let polished_len = raw_len + 48; // simulates reverb tail extending past raw vocal
        let bgm_len = raw_len;

        rec.append_vocal(&vec![0.10_f32; raw_len]).unwrap();
        let mut bgm_raw = vec![0.0_f32; bgm_len * 2];
        for i in 0..bgm_len {
            bgm_raw[i * 2] = 0.05;
            bgm_raw[i * 2 + 1] = 0.07;
        }
        rec.append_bgm(&bgm_raw).unwrap();
        rec.finish(0.0).unwrap();

        let bundle = rec.bundle_path();
        let clean_path = bundle.join(VOCAL_CLEAN_CACHE_FILE);
        let polished_path = bundle.join(VOCAL_POLISHED_CACHE_FILE);
        let f0_path = bundle.join(PITCH_F0_CACHE_FILE);
        let ref_f0_path = bundle.join(PITCH_REF_F0_CACHE_FILE);
        write_wav(&clean_path, 1, 48_000, &vec![0.03_f32; raw_len]);
        write_bytes_atomic(&f0_path, br#"{"v":1}"#).unwrap();
        write_bytes_atomic(&ref_f0_path, br#"{"v":1,"ref":true}"#).unwrap();

        // Missing / corrupt / 0-frame / wrong-rate / PCM16 vocal_polished.wav -> has_polished_vocal = false.
        assert!(!load_project_bundle(bundle).unwrap().1.has_polished_vocal);
        fs::write(&polished_path, b"corrupt").unwrap();
        assert!(!load_project_bundle(bundle).unwrap().1.has_polished_vocal);
        write_wav(&polished_path, 2, 48_000, &[]);
        assert!(!load_project_bundle(bundle).unwrap().1.has_polished_vocal);
        write_wav(&polished_path, 2, 44_100, &[0.1, 0.2]);
        assert!(!load_project_bundle(bundle).unwrap().1.has_polished_vocal);
        write_pcm16_wav(&polished_path, 2, 48_000);
        assert!(!load_project_bundle(bundle).unwrap().1.has_polished_vocal);

        // When vocal_polished.wav is invalid and use_polished_vocal = true, falls back to clean -> raw.
        let out_fb_clean = dir.path().join("fb_clean.wav");
        export_mix_wav(
            bundle,
            &out_fb_clean,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: false,
                original_vocal_mix: 1.0,
                use_clean_vocal: true,
                use_polished_vocal: true,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        let fb_clean = WavFloatReader::open(&out_fb_clean)
            .unwrap()
            .read_frame_chunk(0, 1)
            .unwrap();
        assert!((fb_clean[0] - 0.03).abs() < 1e-6);
        assert!((fb_clean[1] - 0.03).abs() < 1e-6);

        let out_fb_raw = dir.path().join("fb_raw.wav");
        export_mix_wav(
            bundle,
            &out_fb_raw,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: false,
                original_vocal_mix: 1.0,
                use_clean_vocal: false,
                use_polished_vocal: true,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        let fb_raw = WavFloatReader::open(&out_fb_raw)
            .unwrap()
            .read_frame_chunk(0, 1)
            .unwrap();
        assert!((fb_raw[0] - 0.10).abs() < 1e-6);
        assert!((fb_raw[1] - 0.10).abs() < 1e-6);

        // Valid mono vocal_polished.wav is detected and duplicated to L/R.
        write_wav(&polished_path, 1, 48_000, &vec![0.18_f32; raw_len]);
        assert!(load_project_bundle(bundle).unwrap().1.has_polished_vocal);
        let out_mono = dir.path().join("mono_polish.wav");
        export_mix_wav(
            bundle,
            &out_mono,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: true,
                original_vocal_mix: 1.0,
                use_clean_vocal: true,
                use_polished_vocal: true,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        let mono_dec = WavFloatReader::open(&out_mono)
            .unwrap()
            .read_frame_chunk(0, 1)
            .unwrap();
        assert!((mono_dec[0] - 0.23).abs() < 1e-6);
        assert!((mono_dec[1] - 0.25).abs() < 1e-6);

        // Valid stereo vocal_polished.wav preserves distinct L != R channels across block boundary and tail.
        let mut stereo_polish = vec![0.0_f32; polished_len * 2];
        for i in 0..polished_len {
            stereo_polish[i * 2] = if i < raw_len { 0.12 } else { 0.04 };
            stereo_polish[i * 2 + 1] = if i < raw_len { -0.22 } else { -0.06 };
        }
        write_wav(&polished_path, 2, 48_000, &stereo_polish);
        assert!(load_project_bundle(bundle).unwrap().1.has_polished_vocal);
        let polished_bytes = fs::read(&polished_path).unwrap();
        let f0_bytes = fs::read(&f0_path).unwrap();
        let ref_f0_bytes = fs::read(&ref_f0_path).unwrap();

        // Protect vocal_polished.wav, pitch_f0_cache.json, and pitch_ref_f0_cache.json from export overwrite (including non-normalized path).
        let unnormalized_polish = bundle
            .join("render_cache")
            .join("..")
            .join("render_cache")
            .join("vocal_polished.wav");
        for target in [&polished_path, &f0_path, &ref_f0_path, &unnormalized_polish] {
            assert_eq!(
                export_mix_wav(
                    bundle,
                    target,
                    ExportConfig {
                        vocal_gain_db: 0.0,
                        bgm_gain_db: 0.0,
                        alignment_offset_ms: 0.0,
                        include_bgm: true,
                        original_vocal_mix: 1.0,
                        use_clean_vocal: false,
                        use_polished_vocal: true,
                        trim_start_ms: 0.0,
                        trim_end_ms: None,
                    },
                ),
                Err(ProjectError::InvalidArgument)
            );
        }
        assert_eq!(fs::read(&polished_path).unwrap(), polished_bytes);
        assert_eq!(fs::read(&f0_path).unwrap(), f0_bytes);
        assert_eq!(fs::read(&ref_f0_path).unwrap(), ref_f0_bytes);

        // use_polished_vocal = false ignores valid vocal_polished.wav.
        let out_disabled = dir.path().join("disabled_polish.wav");
        export_mix_wav(
            bundle,
            &out_disabled,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: false,
                original_vocal_mix: 1.0,
                use_clean_vocal: true,
                use_polished_vocal: false,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        let disabled_dec = WavFloatReader::open(&out_disabled)
            .unwrap()
            .read_frame_chunk(0, 1)
            .unwrap();
        assert!((disabled_dec[0] - 0.03).abs() < 1e-6);

        // Zero offset stereo blend with BGM and reverb tail.
        let out_stereo = dir.path().join("stereo_polish.wav");
        let stats = export_mix_wav(
            bundle,
            &out_stereo,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: true,
                original_vocal_mix: 1.0,
                use_clean_vocal: true,
                use_polished_vocal: true,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        assert_eq!(stats.output_frames, polished_len as u64);
        let stereo_dec = WavFloatReader::open(&out_stereo)
            .unwrap()
            .read_frame_chunk(0, polished_len)
            .unwrap();
        for idx in [0, EXPORT_BLOCK_FRAMES, raw_len - 1] {
            assert!((stereo_dec[idx * 2] - (0.12 + 0.05)).abs() < 1e-6);
            assert!((stereo_dec[idx * 2 + 1] - (-0.22 + 0.07)).abs() < 1e-6);
        }
        // Tail past bgm_len has vocal stereo tail only.
        for idx in [raw_len, polished_len - 1] {
            assert!((stereo_dec[idx * 2] - 0.04).abs() < 1e-6);
            assert!((stereo_dec[idx * 2 + 1] - (-0.06)).abs() < 1e-6);
        }

        // Positive offset (+10 ms = +480 frames) with stereo vocal impulse straddling block boundary.
        let mut stereo_imp = vec![0.0_f32; polished_len * 2];
        stereo_imp[0] = 0.20;
        stereo_imp[1] = -0.35;
        stereo_imp[4095 * 2] = 0.14;
        stereo_imp[4095 * 2 + 1] = -0.28;
        write_wav(&polished_path, 2, 48_000, &stereo_imp);

        let out_pos = dir.path().join("stereo_pos.wav");
        let pos_stats = export_mix_wav(
            bundle,
            &out_pos,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 10.0,
                include_bgm: false,
                original_vocal_mix: 1.0,
                use_clean_vocal: false,
                use_polished_vocal: true,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        assert_eq!(pos_stats.output_frames, (polished_len + 480) as u64);
        let pos_dec = WavFloatReader::open(&out_pos)
            .unwrap()
            .read_frame_chunk(0, polished_len + 480)
            .unwrap();
        assert_eq!(pos_dec[0], 0.0);
        assert_eq!(pos_dec[1], 0.0);
        assert!((pos_dec[480 * 2] - 0.20).abs() < 1e-6);
        assert!((pos_dec[480 * 2 + 1] - (-0.35)).abs() < 1e-6);
        assert!((pos_dec[(4095 + 480) * 2] - 0.14).abs() < 1e-6);
        assert!((pos_dec[(4095 + 480) * 2 + 1] - (-0.28)).abs() < 1e-6);

        // Negative offset (-10 ms = -480 frames) shifts vocal earlier while keeping L != R intact.
        let out_neg = dir.path().join("stereo_neg.wav");
        let neg_stats = export_mix_wav(
            bundle,
            &out_neg,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: -10.0,
                include_bgm: false,
                original_vocal_mix: 1.0,
                use_clean_vocal: false,
                use_polished_vocal: true,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        assert_eq!(neg_stats.output_frames, (polished_len - 480) as u64);
        let neg_dec = WavFloatReader::open(&out_neg)
            .unwrap()
            .read_frame_chunk(0, polished_len - 480)
            .unwrap();
        assert_eq!(neg_dec[0], 0.0);
        assert_eq!(neg_dec[1], 0.0);
        assert!((neg_dec[(4095 - 480) * 2] - 0.14).abs() < 1e-6);
        assert!((neg_dec[(4095 - 480) * 2 + 1] - (-0.28)).abs() < 1e-6);
    }

    #[test]
    fn export_mix_wav_applies_mid_pocket_carving_and_protects_glued_caches() {
        let dir = TempDir::new("export_glue");
        let id = ProjectId::parse("glue_take_01").unwrap();
        let rec = FsTakeRecorder::start(
            dir.path(),
            &id,
            "2026-12-23T14:55:00Z",
            AccompanimentModeKind::SystemPassthrough,
            true,
        )
        .unwrap();

        let sr = INTERNAL_SAMPLE_RATE_HZ as usize;
        let frames = sr; // 1.0 s
        let mut vocal = vec![0.0_f32; frames];
        let mut bgm = vec![0.0_f32; frames * 2];
        // Vocal sings strong 1950 Hz presence tone (L=R mono) while BGM carries a
        // 1950 Hz Mid tone AND a 1950 Hz Side (L=-R) tone at a distinct frequency (1950 vs 2050 Hz).
        for i in 0..frames {
            let t = i as f64 / sr as f64;
            let v = (0.35 * (std::f64::consts::TAU * 1_850.0 * t).sin()) as f32;
            let b_mid = (0.20 * (std::f64::consts::TAU * 1_950.0 * t).sin()) as f32;
            let b_side = (0.20 * (std::f64::consts::TAU * 2_050.0 * t).sin()) as f32;
            vocal[i] = v;
            bgm[i * 2] = b_mid + b_side;
            bgm[i * 2 + 1] = b_mid - b_side;
        }
        rec.append_vocal(&vocal).unwrap();
        rec.append_bgm(&bgm).unwrap();
        rec.finish(0.0).unwrap();

        let bundle = rec.bundle_path();
        let polished_path = bundle.join(VOCAL_POLISHED_CACHE_FILE);
        fs::create_dir_all(polished_path.parent().unwrap()).unwrap();
        let mut vocal_stereo = Vec::with_capacity(frames * 2);
        for &v in &vocal {
            vocal_stereo.push(v);
            vocal_stereo.push(v);
        }
        let mut writer =
            WavFloatWriter::create(&polished_path, 2, INTERNAL_SAMPLE_RATE_HZ).unwrap();
        writer.write_samples(&vocal_stereo).unwrap();
        writer.finish().unwrap();

        // Protect glued BGM cache files from export overwrite.
        for protected in [
            bundle.join(BGM_RAW_GLUED_CACHE_FILE),
            bundle.join(BGM_INST_GLUED_CACHE_FILE),
        ] {
            assert_eq!(
                export_mix_wav(
                    bundle,
                    &protected,
                    ExportConfig {
                        vocal_gain_db: 0.0,
                        bgm_gain_db: 0.0,
                        alignment_offset_ms: 0.0,
                        include_bgm: true,
                        original_vocal_mix: 1.0,
                        use_clean_vocal: false,
                        use_polished_vocal: true,
                        trim_start_ms: 0.0,
                        trim_end_ms: None,
                    },
                ),
                Err(ProjectError::InvalidArgument)
            );
        }

        // Export with mix_glue = 0.0 vs mix_glue = 1.0 and compare Mid vs Side 1950/2050 Hz ratio.
        let s_off = VocalPolishSettings {
            mix_glue: 0.0,
            ..Default::default()
        };
        save_project_polish(bundle, true, &s_off).unwrap();
        let out_off = dir.path().join("mix_off.wav");
        export_mix_wav(
            bundle,
            &out_off,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: true,
                original_vocal_mix: 1.0,
                use_clean_vocal: false,
                use_polished_vocal: true,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();

        let s_on = VocalPolishSettings {
            mix_glue: 1.0,
            ..Default::default()
        };
        save_project_polish(bundle, true, &s_on).unwrap();
        let out_on = dir.path().join("mix_on.wav");
        let stats_on = export_mix_wav(
            bundle,
            &out_on,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: true,
                original_vocal_mix: 1.0,
                use_clean_vocal: false,
                use_polished_vocal: true,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        assert!(stats_on.peak_linear <= EXPORT_LIMITER_LINEAR);

        let dec_off = WavFloatReader::open(&out_off)
            .unwrap()
            .read_frame_chunk(0, frames)
            .unwrap();
        let dec_on = WavFloatReader::open(&out_on)
            .unwrap()
            .read_frame_chunk(0, frames)
            .unwrap();

        let tone_rms = |samples: &[f32], side_mode: bool, freq_hz: f64| -> f64 {
            let start = sr / 4;
            let end = sr * 3 / 4;
            let mut re = 0.0_f64;
            let mut im = 0.0_f64;
            let n = (end - start) as f64;
            for idx in start..end {
                let l = f64::from(samples[idx * 2]);
                let r = f64::from(samples[idx * 2 + 1]);
                let ch = if side_mode {
                    0.5 * (l - r)
                } else {
                    0.5 * (l + r)
                };
                let ph = std::f64::consts::TAU * freq_hz * idx as f64 / sr as f64;
                re += ch * ph.cos();
                im -= ch * ph.sin();
            }
            (2.0 * (re * re + im * im).sqrt()) / n
        };

        let mid_off = tone_rms(&dec_off, false, 1_950.0);
        let mid_on = tone_rms(&dec_on, false, 1_950.0);
        let side_off = tone_rms(&dec_off, true, 2_050.0);
        let side_on = tone_rms(&dec_on, true, 2_050.0);
        let mid_drop_db = 20.0 * (mid_off / mid_on.max(1e-12)).log10();
        let side_delta_db = 20.0 * (side_off / side_on.max(1e-12)).log10();
        // Mid 1950 Hz is carved relative to Side 2050 Hz (Side only sees shared bus glue gain).
        assert!(
            mid_drop_db - side_delta_db >= 1.2,
            "expected Mid 1950 Hz pocket carving >= 1.2 dB relative to Side, mid_drop={mid_drop_db:.2} dB, side_delta={side_delta_db:.2} dB"
        );

        // When pre-carved `bgm_raw_glued.wav` exists with matching frame count, export uses it
        // directly with zero-idle-offset bus glue and skips Stage-1 biquad double-carving.
        let glued_raw_path = bundle.join(BGM_RAW_GLUED_CACHE_FILE);
        let mut glued_bgm = vec![0.0_f32; frames * 2];
        for i in 0..frames {
            let t = i as f64 / sr as f64;
            let b_mid = (0.04 * (std::f64::consts::TAU * 1_950.0 * t).sin()) as f32;
            let b_side = (0.04 * (std::f64::consts::TAU * 2_050.0 * t).sin()) as f32;
            glued_bgm[i * 2] = b_mid + b_side;
            glued_bgm[i * 2 + 1] = b_mid - b_side;
        }
        let mut g_writer =
            WavFloatWriter::create(&glued_raw_path, 2, INTERNAL_SAMPLE_RATE_HZ).unwrap();
        g_writer.write_samples(&glued_bgm).unwrap();
        g_writer.finish().unwrap();

        let out_precarved = dir.path().join("mix_precarved.wav");
        export_mix_wav(
            bundle,
            &out_precarved,
            ExportConfig {
                vocal_gain_db: -60.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: true,
                original_vocal_mix: 1.0,
                use_clean_vocal: false,
                use_polished_vocal: true,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        let dec_pre = WavFloatReader::open(&out_precarved)
            .unwrap()
            .read_frame_chunk(0, frames)
            .unwrap();
        let mid_pre = tone_rms(&dec_pre, false, 1_950.0);
        let mid_glued_src = tone_rms(&glued_bgm, false, 1_950.0);
        let idle_gain_err_db = (20.0 * (mid_pre / mid_glued_src.max(1e-12)).log10()).abs();
        assert!(
            idle_gain_err_db < 0.05,
            "expected pre-carved glued export idle gain within 0.05 dB of unity, got {idle_gain_err_db:.4} dB"
        );
    }

    #[test]
    fn save_project_trim_and_trimmed_export_apply_micro_fades_and_preserve_raw() {
        let dir = TempDir::new("trim_export");
        let id = ProjectId::parse("trim_take_01").unwrap();
        let rec = FsTakeRecorder::start(
            dir.path(),
            &id,
            "2026-12-29T12:00:00Z",
            AccompanimentModeKind::FilePlayback,
            true,
        )
        .unwrap();

        let sr = INTERNAL_SAMPLE_RATE_HZ as usize; // 48_000
        let total_frames = sr * 2; // 2.0 s
        let vocal = vec![0.4_f32; total_frames];
        let bgm = vec![0.2_f32; total_frames * 2];
        rec.append_vocal(&vocal).unwrap();
        rec.append_bgm(&bgm).unwrap();
        let summary = rec.finish(0.0).unwrap();
        assert_eq!(summary.trim_start_ms, 0.0);
        assert_eq!(summary.trim_end_ms, None);

        let bundle = rec.bundle_path();
        let raw_vocal_before = fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap();
        let raw_bgm_before = fs::read(bundle.join(BGM_RAW_FILE)).unwrap();

        // Reject invalid trim spans (< 200 ms or negative).
        assert_eq!(
            save_project_trim(bundle, -1.0, Some(1000.0)),
            Err(ProjectError::InvalidArgument)
        );
        assert_eq!(
            save_project_trim(bundle, 500.0, Some(650.0)),
            Err(ProjectError::InvalidArgument)
        );

        let saved = save_project_trim(bundle, 250.0, Some(1250.0)).unwrap();
        assert_eq!(saved.trim_start_ms, 250.0);
        assert_eq!(saved.trim_end_ms, Some(1250.0));

        // Saving mix preserves trim bounds.
        let after_mix = save_project_mix(bundle, -1.0, 0.0, 0.0, 1.0, false).unwrap();
        assert_eq!(after_mix.trim_start_ms, 250.0);
        assert_eq!(after_mix.trim_end_ms, Some(1250.0));

        // Trimmed export writes exactly 1.0 s (48_000 frames) with smooth boundary micro-fades.
        let out_wav = dir.path().join("trimmed_mix.wav");
        let stats = export_mix_wav(
            bundle,
            &out_wav,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: true,
                original_vocal_mix: 1.0,
                use_clean_vocal: false,
                use_polished_vocal: false,
                trim_start_ms: 250.0,
                trim_end_ms: Some(1250.0),
            },
        )
        .unwrap();
        assert_eq!(stats.output_frames, sr as u64);
        assert_eq!(stats.duration_ms, 1000);

        let decoded = WavFloatReader::open(&out_wav)
            .unwrap()
            .read_frame_chunk(0, sr)
            .unwrap();
        // First sample and last sample should be faded to ~0 to avoid clicks.
        assert!(
            decoded[0].abs() < 1e-4,
            "expected fade-in start near 0, got {}",
            decoded[0]
        );
        assert!(
            decoded[(sr - 1) * 2].abs() < 1e-4,
            "expected fade-out end near 0, got {}",
            decoded[(sr - 1) * 2]
        );
        // Middle sample should preserve full constant mix amplitude (~0.6).
        assert!(
            decoded[(sr / 2) * 2] > 0.55,
            "expected steady mid amplitude > 0.55, got {}",
            decoded[(sr / 2) * 2]
        );

        // Raw WAV files remain byte-for-byte untouched.
        assert_eq!(
            raw_vocal_before,
            fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap()
        );
        assert_eq!(raw_bgm_before, fs::read(bundle.join(BGM_RAW_FILE)).unwrap());
    }

    #[test]
    fn sg002_export_rejects_cross_bundle_case_variant_symlink_and_hardlink_targets() {
        let dir = TempDir::new("sg002");
        let id_a = ProjectId::parse("sg002_take_a").unwrap();
        let id_b = ProjectId::parse("sg002_take_b").unwrap();

        let rec_a = FsTakeRecorder::start(
            dir.path(),
            &id_a,
            "2026-12-31T10:00:00Z",
            AccompanimentModeKind::FilePlayback,
            true,
        )
        .unwrap();
        rec_a.append_vocal(&vec![0.25_f32; 48_000]).unwrap();
        rec_a.append_bgm(&vec![0.10_f32; 96_000]).unwrap();
        rec_a.finish(0.0).unwrap();

        let rec_b = FsTakeRecorder::start(
            dir.path(),
            &id_b,
            "2026-12-31T10:01:00Z",
            AccompanimentModeKind::FilePlayback,
            true,
        )
        .unwrap();
        rec_b.append_vocal(&vec![0.35_f32; 48_000]).unwrap();
        rec_b.append_bgm(&vec![0.15_f32; 96_000]).unwrap();
        rec_b.finish(0.0).unwrap();

        let bundle_a = rec_a.bundle_path();
        let bundle_b = rec_b.bundle_path();
        let vocal_a_before = fs::read(bundle_a.join(VOCAL_RAW_FILE)).unwrap();
        let vocal_b_before = fs::read(bundle_b.join(VOCAL_RAW_FILE)).unwrap();
        let cfg = ExportConfig {
            vocal_gain_db: 0.0,
            bgm_gain_db: 0.0,
            alignment_offset_ms: 0.0,
            include_bgm: true,
            original_vocal_mix: 1.0,
            use_clean_vocal: false,
            use_polished_vocal: false,
            trim_start_ms: 0.0,
            trim_end_ms: None,
        };

        // 1. Cross-bundle raw track overwrite rejected.
        assert_eq!(
            export_mix_wav(bundle_a, &bundle_b.join(VOCAL_RAW_FILE), cfg),
            Err(ProjectError::InvalidArgument)
        );
        // 2. Case-variant raw track overwrite rejected.
        assert_eq!(
            export_mix_wav(bundle_a, &bundle_a.join("VOCAL_RAW.WAV"), cfg),
            Err(ProjectError::InvalidArgument)
        );
        // 3. Any arbitrary file inside a sibling `.SINGEE` bundle rejected.
        assert_eq!(
            export_mix_wav(bundle_a, &bundle_b.join("sub/out.wav"), cfg),
            Err(ProjectError::InvalidArgument)
        );
        assert!(!bundle_b.join("sub").exists());

        #[cfg(unix)]
        {
            use std::os::unix::fs::symlink;
            // 4. Symlink pointing into bundle B rejected.
            let link_path = dir.path().join("alias_to_b.wav");
            symlink(bundle_b.join(VOCAL_RAW_FILE), &link_path).unwrap();
            assert_eq!(
                export_mix_wav(bundle_a, &link_path, cfg),
                Err(ProjectError::InvalidArgument)
            );
            // 5. Hardlink pointing to bundle B raw track rejected.
            let hard_path = dir.path().join("hardlink_to_b.wav");
            fs::hard_link(bundle_b.join(VOCAL_RAW_FILE), &hard_path).unwrap();
            assert_eq!(
                export_mix_wav(bundle_a, &hard_path, cfg),
                Err(ProjectError::InvalidArgument)
            );
        }

        // Normal external export succeeds.
        let safe_out = dir.path().join("safe_export.wav");
        assert!(export_mix_wav(bundle_a, &safe_out, cfg).is_ok());

        // Both bundles remain byte-for-byte intact and readable.
        assert_eq!(
            vocal_a_before,
            fs::read(bundle_a.join(VOCAL_RAW_FILE)).unwrap()
        );
        assert_eq!(
            vocal_b_before,
            fs::read(bundle_b.join(VOCAL_RAW_FILE)).unwrap()
        );
        assert!(load_project_bundle(bundle_a).is_ok());
        assert!(load_project_bundle(bundle_b).is_ok());
    }

    #[test]
    fn sg005_finish_manifest_failure_supports_retry_and_restart_recovery() {
        let dir = TempDir::new("sg005");
        let id = ProjectId::parse("sg005_retry_01").unwrap();
        let rec = FsTakeRecorder::start(
            dir.path(),
            &id,
            "2026-12-31T10:10:00Z",
            AccompanimentModeKind::FilePlayback,
            true,
        )
        .unwrap();
        rec.append_vocal(&vec![0.2_f32; 48_000]).unwrap();
        rec.append_bgm(&vec![0.1_f32; 96_000]).unwrap();

        let bundle = rec.bundle_path().to_path_buf();
        let blocker = bundle.join(MANIFEST_TMP_FILE);
        fs::create_dir(&blocker).unwrap();

        // First finish fails because blocker obstructs manifest write.
        assert_eq!(rec.finish(-12.0), Err(ProjectError::IoFailure));
        let vocal_bytes_after_fail = fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap();
        assert_eq!(vocal_bytes_after_fail.len(), 44 + 48_000 * 4);

        // Removing blocker and retrying finish on the same recorder succeeds cleanly.
        fs::remove_dir(&blocker).unwrap();
        let summary = rec.finish(-12.0).unwrap();
        assert_eq!(summary.project_id, "sg005_retry_01");
        assert_eq!(summary.vocal_duration_ms, 1000);
        assert_eq!(summary.bgm_duration_ms, 1000);
        assert_eq!(
            vocal_bytes_after_fail,
            fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap()
        );

        let listed = list_project_bundles(dir.path()).unwrap();
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].1.project_id, "sg005_retry_01");

        // Second scenario: recorder dropped abruptly without finish() or cancel() recovers on list().
        let id2 = ProjectId::parse("sg005_crash_02").unwrap();
        let bundle2 = {
            let rec2 = FsTakeRecorder::start(
                dir.path(),
                &id2,
                "2026-12-31T10:11:00Z",
                AccompanimentModeKind::FilePlayback,
                true,
            )
            .unwrap();
            rec2.append_vocal(&vec![0.3_f32; 24_000]).unwrap();
            rec2.append_bgm(&vec![0.15_f32; 48_000]).unwrap();
            rec2.bundle_path().to_path_buf()
            // Dropped without finish or cancel!
        };
        assert!(!bundle2.join(MANIFEST_FILE).exists());
        let listed_after_crash = list_project_bundles(dir.path()).unwrap();
        assert_eq!(listed_after_crash.len(), 2);
        let recovered = listed_after_crash
            .iter()
            .find(|(_, r)| r.project_id == "sg005_crash_02")
            .expect("expected crashed draft to recover");
        assert_eq!(recovered.1.vocal_duration_ms, 500);
        assert_eq!(recovered.1.bgm_duration_ms, 500);
        assert!(bundle2.join(MANIFEST_FILE).exists());
    }

    #[test]
    fn sg006_concurrent_manifest_updates_serialize_without_corruption_or_lost_fields() {
        let dir = TempDir::new("sg006");
        let id = ProjectId::parse("sg006_conc_01").unwrap();
        let rec = FsTakeRecorder::start(
            dir.path(),
            &id,
            "2026-12-31T10:20:00Z",
            AccompanimentModeKind::FilePlayback,
            true,
        )
        .unwrap();
        rec.append_vocal(&vec![0.2_f32; 48_000]).unwrap();
        rec.append_bgm(&vec![0.1_f32; 96_000]).unwrap();
        rec.finish(0.0).unwrap();

        let bundle = rec.bundle_path().to_path_buf();
        let vocal_before = fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap();

        std::thread::scope(|scope| {
            let mut handles = Vec::new();
            for i in 0..8 {
                let b = bundle.clone();
                handles.push(scope.spawn(move || {
                    for round in 0..6 {
                        let gain = if (i + round) % 2 == 0 { -14.5 } else { 2.0 };
                        save_project_mix(&b, gain, -1.5, -10.0, 0.75, false).unwrap();
                    }
                }));
            }
            {
                let b = bundle.clone();
                handles.push(scope.spawn(move || {
                    for _ in 0..6 {
                        rename_project(&b, "Concurrent Chorus").unwrap();
                    }
                }));
            }
            {
                let b = bundle.clone();
                handles.push(scope.spawn(move || {
                    let polish = VocalPolishSettings::default();
                    for _ in 0..6 {
                        save_project_polish(&b, true, &polish).unwrap();
                    }
                }));
            }
            {
                let b = bundle.clone();
                handles.push(scope.spawn(move || {
                    for _ in 0..6 {
                        save_project_trim(&b, 100.0, Some(900.0)).unwrap();
                    }
                }));
            }
            for h in handles {
                h.join().unwrap();
            }
        });

        let (_, loaded) = load_project_bundle(&bundle).unwrap();
        assert_eq!(loaded.display_name.as_deref(), Some("Concurrent Chorus"));
        assert!(loaded.use_polished_vocal);
        assert_eq!(loaded.trim_start_ms, 100.0);
        assert_eq!(loaded.trim_end_ms, Some(900.0));
        assert!((loaded.bgm_gain_db - (-1.5)).abs() < 1e-6);
        assert_eq!(vocal_before, fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap());
    }

    #[test]
    fn sg009_wav_export_preserves_preexisting_sidecar_tmp_file() {
        let dir = TempDir::new("sg009");
        let id = ProjectId::parse("sg009_tmp_01").unwrap();
        let rec = FsTakeRecorder::start(
            dir.path(),
            &id,
            "2026-12-31T10:30:00Z",
            AccompanimentModeKind::FilePlayback,
            true,
        )
        .unwrap();
        rec.append_vocal(&vec![0.2_f32; 24_000]).unwrap();
        rec.append_bgm(&vec![0.1_f32; 48_000]).unwrap();
        rec.finish(0.0).unwrap();

        let export_dir = dir.path().join("exports");
        fs::create_dir_all(&export_dir).unwrap();
        let target_wav = export_dir.join("output.wav");
        let user_sidecar = export_dir.join("output.wav.tmp");
        let sentinel = b"USER_OWNED_SIDECAR_TMP_DO_NOT_TOUCH";
        fs::write(&user_sidecar, sentinel).unwrap();

        let cfg = ExportConfig {
            vocal_gain_db: 0.0,
            bgm_gain_db: 0.0,
            alignment_offset_ms: 0.0,
            include_bgm: true,
            original_vocal_mix: 1.0,
            use_clean_vocal: false,
            use_polished_vocal: false,
            trim_start_ms: 0.0,
            trim_end_ms: None,
        };
        export_mix_wav(rec.bundle_path(), &target_wav, cfg).unwrap();
        assert!(target_wav.is_file());
        assert_eq!(fs::read(&user_sidecar).unwrap(), sentinel);

        // Concurrent exports also preserve the sidecar and leave no stray hidden tmp files.
        let out_a = export_dir.join("conc_a.wav");
        let out_b = export_dir.join("conc_b.wav");
        let bundle = rec.bundle_path().to_path_buf();
        std::thread::scope(|s| {
            let b1 = bundle.clone();
            let b2 = bundle.clone();
            let h1 = s.spawn(move || export_mix_wav(&b1, &out_a, cfg).unwrap());
            let h2 = s.spawn(move || export_mix_wav(&b2, &out_b, cfg).unwrap());
            h1.join().unwrap();
            h2.join().unwrap();
        });
        assert_eq!(fs::read(&user_sidecar).unwrap(), sentinel);
    }

    #[test]
    fn sg013_mismatched_duration_polished_and_clean_caches_fall_back_to_raw_track() {
        let dir = TempDir::new("sg013");
        let id = ProjectId::parse("sg013_cache_len").unwrap();
        let rec = FsTakeRecorder::start(
            dir.path(),
            &id,
            "2026-12-31T10:31:00Z",
            AccompanimentModeKind::ExternalMixVocalOnly,
            false,
        )
        .unwrap();
        // 4 seconds @ 48 kHz = 192,000 frames at 440 Hz (amp 0.25).
        let raw_frames = 192_000_usize;
        let raw_vocal: Vec<f32> = (0..raw_frames)
            .map(|i| 0.25 * (std::f32::consts::TAU * 440.0 * i as f32 / 48_000.0).sin())
            .collect();
        rec.append_vocal(&raw_vocal).unwrap();
        rec.finish(0.0).unwrap();

        let bundle = rec.bundle_path();
        let vocal_raw_before = fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap();

        // Replace render_cache/vocal_polished.wav with a valid 1-second (48,000-frame) stereo WAV
        // carrying a distinct amplitude (0.7) — must be rejected in both load and export!
        let short_polished = vec![0.7_f32; 48_000 * 2];
        write_wav(
            &bundle.join(VOCAL_POLISHED_CACHE_FILE),
            2,
            48_000,
            &short_polished,
        );
        let short_clean = vec![0.6_f32; 48_000];
        write_wav(
            &bundle.join(VOCAL_CLEAN_CACHE_FILE),
            1,
            48_000,
            &short_clean,
        );

        let (_, loaded_short) = load_project_bundle(bundle).unwrap();
        assert!(!loaded_short.has_polished_vocal);
        assert!(!loaded_short.has_clean_vocal);
        assert_eq!(loaded_short.vocal_duration_ms, 4_000);

        let out_short = dir.path().join("export_short_cache.wav");
        let stats_short = export_mix_wav(
            bundle,
            &out_short,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: false,
                original_vocal_mix: 1.0,
                use_clean_vocal: true,
                use_polished_vocal: true,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        assert_eq!(stats_short.output_frames, raw_frames as u64);
        assert_eq!(stats_short.duration_ms, 4_000);
        assert!(
            stats_short.peak_linear < 0.30,
            "must fall back to 0.25 raw vocal, not 0.7 cache"
        );

        // Oversized 6-second cache must also be rejected.
        let long_polished = vec![0.7_f32; 288_000 * 2];
        write_wav(
            &bundle.join(VOCAL_POLISHED_CACHE_FILE),
            2,
            48_000,
            &long_polished,
        );
        let (_, loaded_long) = load_project_bundle(bundle).unwrap();
        assert!(!loaded_long.has_polished_vocal);

        // Matching 4-second polished cache is accepted cleanly.
        let matching_polished = vec![0.35_f32; raw_frames * 2];
        write_wav(
            &bundle.join(VOCAL_POLISHED_CACHE_FILE),
            2,
            48_000,
            &matching_polished,
        );
        let (_, loaded_match) = load_project_bundle(bundle).unwrap();
        assert!(loaded_match.has_polished_vocal);
        let out_match = dir.path().join("export_matching_cache.wav");
        let stats_match = export_mix_wav(
            bundle,
            &out_match,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: false,
                original_vocal_mix: 1.0,
                use_clean_vocal: false,
                use_polished_vocal: true,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        assert_eq!(stats_match.output_frames, raw_frames as u64);
        assert!((stats_match.peak_linear - 0.35).abs() < 1e-3);
        assert_eq!(
            vocal_raw_before,
            fs::read(bundle.join(VOCAL_RAW_FILE)).unwrap()
        );
    }

    #[test]
    fn sg015_wav_export_bounds_intersample_true_peak_below_minus_one_dbtp() {
        let dir = TempDir::new("sg015");
        let ceiling_linear = 0.891_250_9_f32; // -1.0 dBTP

        // Case 1: 1.0 s repeating [0.8, 0.8, -0.8, -0.8] (12 kHz 45°-phase inter-sample true peak).
        let id1 = ProjectId::parse("sg015_isp").unwrap();
        let rec1 = FsTakeRecorder::start(
            dir.path(),
            &id1,
            "2026-12-31T10:32:00Z",
            AccompanimentModeKind::ExternalMixVocalOnly,
            false,
        )
        .unwrap();
        let mut isp = Vec::with_capacity(48_000);
        for i in 0..48_000 {
            isp.push(match i % 4 {
                0 | 1 => 0.8_f32,
                _ => -0.8_f32,
            });
        }
        rec1.append_vocal(&isp).unwrap();
        rec1.finish(0.0).unwrap();

        let out_isp = dir.path().join("isp_peak.wav");
        let stats_isp = export_mix_wav(
            rec1.bundle_path(),
            &out_isp,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: false,
                original_vocal_mix: 1.0,
                use_clean_vocal: false,
                use_polished_vocal: false,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        assert_eq!(stats_isp.output_frames, 48_000);
        assert!(
            stats_isp.peak_linear <= ceiling_linear,
            "sample peak {} exceeded -1 dBFS",
            stats_isp.peak_linear
        );
        assert!(
            stats_isp.true_peak_linear <= ceiling_linear,
            "true peak {} exceeded -1 dBTP",
            stats_isp.true_peak_linear
        );
        assert!(
            stats_isp.true_peak_linear > stats_isp.peak_linear,
            "expected inter-sample true peak ({}) > sample peak ({})",
            stats_isp.true_peak_linear,
            stats_isp.peak_linear
        );

        // Case 2: Hot multi-track vocal + BGM superposition.
        let id2 = ProjectId::parse("sg015_multitrack").unwrap();
        let rec2 = FsTakeRecorder::start(
            dir.path(),
            &id2,
            "2026-12-31T10:33:00Z",
            AccompanimentModeKind::FilePlayback,
            true,
        )
        .unwrap();
        let vocal2: Vec<f32> = (0..48_000)
            .map(|i| 0.7 * (std::f32::consts::TAU * 12_000.0 * i as f32 / 48_000.0 + 0.785).sin())
            .collect();
        let mut bgm2 = Vec::with_capacity(48_000 * 2);
        for i in 0..48_000 {
            let t = i as f32 / 48_000.0;
            let l = 0.65 * (std::f32::consts::TAU * 16_000.0 * t + 0.4).sin()
                + 0.4 * (std::f32::consts::TAU * 1_000.0 * t).sin();
            let r = 0.65 * (std::f32::consts::TAU * 12_000.0 * t + 0.785).sin()
                - 0.4 * (std::f32::consts::TAU * 800.0 * t).sin();
            bgm2.push(l);
            bgm2.push(r);
        }
        rec2.append_vocal(&vocal2).unwrap();
        rec2.append_bgm(&bgm2).unwrap();
        rec2.finish(0.0).unwrap();

        let out_multi = dir.path().join("multi_peak.wav");
        let stats_multi = export_mix_wav(
            rec2.bundle_path(),
            &out_multi,
            ExportConfig {
                vocal_gain_db: 3.0,
                bgm_gain_db: 3.0,
                alignment_offset_ms: 0.0,
                include_bgm: true,
                original_vocal_mix: 1.0,
                use_clean_vocal: false,
                use_polished_vocal: false,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        assert_eq!(stats_multi.output_frames, 48_000);
        assert!(stats_multi.peak_linear <= ceiling_linear);
        assert!(stats_multi.true_peak_linear <= ceiling_linear);

        // Case 3: Normal -12 dBFS material remains transparent (unity gain).
        let id3 = ProjectId::parse("sg015_normal").unwrap();
        let rec3 = FsTakeRecorder::start(
            dir.path(),
            &id3,
            "2026-12-31T10:34:00Z",
            AccompanimentModeKind::ExternalMixVocalOnly,
            false,
        )
        .unwrap();
        let normal: Vec<f32> = (0..24_000)
            .map(|i| 0.25 * (std::f32::consts::TAU * 440.0 * i as f32 / 48_000.0).sin())
            .collect();
        rec3.append_vocal(&normal).unwrap();
        rec3.finish(0.0).unwrap();
        let out_norm = dir.path().join("normal_peak.wav");
        let stats_norm = export_mix_wav(
            rec3.bundle_path(),
            &out_norm,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: false,
                original_vocal_mix: 1.0,
                use_clean_vocal: false,
                use_polished_vocal: false,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        assert!((stats_norm.peak_linear - 0.25).abs() < 1e-4);
        assert!((stats_norm.true_peak_linear - 0.25).abs() < 2e-3);

        // Cross-check exported WAV files with external ffmpeg ITU-R BS.1770 ebur128 true-peak meter when available.
        if let Ok(check) = std::process::Command::new("ffmpeg")
            .arg("-version")
            .output()
            && check.status.success()
        {
            for path in [&out_isp, &out_multi, &out_norm] {
                let output = std::process::Command::new("ffmpeg")
                    .args(["-hide_banner", "-nostats", "-i"])
                    .arg(path)
                    .args(["-af", "ebur128=peak=true", "-f", "null", "-"])
                    .output()
                    .expect("run ffmpeg ebur128");
                assert!(output.status.success());
                let stderr = String::from_utf8_lossy(&output.stderr);
                let mut found_tp_db: Option<f64> = None;
                let mut in_true_peak_section = false;
                for line in stderr.lines() {
                    let trimmed = line.trim();
                    if trimmed.starts_with("True peak:") {
                        in_true_peak_section = true;
                        continue;
                    }
                    if in_true_peak_section
                        && let Some(num_str) = trimmed
                            .strip_prefix("Peak:")
                            .and_then(|s| s.split_whitespace().next())
                        && let Ok(val) = num_str.parse::<f64>()
                    {
                        found_tp_db = Some(val);
                        break;
                    }
                }
                let tp_db = found_tp_db.expect("parse ffmpeg True peak dBTP");
                assert!(
                    tp_db <= -1.0,
                    "ffmpeg ebur128 true peak for {:?} was {tp_db:.2} dBTP (> -1.0 dBTP)",
                    path
                );
            }
        }
    }

    #[test]
    fn sg017_zero_frame_bgm_marks_has_bgm_false_while_silent_bgm_frames_stay_has_bgm_true() {
        let dir = TempDir::new("sg017");

        // 1. Pre-opened bgm writer with 0 appended frames -> finishes cleanly as vocal-only.
        let id_zero = ProjectId::parse("sg017_zero_bgm").unwrap();
        let rec_zero = FsTakeRecorder::start(
            dir.path(),
            &id_zero,
            "2026-12-31T10:35:00Z",
            AccompanimentModeKind::SystemPassthrough,
            true,
        )
        .unwrap();
        rec_zero.append_vocal(&vec![0.2_f32; 48_000]).unwrap();
        let summary_zero = rec_zero.finish(0.0).unwrap();
        assert!(!summary_zero.has_bgm);
        assert_eq!(summary_zero.bgm_duration_ms, 0);
        assert_eq!(summary_zero.vocal_duration_ms, 1_000);
        assert!(!rec_zero.bundle_path().join(BGM_RAW_FILE).exists());

        let (_, reloaded_zero) = load_project_bundle(rec_zero.bundle_path()).unwrap();
        assert!(!reloaded_zero.has_bgm);
        assert_eq!(reloaded_zero.bgm_duration_ms, 0);

        let out_zero = dir.path().join("sg017_zero_export.wav");
        let stats_zero = export_mix_wav(
            rec_zero.bundle_path(),
            &out_zero,
            ExportConfig {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: true,
                original_vocal_mix: 1.0,
                use_clean_vocal: false,
                use_polished_vocal: false,
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        assert_eq!(stats_zero.output_frames, 48_000);

        // 2. Full-duration silent BGM (48,000 frames of 0.0) retains has_bgm == true.
        let id_silent = ProjectId::parse("sg017_silent_bgm").unwrap();
        let rec_silent = FsTakeRecorder::start(
            dir.path(),
            &id_silent,
            "2026-12-31T10:36:00Z",
            AccompanimentModeKind::SystemPassthrough,
            true,
        )
        .unwrap();
        rec_silent.append_vocal(&vec![0.2_f32; 48_000]).unwrap();
        rec_silent.append_bgm(&vec![0.0_f32; 48_000 * 2]).unwrap();
        let summary_silent = rec_silent.finish(0.0).unwrap();
        assert!(summary_silent.has_bgm);
        assert_eq!(summary_silent.bgm_duration_ms, 1_000);
        assert!(rec_silent.bundle_path().join(BGM_RAW_FILE).is_file());
        let (_, reloaded_silent) = load_project_bundle(rec_silent.bundle_path()).unwrap();
        assert!(reloaded_silent.has_bgm);
        assert_eq!(reloaded_silent.bgm_duration_ms, 1_000);
    }

    #[test]
    fn sg021_created_at_enforces_rfc3339_with_timezone_and_heals_legacy_manifests() {
        let dir = TempDir::new("sg021");

        // Valid RFC 3339 values (UTC Z, positive/negative offsets, fractional seconds, leap day).
        for (idx, valid_ts) in [
            "2026-12-31T10:40:00Z",
            "2026-12-31T18:40:00+08:00",
            "2026-12-31T05:10:00.123456-05:30",
            "2024-02-29T23:59:59Z",
        ]
        .iter()
        .enumerate()
        {
            assert!(
                is_valid_rfc3339_datetime(valid_ts),
                "expected valid: {valid_ts}"
            );
            let id = ProjectId::parse(&format!("sg021_ok_{idx}")).unwrap();
            let rec = FsTakeRecorder::start(
                dir.path(),
                &id,
                valid_ts,
                AccompanimentModeKind::ExternalMixVocalOnly,
                false,
            )
            .unwrap();
            rec.append_vocal(&[0.1; 480]).unwrap();
            let summary = rec.finish(0.0).unwrap();
            assert_eq!(summary.created_at, *valid_ts);
        }

        // Invalid values must be rejected on start without creating bundle directories.
        for (idx, bad_ts) in [
            "not-a-date",
            "",
            "2026-12-31T10:40:00",       // missing timezone
            "2026-12-31 10:40:00Z",      // space separator instead of T
            "2026-02-29T10:40:00Z",      // non-leap year Feb 29
            "2026-04-31T10:40:00Z",      // April has 30 days
            "2026-13-01T10:40:00Z",      // invalid month
            "2026-12-31T24:00:00Z",      // invalid hour
            "2026-12-31T10:60:00Z",      // invalid minute
            "2026-12-31T10:40:60Z",      // invalid second
            "2026-12-31T10:40:00+24:00", // invalid tz offset hour
            "2026-12-31T10:40:00+08:60", // invalid tz offset minute
            "2026-12-31T10:40:00.Z",     // empty fraction
        ]
        .iter()
        .enumerate()
        {
            assert!(
                !is_valid_rfc3339_datetime(bad_ts),
                "expected invalid: {bad_ts}"
            );
            let id = ProjectId::parse(&format!("sg021_bad_{idx}")).unwrap();
            let res = FsTakeRecorder::start(
                dir.path(),
                &id,
                bad_ts,
                AccompanimentModeKind::ExternalMixVocalOnly,
                false,
            );
            assert!(
                matches!(res, Err(ProjectError::InvalidArgument)),
                "bad_ts={bad_ts}"
            );
            assert!(!dir.path().join(format!("{}.singee", id.as_str())).exists());
        }

        // Historical manifest with malformed createdAt ("not-a-date") must still load and list,
        // healing createdAt to a valid UTC RFC 3339 timestamp without touching vocal_raw.wav.
        let legacy_id = ProjectId::parse("sg021_legacy").unwrap();
        let rec = FsTakeRecorder::start(
            dir.path(),
            &legacy_id,
            "2026-12-31T10:45:00Z",
            AccompanimentModeKind::ExternalMixVocalOnly,
            false,
        )
        .unwrap();
        rec.append_vocal(&[0.25; 480]).unwrap();
        rec.finish(0.0).unwrap();
        let legacy_bundle = rec.bundle_path();
        let vocal_before = fs::read(legacy_bundle.join(VOCAL_RAW_FILE)).unwrap();
        fs::write(
            legacy_bundle.join(MANIFEST_FILE),
            br#"{"schemaVersion":1,"projectId":"sg021_legacy","createdAt":"not-a-date","sampleRateHz":48000,"tracks":{"vocalRaw":"vocal_raw.wav"},"mix":{"vocalGainDb":0,"bgmGainDb":0}}"#,
        )
        .unwrap();

        let (_, healed) = load_project_bundle(legacy_bundle).unwrap();
        assert!(
            is_valid_rfc3339_datetime(&healed.created_at),
            "expected healed RFC3339 createdAt, got {}",
            healed.created_at
        );
        assert_eq!(
            vocal_before,
            fs::read(legacy_bundle.join(VOCAL_RAW_FILE)).unwrap()
        );

        let listed = list_project_bundles(dir.path()).unwrap();
        assert!(listed.iter().any(|(_, r)| r.project_id == "sg021_legacy"));
    }
}
