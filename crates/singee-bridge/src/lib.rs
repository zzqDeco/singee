//! Composition root and UniFFI control-plane bridge for Singee.

use std::fmt;
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Instant, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use singee_audio::adapter as audio_adapter;
use singee_core_shared::errors::{ErrorCode, SafeError};
use singee_core_shared::observability::{LogLevel, log_event};
use singee_core_shared::timebase::ms_to_frames;
use singee_mix::adapter as mix_adapter;
use singee_mix::infra::{
    SpectralRoomPurifier, StudioVocalChainProcessor, VOXGLUE_V4_PRE_ANCHOR_TARGET_DB,
    VoxGlueV4ConsoleProcessor, apply_vocal_pre_anchor_48k,
};
use singee_pitch::adapter as pitch_adapter;
use singee_pitch::infra::{
    ChromaKeyAnalyzer, FormantPreservingPitchShifter, YinViterbiPitchEstimator,
    compute_sibilant_mask,
};
use singee_project::adapter as project_adapter;
use singee_project::infra::fs::{
    BGM_INST_GLUED_CACHE_FILE, BGM_INSTRUMENTAL_CACHE_FILE, BGM_RAW_GLUED_CACHE_FILE,
    FsProjectRepository, FsTakeRecorder, PITCH_F0_CACHE_FILE, PITCH_REF_F0_CACHE_FILE,
    VOCAL_CLEAN_CACHE_FILE, VOCAL_POLISHED_CACHE_FILE, export_mix_wav as fs_export_mix_wav,
    write_bytes_atomic,
};
use singee_project::infra::wav::{WavFloatReader, WavFloatWriter};

pub use singee_audio::infra::rt::{
    singee_rt_abi_version, singee_rt_clamp_sample, singee_rt_soft_limit_export,
};

uniffi::setup_scaffolding!();

const MAX_POLISH_FRAMES: u64 = 48_000 * 60 * 30;
const MAX_CONTOUR_POINTS: usize = 3_000;
const F0_CACHE_VERSION: u32 = 1;
const REF_F0_CACHE_VERSION: u32 = 1;
const MIN_REF_VOCAL_ACTIVE_RMS: f64 = 0.003_981_071_7; // -48 dBFS
static POLISH_TMP_COUNTER: AtomicU64 = AtomicU64::new(0);

/// Target operating system queried for authoritative runtime capabilities.
#[allow(clippy::upper_case_acronyms)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum TargetPlatform {
    MacOS,
    IOS,
    Android,
}

/// Accompaniment capture and monitoring routing mode for a recording session.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum AccompanimentMode {
    FilePlayback,
    SystemPassthrough,
    SystemManagedMix,
    ExternalMixVocalOnly,
    ReplaykitBroadcast,
}

/// Active transport state of a recording session.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum RecordingState {
    Idle,
    Monitoring,
    Recording,
}

/// Coded, redacted error variants returned across the UniFFI boundary.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Error)]
pub enum BridgeError {
    InvalidArgument,
    InvalidState,
    UnsupportedCapability,
    SelfExclusionRequired,
    PermissionDenied,
    IoFailure,
    SchemaMismatch,
    LockedWhileRecording,
}

impl fmt::Display for BridgeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let message = match self {
            Self::InvalidArgument => "invalid argument",
            Self::InvalidState => "invalid state",
            Self::UnsupportedCapability => "unsupported capability",
            Self::SelfExclusionRequired => "self-process exclusion is required",
            Self::PermissionDenied => "permission denied",
            Self::IoFailure => "I/O failure",
            Self::SchemaMismatch => "schema mismatch",
            Self::LockedWhileRecording => "accompaniment mode is locked while recording",
        };
        f.write_str(message)
    }
}

impl std::error::Error for BridgeError {}

/// Authoritative feature and framework capabilities reported by the Rust core.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct PlatformCapabilities {
    pub file_playback: bool,
    pub system_passthrough: bool,
    pub system_managed_mix: bool,
    pub external_mix_vocal_only: bool,
    pub replaykit_broadcast: bool,
    pub live_vocal_monitoring: bool,
    pub core_ai: bool,
    pub music_understanding: bool,
    pub bnns_graph: bool,
    pub background_assets: bool,
    pub speech_analyzer: bool,
    pub foundation_models: bool,
}

/// Latency and stream-start measurements used to compute initial vocal-to-BGM alignment.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct AlignmentInputs {
    pub mode: AccompanimentMode,
    pub input_latency_ms: f64,
    pub output_latency_ms: f64,
    pub tap_to_mix_latency_ms: f64,
    pub stream_start_delta_ms: f64,
}

/// Named vocal auto-tune and polish style preset.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum VocalPolishPreset {
    Natural,
    PopKtv,
    Studio,
    WarmFolk,
    LightElectro,
    Custom,
}

/// Musical scale mode used when snapping detected notes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum MusicalScale {
    Major,
    Minor,
    Chromatic,
}

/// Per-note pitch-correction behavior override.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum NoteEditMode {
    Auto,
    Flatten,
    Bypass,
}

/// Manual pitch override applied to a single detected vocal note.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct NoteEdit {
    pub note_id: u32,
    pub semitone_offset: i32,
    pub mode: NoteEditMode,
}

/// Time-bounded musical key hint segment supplied by Apple `MusicUnderstanding` or callers.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct KeySegmentInput {
    pub start_ms: f64,
    pub end_ms: f64,
    pub root_pitch_class: u8,
    pub scale: MusicalScale,
}

/// Persisted and rendered configuration for non-destructive vocal auto-tune and polish.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct VocalPolishConfig {
    pub enabled: bool,
    pub preset: VocalPolishPreset,
    pub key_root: Option<u8>,
    pub scale: MusicalScale,
    pub key_manual: bool,
    pub pitch_amount: f32,
    pub pitch_speed: f32,
    pub clarity: f32,
    pub reverb: f32,
    pub high_note_support: f32,
    pub room_clarity: f32,
    pub mix_glue: f32,
    pub note_edits: Vec<NoteEdit>,
}

/// Detected sung note span and tuning metadata returned for manual note editing.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct DetectedVocalNote {
    pub note_id: u32,
    pub start_ms: f64,
    pub end_ms: f64,
    pub median_midi: f32,
    pub auto_target_midi: i32,
    pub effective_target_midi: i32,
    pub mode: NoteEditMode,
    pub chromatic_preserved: bool,
    pub reference_midi: Option<f32>,
}

/// Downsampled F0 contour point returned for visual pitch-trace display.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct PitchContourPoint {
    pub time_ms: f64,
    pub raw_midi: f32,
    pub target_midi: f32,
    pub voiced: bool,
    pub reference_midi: Option<f32>,
}

/// Outcome of rendering `render_cache/vocal_polished.wav` and saving polish metadata.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct VocalPolishResult {
    pub summary: ProjectSummary,
    pub detected_key_root_pitch_class: u8,
    pub detected_scale: MusicalScale,
    pub detected_key_confidence: f32,
    pub median_abs_cents_before: f32,
    pub median_abs_cents_after: f32,
    pub active_vocal_rms_db: f64,
    pub bgm_rms_db: Option<f64>,
    pub recommended_vocal_gain_db: f64,
    pub recommended_bgm_gain_db: f64,
    pub used_f0_cache: bool,
    pub used_clean_vocal_source: bool,
    pub render_duration_ms: u64,
    pub notes: Vec<DetectedVocalNote>,
    pub contour: Vec<PitchContourPoint>,
}

/// Prepared sliding-window 50 Hz VoxGlue v4 feature tensors ready for CoreAI / ONNX inference.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct VoxGluePreparedJob {
    pub window_count: u32,
    pub window_frames: u32,
    pub feature_dim: u32,
    pub features_flat: Vec<f32>,
    pub window_weights: Vec<f32>,
    pub used_clean_vocal_source: bool,
}

/// Neural automation curves returned from CoreAI / ONNX VoxGlue v4 inference.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct VoxGlueCurveInput {
    pub window_count: u32,
    pub rider_db_flat: Vec<f32>,
    pub vocal_eq_db_flat: Vec<f32>,
    pub bgm_mid_cut_db_flat: Vec<f32>,
    pub global_params_flat: Vec<f32>,
}

/// Summary metadata for a persisted `.singee` project bundle.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct ProjectSummary {
    pub project_id: String,
    pub bundle_path: String,
    pub created_at: String,
    pub sample_rate_hz: u32,
    pub accompaniment_mode: AccompanimentMode,
    pub alignment_offset_ms: f64,
    pub has_bgm: bool,
    pub vocal_gain_db: f64,
    pub bgm_gain_db: f64,
    pub vocal_duration_ms: u64,
    pub bgm_duration_ms: u64,
    pub original_vocal_mix: f64,
    pub use_clean_vocal: bool,
    pub has_bgm_instrumental: bool,
    pub has_clean_vocal: bool,
    pub display_name: Option<String>,
    pub use_polished_vocal: bool,
    pub has_polished_vocal: bool,
    pub polish_config: VocalPolishConfig,
}

/// Parameters controlling an offline stereo WAV mixdown export.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct ExportRequest {
    pub vocal_gain_db: f64,
    pub bgm_gain_db: f64,
    pub alignment_offset_ms: f64,
    pub include_bgm: bool,
    pub original_vocal_mix: f64,
    pub use_clean_vocal: bool,
    pub use_polished_vocal: bool,
}

/// Summary metrics reported after a completed stereo WAV mixdown export.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct ExportResult {
    pub output_frames: u64,
    pub duration_ms: u64,
    pub peak_linear: f32,
    pub sample_rate_hz: u32,
}

impl From<TargetPlatform> for audio_adapter::TargetPlatform {
    fn from(platform: TargetPlatform) -> Self {
        match platform {
            TargetPlatform::MacOS => Self::MacOS,
            TargetPlatform::IOS => Self::IOS,
            TargetPlatform::Android => Self::Android,
        }
    }
}

impl From<AccompanimentMode> for audio_adapter::AccompanimentMode {
    fn from(mode: AccompanimentMode) -> Self {
        match mode {
            AccompanimentMode::FilePlayback => Self::FilePlayback,
            AccompanimentMode::SystemPassthrough => Self::SystemPassthrough,
            AccompanimentMode::SystemManagedMix => Self::SystemManagedMix,
            AccompanimentMode::ExternalMixVocalOnly => Self::ExternalMixVocalOnly,
            AccompanimentMode::ReplaykitBroadcast => Self::ReplaykitBroadcast,
        }
    }
}

impl From<audio_adapter::AccompanimentMode> for AccompanimentMode {
    fn from(mode: audio_adapter::AccompanimentMode) -> Self {
        match mode {
            audio_adapter::AccompanimentMode::FilePlayback => Self::FilePlayback,
            audio_adapter::AccompanimentMode::SystemPassthrough => Self::SystemPassthrough,
            audio_adapter::AccompanimentMode::SystemManagedMix => Self::SystemManagedMix,
            audio_adapter::AccompanimentMode::ExternalMixVocalOnly => Self::ExternalMixVocalOnly,
            audio_adapter::AccompanimentMode::ReplaykitBroadcast => Self::ReplaykitBroadcast,
        }
    }
}

impl From<AccompanimentMode> for project_adapter::AccompanimentModeKind {
    fn from(mode: AccompanimentMode) -> Self {
        match mode {
            AccompanimentMode::FilePlayback => Self::FilePlayback,
            AccompanimentMode::SystemPassthrough => Self::SystemPassthrough,
            AccompanimentMode::SystemManagedMix => Self::SystemManagedMix,
            AccompanimentMode::ExternalMixVocalOnly => Self::ExternalMixVocalOnly,
            AccompanimentMode::ReplaykitBroadcast => Self::ReplaykitBroadcast,
        }
    }
}

fn mode_from_project_record(
    kind: project_adapter::AccompanimentModeKind,
    _has_bgm: bool,
) -> AccompanimentMode {
    match kind {
        project_adapter::AccompanimentModeKind::FilePlayback => AccompanimentMode::FilePlayback,
        project_adapter::AccompanimentModeKind::SystemPassthrough => {
            AccompanimentMode::SystemPassthrough
        }
        project_adapter::AccompanimentModeKind::SystemManagedMix => {
            AccompanimentMode::SystemManagedMix
        }
        project_adapter::AccompanimentModeKind::ExternalMixVocalOnly => {
            AccompanimentMode::ExternalMixVocalOnly
        }
        project_adapter::AccompanimentModeKind::ReplaykitBroadcast => {
            AccompanimentMode::ReplaykitBroadcast
        }
    }
}

impl From<RecordingState> for audio_adapter::RecordingState {
    fn from(state: RecordingState) -> Self {
        match state {
            RecordingState::Idle => Self::Idle,
            RecordingState::Monitoring => Self::Monitoring,
            RecordingState::Recording => Self::Recording,
        }
    }
}

impl From<audio_adapter::MonitorModeError> for BridgeError {
    fn from(err: audio_adapter::MonitorModeError) -> Self {
        match err {
            audio_adapter::MonitorModeError::LockedWhileRecording => Self::LockedWhileRecording,
            audio_adapter::MonitorModeError::UnsupportedOnPlatform => Self::UnsupportedCapability,
            audio_adapter::MonitorModeError::SelfExclusionRequired => Self::SelfExclusionRequired,
        }
    }
}

impl From<project_adapter::ProjectError> for BridgeError {
    fn from(err: project_adapter::ProjectError) -> Self {
        match err {
            project_adapter::ProjectError::InvalidArgument
            | project_adapter::ProjectError::NotFound => Self::InvalidArgument,
            project_adapter::ProjectError::InvalidState => Self::InvalidState,
            project_adapter::ProjectError::UnsupportedSchema => Self::SchemaMismatch,
            project_adapter::ProjectError::IoFailure
            | project_adapter::ProjectError::StorageUnavailable => Self::IoFailure,
        }
    }
}

impl From<audio_adapter::PlatformCapabilities> for PlatformCapabilities {
    fn from(caps: audio_adapter::PlatformCapabilities) -> Self {
        Self {
            file_playback: caps.file_playback,
            system_passthrough: caps.system_passthrough,
            system_managed_mix: caps.system_managed_mix,
            external_mix_vocal_only: caps.external_mix_vocal_only,
            replaykit_broadcast: caps.replaykit_broadcast,
            live_vocal_monitoring: caps.live_vocal_monitoring,
            core_ai: caps.core_ai,
            music_understanding: caps.music_understanding,
            bnns_graph: caps.bnns_graph,
            background_assets: caps.background_assets,
            speech_analyzer: caps.speech_analyzer,
            foundation_models: caps.foundation_models,
        }
    }
}

impl From<AlignmentInputs> for audio_adapter::AlignmentInputs {
    fn from(inputs: AlignmentInputs) -> Self {
        Self {
            mode: inputs.mode.into(),
            input_latency_ms: inputs.input_latency_ms,
            output_latency_ms: inputs.output_latency_ms,
            tap_to_mix_latency_ms: inputs.tap_to_mix_latency_ms,
            stream_start_delta_ms: inputs.stream_start_delta_ms,
        }
    }
}

impl From<SafeError> for BridgeError {
    fn from(err: SafeError) -> Self {
        match err.code {
            ErrorCode::InvalidArgument => Self::InvalidArgument,
            ErrorCode::InvalidState => Self::InvalidState,
            ErrorCode::UnsupportedCapability => Self::UnsupportedCapability,
            ErrorCode::SelfExclusionRequired => Self::SelfExclusionRequired,
            ErrorCode::PermissionDenied => Self::PermissionDenied,
            ErrorCode::IoFailure | ErrorCode::ChecksumMismatch => Self::IoFailure,
            ErrorCode::SchemaMismatch => Self::SchemaMismatch,
        }
    }
}

impl From<VocalPolishPreset> for project_adapter::PolishPresetKind {
    fn from(preset: VocalPolishPreset) -> Self {
        match preset {
            VocalPolishPreset::Natural => Self::Natural,
            VocalPolishPreset::PopKtv => Self::PopKtv,
            VocalPolishPreset::Studio => Self::Studio,
            VocalPolishPreset::WarmFolk => Self::WarmFolk,
            VocalPolishPreset::LightElectro => Self::LightElectro,
            VocalPolishPreset::Custom => Self::Custom,
        }
    }
}

impl From<project_adapter::PolishPresetKind> for VocalPolishPreset {
    fn from(preset: project_adapter::PolishPresetKind) -> Self {
        match preset {
            project_adapter::PolishPresetKind::Natural => Self::Natural,
            project_adapter::PolishPresetKind::PopKtv => Self::PopKtv,
            project_adapter::PolishPresetKind::Studio => Self::Studio,
            project_adapter::PolishPresetKind::WarmFolk => Self::WarmFolk,
            project_adapter::PolishPresetKind::LightElectro => Self::LightElectro,
            project_adapter::PolishPresetKind::Custom => Self::Custom,
        }
    }
}

impl From<VocalPolishPreset> for mix_adapter::VocalChainPreset {
    fn from(preset: VocalPolishPreset) -> Self {
        match preset {
            VocalPolishPreset::Natural => Self::Natural,
            VocalPolishPreset::PopKtv => Self::PopKtv,
            VocalPolishPreset::Studio => Self::Studio,
            VocalPolishPreset::WarmFolk => Self::WarmFolk,
            VocalPolishPreset::LightElectro => Self::LightElectro,
            VocalPolishPreset::Custom => Self::Custom,
        }
    }
}

impl From<MusicalScale> for project_adapter::ScaleModeKind {
    fn from(scale: MusicalScale) -> Self {
        match scale {
            MusicalScale::Major => Self::Major,
            MusicalScale::Minor => Self::Minor,
            MusicalScale::Chromatic => Self::Chromatic,
        }
    }
}

impl From<project_adapter::ScaleModeKind> for MusicalScale {
    fn from(scale: project_adapter::ScaleModeKind) -> Self {
        match scale {
            project_adapter::ScaleModeKind::Major => Self::Major,
            project_adapter::ScaleModeKind::Minor => Self::Minor,
            project_adapter::ScaleModeKind::Chromatic => Self::Chromatic,
        }
    }
}

impl From<MusicalScale> for pitch_adapter::ScaleKind {
    fn from(scale: MusicalScale) -> Self {
        match scale {
            MusicalScale::Major => Self::Major,
            MusicalScale::Minor => Self::Minor,
            MusicalScale::Chromatic => Self::Chromatic,
        }
    }
}

impl From<pitch_adapter::ScaleKind> for MusicalScale {
    fn from(scale: pitch_adapter::ScaleKind) -> Self {
        match scale {
            pitch_adapter::ScaleKind::Major => Self::Major,
            pitch_adapter::ScaleKind::Minor => Self::Minor,
            pitch_adapter::ScaleKind::Chromatic => Self::Chromatic,
        }
    }
}

impl From<NoteEditMode> for project_adapter::NoteEditModeKind {
    fn from(mode: NoteEditMode) -> Self {
        match mode {
            NoteEditMode::Auto => Self::Auto,
            NoteEditMode::Flatten => Self::Flatten,
            NoteEditMode::Bypass => Self::Bypass,
        }
    }
}

impl From<project_adapter::NoteEditModeKind> for NoteEditMode {
    fn from(mode: project_adapter::NoteEditModeKind) -> Self {
        match mode {
            project_adapter::NoteEditModeKind::Auto => Self::Auto,
            project_adapter::NoteEditModeKind::Flatten => Self::Flatten,
            project_adapter::NoteEditModeKind::Bypass => Self::Bypass,
        }
    }
}

impl From<NoteEditMode> for pitch_adapter::NoteTuneMode {
    fn from(mode: NoteEditMode) -> Self {
        match mode {
            NoteEditMode::Auto => Self::Auto,
            NoteEditMode::Flatten => Self::Flatten,
            NoteEditMode::Bypass => Self::Bypass,
        }
    }
}

impl From<pitch_adapter::NoteTuneMode> for NoteEditMode {
    fn from(mode: pitch_adapter::NoteTuneMode) -> Self {
        match mode {
            pitch_adapter::NoteTuneMode::Auto => Self::Auto,
            pitch_adapter::NoteTuneMode::Flatten => Self::Flatten,
            pitch_adapter::NoteTuneMode::Bypass => Self::Bypass,
        }
    }
}

fn round_slider_f64(value: f32) -> f64 {
    if !value.is_finite() {
        return f64::from(value);
    }
    let rounded = (f64::from(value) * 10_000.0).round() / 10_000.0;
    if rounded == 0.0 { 0.0 } else { rounded }
}

fn settings_from_config(config: &VocalPolishConfig) -> project_adapter::VocalPolishSettings {
    project_adapter::VocalPolishSettings {
        preset: config.preset.into(),
        key_root: config.key_root,
        scale: config.scale.into(),
        key_manual: config.key_manual,
        pitch_amount: round_slider_f64(config.pitch_amount),
        pitch_speed: round_slider_f64(config.pitch_speed),
        clarity: round_slider_f64(config.clarity),
        reverb: round_slider_f64(config.reverb),
        high_note_support: round_slider_f64(config.high_note_support),
        room_clarity: round_slider_f64(config.room_clarity),
        mix_glue: round_slider_f64(config.mix_glue),
        note_edits: config
            .note_edits
            .iter()
            .map(|e| project_adapter::NoteEditRecord {
                note_id: e.note_id,
                semitone_offset: e.semitone_offset,
                mode: e.mode.into(),
            })
            .collect(),
    }
}

fn config_from_settings(
    enabled: bool,
    settings: project_adapter::VocalPolishSettings,
) -> VocalPolishConfig {
    VocalPolishConfig {
        enabled,
        preset: settings.preset.into(),
        key_root: settings.key_root,
        scale: settings.scale.into(),
        key_manual: settings.key_manual,
        pitch_amount: settings.pitch_amount as f32,
        pitch_speed: settings.pitch_speed as f32,
        clarity: settings.clarity as f32,
        reverb: settings.reverb as f32,
        high_note_support: settings.high_note_support as f32,
        room_clarity: settings.room_clarity as f32,
        mix_glue: settings.mix_glue as f32,
        note_edits: settings
            .note_edits
            .into_iter()
            .map(|e| NoteEdit {
                note_id: e.note_id,
                semitone_offset: e.semitone_offset,
                mode: e.mode.into(),
            })
            .collect(),
    }
}

impl From<ExportRequest> for project_adapter::ExportConfig {
    fn from(req: ExportRequest) -> Self {
        Self {
            vocal_gain_db: req.vocal_gain_db,
            bgm_gain_db: req.bgm_gain_db,
            alignment_offset_ms: req.alignment_offset_ms,
            include_bgm: req.include_bgm,
            original_vocal_mix: req.original_vocal_mix,
            use_clean_vocal: req.use_clean_vocal,
            use_polished_vocal: req.use_polished_vocal,
        }
    }
}

impl From<project_adapter::ExportStats> for ExportResult {
    fn from(stats: project_adapter::ExportStats) -> Self {
        Self {
            output_frames: stats.output_frames,
            duration_ms: stats.duration_ms,
            peak_linear: stats.peak_linear,
            sample_rate_hz: stats.sample_rate_hz,
        }
    }
}

fn summary_from_record(bundle_path: String, record: project_adapter::ProjectRecord) -> ProjectSummary {
    let accompaniment_mode = mode_from_project_record(record.accompaniment_mode, record.has_bgm);
    let polish_config = config_from_settings(record.use_polished_vocal, record.polish);
    ProjectSummary {
        project_id: record.project_id,
        bundle_path,
        created_at: record.created_at,
        sample_rate_hz: record.sample_rate_hz,
        accompaniment_mode,
        alignment_offset_ms: record.alignment_offset_ms,
        has_bgm: record.has_bgm,
        vocal_gain_db: record.vocal_gain_db,
        bgm_gain_db: record.bgm_gain_db,
        vocal_duration_ms: record.vocal_duration_ms,
        bgm_duration_ms: record.bgm_duration_ms,
        original_vocal_mix: record.original_vocal_mix,
        use_clean_vocal: record.use_clean_vocal,
        has_bgm_instrumental: record.has_bgm_instrumental,
        has_clean_vocal: record.has_clean_vocal,
        display_name: record.display_name,
        use_polished_vocal: record.use_polished_vocal,
        has_polished_vocal: record.has_polished_vocal,
        polish_config,
    }
}

/// Non-RT handle writing a split-track `.singee` recording bundle to disk.
#[derive(uniffi::Object)]
pub struct TakeRecorder {
    inner: FsTakeRecorder,
}

#[uniffi::export]
impl TakeRecorder {
    /// Creates a new `.singee` bundle under `parent_dir` and opens its raw WAV tracks.
    #[uniffi::constructor]
    pub fn start(
        parent_dir: String,
        project_id: String,
        created_at: String,
        mode: AccompanimentMode,
        has_bgm: bool,
    ) -> Result<Arc<Self>, BridgeError> {
        let parsed_id = project_adapter::ProjectId::parse(&project_id)?;
        let inner = FsTakeRecorder::start(
            Path::new(&parent_dir),
            &parsed_id,
            &created_at,
            mode.into(),
            has_bgm,
        )?;
        Ok(Arc::new(Self { inner }))
    }

    /// Appends mono 48 kHz dry vocal PCM samples from a non-RT drain thread.
    pub fn append_vocal_pcm(&self, samples: Vec<f32>) -> Result<(), BridgeError> {
        self.inner.append_vocal(&samples).map_err(BridgeError::from)
    }

    /// Appends interleaved stereo 48 kHz accompaniment PCM samples from a non-RT drain thread.
    pub fn append_bgm_pcm(&self, interleaved_stereo: Vec<f32>) -> Result<(), BridgeError> {
        self.inner
            .append_bgm(&interleaved_stereo)
            .map_err(BridgeError::from)
    }

    /// Finalizes raw WAV files and atomically writes `project.json`.
    pub fn finish(&self, alignment_offset_ms: f64) -> Result<ProjectSummary, BridgeError> {
        let record = self.inner.finish(alignment_offset_ms)?;
        let bundle_path = self.inner.bundle_path().to_string_lossy().into_owned();
        Ok(summary_from_record(bundle_path, record))
    }

    /// Closes open track files and removes the incomplete bundle directory.
    pub fn cancel(&self) {
        self.inner.cancel();
    }
}

/// Returns the semantic version of the Singee core package.
#[uniffi::export]
pub fn core_version() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}

/// Returns the authoritative platform capabilities for the requested target platform.
#[uniffi::export]
pub fn platform_capabilities(platform: TargetPlatform) -> PlatformCapabilities {
    audio_adapter::platform_capabilities(platform.into()).into()
}

/// Validates an accompaniment mode transition for the given platform and transport state.
#[uniffi::export]
pub fn validate_mode_switch(
    platform: TargetPlatform,
    current_mode: AccompanimentMode,
    recording_state: RecordingState,
    next_mode: AccompanimentMode,
    self_process_excluded: bool,
) -> Result<AccompanimentMode, BridgeError> {
    audio_adapter::validate_mode_switch(
        platform.into(),
        current_mode.into(),
        recording_state.into(),
        next_mode.into(),
        self_process_excluded,
    )
    .map(AccompanimentMode::from)
    .map_err(BridgeError::from)
}

/// Computes the clamped initial vocal-to-BGM alignment offset in milliseconds (`[-10000, 10000]`).
#[uniffi::export]
pub fn compute_alignment_offset_ms(inputs: AlignmentInputs) -> f64 {
    audio_adapter::compute_alignment_offset_ms(inputs.into())
}

/// Loads and validates a `.singee` project bundle from `bundle_path`.
#[uniffi::export]
pub fn load_project(bundle_path: String) -> Result<ProjectSummary, BridgeError> {
    let (path, record) = project_adapter::load_manifest(&FsProjectRepository, &bundle_path)?;
    Ok(summary_from_record(path, record))
}

/// Atomically updates non-destructive mix settings and alignment offset in `project.json`.
#[uniffi::export]
pub fn save_project_mix(
    bundle_path: String,
    vocal_gain_db: f64,
    bgm_gain_db: f64,
    alignment_offset_ms: f64,
    original_vocal_mix: f64,
    use_clean_vocal: bool,
) -> Result<ProjectSummary, BridgeError> {
    let record = project_adapter::save_manifest(
        &FsProjectRepository,
        &bundle_path,
        vocal_gain_db,
        bgm_gain_db,
        alignment_offset_ms,
        original_vocal_mix,
        use_clean_vocal,
    )?;
    Ok(summary_from_record(bundle_path, record))
}

/// Atomically updates `displayName` in `project.json` without renaming the bundle directory.
#[uniffi::export]
pub fn rename_project(
    bundle_path: String,
    display_name: String,
) -> Result<ProjectSummary, BridgeError> {
    let record =
        project_adapter::rename_manifest(&FsProjectRepository, &bundle_path, &display_name)?;
    Ok(summary_from_record(bundle_path, record))
}

/// Streams a stereo 48 kHz float32 WAV mixdown to `output_wav_path` atomically.
#[uniffi::export]
pub fn export_mix_wav(
    bundle_path: String,
    output_wav_path: String,
    request: ExportRequest,
) -> Result<ExportResult, BridgeError> {
    fs_export_mix_wav(
        Path::new(&bundle_path),
        Path::new(&output_wav_path),
        request.into(),
    )
    .map(ExportResult::from)
    .map_err(BridgeError::from)
}

/// Lists valid `.singee` project bundles under `parent_dir`, newest first.
#[uniffi::export]
pub fn list_projects(parent_dir: String) -> Result<Vec<ProjectSummary>, BridgeError> {
    let entries = project_adapter::list_manifests(&FsProjectRepository, &parent_dir)?;
    Ok(entries
        .into_iter()
        .map(|(path, record)| summary_from_record(path, record))
        .collect())
}

/// Returns the default improvisation-safe vocal polish configuration for `preset`.
#[uniffi::export]
pub fn preset_default_vocal_polish_config(preset: VocalPolishPreset) -> VocalPolishConfig {
    let kind: project_adapter::PolishPresetKind = preset.into();
    let (pitch_amount, pitch_speed, clarity, reverb, high_note_support, room_clarity) =
        project_adapter::VocalPolishSettings::preset_slider_defaults(kind);
    let mix_glue = project_adapter::VocalPolishSettings::preset_default_mix_glue(kind);
    VocalPolishConfig {
        enabled: true,
        preset,
        key_root: None,
        scale: MusicalScale::Major,
        key_manual: false,
        pitch_amount: pitch_amount as f32,
        pitch_speed: pitch_speed as f32,
        clarity: clarity as f32,
        reverb: reverb as f32,
        high_note_support: high_note_support as f32,
        room_clarity: room_clarity as f32,
        mix_glue: mix_glue as f32,
        note_edits: Vec::new(),
    }
}

/// Atomically persists vocal polish state and toggle in `project.json` without touching raw WAVs.
#[uniffi::export]
pub fn save_project_vocal_polish_state(
    bundle_path: String,
    config: VocalPolishConfig,
) -> Result<ProjectSummary, BridgeError> {
    let settings = settings_from_config(&config);
    project_adapter::validate_polish_settings(&settings)?;
    let record = project_adapter::save_manifest_polish(
        &FsProjectRepository,
        &bundle_path,
        config.enabled,
        &settings,
    )?;
    Ok(summary_from_record(bundle_path, record))
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct F0CacheFile {
    version: u32,
    source_kind: String,
    sample_rate_hz: u32,
    total_frames: u64,
    source_len_bytes: u64,
    source_mtime_secs: u64,
    source_mtime_nanos: u32,
    frames: Vec<[f32; 2]>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct RefF0CacheFile {
    version: u32,
    sample_rate_hz: u32,
    bgm_raw_len_bytes: u64,
    bgm_raw_mtime_secs: u64,
    bgm_raw_mtime_nanos: u32,
    bgm_inst_len_bytes: u64,
    bgm_inst_mtime_secs: u64,
    bgm_inst_mtime_nanos: u32,
    hop_ms: f64,
    frames: Vec<[f32; 2]>,
}

fn file_stamp(path: &Path) -> (u64, u64, u32) {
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

fn read_wav_mono(path: &Path) -> Result<(Vec<f32>, u32, u64), BridgeError> {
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

fn read_wav_interleaved_stereo(path: &Path) -> Result<(Vec<f32>, u32, u64), BridgeError> {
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

fn write_stereo_wav_atomic(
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
    let tmp_path = final_path.with_file_name(format!("{file_name}.{}.{seq}.tmp", std::process::id()));
    let write_res = (|| -> Result<(), BridgeError> {
        let mut writer =
            WavFloatWriter::create(&tmp_path, 2, sample_rate_hz).map_err(|_| BridgeError::IoFailure)?;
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

fn analysis_hop_for_rate(sample_rate_hz: u32) -> usize {
    if sample_rate_hz == 48_000 {
        480
    } else {
        (480.0 * f64::from(sample_rate_hz) / 48_000.0)
            .round()
            .max(1.0) as usize
    }
}

fn try_load_f0_cache(
    cache_path: &Path,
    source_kind: &str,
    sample_rate_hz: u32,
    total_frames: u64,
    stamp: (u64, u64, u32),
    hop_ms: f64,
) -> Option<Vec<pitch_adapter::PitchFrame>> {
    let bytes = std::fs::read(cache_path).ok()?;
    let parsed: F0CacheFile = serde_json::from_slice(&bytes).ok()?;
    if parsed.version != F0_CACHE_VERSION
        || parsed.source_kind != source_kind
        || parsed.sample_rate_hz != sample_rate_hz
        || parsed.total_frames != total_frames
        || parsed.source_len_bytes != stamp.0
        || parsed.source_mtime_secs != stamp.1
        || parsed.source_mtime_nanos != stamp.2
    {
        return None;
    }
    let expected = (total_frames as usize).div_ceil(analysis_hop_for_rate(sample_rate_hz));
    if parsed.frames.len() != expected {
        return None;
    }
    Some(
        parsed
            .frames
            .into_iter()
            .enumerate()
            .map(|(k, pair)| pitch_adapter::PitchFrame {
                time_ms: k as f64 * hop_ms,
                frequency_hz: if pair[0].is_finite() { pair[0] } else { 0.0 },
                confidence: if pair[1].is_finite() {
                    pair[1].clamp(0.0, 1.0)
                } else {
                    0.0
                },
            })
            .collect(),
    )
}

fn save_f0_cache(
    cache_path: &Path,
    source_kind: &str,
    sample_rate_hz: u32,
    total_frames: u64,
    stamp: (u64, u64, u32),
    frames: &[pitch_adapter::PitchFrame],
) {
    let payload = F0CacheFile {
        version: F0_CACHE_VERSION,
        source_kind: source_kind.to_owned(),
        sample_rate_hz,
        total_frames,
        source_len_bytes: stamp.0,
        source_mtime_secs: stamp.1,
        source_mtime_nanos: stamp.2,
        frames: frames
            .iter()
            .map(|f| [f.frequency_hz, f.confidence])
            .collect(),
    };
    if let Ok(bytes) = serde_json::to_vec(&payload) {
        let _ = write_bytes_atomic(cache_path, &bytes);
    }
}

fn load_or_extract_reference_vocal_f0(
    bundle_dir: &Path,
    bgm_raw_path: &Path,
    bgm_inst_path: &Path,
) -> Option<(Vec<pitch_adapter::PitchFrame>, f64)> {
    let raw_stamp = file_stamp(bgm_raw_path);
    let inst_stamp = file_stamp(bgm_inst_path);
    if raw_stamp.0 == 0 || inst_stamp.0 == 0 {
        return None;
    }

    let cache_path = bundle_dir.join(PITCH_REF_F0_CACHE_FILE);
    if let Ok(bytes) = std::fs::read(&cache_path)
        && let Ok(parsed) = serde_json::from_slice::<RefF0CacheFile>(&bytes)
        && parsed.version == REF_F0_CACHE_VERSION
        && parsed.bgm_raw_len_bytes == raw_stamp.0
        && parsed.bgm_raw_mtime_secs == raw_stamp.1
        && parsed.bgm_raw_mtime_nanos == raw_stamp.2
        && parsed.bgm_inst_len_bytes == inst_stamp.0
        && parsed.bgm_inst_mtime_secs == inst_stamp.1
        && parsed.bgm_inst_mtime_nanos == inst_stamp.2
        && parsed.hop_ms.is_finite()
        && parsed.hop_ms > 0.0
        && !parsed.frames.is_empty()
    {
        let hop_ms = parsed.hop_ms;
        let frames = parsed
            .frames
            .into_iter()
            .enumerate()
            .map(|(k, pair)| pitch_adapter::PitchFrame {
                time_ms: k as f64 * hop_ms,
                frequency_hz: if pair[0].is_finite() { pair[0] } else { 0.0 },
                confidence: if pair[1].is_finite() {
                    pair[1].clamp(0.0, 1.0)
                } else {
                    0.0
                },
            })
            .collect();
        return Some((frames, hop_ms));
    }

    let (bgm_raw, raw_sr, _) = read_wav_mono(bgm_raw_path).ok()?;
    let (bgm_inst, inst_sr, _) = read_wav_mono(bgm_inst_path).ok()?;
    if raw_sr == 0 || raw_sr != inst_sr {
        return None;
    }
    let min_len = bgm_raw.len().min(bgm_inst.len());
    if min_len == 0 {
        return None;
    }

    let mut orig_vocal = Vec::with_capacity(min_len);
    for i in 0..min_len {
        let diff = bgm_raw[i] - bgm_inst[i];
        orig_vocal.push(if diff.is_finite() { diff } else { 0.0 });
    }

    let ref_hop = analysis_hop_for_rate(raw_sr);
    let ref_hop_ms = ref_hop as f64 * 1000.0 / f64::from(raw_sr);
    let ref_rms = mix_adapter::measure_active_rms(&orig_vocal, raw_sr).ok()?;

    let frames = if ref_rms > MIN_REF_VOCAL_ACTIVE_RMS {
        let estimator = YinViterbiPitchEstimator::new();
        let estimated = pitch_adapter::estimate_f0(&estimator, &orig_vocal, raw_sr).ok()?;
        if !estimated.is_empty() {
            let payload = RefF0CacheFile {
                version: REF_F0_CACHE_VERSION,
                sample_rate_hz: raw_sr,
                bgm_raw_len_bytes: raw_stamp.0,
                bgm_raw_mtime_secs: raw_stamp.1,
                bgm_raw_mtime_nanos: raw_stamp.2,
                bgm_inst_len_bytes: inst_stamp.0,
                bgm_inst_mtime_secs: inst_stamp.1,
                bgm_inst_mtime_nanos: inst_stamp.2,
                hop_ms: ref_hop_ms,
                frames: estimated
                    .iter()
                    .map(|f| [f.frequency_hz, f.confidence])
                    .collect(),
            };
            if let Ok(bytes) = serde_json::to_vec(&payload) {
                let _ = write_bytes_atomic(&cache_path, &bytes);
            }
        }
        estimated
    } else {
        Vec::new()
    };

    Some((frames, ref_hop_ms))
}

fn dominant_key_from_segments(
    segments: &[pitch_adapter::KeySegment],
) -> (u8, MusicalScale) {
    let mut totals = [(0.0_f64, 0_u8, MusicalScale::Major); 36];
    for (idx, slot) in totals.iter_mut().enumerate() {
        slot.1 = (idx % 12) as u8;
        slot.2 = match idx / 12 {
            0 => MusicalScale::Major,
            1 => MusicalScale::Minor,
            _ => MusicalScale::Chromatic,
        };
    }
    for seg in segments {
        let scale_idx = match seg.scale {
            pitch_adapter::ScaleKind::Major => 0,
            pitch_adapter::ScaleKind::Minor => 1,
            pitch_adapter::ScaleKind::Chromatic => 2,
        };
        let key_idx = scale_idx * 12 + usize::from(seg.root_pc % 12);
        let span = (seg.end_ms - seg.start_ms).max(0.0);
        if span.is_finite() {
            totals[key_idx].0 += span;
        }
    }
    let dominant = totals
        .iter()
        .max_by(|a, b| a.0.total_cmp(&b.0))
        .copied()
        .unwrap_or((0.0, 0, MusicalScale::Major));
    (dominant.1, dominant.2)
}

fn lookup_projected_reference_midi(
    ref_frames: &[pitch_adapter::PitchFrame],
    ref_hop_ms: f64,
    bgm_time_ms: f64,
    singer_midi: Option<f32>,
) -> Option<f32> {
    if ref_frames.is_empty() || !ref_hop_ms.is_finite() || ref_hop_ms <= 0.0 || !bgm_time_ms.is_finite() {
        return None;
    }
    let idx_f = (bgm_time_ms / ref_hop_ms).round();
    if idx_f < 0.0 || idx_f >= ref_frames.len() as f64 {
        return None;
    }
    let idx = idx_f as usize;
    let rf = ref_frames[idx];
    if !rf.frequency_hz.is_finite() || rf.frequency_hz <= 0.0 || rf.confidence < 0.50 {
        return None;
    }
    let raw_ref = pitch_adapter::hz_to_midi(rf.frequency_hz);
    if !raw_ref.is_finite() || raw_ref <= 0.0 {
        return None;
    }
    if let Some(anchor) = singer_midi {
        let octave_shift = 12.0 * ((anchor - raw_ref) / 12.0).round();
        let projected = raw_ref + octave_shift;
        if projected.is_finite() {
            Some(projected)
        } else {
            Some(raw_ref)
        }
    } else {
        Some(raw_ref)
    }
}

fn rms_to_db(rms: f64) -> f64 {
    if rms.is_finite() && rms > 1e-6 {
        20.0 * rms.log10()
    } else {
        -120.0
    }
}

fn downsample_contour(
    frames: &[pitch_adapter::PitchFrame],
    target_midi: &[f32],
    ref_frames: &[pitch_adapter::PitchFrame],
    ref_hop_ms: f64,
    alignment_offset_ms: f64,
    singer_median_midi: Option<f32>,
) -> Vec<PitchContourPoint> {
    if frames.is_empty() {
        return Vec::new();
    }
    let step = frames.len().div_ceil(MAX_CONTOUR_POINTS).max(1);
    let mut out = Vec::with_capacity(frames.len().div_ceil(step));
    for i in (0..frames.len()).step_by(step) {
        let frame = frames[i];
        let voiced =
            frame.frequency_hz.is_finite() && frame.frequency_hz > 0.0 && frame.confidence >= 0.45;
        let raw_midi = if voiced {
            pitch_adapter::hz_to_midi(frame.frequency_hz)
        } else {
            0.0
        };
        let tgt = target_midi.get(i).copied().unwrap_or(raw_midi);
        let anchor = if voiced && raw_midi > 0.0 {
            Some(raw_midi)
        } else {
            singer_median_midi
        };
        let reference_midi = lookup_projected_reference_midi(
            ref_frames,
            ref_hop_ms,
            frame.time_ms + alignment_offset_ms,
            anchor,
        );
        out.push(PitchContourPoint {
            time_ms: frame.time_ms,
            raw_midi,
            target_midi: if voiced && tgt.is_finite() && tgt > 0.0 {
                tgt
            } else {
                raw_midi
            },
            voiced,
            reference_midi,
        });
    }
    out
}

#[derive(Clone)]
struct VocalPolishStage {
    record: project_adapter::ProjectRecord,
    vocal_mono: Vec<f32>,
    tuned_mono: Vec<f32>,
    sample_rate_hz: u32,
    hop: usize,
    frame_f0_hz: Vec<f32>,
    frame_conf: Vec<f32>,
    sibilant_prob: Vec<f32>,
    offset_ms: f64,
    detected_root: u8,
    detected_scale: MusicalScale,
    detected_confidence: f32,
    median_abs_cents_before: f32,
    median_abs_cents_after: f32,
    bgm_rms_db: Option<f64>,
    cached_bgm_mono: Option<(Vec<f32>, u32)>,
    used_f0_cache: bool,
    used_clean_vocal_source: bool,
    notes: Vec<DetectedVocalNote>,
    contour: Vec<PitchContourPoint>,
}

#[derive(Clone, PartialEq, Eq)]
struct VoxGlueStageKey {
    bundle_path: String,
    used_clean_vocal_source: bool,
    vocal_stamp: (u64, u64, u32),
    bgm_raw_stamp: (u64, u64, u32),
    bgm_inst_stamp: (u64, u64, u32),
    alignment_offset_bits: u64,
    original_vocal_mix_bits: u64,
    key_root: Option<u8>,
    key_manual: bool,
    scale: u8,
    pitch_amount_bits: u32,
    pitch_speed_bits: u32,
    high_note_support_bits: u32,
    room_clarity_bits: u32,
    note_edits: Vec<(u32, i32, u8)>,
    key_segments: Vec<(u64, u64, u8, u8)>,
    bgm_lufs_db_bits: Option<u64>,
}

struct CachedVoxGlueStage {
    key: VoxGlueStageKey,
    stage: VocalPolishStage,
    pre_anchor_gain: f32,
    window_count: u32,
    features_flat: Vec<f32>,
    window_weights: Vec<f32>,
}

static LAST_VOXGLUE_STAGE: Mutex<Option<CachedVoxGlueStage>> = Mutex::new(None);

#[allow(clippy::too_many_arguments)]
fn build_voxglue_stage_key(
    bundle_path: &str,
    record: &project_adapter::ProjectRecord,
    used_clean_vocal_source: bool,
    vocal_stamp: (u64, u64, u32),
    bgm_raw_stamp: (u64, u64, u32),
    bgm_inst_stamp: (u64, u64, u32),
    config: &VocalPolishConfig,
    key_segments: &[KeySegmentInput],
    bgm_lufs_db: Option<f64>,
) -> VoxGlueStageKey {
    VoxGlueStageKey {
        bundle_path: bundle_path.to_owned(),
        used_clean_vocal_source,
        vocal_stamp,
        bgm_raw_stamp,
        bgm_inst_stamp,
        alignment_offset_bits: record.alignment_offset_ms.to_bits(),
        original_vocal_mix_bits: record.original_vocal_mix.to_bits(),
        key_root: config.key_root,
        key_manual: config.key_manual,
        scale: config.scale as u8,
        pitch_amount_bits: config.pitch_amount.to_bits(),
        pitch_speed_bits: config.pitch_speed.to_bits(),
        high_note_support_bits: config.high_note_support.to_bits(),
        room_clarity_bits: config.room_clarity.to_bits(),
        note_edits: config
            .note_edits
            .iter()
            .map(|e| (e.note_id, e.semitone_offset, e.mode as u8))
            .collect(),
        key_segments: key_segments
            .iter()
            .map(|s| {
                (
                    s.start_ms.to_bits(),
                    s.end_ms.to_bits(),
                    s.root_pitch_class,
                    s.scale as u8,
                )
            })
            .collect(),
        bgm_lufs_db_bits: bgm_lufs_db.map(f64::to_bits),
    }
}

fn prepare_vocal_polish_stage(
    bundle_path: &str,
    config: &VocalPolishConfig,
    key_segments: &[KeySegmentInput],
    bgm_lufs_db: Option<f64>,
    use_clean_vocal: bool,
) -> Result<VocalPolishStage, BridgeError> {
    let (_, record) = project_adapter::load_manifest(&FsProjectRepository, bundle_path)?;
    let bundle_dir = Path::new(bundle_path);
    let used_clean_vocal_source = use_clean_vocal && record.has_clean_vocal;
    let (source_path, source_kind) = if used_clean_vocal_source {
        (bundle_dir.join(VOCAL_CLEAN_CACHE_FILE), "clean")
    } else {
        (bundle_dir.join("vocal_raw.wav"), "raw")
    };

    let (vocal_mono, sample_rate_hz, total_frames) = read_wav_mono(&source_path)?;
    let hop = analysis_hop_for_rate(sample_rate_hz);
    let hop_ms = hop as f64 * 1000.0 / f64::from(sample_rate_hz);
    let duration_ms = total_frames as f64 * 1000.0 / f64::from(sample_rate_hz);
    let stamp = file_stamp(&source_path);
    let cache_path = bundle_dir.join(PITCH_F0_CACHE_FILE);

    let (frames, used_f0_cache) = if let Some(cached) =
        try_load_f0_cache(&cache_path, source_kind, sample_rate_hz, total_frames, stamp, hop_ms)
    {
        (cached, true)
    } else {
        let estimator = YinViterbiPitchEstimator::new();
        let estimated = pitch_adapter::estimate_f0(&estimator, &vocal_mono, sample_rate_hz)?;
        save_f0_cache(
            &cache_path,
            source_kind,
            sample_rate_hz,
            total_frames,
            stamp,
            &estimated,
        );
        (estimated, false)
    };

    let sibilant_prob = compute_sibilant_mask(&vocal_mono, sample_rate_hz, hop, &frames);

    let (ref_frames, ref_hop_ms) = if record.has_bgm && record.has_bgm_instrumental {
        load_or_extract_reference_vocal_f0(
            bundle_dir,
            &bundle_dir.join("bgm_raw.wav"),
            &bundle_dir.join(BGM_INSTRUMENTAL_CACHE_FILE),
        )
        .unwrap_or_else(|| (Vec::new(), hop_ms))
    } else {
        (Vec::new(), hop_ms)
    };

    let sanitized_hints: Vec<pitch_adapter::KeySegment> = key_segments
        .iter()
        .filter(|seg| {
            seg.start_ms.is_finite()
                && seg.end_ms.is_finite()
                && seg.end_ms > seg.start_ms
                && seg.root_pitch_class < 12
        })
        .map(|seg| pitch_adapter::KeySegment {
            start_ms: seg.start_ms.max(0.0),
            end_ms: seg.end_ms,
            root_pc: seg.root_pitch_class,
            scale: seg.scale.into(),
        })
        .collect();

    let mut cached_bgm_mono: Option<(Vec<f32>, u32)> = None;
    let load_bgm_if_needed = |slot: &mut Option<(Vec<f32>, u32)>| {
        if slot.is_none() && record.has_bgm {
            let bgm_path = if record.has_bgm_instrumental {
                bundle_dir.join(BGM_INSTRUMENTAL_CACHE_FILE)
            } else {
                bundle_dir.join("bgm_raw.wav")
            };
            if let Ok((samples, sr, _)) = read_wav_mono(&bgm_path) {
                *slot = Some((samples, sr));
            }
        }
    };

    let mut bgm_timeline_keys: Vec<pitch_adapter::KeySegment> = Vec::new();
    let mut bgm_chords: Vec<pitch_adapter::ChordFrame> = Vec::new();
    if record.has_bgm {
        load_bgm_if_needed(&mut cached_bgm_mono);
        if let Some((bgm, bgm_sr)) = cached_bgm_mono.as_ref() {
            let analyzer = ChromaKeyAnalyzer::new();
            if let Ok((segs, chords)) = analyzer.analyze_timeline(bgm, *bgm_sr) {
                bgm_timeline_keys = segs;
                bgm_chords = chords;
            }
        }
    }

    let offset_ms = if record.alignment_offset_ms.is_finite() {
        record.alignment_offset_ms
    } else {
        0.0
    };

    let (active_segments, detected_root, detected_scale, detected_confidence) = if config.key_manual
    {
        let root = config.key_root.unwrap_or(0) % 12;
        let seg = pitch_adapter::KeySegment {
            start_ms: 0.0,
            end_ms: duration_ms.max(1.0),
            root_pc: root,
            scale: config.scale.into(),
        };
        (vec![seg], root, config.scale, 1.0_f32)
    } else if !sanitized_hints.is_empty() {
        let (dom_root, dom_scale) = dominant_key_from_segments(&sanitized_hints);
        (sanitized_hints, dom_root, dom_scale, 0.90_f32)
    } else if !bgm_timeline_keys.is_empty() {
        let mut shifted: Vec<pitch_adapter::KeySegment> = bgm_timeline_keys
            .iter()
            .filter_map(|seg| {
                let s = (seg.start_ms - offset_ms).max(0.0);
                let e = (seg.end_ms - offset_ms).min(duration_ms.max(1.0));
                (e > s).then_some(pitch_adapter::KeySegment {
                    start_ms: s,
                    end_ms: e,
                    root_pc: seg.root_pc,
                    scale: seg.scale,
                })
            })
            .collect();
        if let Some(first) = shifted.first_mut() {
            first.start_ms = 0.0;
        }
        if let Some(last) = shifted.last_mut() {
            last.end_ms = duration_ms.max(1.0);
        }
        if shifted.is_empty() {
            let est = cached_bgm_mono
                .as_ref()
                .and_then(|(bgm, bgm_sr)| {
                    let analyzer = ChromaKeyAnalyzer::new();
                    pitch_adapter::estimate_key_from_audio(&analyzer, bgm, *bgm_sr).ok()
                })
                .filter(|key| key.confidence > 0.05)
                .unwrap_or_else(|| pitch_adapter::estimate_key_from_frames(&frames));
            let scale = if est.is_minor {
                MusicalScale::Minor
            } else {
                MusicalScale::Major
            };
            let root = est.root_pc();
            let seg = pitch_adapter::KeySegment {
                start_ms: 0.0,
                end_ms: duration_ms.max(1.0),
                root_pc: root,
                scale: scale.into(),
            };
            (vec![seg], root, scale, est.confidence.clamp(0.0, 1.0))
        } else {
            let (dom_root, dom_scale) = dominant_key_from_segments(&shifted);
            let conf = cached_bgm_mono
                .as_ref()
                .and_then(|(bgm, bgm_sr)| {
                    let analyzer = ChromaKeyAnalyzer::new();
                    pitch_adapter::estimate_key_from_audio(&analyzer, bgm, *bgm_sr).ok()
                })
                .map_or(0.80_f32, |k| k.confidence.clamp(0.25, 1.0));
            (shifted, dom_root, dom_scale, conf)
        }
    } else {
        let est = pitch_adapter::estimate_key_from_frames(&frames);
        let scale = if est.is_minor {
            MusicalScale::Minor
        } else {
            MusicalScale::Major
        };
        let root = est.root_pc();
        let seg = pitch_adapter::KeySegment {
            start_ms: 0.0,
            end_ms: duration_ms.max(1.0),
            root_pc: root,
            scale: scale.into(),
        };
        (vec![seg], root, scale, est.confidence.clamp(0.0, 1.0))
    };

    let bgm_rms_db = match bgm_lufs_db {
        Some(db) if db.is_finite() && db > -90.0 && db < 12.0 => Some(db),
        _ => {
            load_bgm_if_needed(&mut cached_bgm_mono);
            cached_bgm_mono.as_ref().and_then(|(bgm, bgm_sr)| {
                mix_adapter::measure_active_rms(bgm, *bgm_sr)
                    .ok()
                    .filter(|&r| r.is_finite() && r > 1e-6)
                    .map(rms_to_db)
            })
        }
    };

    let overrides: Vec<pitch_adapter::NoteOverride> = config
        .note_edits
        .iter()
        .map(|e| pitch_adapter::NoteOverride {
            note_id: e.note_id,
            semitone_offset: e.semitone_offset,
            mode: e.mode.into(),
        })
        .collect();
    let chromatic_guard = config.pitch_speed < 0.85;
    let ref_guide = pitch_adapter::ReferenceMelodyConfig {
        ref_frames: &ref_frames,
        ref_hop_ms,
        alignment_offset_ms: offset_ms,
        high_note_support: config.high_note_support,
    };
    let notes = pitch_adapter::segment_detected_notes_guided(
        &frames,
        &active_segments,
        &bgm_chords,
        Some(ref_guide),
        &overrides,
        hop_ms,
        chromatic_guard,
    );
    let tune_params = pitch_adapter::PitchTuneParams {
        amount: config.pitch_amount,
        speed: config.pitch_speed,
        key_segments: active_segments,
        overrides,
    };
    let curve_v2_params = pitch_adapter::PitchCurveV2Params {
        base: &tune_params,
        high_note_support: config.high_note_support,
        sibilant_prob: &sibilant_prob,
    };
    let curve_v2 = pitch_adapter::build_pitch_curve_v2(&frames, &notes, &curve_v2_params, hop_ms);
    let curve = curve_v2.base;
    let formant_ratios = curve_v2.formant_ratios;

    let purified_vocal = if config.room_clarity > 1e-4 {
        mix_adapter::purify_vocal_room(
            &SpectralRoomPurifier,
            &vocal_mono,
            sample_rate_hz,
            config.room_clarity,
        )?
    } else {
        vocal_mono.clone()
    };

    let frame_f0_hz: Vec<f32> = frames.iter().map(|f| f.frequency_hz).collect();
    let frame_conf: Vec<f32> = frames.iter().map(|f| f.confidence).collect();

    let needs_pitch_shift = config.pitch_amount > 1e-4
        && curve.ratios.iter().any(|&r| (r - 1.0).abs() > 1e-4);
    let needs_formant_shift = config.high_note_support > 1e-4
        && formant_ratios.iter().any(|&g| (g - 1.0).abs() > 1e-4);
    let tuned_mono = if needs_pitch_shift || needs_formant_shift {
        let shifter = FormantPreservingPitchShifter::new();
        shifter.shift_mono_v2(
            &purified_vocal,
            sample_rate_hz,
            &frame_f0_hz,
            &curve.ratios,
            Some(&formant_ratios),
            Some(&sibilant_prob),
            hop,
        )
    } else {
        purified_vocal
    };

    let mut voiced_midis_for_anchor: Vec<f32> = frames
        .iter()
        .filter(|f| f.frequency_hz.is_finite() && f.frequency_hz > 0.0 && f.confidence >= 0.45)
        .map(|f| pitch_adapter::hz_to_midi(f.frequency_hz))
        .filter(|m| m.is_finite() && *m > 0.0)
        .collect();
    let singer_median_midi = if voiced_midis_for_anchor.is_empty() {
        None
    } else {
        voiced_midis_for_anchor.sort_by(f32::total_cmp);
        Some(voiced_midis_for_anchor[voiced_midis_for_anchor.len() / 2])
    };

    let out_notes = notes
        .into_iter()
        .map(|n| DetectedVocalNote {
            note_id: n.note_id,
            start_ms: n.start_ms,
            end_ms: n.end_ms,
            median_midi: n.median_midi,
            auto_target_midi: n.auto_target_midi,
            effective_target_midi: n.effective_target_midi,
            mode: n.mode.into(),
            chromatic_preserved: n.chromatic_preserved,
            reference_midi: n.reference_midi,
        })
        .collect();
    let contour = downsample_contour(
        &frames,
        &curve.target_midi,
        &ref_frames,
        ref_hop_ms,
        offset_ms,
        singer_median_midi,
    );

    Ok(VocalPolishStage {
        record,
        vocal_mono,
        tuned_mono,
        sample_rate_hz,
        hop,
        frame_f0_hz,
        frame_conf,
        sibilant_prob,
        offset_ms,
        detected_root,
        detected_scale,
        detected_confidence,
        median_abs_cents_before: curve.median_abs_cents_before,
        median_abs_cents_after: curve.median_abs_cents_after,
        bgm_rms_db,
        cached_bgm_mono,
        used_f0_cache,
        used_clean_vocal_source,
        notes: out_notes,
        contour,
    })
}

fn load_aligned_effective_bgm_stereo(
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

/// Renders non-destructive pitch-aware Vocal Engine v2 (room purification, guided 3-way
/// auto-tune, true-cepstral formant-compensated pitch shifting, high-note support, and
/// harmonic air polish) to `render_cache/vocal_polished.wav`, caching F0 frames in
/// `render_cache/pitch_f0_cache.json` and optional reference F0 in
/// `render_cache/pitch_ref_f0_cache.json`.
#[uniffi::export]
pub fn render_project_vocal_polish(
    bundle_path: String,
    config: VocalPolishConfig,
    key_segments: Vec<KeySegmentInput>,
    bgm_lufs_db: Option<f64>,
    use_clean_vocal: bool,
) -> Result<VocalPolishResult, BridgeError> {
    let started = Instant::now();
    let base_settings = settings_from_config(&config);
    project_adapter::validate_polish_settings(&base_settings)?;

    let stage = prepare_vocal_polish_stage(
        &bundle_path,
        &config,
        &key_segments,
        bgm_lufs_db,
        use_clean_vocal,
    )?;
    let bundle_dir = Path::new(&bundle_path);
    let sample_rate_hz = stage.sample_rate_hz;
    let offset_frames = ms_to_frames(stage.offset_ms, sample_rate_hz);

    let preset_defaults = mix_adapter::VocalPolishChainParams::for_preset(config.preset.into());
    let chain_v2_params = mix_adapter::VocalChainV2Params {
        base: mix_adapter::VocalPolishChainParams {
            preset_warmth: preset_defaults.preset_warmth,
            clarity: config.clarity,
            reverb: config.reverb,
            denoise: preset_defaults.denoise,
        },
        high_note_support: config.high_note_support,
        room_clarity: config.room_clarity,
        mix_glue: config.mix_glue,
    };
    let telemetry = mix_adapter::VocalPitchTelemetry {
        hop_samples: stage.hop,
        frame_f0_hz: &stage.frame_f0_hz,
        frame_voiced_conf: &stage.frame_conf,
        frame_sibilant_prob: &stage.sibilant_prob,
    };

    let aligned_bgm_mono = if stage.record.has_bgm && config.mix_glue > 1e-4 {
        stage
            .cached_bgm_mono
            .as_ref()
            .filter(|(_, bgm_sr)| *bgm_sr == sample_rate_hz)
            .map(|(bgm, _)| {
                let mut aligned = vec![0.0_f32; stage.tuned_mono.len()];
                let bgm_len = bgm.len() as i64;
                for (v_idx, slot) in aligned.iter_mut().enumerate() {
                    let b_idx = v_idx as i64 + offset_frames;
                    if b_idx >= 0 && b_idx < bgm_len {
                        *slot = bgm[b_idx as usize];
                    }
                }
                aligned
            })
    } else {
        None
    };
    let bgm_glue_ctx = aligned_bgm_mono.as_deref().map(|aligned| {
        mix_adapter::AccompanimentGlueContext {
            aligned_bgm_mono: aligned,
            bgm_sample_rate_hz: sample_rate_hz,
        }
    });

    let polished_stereo = mix_adapter::polish_vocal_glued(
        &StudioVocalChainProcessor,
        &stage.tuned_mono,
        sample_rate_hz,
        &chain_v2_params,
        Some(&telemetry),
        bgm_glue_ctx.as_ref(),
    )?;
    drop(aligned_bgm_mono);

    let polished_path = bundle_dir.join(VOCAL_POLISHED_CACHE_FILE);
    write_stereo_wav_atomic(&polished_path, sample_rate_hz, &polished_stereo)?;

    let active_vocal_rms = mix_adapter::measure_active_rms(&stage.vocal_mono, sample_rate_hz)?;
    let polished_mid: Vec<f32> = polished_stereo
        .as_chunks::<2>()
        .0
        .iter()
        .map(|lr| 0.5 * (lr[0] + lr[1]))
        .collect();
    drop(polished_stereo);
    let measured_post_rms = mix_adapter::measure_active_rms(&polished_mid, sample_rate_hz)
        .ok()
        .filter(|&r| r.is_finite() && r > 1e-6)
        .unwrap_or_else(|| active_vocal_rms * 10_f64.powf(1.2 / 20.0));
    let balance = mix_adapter::recommend_glued_auto_balance(
        measured_post_rms,
        stage.bgm_rms_db,
        config.mix_glue,
    );

    let bgm_raw_glued_path = bundle_dir.join(BGM_RAW_GLUED_CACHE_FILE);
    let bgm_inst_glued_path = bundle_dir.join(BGM_INST_GLUED_CACHE_FILE);
    if stage.record.has_bgm && config.enabled && config.mix_glue > 1e-4 && sample_rate_hz == 48_000
    {
        let raw_carved_ok = read_wav_interleaved_stereo(&bundle_dir.join("bgm_raw.wav"))
            .ok()
            .filter(|(_, bgm_sr, _)| *bgm_sr == sample_rate_hz)
            .and_then(|(bgm_raw_stereo, _, _)| {
                mix_adapter::carve_accompaniment_pocket(
                    &StudioVocalChainProcessor,
                    &bgm_raw_stereo,
                    &polished_mid,
                    sample_rate_hz,
                    offset_frames,
                    config.mix_glue,
                )
                .ok()
            })
            .is_some_and(|carved_raw| {
                write_stereo_wav_atomic(&bgm_raw_glued_path, sample_rate_hz, &carved_raw).is_ok()
            });
        if !raw_carved_ok {
            let _ = std::fs::remove_file(&bgm_raw_glued_path);
            log_event(
                LogLevel::Warn,
                "singee-bridge",
                "bgm_pocket_carve",
                "fallback_uncarved",
                0,
            );
        }

        if stage.record.has_bgm_instrumental {
            let inst_carved_ok =
                read_wav_interleaved_stereo(&bundle_dir.join(BGM_INSTRUMENTAL_CACHE_FILE))
                    .ok()
                    .filter(|(_, inst_sr, _)| *inst_sr == sample_rate_hz)
                    .and_then(|(bgm_inst_stereo, _, _)| {
                        mix_adapter::carve_accompaniment_pocket(
                            &StudioVocalChainProcessor,
                            &bgm_inst_stereo,
                            &polished_mid,
                            sample_rate_hz,
                            offset_frames,
                            config.mix_glue,
                        )
                        .ok()
                    })
                    .is_some_and(|carved_inst| {
                        write_stereo_wav_atomic(&bgm_inst_glued_path, sample_rate_hz, &carved_inst)
                            .is_ok()
                    });
            if !inst_carved_ok {
                let _ = std::fs::remove_file(&bgm_inst_glued_path);
                log_event(
                    LogLevel::Warn,
                    "singee-bridge",
                    "bgm_pocket_carve",
                    "fallback_uncarved",
                    0,
                );
            }
        } else {
            let _ = std::fs::remove_file(&bgm_inst_glued_path);
        }
    } else {
        let _ = std::fs::remove_file(&bgm_raw_glued_path);
        let _ = std::fs::remove_file(&bgm_inst_glued_path);
    }

    let mut persisted_settings = base_settings;
    if !persisted_settings.key_manual {
        persisted_settings.key_root = Some(stage.detected_root);
        persisted_settings.scale = stage.detected_scale.into();
    }
    let updated_record = project_adapter::save_manifest_polish(
        &FsProjectRepository,
        &bundle_path,
        config.enabled,
        &persisted_settings,
    )?;
    let summary = summary_from_record(bundle_path, updated_record);

    Ok(VocalPolishResult {
        summary,
        detected_key_root_pitch_class: stage.detected_root,
        detected_scale: stage.detected_scale,
        detected_key_confidence: stage.detected_confidence,
        median_abs_cents_before: stage.median_abs_cents_before,
        median_abs_cents_after: stage.median_abs_cents_after,
        active_vocal_rms_db: rms_to_db(active_vocal_rms),
        bgm_rms_db: stage.bgm_rms_db,
        recommended_vocal_gain_db: balance.vocal_gain_db,
        recommended_bgm_gain_db: balance.bgm_gain_db,
        used_f0_cache: stage.used_f0_cache,
        used_clean_vocal_source: stage.used_clean_vocal_source,
        render_duration_ms: started.elapsed().as_millis() as u64,
        notes: stage.notes,
        contour: stage.contour,
    })
}

/// Prepares pitch-corrected vocal audio and extracts song-anchored 171-dim 50 Hz sliding-window
/// features for external VoxGlue v4 neural inference (`CoreAI` on Apple 27, `ONNX Runtime` on Android).
#[uniffi::export]
pub fn prepare_project_voxglue_job(
    bundle_path: String,
    config: VocalPolishConfig,
    key_segments: Vec<KeySegmentInput>,
    bgm_lufs_db: Option<f64>,
    use_clean_vocal: bool,
) -> Result<VoxGluePreparedJob, BridgeError> {
    let base_settings = settings_from_config(&config);
    project_adapter::validate_polish_settings(&base_settings)?;

    let (_, record) = project_adapter::load_manifest(&FsProjectRepository, &bundle_path)?;
    if !record.has_bgm || record.sample_rate_hz != mix_adapter::VOXGLUE_V4_SAMPLE_RATE_HZ {
        return Err(BridgeError::InvalidState);
    }

    let bundle_dir = Path::new(&bundle_path);
    let used_clean = use_clean_vocal && record.has_clean_vocal;
    let vocal_path = if used_clean {
        bundle_dir.join(VOCAL_CLEAN_CACHE_FILE)
    } else {
        bundle_dir.join("vocal_raw.wav")
    };
    let stage_key = build_voxglue_stage_key(
        &bundle_path,
        &record,
        used_clean,
        file_stamp(&vocal_path),
        file_stamp(&bundle_dir.join("bgm_raw.wav")),
        file_stamp(&bundle_dir.join(BGM_INSTRUMENTAL_CACHE_FILE)),
        &config,
        &key_segments,
        bgm_lufs_db,
    );

    {
        let guard = LAST_VOXGLUE_STAGE
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if let Some(cached) = guard.as_ref()
            && cached.key == stage_key
        {
            return Ok(VoxGluePreparedJob {
                window_count: cached.window_count,
                window_frames: mix_adapter::VOXGLUE_V4_WINDOW_FRAMES as u32,
                feature_dim: mix_adapter::VOXGLUE_V4_FEATURE_DIM as u32,
                features_flat: cached.features_flat.clone(),
                window_weights: cached.window_weights.clone(),
                used_clean_vocal_source: cached.stage.used_clean_vocal_source,
            });
        }
    }

    let stage = prepare_vocal_polish_stage(
        &bundle_path,
        &config,
        &key_segments,
        bgm_lufs_db,
        use_clean_vocal,
    )?;
    if stage.sample_rate_hz != mix_adapter::VOXGLUE_V4_SAMPLE_RATE_HZ {
        return Err(BridgeError::InvalidArgument);
    }
    let offset_frames = ms_to_frames(stage.offset_ms, stage.sample_rate_hz);
    let aligned_bgm_stereo = load_aligned_effective_bgm_stereo(
        bundle_dir,
        &stage.record,
        stage.tuned_mono.len(),
        stage.sample_rate_hz,
        offset_frames,
    )?;

    let (anchored_vocal, pre_anchor_gain) = apply_vocal_pre_anchor_48k(
        &stage.tuned_mono,
        &aligned_bgm_stereo,
        stage.sample_rate_hz,
        VOXGLUE_V4_PRE_ANCHOR_TARGET_DB,
    );

    let batch = mix_adapter::extract_voxglue_v4_windows(
        &VoxGlueV4ConsoleProcessor,
        &anchored_vocal,
        &aligned_bgm_stereo,
        stage.sample_rate_hz,
    )?;
    drop(anchored_vocal);
    drop(aligned_bgm_stereo);

    let job = VoxGluePreparedJob {
        window_count: batch.window_count as u32,
        window_frames: batch.window_frames as u32,
        feature_dim: batch.feature_dim as u32,
        features_flat: batch.features_flat.clone(),
        window_weights: batch.window_weights.clone(),
        used_clean_vocal_source: stage.used_clean_vocal_source,
    };

    {
        let mut guard = LAST_VOXGLUE_STAGE
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        *guard = Some(CachedVoxGlueStage {
            key: stage_key,
            stage,
            pre_anchor_gain,
            window_count: batch.window_count as u32,
            features_flat: batch.features_flat,
            window_weights: batch.window_weights,
        });
    }

    Ok(job)
}

/// Applies predicted VoxGlue v4 automation curves through DiffVoxConsole v4 to write
/// `render_cache/vocal_polished.wav`, `render_cache/bgm_raw_glued.wav`, and optional
/// `render_cache/bgm_inst_glued.wav` atomically, updating `project.json` non-destructively.
#[uniffi::export]
pub fn render_project_voxglue_polish(
    bundle_path: String,
    config: VocalPolishConfig,
    key_segments: Vec<KeySegmentInput>,
    bgm_lufs_db: Option<f64>,
    use_clean_vocal: bool,
    curves: VoxGlueCurveInput,
) -> Result<VocalPolishResult, BridgeError> {
    let started = Instant::now();
    let base_settings = settings_from_config(&config);
    project_adapter::validate_polish_settings(&base_settings)?;

    let (_, record) = project_adapter::load_manifest(&FsProjectRepository, &bundle_path)?;
    if !record.has_bgm || record.sample_rate_hz != mix_adapter::VOXGLUE_V4_SAMPLE_RATE_HZ {
        return Err(BridgeError::InvalidState);
    }

    let bundle_dir = Path::new(&bundle_path);
    let used_clean = use_clean_vocal && record.has_clean_vocal;
    let vocal_path = if used_clean {
        bundle_dir.join(VOCAL_CLEAN_CACHE_FILE)
    } else {
        bundle_dir.join("vocal_raw.wav")
    };
    let stage_key = build_voxglue_stage_key(
        &bundle_path,
        &record,
        used_clean,
        file_stamp(&vocal_path),
        file_stamp(&bundle_dir.join("bgm_raw.wav")),
        file_stamp(&bundle_dir.join(BGM_INSTRUMENTAL_CACHE_FILE)),
        &config,
        &key_segments,
        bgm_lufs_db,
    );

    let (stage, pre_anchor_gain, window_weights) = {
        let cached = {
            let mut guard = LAST_VOXGLUE_STAGE
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            if guard.as_ref().is_some_and(|c| c.key == stage_key) {
                guard
                    .take()
                    .map(|c| (c.stage, c.pre_anchor_gain, c.window_weights))
            } else {
                None
            }
        };
        if let Some(hit) = cached {
            hit
        } else {
            let fresh = prepare_vocal_polish_stage(
                &bundle_path,
                &config,
                &key_segments,
                bgm_lufs_db,
                use_clean_vocal,
            )?;
            let offset_f = ms_to_frames(fresh.offset_ms, fresh.sample_rate_hz);
            let gain = load_aligned_effective_bgm_stereo(
                bundle_dir,
                &record,
                fresh.tuned_mono.len(),
                fresh.sample_rate_hz,
                offset_f,
            )
            .map(|bgm| {
                singee_mix::infra::compute_vocal_pre_anchor_gain_48k(
                    &fresh.tuned_mono,
                    &bgm,
                    fresh.sample_rate_hz,
                    VOXGLUE_V4_PRE_ANCHOR_TARGET_DB,
                )
            })
            .unwrap_or(1.0);
            let weights = vec![1.0_f32; curves.window_count as usize];
            (fresh, gain, weights)
        }
    };

    let sample_rate_hz = stage.sample_rate_hz;
    if sample_rate_hz != mix_adapter::VOXGLUE_V4_SAMPLE_RATE_HZ {
        return Err(BridgeError::InvalidArgument);
    }
    let offset_frames = ms_to_frames(stage.offset_ms, sample_rate_hz);

    let predictions = mix_adapter::VoxGlueCurvePredictions {
        window_count: curves.window_count as usize,
        rider_db_flat: curves.rider_db_flat,
        vocal_eq_db_flat: curves.vocal_eq_db_flat,
        bgm_mid_cut_db_flat: curves.bgm_mid_cut_db_flat,
        global_params_flat: curves.global_params_flat,
    };
    let controls = mix_adapter::VoxGlueRenderControls {
        mix_glue: config.mix_glue,
        clarity: config.clarity,
        reverb: config.reverb,
    };

    let anchored_vocal: Vec<f32> = stage
        .tuned_mono
        .iter()
        .map(|&s| s * pre_anchor_gain)
        .collect();
    let console_out = mix_adapter::render_voxglue_v4_vocal_and_curves(
        &VoxGlueV4ConsoleProcessor,
        &anchored_vocal,
        &window_weights,
        &predictions,
        &controls,
        sample_rate_hz,
    )?;
    drop(anchored_vocal);

    let polished_path = bundle_dir.join(VOCAL_POLISHED_CACHE_FILE);
    write_stereo_wav_atomic(&polished_path, sample_rate_hz, &console_out.vocal_wet_stereo)?;

    let active_vocal_rms = mix_adapter::measure_active_rms(&stage.vocal_mono, sample_rate_hz)?;
    let polished_mid: Vec<f32> = console_out
        .vocal_wet_stereo
        .as_chunks::<2>()
        .0
        .iter()
        .map(|lr| 0.5 * (lr[0] + lr[1]))
        .collect();
    let continuous_bgm_mid_cut_db = console_out.continuous_bgm_mid_cut_db;
    let locked_vocal_gain_db = console_out.locked_vocal_gain_db;
    let locked_bgm_gain_db = console_out.locked_bgm_gain_db;
    drop(console_out.vocal_wet_stereo);

    let measured_post_rms = mix_adapter::measure_active_rms(&polished_mid, sample_rate_hz)
        .ok()
        .filter(|&r| r.is_finite() && r > 1e-6)
        .unwrap_or_else(|| active_vocal_rms * 10_f64.powf(1.2 / 20.0));
    let mut balance = mix_adapter::recommend_glued_auto_balance(
        measured_post_rms,
        stage.bgm_rms_db,
        config.mix_glue,
    );
    // Gently fold VoxGlue's learned vocal-to-BGM pocket bias into auto-balance recommendation.
    let voxglue_pocket_bias = f64::from(
        (locked_vocal_gain_db - locked_bgm_gain_db).clamp(-6.0, 6.0),
    );
    let blend_w = f64::from(config.mix_glue.clamp(0.0, 1.0)) * 0.25;
    balance.vocal_gain_db = (balance.vocal_gain_db + blend_w * voxglue_pocket_bias).clamp(-15.0, 15.0);

    let bgm_raw_glued_path = bundle_dir.join(BGM_RAW_GLUED_CACHE_FILE);
    let bgm_inst_glued_path = bundle_dir.join(BGM_INST_GLUED_CACHE_FILE);
    if config.enabled && config.mix_glue > 1e-4 {
        let raw_carved_ok = read_wav_interleaved_stereo(&bundle_dir.join("bgm_raw.wav"))
            .ok()
            .filter(|(_, bgm_sr, _)| *bgm_sr == sample_rate_hz)
            .and_then(|(bgm_raw_stereo, _, _)| {
                mix_adapter::carve_voxglue_v4_bgm_pocket(
                    &VoxGlueV4ConsoleProcessor,
                    &bgm_raw_stereo,
                    &continuous_bgm_mid_cut_db,
                    stage.tuned_mono.len(),
                    offset_frames,
                    sample_rate_hz,
                )
                .ok()
            })
            .is_some_and(|carved_raw| {
                write_stereo_wav_atomic(&bgm_raw_glued_path, sample_rate_hz, &carved_raw).is_ok()
            });
        if !raw_carved_ok {
            let _ = std::fs::remove_file(&bgm_raw_glued_path);
            log_event(
                LogLevel::Warn,
                "singee-bridge",
                "bgm_pocket_carve",
                "fallback_uncarved",
                0,
            );
        }

        if stage.record.has_bgm_instrumental {
            let inst_carved_ok =
                read_wav_interleaved_stereo(&bundle_dir.join(BGM_INSTRUMENTAL_CACHE_FILE))
                    .ok()
                    .filter(|(_, inst_sr, _)| *inst_sr == sample_rate_hz)
                    .and_then(|(bgm_inst_stereo, _, _)| {
                        mix_adapter::carve_voxglue_v4_bgm_pocket(
                            &VoxGlueV4ConsoleProcessor,
                            &bgm_inst_stereo,
                            &continuous_bgm_mid_cut_db,
                            stage.tuned_mono.len(),
                            offset_frames,
                            sample_rate_hz,
                        )
                        .ok()
                    })
                    .is_some_and(|carved_inst| {
                        write_stereo_wav_atomic(&bgm_inst_glued_path, sample_rate_hz, &carved_inst)
                            .is_ok()
                    });
            if !inst_carved_ok {
                let _ = std::fs::remove_file(&bgm_inst_glued_path);
                log_event(
                    LogLevel::Warn,
                    "singee-bridge",
                    "bgm_pocket_carve",
                    "fallback_uncarved",
                    0,
                );
            }
        } else {
            let _ = std::fs::remove_file(&bgm_inst_glued_path);
        }
    } else {
        let _ = std::fs::remove_file(&bgm_raw_glued_path);
        let _ = std::fs::remove_file(&bgm_inst_glued_path);
    }

    let mut persisted_settings = base_settings;
    if !persisted_settings.key_manual {
        persisted_settings.key_root = Some(stage.detected_root);
        persisted_settings.scale = stage.detected_scale.into();
    }
    let updated_record = project_adapter::save_manifest_polish(
        &FsProjectRepository,
        &bundle_path,
        config.enabled,
        &persisted_settings,
    )?;
    let summary = summary_from_record(bundle_path, updated_record);

    Ok(VocalPolishResult {
        summary,
        detected_key_root_pitch_class: stage.detected_root,
        detected_scale: stage.detected_scale,
        detected_key_confidence: stage.detected_confidence,
        median_abs_cents_before: stage.median_abs_cents_before,
        median_abs_cents_after: stage.median_abs_cents_after,
        active_vocal_rms_db: rms_to_db(active_vocal_rms),
        bgm_rms_db: stage.bgm_rms_db,
        recommended_vocal_gain_db: balance.vocal_gain_db,
        recommended_bgm_gain_db: balance.bgm_gain_db,
        used_f0_cache: stage.used_f0_cache,
        used_clean_vocal_source: stage.used_clean_vocal_source,
        render_duration_ms: started.elapsed().as_millis() as u64,
        notes: stage.notes,
        contour: stage.contour,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    static TEST_COUNTER: AtomicU64 = AtomicU64::new(0);

    #[test]
    fn core_version_matches_workspace() {
        assert_eq!(core_version(), "0.4.0");
    }

    #[test]
    fn bridge_capabilities_delegate_to_audio_core() {
        let mac = platform_capabilities(TargetPlatform::MacOS);
        let ios = platform_capabilities(TargetPlatform::IOS);
        let android = platform_capabilities(TargetPlatform::Android);
        assert!(mac.system_passthrough);
        assert!(mac.system_managed_mix);
        assert!(!mac.replaykit_broadcast);
        assert!(mac.live_vocal_monitoring);
        assert!(!ios.system_passthrough);
        assert!(!ios.system_managed_mix);
        assert!(ios.replaykit_broadcast);
        assert!(!ios.live_vocal_monitoring);
        assert!(ios.file_playback);
        assert!(ios.external_mix_vocal_only);
        assert!(android.file_playback);
        assert!(android.system_passthrough);
        assert!(!android.system_managed_mix);
        assert!(android.external_mix_vocal_only);
        assert!(!android.replaykit_broadcast);
        assert!(!android.live_vocal_monitoring);
        assert!(!android.core_ai);
    }

    #[test]
    fn rt_abi_symbol_reexport_works() {
        assert_eq!(singee_rt_abi_version(), 1);
        assert_eq!(singee_rt_soft_limit_export(0.25), 0.25);
    }

    #[test]
    fn bridge_mode_switch_and_alignment() {
        assert_eq!(
            validate_mode_switch(
                TargetPlatform::MacOS,
                AccompanimentMode::FilePlayback,
                RecordingState::Recording,
                AccompanimentMode::SystemPassthrough,
                true,
            ),
            Err(BridgeError::LockedWhileRecording)
        );
        assert_eq!(
            validate_mode_switch(
                TargetPlatform::MacOS,
                AccompanimentMode::FilePlayback,
                RecordingState::Idle,
                AccompanimentMode::SystemManagedMix,
                false,
            ),
            Err(BridgeError::SelfExclusionRequired)
        );
        assert_eq!(
            validate_mode_switch(
                TargetPlatform::IOS,
                AccompanimentMode::FilePlayback,
                RecordingState::Idle,
                AccompanimentMode::SystemPassthrough,
                true,
            ),
            Err(BridgeError::UnsupportedCapability)
        );
        assert_eq!(
            validate_mode_switch(
                TargetPlatform::Android,
                AccompanimentMode::FilePlayback,
                RecordingState::Idle,
                AccompanimentMode::SystemPassthrough,
                true,
            ),
            Ok(AccompanimentMode::SystemPassthrough)
        );
        assert_eq!(
            validate_mode_switch(
                TargetPlatform::Android,
                AccompanimentMode::FilePlayback,
                RecordingState::Idle,
                AccompanimentMode::SystemManagedMix,
                true,
            ),
            Err(BridgeError::UnsupportedCapability)
        );
        assert_eq!(
            validate_mode_switch(
                TargetPlatform::IOS,
                AccompanimentMode::FilePlayback,
                RecordingState::Idle,
                AccompanimentMode::ReplaykitBroadcast,
                true,
            ),
            Ok(AccompanimentMode::ReplaykitBroadcast)
        );
        assert_eq!(
            validate_mode_switch(
                TargetPlatform::MacOS,
                AccompanimentMode::FilePlayback,
                RecordingState::Idle,
                AccompanimentMode::ReplaykitBroadcast,
                true,
            ),
            Err(BridgeError::UnsupportedCapability)
        );
        assert_eq!(
            validate_mode_switch(
                TargetPlatform::MacOS,
                AccompanimentMode::FilePlayback,
                RecordingState::Monitoring,
                AccompanimentMode::SystemManagedMix,
                true,
            ),
            Ok(AccompanimentMode::SystemManagedMix)
        );

        let offset = compute_alignment_offset_ms(AlignmentInputs {
            mode: AccompanimentMode::SystemManagedMix,
            input_latency_ms: 4.0,
            output_latency_ms: 6.0,
            tap_to_mix_latency_ms: 2.0,
            stream_start_delta_ms: 5.0,
        });
        assert!((offset - (-7.0)).abs() < 1e-9);

        let broadcast_offset = compute_alignment_offset_ms(AlignmentInputs {
            mode: AccompanimentMode::ReplaykitBroadcast,
            input_latency_ms: 4.0,
            output_latency_ms: 6.0,
            tap_to_mix_latency_ms: 0.0,
            stream_start_delta_ms: 5.0,
        });
        assert!((broadcast_offset - (-5.0)).abs() < 1e-9);
    }

    #[test]
    fn bridge_replaykit_broadcast_take_persists_mode() {
        let id = TEST_COUNTER.fetch_add(1, Ordering::Relaxed);
        let root = std::env::temp_dir().join(format!(
            "singee-bridge-broadcast-test-{}-{id}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&root);

        let recorder = TakeRecorder::start(
            root.to_string_lossy().into_owned(),
            "bridge_broadcast_01".to_owned(),
            "2026-12-23T18:00:00Z".to_owned(),
            AccompanimentMode::ReplaykitBroadcast,
            true,
        )
        .unwrap();
        recorder.append_vocal_pcm(vec![0.15; 480]).unwrap();
        recorder.append_bgm_pcm(vec![0.10; 960]).unwrap();
        let summary = recorder.finish(-12.0).unwrap();
        assert_eq!(
            summary.accompaniment_mode,
            AccompanimentMode::ReplaykitBroadcast
        );
        assert!(summary.has_bgm);

        let reloaded = load_project(summary.bundle_path.clone()).unwrap();
        assert_eq!(
            reloaded.accompaniment_mode,
            AccompanimentMode::ReplaykitBroadcast
        );
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn bridge_take_lifecycle_mix_and_export() {
        let id = TEST_COUNTER.fetch_add(1, Ordering::Relaxed);
        let root = std::env::temp_dir().join(format!(
            "singee-bridge-test-{}-{id}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&root);

        let recorder = TakeRecorder::start(
            root.to_string_lossy().into_owned(),
            "bridge_take_01".to_owned(),
            "2026-12-18T11:30:00Z".to_owned(),
            AccompanimentMode::SystemManagedMix,
            true,
        )
        .unwrap();
        recorder.append_vocal_pcm(vec![0.25; 480]).unwrap();
        recorder.append_bgm_pcm(vec![0.1; 960]).unwrap();
        let summary = recorder.finish(-5.0).unwrap();
        assert_eq!(summary.project_id, "bridge_take_01");
        assert_eq!(summary.vocal_duration_ms, 10);
        assert_eq!(summary.bgm_duration_ms, 10);
        assert_eq!(summary.original_vocal_mix, 1.0);
        assert!(!summary.use_clean_vocal);
        assert!(!summary.has_bgm_instrumental);
        assert!(!summary.has_clean_vocal);
        assert!(!summary.use_polished_vocal);
        assert!(!summary.has_polished_vocal);
        assert_eq!(summary.display_name, None);

        let loaded = load_project(summary.bundle_path.clone()).unwrap();
        assert_eq!(loaded, summary);

        let renamed = rename_project(
            summary.bundle_path.clone(),
            "  晴天（测试）  ".to_owned(),
        )
        .unwrap();
        assert_eq!(renamed.display_name.as_deref(), Some("晴天（测试）"));
        assert_eq!(renamed.bundle_path, summary.bundle_path);
        assert_eq!(renamed.project_id, "bridge_take_01");
        assert_eq!(load_project(summary.bundle_path.clone()).unwrap(), renamed);

        assert_eq!(
            rename_project(summary.bundle_path.clone(), "   ".to_owned()),
            Err(BridgeError::InvalidArgument)
        );
        assert_eq!(
            rename_project(summary.bundle_path.clone(), "bad\nname".to_owned()),
            Err(BridgeError::InvalidArgument)
        );
        assert_eq!(
            rename_project(summary.bundle_path.clone(), "a".repeat(121)),
            Err(BridgeError::InvalidArgument)
        );

        let saved =
            save_project_mix(summary.bundle_path.clone(), -2.0, 1.0, 2.5, 0.4, true).unwrap();
        assert_eq!(saved.vocal_gain_db, -2.0);
        assert_eq!(saved.alignment_offset_ms, 2.5);
        assert_eq!(saved.original_vocal_mix, 0.4);
        assert!(saved.use_clean_vocal);
        assert!(!saved.has_bgm_instrumental);
        assert!(!saved.has_clean_vocal);
        assert_eq!(saved.display_name.as_deref(), Some("晴天（测试）"));

        assert_eq!(
            save_project_mix(summary.bundle_path.clone(), -2.0, 1.0, 2.5, 1.2, false),
            Err(BridgeError::InvalidArgument)
        );
        assert_eq!(
            save_project_mix(summary.bundle_path.clone(), -2.0, 1.0, 2.5, f64::NAN, false),
            Err(BridgeError::InvalidArgument)
        );

        let out_wav = root.join("exports/out.wav");
        let export = export_mix_wav(
            summary.bundle_path.clone(),
            out_wav.to_string_lossy().into_owned(),
            ExportRequest {
                vocal_gain_db: -2.0,
                bgm_gain_db: 1.0,
                alignment_offset_ms: 2.5,
                include_bgm: true,
                original_vocal_mix: 0.4,
                use_clean_vocal: true,
                use_polished_vocal: false,
            },
        )
        .unwrap();
        assert_eq!(export.output_frames, 600);
        assert_eq!(export.sample_rate_hz, 48_000);
        assert!(export.peak_linear > 0.0 && export.peak_linear <= 0.891_250_9);

        let listed = list_projects(root.to_string_lossy().into_owned()).unwrap();
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].project_id, "bridge_take_01");
        assert_eq!(listed[0].display_name.as_deref(), Some("晴天（测试）"));

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn bridge_vocal_polish_renders_caches_and_preserves_raw_wav() {
        let id = TEST_COUNTER.fetch_add(1, Ordering::Relaxed);
        let root = std::env::temp_dir().join(format!(
            "singee-bridge-polish-test-{}-{id}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&root);

        let recorder = TakeRecorder::start(
            root.to_string_lossy().into_owned(),
            "bridge_polish_01".to_owned(),
            "2026-12-18T15:30:00Z".to_owned(),
            AccompanimentMode::SystemPassthrough,
            true,
        )
        .unwrap();
        let sr = 48_000.0_f32;
        let n = 48_000;
        let detuned_a4 = 440.0 * 2.0_f32.powf(0.45 / 12.0);
        let mut vocal = Vec::with_capacity(n);
        let mut bgm = Vec::with_capacity(n * 2);
        for i in 0..n {
            let t = i as f32 / sr;
            let env = if i < 2400 {
                i as f32 / 2400.0
            } else if i > n - 2400 {
                (n - i) as f32 / 2400.0
            } else {
                1.0
            };
            let v = env
                * (0.18 * (std::f32::consts::TAU * detuned_a4 * t).sin()
                    + 0.09 * (std::f32::consts::TAU * 2.0 * detuned_a4 * t).sin());
            vocal.push(v);
            let b = 0.05 * (std::f32::consts::TAU * 261.63 * t).sin();
            bgm.push(b);
            bgm.push(b);
        }
        recorder.append_vocal_pcm(vocal).unwrap();
        recorder.append_bgm_pcm(bgm).unwrap();
        let summary = recorder.finish(0.0).unwrap();
        let bundle = Path::new(&summary.bundle_path);
        let raw_before = std::fs::read(bundle.join("vocal_raw.wav")).unwrap();

        let cfg = preset_default_vocal_polish_config(VocalPolishPreset::PopKtv);
        assert_eq!(cfg.pitch_amount, 0.88);
        assert_eq!(cfg.pitch_speed, 0.46);
        assert_eq!(cfg.high_note_support, 0.65);
        assert_eq!(cfg.room_clarity, 0.65);
        let hint = vec![KeySegmentInput {
            start_ms: 0.0,
            end_ms: 1000.0,
            root_pitch_class: 0,
            scale: MusicalScale::Major,
        }];
        let res1 = render_project_vocal_polish(
            summary.bundle_path.clone(),
            cfg.clone(),
            hint.clone(),
            Some(-26.0),
            false,
        )
        .unwrap();
        assert!(!res1.used_f0_cache);
        assert!(res1.summary.has_polished_vocal);
        assert!(res1.summary.use_polished_vocal);
        assert_eq!(res1.detected_key_root_pitch_class, 0);
        assert!(res1.median_abs_cents_before > 30.0);
        assert!(res1.median_abs_cents_after < res1.median_abs_cents_before * 0.5);
        assert!(!res1.notes.is_empty());
        assert!(!res1.contour.is_empty());

        let mut cfg_electro = preset_default_vocal_polish_config(VocalPolishPreset::LightElectro);
        cfg_electro.key_manual = true;
        cfg_electro.key_root = Some(0);
        cfg_electro.scale = MusicalScale::Major;
        let res2 = render_project_vocal_polish(
            summary.bundle_path.clone(),
            cfg_electro,
            hint,
            Some(-26.0),
            false,
        )
        .unwrap();
        assert!(res2.used_f0_cache);
        assert!(res2.median_abs_cents_after < 8.0);

        let mut disabled = res2.summary.polish_config.clone();
        disabled.enabled = false;
        let toggled = save_project_vocal_polish_state(summary.bundle_path.clone(), disabled).unwrap();
        assert!(!toggled.use_polished_vocal);
        assert!(toggled.has_polished_vocal);

        let out_wav = root.join("exports/polished_mix.wav");
        let export = export_mix_wav(
            summary.bundle_path.clone(),
            out_wav.to_string_lossy().into_owned(),
            ExportRequest {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: true,
                original_vocal_mix: 1.0,
                use_clean_vocal: false,
                use_polished_vocal: true,
            },
        )
        .unwrap();
        assert_eq!(export.output_frames, n as u64);

        let raw_after = std::fs::read(bundle.join("vocal_raw.wav")).unwrap();
        assert_eq!(raw_before, raw_after);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn bridge_vocal_polish_uses_reference_vocal_and_high_note_support() {
        let id = TEST_COUNTER.fetch_add(1, Ordering::Relaxed);
        let root = std::env::temp_dir().join(format!(
            "singee-bridge-ref-test-{}-{id}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&root);

        let recorder = TakeRecorder::start(
            root.to_string_lossy().into_owned(),
            "bridge_ref_01".to_owned(),
            "2026-12-23T10:30:00Z".to_owned(),
            AccompanimentMode::SystemPassthrough,
            true,
        )
        .unwrap();

        let sr = 48_000_u32;
        let sr_f = sr as f32;
        let seg_frames = 24_000_usize; // 0.5 s per segment
        let total = seg_frames * 2;
        let mut vocal = Vec::with_capacity(total);
        let mut bgm_raw = Vec::with_capacity(total * 2);
        let mut bgm_inst = Vec::with_capacity(total * 2);

        // Segment 0 (0.0..0.5s): low chest note C4 (MIDI 60 = 261.63 Hz) strong (-18 dBFS)
        // Segment 1 (0.5..1.0s): strained high note G#4-30c (MIDI 67.70) while original singer
        // sings A4 (MIDI 69 = 440 Hz) in bgm_raw - bgm_inst (1.30 st higher!).
        let c4_hz = pitch_adapter::midi_to_hz(60.0);
        let strained_hz = pitch_adapter::midi_to_hz(67.70);
        let ref_a4_hz = pitch_adapter::midi_to_hz(69.0);
        let inst_hz = 130.81_f32; // C3 drone in accompaniment

        for i in 0..total {
            let t = i as f32 / sr_f;
            let in_high = i >= seg_frames;
            let local_i = if in_high { i - seg_frames } else { i };
            let env = if local_i < 1200 {
                local_i as f32 / 1200.0
            } else if local_i > seg_frames - 1200 {
                (seg_frames - local_i) as f32 / 1200.0
            } else {
                1.0
            };

            let v = if !in_high {
                env * (0.18 * (std::f32::consts::TAU * c4_hz * t).sin()
                    + 0.08 * (std::f32::consts::TAU * 2.0 * c4_hz * t).sin())
            } else {
                env * (0.055 * (std::f32::consts::TAU * strained_hz * t).sin())
            };
            vocal.push(v);

            let inst = 0.06 * (std::f32::consts::TAU * inst_hz * t).sin();
            let orig_v = if !in_high {
                env * 0.14 * (std::f32::consts::TAU * c4_hz * t).sin()
            } else {
                env * 0.14 * (std::f32::consts::TAU * ref_a4_hz * t).sin()
            };
            bgm_inst.push(inst);
            bgm_inst.push(inst);
            bgm_raw.push(inst + orig_v);
            bgm_raw.push(inst + orig_v);
        }

        recorder.append_vocal_pcm(vocal).unwrap();
        recorder.append_bgm_pcm(bgm_raw).unwrap();
        let summary = recorder.finish(0.0).unwrap();
        let bundle = Path::new(&summary.bundle_path);
        write_stereo_wav_atomic(&bundle.join(BGM_INSTRUMENTAL_CACHE_FILE), sr, &bgm_inst).unwrap();
        let raw_before = std::fs::read(bundle.join("vocal_raw.wav")).unwrap();

        let cfg = preset_default_vocal_polish_config(VocalPolishPreset::PopKtv);
        let hint = vec![KeySegmentInput {
            start_ms: 0.0,
            end_ms: 1000.0,
            root_pitch_class: 0,
            scale: MusicalScale::Major,
        }];
        let res = render_project_vocal_polish(
            summary.bundle_path.clone(),
            cfg,
            hint,
            Some(-24.0),
            false,
        )
        .unwrap();

        assert!(bundle.join(PITCH_REF_F0_CACHE_FILE).exists());
        assert!(bundle.join(BGM_RAW_GLUED_CACHE_FILE).exists());
        assert!(bundle.join(BGM_INST_GLUED_CACHE_FILE).exists());
        assert_eq!(res.summary.polish_config.mix_glue, 0.65);
        assert!(res.notes.iter().any(|n| n.reference_midi.is_some()));
        let high_note = res
            .notes
            .iter()
            .find(|n| n.start_ms >= 420.0)
            .expect("expected high note segment");
        assert_eq!(
            high_note.effective_target_midi, 69,
            "expected strained high note (67.70) lifted up to reference A4 (69), got {high_note:?}"
        );
        assert!(res.contour.iter().any(|pt| pt.reference_midi.is_some()));

        let out_wav = root.join("exports/glued_master.wav");
        let exported = export_mix_wav(
            summary.bundle_path.clone(),
            out_wav.to_string_lossy().into_owned(),
            ExportRequest {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: true,
                original_vocal_mix: 0.0,
                use_clean_vocal: false,
                use_polished_vocal: true,
            },
        )
        .unwrap();
        assert_eq!(exported.output_frames, total as u64);
        assert!(exported.peak_linear > 0.0 && exported.peak_linear <= 0.892);

        let raw_after = std::fs::read(bundle.join("vocal_raw.wav")).unwrap();
        assert_eq!(raw_before, raw_after);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn voxglue_v4_prepare_render_and_export_preserve_raw_tracks() {
        let root = std::env::temp_dir().join(format!(
            "singee_bridge_voxglue_test_{}_{}",
            std::process::id(),
            TEST_COUNTER.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = std::fs::remove_dir_all(&root);
        let projects_dir = root.join("projects");
        let recorder = TakeRecorder::start(
            projects_dir.to_string_lossy().into_owned(),
            "voxglue_take_01".to_owned(),
            "2026-12-26T10:00:00Z".to_owned(),
            AccompanimentMode::FilePlayback,
            true,
        )
        .unwrap();

        let sr = 48_000_u32;
        let total = sr as usize; // 1.0 s
        let mut vocal = Vec::with_capacity(total);
        let mut bgm_raw = Vec::with_capacity(total * 2);
        for i in 0..total {
            let t = i as f32 / sr as f32;
            vocal.push(0.18 * (std::f32::consts::TAU * 440.0 * t).sin());
            let m = 0.14 * (std::f32::consts::TAU * 1_950.0 * t).sin();
            let s = 0.08 * (std::f32::consts::TAU * 2_050.0 * t).cos();
            bgm_raw.push(m + s);
            bgm_raw.push(m - s);
        }
        recorder.append_vocal_pcm(vocal).unwrap();
        recorder.append_bgm_pcm(bgm_raw).unwrap();
        let summary = recorder.finish(0.0).unwrap();
        let bundle = Path::new(&summary.bundle_path);
        let vocal_raw_before = std::fs::read(bundle.join("vocal_raw.wav")).unwrap();
        let bgm_raw_before = std::fs::read(bundle.join("bgm_raw.wav")).unwrap();

        let cfg = preset_default_vocal_polish_config(VocalPolishPreset::PopKtv);
        let job = prepare_project_voxglue_job(
            summary.bundle_path.clone(),
            cfg.clone(),
            Vec::new(),
            Some(-20.0),
            false,
        )
        .unwrap();
        assert_eq!(job.window_count, 1);
        assert_eq!(job.window_frames, 500);
        assert_eq!(job.feature_dim, 171);
        assert_eq!(job.features_flat.len(), 500 * 171);
        assert!(job.features_flat.iter().all(|v| v.is_finite()));

        let curves = VoxGlueCurveInput {
            window_count: 1,
            rider_db_flat: vec![0.5; 500],
            vocal_eq_db_flat: vec![0.0; 25 * 12],
            bgm_mid_cut_db_flat: vec![2.5; 500 * 8],
            global_params_flat: vec![0.5; 10],
        };
        let res = render_project_voxglue_polish(
            summary.bundle_path.clone(),
            cfg,
            Vec::new(),
            Some(-20.0),
            false,
            curves,
        )
        .unwrap();
        assert!(res.summary.has_polished_vocal);
        assert!(bundle.join(VOCAL_POLISHED_CACHE_FILE).exists());
        assert!(bundle.join(BGM_RAW_GLUED_CACHE_FILE).exists());

        let out_wav = root.join("exports/voxglue_master.wav");
        let exported = export_mix_wav(
            summary.bundle_path.clone(),
            out_wav.to_string_lossy().into_owned(),
            ExportRequest {
                vocal_gain_db: 0.0,
                bgm_gain_db: 0.0,
                alignment_offset_ms: 0.0,
                include_bgm: true,
                original_vocal_mix: 1.0,
                use_clean_vocal: false,
                use_polished_vocal: true,
            },
        )
        .unwrap();
        assert_eq!(exported.output_frames, total as u64);
        assert!(exported.peak_linear > 0.0 && exported.peak_linear <= 0.892);

        assert_eq!(vocal_raw_before, std::fs::read(bundle.join("vocal_raw.wav")).unwrap());
        assert_eq!(bgm_raw_before, std::fs::read(bundle.join("bgm_raw.wav")).unwrap());
        // Verify LAST_VOXGLUE_STAGE was evicted on render completion (no ~186 MB static retention).
        assert!(
            LAST_VOXGLUE_STAGE
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .is_none()
        );
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn preset_defaults_stay_aligned_across_project_mix_and_bridge() {
        for preset in [
            VocalPolishPreset::Natural,
            VocalPolishPreset::PopKtv,
            VocalPolishPreset::Studio,
            VocalPolishPreset::WarmFolk,
            VocalPolishPreset::LightElectro,
            VocalPolishPreset::Custom,
        ] {
            let bridge_cfg = preset_default_vocal_polish_config(preset);
            let mix_v2 = mix_adapter::VocalChainV2Params::for_preset(preset.into());
            assert!(
                (bridge_cfg.clarity - mix_v2.base.clarity).abs() < 1e-6,
                "clarity drift for {preset:?}: bridge={} mix={}",
                bridge_cfg.clarity,
                mix_v2.base.clarity
            );
            assert!(
                (bridge_cfg.reverb - mix_v2.base.reverb).abs() < 1e-6,
                "reverb drift for {preset:?}: bridge={} mix={}",
                bridge_cfg.reverb,
                mix_v2.base.reverb
            );
            assert!(
                (bridge_cfg.high_note_support - mix_v2.high_note_support).abs() < 1e-6,
                "high_note_support drift for {preset:?}"
            );
            assert!(
                (bridge_cfg.room_clarity - mix_v2.room_clarity).abs() < 1e-6,
                "room_clarity drift for {preset:?}"
            );
            assert!(
                (bridge_cfg.mix_glue - mix_v2.mix_glue).abs() < 1e-6,
                "mix_glue drift for {preset:?}"
            );
        }
    }
}
