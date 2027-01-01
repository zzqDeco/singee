//! Composition root and UniFFI control-plane bridge for Singee.

mod le_bytes;
mod pipeline;

use std::fmt;
use std::path::Path;
use std::sync::Arc;

use singee_audio::adapter as audio_adapter;
use singee_core_shared::errors::{ErrorCode, SafeError};
use singee_mix::adapter as mix_adapter;
use singee_pitch::adapter as pitch_adapter;
use singee_project::adapter as project_adapter;
use singee_project::infra::fs::{
    FsProjectRepository, FsTakeRecorder, export_mix_wav as fs_export_mix_wav,
};

pub use singee_audio::infra::rt::{
    singee_rt_abi_version, singee_rt_clamp_sample, singee_rt_soft_limit_export,
};

uniffi::setup_scaffolding!();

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

/// Prepared sliding-window 50 Hz VoxGlue v4 feature tensors packed as little-endian IEEE-754 `f32` bytes.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct VoxGluePreparedJobBytes {
    pub window_count: u32,
    pub window_frames: u32,
    pub feature_dim: u32,
    pub features_f32_le: Vec<u8>,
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

/// Neural automation curves packed as little-endian IEEE-754 `f32` bytes returned from CoreAI / ONNX inference.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct VoxGlueCurveInputBytes {
    pub window_count: u32,
    pub rider_db_f32_le: Vec<u8>,
    pub vocal_eq_db_f32_le: Vec<u8>,
    pub bgm_mid_cut_db_f32_le: Vec<u8>,
    pub global_params_f32_le: Vec<u8>,
}

/// Prepared overlapping 100 Hz Log-Mel windows ready for optional `pitch-fcpe` inference.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FcpePreparedJobBytes {
    pub vocal_window_count: u32,
    pub ref_window_count: u32,
    pub window_frames: u32,
    pub mel_bins: u32,
    pub out_bins: u32,
    pub vocal_mel_f32_le: Vec<u8>,
    pub ref_mel_f32_le: Vec<u8>,
    pub used_clean_vocal_source: bool,
}

/// Prepared overlapping 100 Hz 36-dim feature windows and 4-knob controls ready for optional
/// `pitch-voxtune` (`VoxTune v1.1`) neural pitch-curve inference.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct VoxTunePreparedJobBytes {
    pub window_count: u32,
    pub total_frames: u32,
    pub window_frames: u32,
    pub feature_dim: u32,
    pub controls_dim: u32,
    pub features_f32_le: Vec<u8>,
    pub controls_f32_le: Vec<u8>,
    pub used_clean_vocal_source: bool,
}

/// Overlapping `[W, 1000]` neural pitch curves packed as little-endian IEEE-754 `f32` bytes
/// returned from `CoreAI` / `ONNX Runtime` `pitch-voxtune` inference.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct VoxTuneCurveInputBytes {
    pub window_count: u32,
    pub delta_cents_f32_le: Vec<u8>,
    pub note_boundary_probs_f32_le: Vec<u8>,
    pub note_center_delta_cents_f32_le: Vec<u8>,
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
    pub trim_start_ms: f64,
    pub trim_end_ms: Option<f64>,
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
    pub trim_start_ms: f64,
    pub trim_end_ms: Option<f64>,
}

/// Summary metrics reported after a completed stereo WAV mixdown export.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct ExportResult {
    pub output_frames: u64,
    pub duration_ms: u64,
    pub peak_linear: f32,
    pub true_peak_linear: f32,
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

pub(crate) fn settings_from_config(
    config: &VocalPolishConfig,
) -> project_adapter::VocalPolishSettings {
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
            trim_start_ms: req.trim_start_ms,
            trim_end_ms: req.trim_end_ms,
        }
    }
}

impl From<project_adapter::ExportStats> for ExportResult {
    fn from(stats: project_adapter::ExportStats) -> Self {
        Self {
            output_frames: stats.output_frames,
            duration_ms: stats.duration_ms,
            peak_linear: stats.peak_linear,
            true_peak_linear: stats.true_peak_linear,
            sample_rate_hz: stats.sample_rate_hz,
        }
    }
}

pub(crate) fn summary_from_record(
    bundle_path: String,
    record: project_adapter::ProjectRecord,
) -> ProjectSummary {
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
        trim_start_ms: record.trim_start_ms,
        trim_end_ms: record.trim_end_ms,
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

    /// Appends mono 48 kHz dry vocal PCM encoded as packed little-endian IEEE-754 `f32` bytes (non-RT drain thread).
    pub fn append_vocal_pcm_le_bytes(&self, pcm_f32_le: Vec<u8>) -> Result<(), BridgeError> {
        self.inner
            .append_vocal_le_bytes(&pcm_f32_le)
            .map_err(BridgeError::from)
    }

    /// Appends interleaved stereo 48 kHz accompaniment PCM encoded as packed little-endian IEEE-754 `f32` bytes (non-RT drain thread).
    pub fn append_bgm_pcm_le_bytes(&self, pcm_f32_le: Vec<u8>) -> Result<(), BridgeError> {
        self.inner
            .append_bgm_le_bytes(&pcm_f32_le)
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

/// Atomically updates non-destructive trim bounds (`trimStartMs`, `trimEndMs`) in `project.json`.
#[uniffi::export]
pub fn save_project_trim(
    bundle_path: String,
    trim_start_ms: f64,
    trim_end_ms: Option<f64>,
) -> Result<ProjectSummary, BridgeError> {
    let record = project_adapter::save_manifest_trim(
        &FsProjectRepository,
        &bundle_path,
        trim_start_ms,
        trim_end_ms,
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
    let bundle_dir = Path::new(&bundle_path);
    let record = pipeline::polish::with_polish_commit_lock(bundle_dir, || {
        pipeline::polish::bump_polish_bundle_epoch(bundle_dir);
        pipeline::voxglue::clear_stage_cache();
        project_adapter::save_manifest_polish(
            &FsProjectRepository,
            &bundle_path,
            config.enabled,
            &settings,
        )
        .map_err(BridgeError::from)
    })?;
    Ok(summary_from_record(bundle_path, record))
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
    pipeline::polish::render_project_vocal_polish_impl(
        bundle_path,
        config,
        key_segments,
        bgm_lufs_db,
        use_clean_vocal,
    )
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
    pipeline::voxglue::prepare_voxglue_job_impl(
        bundle_path,
        config,
        key_segments,
        bgm_lufs_db,
        use_clean_vocal,
    )
}

/// Zero-boxing byte-buffer counterpart to [`prepare_project_voxglue_job`] returning packed
/// little-endian IEEE-754 `f32` bytes for `features_f32_le`.
#[uniffi::export]
pub fn prepare_project_voxglue_job_bytes(
    bundle_path: String,
    config: VocalPolishConfig,
    key_segments: Vec<KeySegmentInput>,
    bgm_lufs_db: Option<f64>,
    use_clean_vocal: bool,
) -> Result<VoxGluePreparedJobBytes, BridgeError> {
    pipeline::voxglue::prepare_voxglue_job_bytes_impl(
        bundle_path,
        config,
        key_segments,
        bgm_lufs_db,
        use_clean_vocal,
    )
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
    pipeline::voxglue::render_voxglue_polish_impl(
        bundle_path,
        config,
        key_segments,
        bgm_lufs_db,
        use_clean_vocal,
        curves,
    )
}

/// Zero-boxing byte-buffer counterpart to [`render_project_voxglue_polish`] accepting packed
/// little-endian IEEE-754 `f32` byte buffers for automation curves.
#[uniffi::export]
pub fn render_project_voxglue_polish_bytes(
    bundle_path: String,
    config: VocalPolishConfig,
    key_segments: Vec<KeySegmentInput>,
    bgm_lufs_db: Option<f64>,
    use_clean_vocal: bool,
    curves: VoxGlueCurveInputBytes,
) -> Result<VocalPolishResult, BridgeError> {
    pipeline::voxglue::render_voxglue_polish_bytes_impl(
        bundle_path,
        config,
        key_segments,
        bgm_lufs_db,
        use_clean_vocal,
        curves,
    )
}

/// Prepares overlapping `[W, 1000, 128]` 16 kHz Log-Mel tensors packed as little-endian IEEE-754
/// `f32` bytes for optional `pitch-fcpe` neural F0 tracking. Returns `0` windows for tracks whose
/// fresh FCPE F0 cache already matches the current WAV stamps.
#[uniffi::export]
pub fn prepare_project_fcpe_job_bytes(
    bundle_path: String,
    use_clean_vocal: bool,
) -> Result<FcpePreparedJobBytes, BridgeError> {
    pipeline::fcpe::prepare_project_fcpe_job_bytes_impl(bundle_path, use_clean_vocal)
}

/// Decodes packed little-endian IEEE-754 `f32` `[W, 1000, 360]` FCPE probability tensors into
/// `render_cache/pitch_f0_cache.json` and/or `render_cache/pitch_ref_f0_cache.json` tagged
/// `tracker: "fcpe"`, clearing any cached VoxGlue staging built on an older F0 contour.
#[uniffi::export]
pub fn commit_project_fcpe_f0_bytes(
    bundle_path: String,
    use_clean_vocal: bool,
    vocal_window_count: u32,
    vocal_probs_f32_le: Vec<u8>,
    ref_window_count: u32,
    ref_probs_f32_le: Vec<u8>,
) -> Result<(), BridgeError> {
    pipeline::fcpe::commit_project_fcpe_f0_bytes_impl(
        bundle_path,
        use_clean_vocal,
        vocal_window_count,
        vocal_probs_f32_le,
        ref_window_count,
        ref_probs_f32_le,
    )
}

/// Prepares overlapping `[W, 1000, 36]` 100 Hz feature windows and `[1, 4]` expressive control
/// vector packed as little-endian IEEE-754 `f32` bytes for optional `pitch-voxtune` (`VoxTune v1.1`)
/// inference. Returns `window_count == 0` when vocal polish is disabled or an identical neural curve
/// is already committed in-process.
#[uniffi::export]
pub fn prepare_project_voxtune_job_bytes(
    bundle_path: String,
    config: VocalPolishConfig,
    key_segments: Vec<KeySegmentInput>,
    use_clean_vocal: bool,
) -> Result<VoxTunePreparedJobBytes, BridgeError> {
    pipeline::voxtune::prepare_project_voxtune_job_bytes_impl(
        bundle_path,
        config,
        key_segments,
        use_clean_vocal,
        singee_pitch::infra::VOXTUNE_FEATURE_DIM as u32,
    )
}

/// Prepares overlapping `[W, T_win, D]` (`D = 36` for `VoxTune v1.1`, `D = 40` for `VoxTune v1.2`,
/// `D = 64` for `VoxTune v2.0`, defaulting to `1000/200` for v1.x and `4000/800` for v2.0) 100 Hz
/// feature windows and `[1, 4]` expressive control vector packed as little-endian IEEE-754 `f32`
/// bytes. Rejects unsupported dimensions with `BridgeError::InvalidArgument`.
#[uniffi::export]
pub fn prepare_project_voxtune_job_bytes_with_dim(
    bundle_path: String,
    config: VocalPolishConfig,
    key_segments: Vec<KeySegmentInput>,
    use_clean_vocal: bool,
    requested_feature_dim: u32,
) -> Result<VoxTunePreparedJobBytes, BridgeError> {
    pipeline::voxtune::prepare_project_voxtune_job_bytes_impl(
        bundle_path,
        config,
        key_segments,
        use_clean_vocal,
        requested_feature_dim,
    )
}

/// Prepares overlapping `[W, requested_window_frames, requested_feature_dim]` (`D ∈ {36, 40, 64}`)
/// 100 Hz feature windows and `[1, 4]` expressive control vector packed as little-endian IEEE-754
/// `f32` bytes for `VoxTune v1.1 / v1.2 / v2.0`. Rejects unsupported feature dimensions or invalid
/// window geometry (`window_frames < 64` or `overlap_frames >= window_frames`) with
/// `BridgeError::InvalidArgument`.
#[uniffi::export]
pub fn prepare_project_voxtune_job_bytes_v2(
    bundle_path: String,
    config: VocalPolishConfig,
    key_segments: Vec<KeySegmentInput>,
    use_clean_vocal: bool,
    requested_feature_dim: u32,
    requested_window_frames: u32,
    requested_overlap_frames: u32,
) -> Result<VoxTunePreparedJobBytes, BridgeError> {
    pipeline::voxtune::prepare_project_voxtune_job_bytes_v2_impl(
        bundle_path,
        config,
        key_segments,
        use_clean_vocal,
        requested_feature_dim,
        requested_window_frames,
        requested_overlap_frames,
    )
}

/// Decodes and Hann-stitches packed little-endian IEEE-754 `f32` `[W, T_win]` `pitch-voxtune`
/// predictions into the in-process vocal polish cache, invalidating any cached VoxGlue staging so
/// the subsequent vocal polish or VoxGlue render applies the neural pitch curve through HNM-PS v3.1.
#[uniffi::export]
pub fn commit_project_voxtune_curve_bytes(
    bundle_path: String,
    config: VocalPolishConfig,
    key_segments: Vec<KeySegmentInput>,
    use_clean_vocal: bool,
    curves: VoxTuneCurveInputBytes,
) -> Result<(), BridgeError> {
    pipeline::voxtune::commit_project_voxtune_curve_bytes_impl(
        bundle_path,
        config,
        key_segments,
        use_clean_vocal,
        curves,
    )
}

#[cfg(test)]
mod tests {
    use std::sync::Mutex;
    use std::sync::atomic::{AtomicU64, Ordering};

    use singee_project::infra::fs::{
        BGM_INST_GLUED_CACHE_FILE, BGM_INSTRUMENTAL_CACHE_FILE, BGM_RAW_GLUED_CACHE_FILE,
        PITCH_REF_F0_CACHE_FILE, VOCAL_POLISHED_CACHE_FILE,
    };

    use super::*;
    use crate::le_bytes::encode_f32_slice_le;
    use crate::pipeline::voxglue::{has_cached_stage_for_bundle, is_stage_cache_empty};
    use crate::pipeline::voxtune::{clear_voxtune_cache, has_committed_voxtune_curve};
    use crate::pipeline::wav_io::write_stereo_wav_atomic;

    static TEST_COUNTER: AtomicU64 = AtomicU64::new(0);
    static VOXGLUE_CACHE_TEST_LOCK: Mutex<()> = Mutex::new(());

    #[test]
    fn core_version_matches_workspace() {
        assert_eq!(core_version(), "0.8.0");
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
        let root =
            std::env::temp_dir().join(format!("singee-bridge-test-{}-{id}", std::process::id()));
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

        let renamed =
            rename_project(summary.bundle_path.clone(), "  晴天（测试）  ".to_owned()).unwrap();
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
                trim_start_ms: 0.0,
                trim_end_ms: None,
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
        let toggled =
            save_project_vocal_polish_state(summary.bundle_path.clone(), disabled).unwrap();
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
                trim_start_ms: 0.0,
                trim_end_ms: None,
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

        let c4_hz = pitch_adapter::midi_to_hz(60.0);
        let strained_hz = pitch_adapter::midi_to_hz(67.70);
        let ref_a4_hz = pitch_adapter::midi_to_hz(69.0);
        let inst_hz = 130.81_f32;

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
        let res =
            render_project_vocal_polish(summary.bundle_path.clone(), cfg, hint, Some(-24.0), false)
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
                trim_start_ms: 0.0,
                trim_end_ms: None,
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
        let _guard = VOXGLUE_CACHE_TEST_LOCK
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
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
        assert!(has_cached_stage_for_bundle(&summary.bundle_path));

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
                trim_start_ms: 0.0,
                trim_end_ms: None,
            },
        )
        .unwrap();
        assert_eq!(exported.output_frames, total as u64);
        assert!(exported.peak_linear > 0.0 && exported.peak_linear <= 0.892);

        assert_eq!(
            vocal_raw_before,
            std::fs::read(bundle.join("vocal_raw.wav")).unwrap()
        );
        assert_eq!(
            bgm_raw_before,
            std::fs::read(bundle.join("bgm_raw.wav")).unwrap()
        );
        assert!(is_stage_cache_empty());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn voxglue_bytes_and_take_recorder_le_bytes_match_float_paths() {
        let _guard = VOXGLUE_CACHE_TEST_LOCK
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let root = std::env::temp_dir().join(format!(
            "singee_bridge_le_bytes_test_{}_{}",
            std::process::id(),
            TEST_COUNTER.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = std::fs::remove_dir_all(&root);
        let projects_dir = root.join("projects");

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

        // Take A: legacy float-vector path.
        let rec_float = TakeRecorder::start(
            projects_dir.to_string_lossy().into_owned(),
            "take_float_path".to_owned(),
            "2026-12-28T10:00:00Z".to_owned(),
            AccompanimentMode::FilePlayback,
            true,
        )
        .unwrap();
        rec_float.append_vocal_pcm(vocal.clone()).unwrap();
        rec_float.append_bgm_pcm(bgm_raw.clone()).unwrap();
        let sum_float = rec_float.finish(0.0).unwrap();

        // Take B: zero-boxing little-endian IEEE-754 byte-buffer path.
        let rec_bytes = TakeRecorder::start(
            projects_dir.to_string_lossy().into_owned(),
            "take_bytes_path".to_owned(),
            "2026-12-28T10:00:00Z".to_owned(),
            AccompanimentMode::FilePlayback,
            true,
        )
        .unwrap();
        // Verify unaligned byte buffers are rejected cleanly.
        assert_eq!(
            rec_bytes.append_vocal_pcm_le_bytes(vec![0u8; 3]),
            Err(BridgeError::InvalidArgument)
        );
        assert_eq!(
            rec_bytes.append_bgm_pcm_le_bytes(vec![0u8; 4]),
            Err(BridgeError::InvalidArgument)
        );
        rec_bytes
            .append_vocal_pcm_le_bytes(encode_f32_slice_le(&vocal))
            .unwrap();
        rec_bytes
            .append_bgm_pcm_le_bytes(encode_f32_slice_le(&bgm_raw))
            .unwrap();
        let sum_bytes = rec_bytes.finish(0.0).unwrap();

        let bundle_float = Path::new(&sum_float.bundle_path);
        let bundle_bytes = Path::new(&sum_bytes.bundle_path);
        assert_eq!(
            std::fs::read(bundle_float.join("vocal_raw.wav")).unwrap(),
            std::fs::read(bundle_bytes.join("vocal_raw.wav")).unwrap()
        );
        assert_eq!(
            std::fs::read(bundle_float.join("bgm_raw.wav")).unwrap(),
            std::fs::read(bundle_bytes.join("bgm_raw.wav")).unwrap()
        );

        let cfg = preset_default_vocal_polish_config(VocalPolishPreset::PopKtv);
        let job_float = prepare_project_voxglue_job(
            sum_float.bundle_path.clone(),
            cfg.clone(),
            Vec::new(),
            Some(-20.0),
            false,
        )
        .unwrap();
        let job_bytes = prepare_project_voxglue_job_bytes(
            sum_bytes.bundle_path.clone(),
            cfg.clone(),
            Vec::new(),
            Some(-20.0),
            false,
        )
        .unwrap();
        assert_eq!(job_float.window_count, job_bytes.window_count);
        assert_eq!(job_float.window_frames, job_bytes.window_frames);
        assert_eq!(job_float.feature_dim, job_bytes.feature_dim);
        assert_eq!(job_float.window_weights, job_bytes.window_weights);
        assert_eq!(
            encode_f32_slice_le(&job_float.features_flat),
            job_bytes.features_f32_le
        );

        let rider = vec![0.5_f32; 500];
        let vocal_eq = vec![0.25_f32; 25 * 12];
        let bgm_mid_cut = vec![2.5_f32; 500 * 8];
        let global_params = vec![0.5_f32; 10];

        // Reject unaligned byte curve inputs cleanly.
        assert_eq!(
            render_project_voxglue_polish_bytes(
                sum_bytes.bundle_path.clone(),
                cfg.clone(),
                Vec::new(),
                Some(-20.0),
                false,
                VoxGlueCurveInputBytes {
                    window_count: 1,
                    rider_db_f32_le: vec![0u8; 3],
                    vocal_eq_db_f32_le: encode_f32_slice_le(&vocal_eq),
                    bgm_mid_cut_db_f32_le: encode_f32_slice_le(&bgm_mid_cut),
                    global_params_f32_le: encode_f32_slice_le(&global_params),
                },
            ),
            Err(BridgeError::InvalidArgument)
        );

        let res_float = render_project_voxglue_polish(
            sum_float.bundle_path.clone(),
            cfg.clone(),
            Vec::new(),
            Some(-20.0),
            false,
            VoxGlueCurveInput {
                window_count: 1,
                rider_db_flat: rider.clone(),
                vocal_eq_db_flat: vocal_eq.clone(),
                bgm_mid_cut_db_flat: bgm_mid_cut.clone(),
                global_params_flat: global_params.clone(),
            },
        )
        .unwrap();
        let res_bytes = render_project_voxglue_polish_bytes(
            sum_bytes.bundle_path.clone(),
            cfg,
            Vec::new(),
            Some(-20.0),
            false,
            VoxGlueCurveInputBytes {
                window_count: 1,
                rider_db_f32_le: encode_f32_slice_le(&rider),
                vocal_eq_db_f32_le: encode_f32_slice_le(&vocal_eq),
                bgm_mid_cut_db_f32_le: encode_f32_slice_le(&bgm_mid_cut),
                global_params_f32_le: encode_f32_slice_le(&global_params),
            },
        )
        .unwrap();

        assert!(res_float.summary.has_polished_vocal);
        assert!(res_bytes.summary.has_polished_vocal);
        assert_eq!(
            std::fs::read(bundle_float.join(VOCAL_POLISHED_CACHE_FILE)).unwrap(),
            std::fs::read(bundle_bytes.join(VOCAL_POLISHED_CACHE_FILE)).unwrap()
        );
        assert_eq!(
            std::fs::read(bundle_float.join(BGM_RAW_GLUED_CACHE_FILE)).unwrap(),
            std::fs::read(bundle_bytes.join(BGM_RAW_GLUED_CACHE_FILE)).unwrap()
        );
        assert!(is_stage_cache_empty());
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

    #[test]
    fn voxtune_prepare_commit_fuses_with_polish_voxglue_and_note_edits() {
        let _guard = VOXGLUE_CACHE_TEST_LOCK
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        clear_voxtune_cache();

        let root = std::env::temp_dir().join(format!(
            "singee_bridge_voxtune_test_{}_{}",
            std::process::id(),
            TEST_COUNTER.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = std::fs::remove_dir_all(&root);
        let projects_dir = root.join("projects");
        let recorder = TakeRecorder::start(
            projects_dir.to_string_lossy().into_owned(),
            "voxtune_take_01".to_owned(),
            "2026-12-30T09:40:00Z".to_owned(),
            AccompanimentMode::FilePlayback,
            true,
        )
        .unwrap();

        let sr = 48_000_u32;
        let total = sr as usize; // 1.0 s -> 100 frames at 100 Hz
        let detuned_hz = 440.0 * 2.0_f32.powf(-0.35 / 12.0); // 35c flat of A4 (69)
        let mut vocal = Vec::with_capacity(total);
        let mut bgm_raw = Vec::with_capacity(total * 2);
        for i in 0..total {
            let t = i as f32 / sr as f32;
            let env = if i < 2400 {
                i as f32 / 2400.0
            } else if i > total - 2400 {
                (total - i) as f32 / 2400.0
            } else {
                1.0
            };
            vocal.push(
                env * (0.18 * (std::f32::consts::TAU * detuned_hz * t).sin()
                    + 0.08 * (std::f32::consts::TAU * 2.0 * detuned_hz * t).sin()),
            );
            let b = 0.08 * (std::f32::consts::TAU * 440.0 * t).sin();
            bgm_raw.push(b);
            bgm_raw.push(b);
        }
        recorder.append_vocal_pcm(vocal).unwrap();
        recorder.append_bgm_pcm(bgm_raw).unwrap();
        let summary = recorder.finish(0.0).unwrap();
        let bundle = Path::new(&summary.bundle_path);
        let vocal_raw_before = std::fs::read(bundle.join("vocal_raw.wav")).unwrap();

        // Disabled config returns 0 windows cleanly.
        let mut disabled_cfg = preset_default_vocal_polish_config(VocalPolishPreset::Natural);
        disabled_cfg.enabled = false;
        let disabled_job = prepare_project_voxtune_job_bytes(
            summary.bundle_path.clone(),
            disabled_cfg,
            Vec::new(),
            false,
        )
        .unwrap();
        assert_eq!(disabled_job.window_count, 0);
        assert!(disabled_job.features_f32_le.is_empty());
        assert_eq!(disabled_job.controls_f32_le.len(), 4 * 4);

        // Enabled config prepares [1, 1000, 36] features + [1, 4] controls.
        let mut cfg = preset_default_vocal_polish_config(VocalPolishPreset::PopKtv);
        cfg.key_manual = true;
        cfg.key_root = Some(0);
        cfg.scale = MusicalScale::Major;

        let job = prepare_project_voxtune_job_bytes(
            summary.bundle_path.clone(),
            cfg.clone(),
            Vec::new(),
            false,
        )
        .unwrap();
        assert_eq!(job.window_count, 1);
        assert_eq!(job.total_frames, 100);
        assert_eq!(job.window_frames, 1000);
        assert_eq!(job.feature_dim, 36);
        assert_eq!(job.controls_dim, 4);
        assert_eq!(job.features_f32_le.len(), 1000 * 36 * 4);
        assert_eq!(job.controls_f32_le.len(), 4 * 4);

        // Additive v1.2 40-dim feature extraction and invalid dimension rejection.
        let job_v12 = prepare_project_voxtune_job_bytes_with_dim(
            summary.bundle_path.clone(),
            cfg.clone(),
            Vec::new(),
            false,
            40,
        )
        .unwrap();
        assert_eq!(job_v12.window_count, 1);
        assert_eq!(job_v12.feature_dim, 40);
        assert_eq!(job_v12.features_f32_le.len(), 1000 * 40 * 4);
        assert_eq!(
            prepare_project_voxtune_job_bytes_with_dim(
                summary.bundle_path.clone(),
                cfg.clone(),
                Vec::new(),
                false,
                38,
            )
            .unwrap_err(),
            BridgeError::InvalidArgument
        );
        // Re-prepare 36-dim so subsequent 36-dim cache-hit test verifies exact dim matching.
        let _ = prepare_project_voxtune_job_bytes(
            summary.bundle_path.clone(),
            cfg.clone(),
            Vec::new(),
            false,
        )
        .unwrap();

        // Commit a +35c neural pitch curve (+35c pulls 68.65 -> 69.00 A4).
        let delta = vec![35.0_f32; 1000];
        let bnd = vec![0.0_f32; 1000];
        let center = vec![35.0_f32; 1000];
        commit_project_voxtune_curve_bytes(
            summary.bundle_path.clone(),
            cfg.clone(),
            Vec::new(),
            false,
            VoxTuneCurveInputBytes {
                window_count: 1,
                delta_cents_f32_le: encode_f32_slice_le(&delta),
                note_boundary_probs_f32_le: encode_f32_slice_le(&bnd),
                note_center_delta_cents_f32_le: encode_f32_slice_le(&center),
            },
        )
        .unwrap();
        assert!(has_committed_voxtune_curve());

        // Calling prepare again with only reverb changed reuses the committed curve (0 windows).
        let mut reverb_tweaked = cfg.clone();
        reverb_tweaked.reverb = 0.72;
        let cached_hit = prepare_project_voxtune_job_bytes(
            summary.bundle_path.clone(),
            reverb_tweaked,
            Vec::new(),
            false,
        )
        .unwrap();
        assert_eq!(cached_hit.window_count, 0);

        // Render via pure-DSP polish path consuming the committed VoxTune curve.
        let res_vt = render_project_vocal_polish(
            summary.bundle_path.clone(),
            cfg.clone(),
            Vec::new(),
            Some(-22.0),
            false,
        )
        .unwrap();
        assert!(res_vt.summary.has_polished_vocal);
        assert!(
            res_vt.median_abs_cents_after < 5.0,
            "expected +35c committed VoxTune curve to align 68.65 -> 69.00, got {}c",
            res_vt.median_abs_cents_after
        );
        assert!(!res_vt.notes.is_empty());

        // Manual Bypass override must leave target_midi == raw_midi on that note.
        let first_note_id = res_vt.notes[0].note_id;
        let mut cfg_bypass = cfg.clone();
        cfg_bypass.note_edits = vec![NoteEdit {
            note_id: first_note_id,
            semitone_offset: 0,
            mode: NoteEditMode::Bypass,
        }];
        let res_bypass = render_project_vocal_polish(
            summary.bundle_path.clone(),
            cfg_bypass,
            Vec::new(),
            Some(-22.0),
            false,
        )
        .unwrap();
        let voiced_pts: Vec<_> = res_bypass.contour.iter().filter(|p| p.voiced).collect();
        assert!(!voiced_pts.is_empty());
        assert!(
            voiced_pts
                .iter()
                .all(|p| (p.target_midi - p.raw_midi).abs() < 1e-3),
            "expected Bypass note edit to suppress neural shift"
        );

        // Manual +2 semitone offset on Auto note composes cleanly on top of VoxTune curve.
        let mut cfg_shift = cfg.clone();
        cfg_shift.note_edits = vec![NoteEdit {
            note_id: first_note_id,
            semitone_offset: 2,
            mode: NoteEditMode::Auto,
        }];
        let res_shift = render_project_vocal_polish(
            summary.bundle_path.clone(),
            cfg_shift,
            Vec::new(),
            Some(-22.0),
            false,
        )
        .unwrap();
        let mid_pt = res_shift
            .contour
            .iter()
            .filter(|p| p.voiced)
            .nth(res_shift.contour.len() / 2)
            .expect("voiced contour point");
        assert!(
            (mid_pt.target_midi - mid_pt.raw_midi - 2.35).abs() < 0.15,
            "expected +2.35 st total shift (35c neural + 2 st manual), got raw={} target={}",
            mid_pt.raw_midi,
            mid_pt.target_midi
        );

        // VoxGlue staging composes seamlessly with committed VoxTune curve.
        let vg_job = prepare_project_voxglue_job_bytes(
            summary.bundle_path.clone(),
            cfg.clone(),
            Vec::new(),
            Some(-22.0),
            false,
        )
        .unwrap();
        assert_eq!(vg_job.window_count, 1);

        // Clearing VoxTune cache falls back cleanly to pure-DSP pitch curve.
        clear_voxtune_cache();
        assert!(!has_committed_voxtune_curve());
        let res_fallback = render_project_vocal_polish(
            summary.bundle_path.clone(),
            cfg,
            Vec::new(),
            Some(-22.0),
            false,
        )
        .unwrap();
        assert!(res_fallback.summary.has_polished_vocal);
        assert_eq!(
            vocal_raw_before,
            std::fs::read(bundle.join("vocal_raw.wav")).unwrap()
        );
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn sg011_stale_polish_render_never_overwrites_newer_disabled_state() {
        let id = TEST_COUNTER.fetch_add(1, Ordering::Relaxed);
        let root =
            std::env::temp_dir().join(format!("singee-sg011-test-{}-{id}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);

        let recorder = TakeRecorder::start(
            root.to_string_lossy().into_owned(),
            "sg011_polish_race".to_owned(),
            "2026-12-31T10:37:00Z".to_owned(),
            AccompanimentMode::ExternalMixVocalOnly,
            false,
        )
        .unwrap();
        // 8 seconds of voiced synthetic vocal so F0 + DSP render takes measurable time.
        let sr = 48_000_usize;
        let frames = sr * 8;
        let vocal: Vec<f32> = (0..frames)
            .map(|i| {
                let t = i as f32 / sr as f32;
                0.25 * (std::f32::consts::TAU * 265.0 * t).sin()
                    + 0.08 * (std::f32::consts::TAU * 530.0 * t).sin()
            })
            .collect();
        recorder.append_vocal_pcm(vocal).unwrap();
        let summary = recorder.finish(0.0).unwrap();
        let bundle_path = summary.bundle_path.clone();
        let f0_cache_path = Path::new(&bundle_path).join("render_cache/pitch_f0_cache.json");

        let pop_cfg = preset_default_vocal_polish_config(VocalPolishPreset::PopKtv);
        let mut disabled_cfg = pop_cfg.clone();
        disabled_cfg.enabled = false;

        let render_bundle = bundle_path.clone();
        let render_cfg = pop_cfg.clone();
        let handle = std::thread::spawn(move || {
            render_project_vocal_polish(render_bundle, render_cfg, Vec::new(), None, false)
        });

        // Wait until F0 cache appears (mid-render), then disable polish on main thread.
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
        while !f0_cache_path.exists() && std::time::Instant::now() < deadline {
            std::thread::sleep(std::time::Duration::from_millis(5));
        }
        let disabled_summary =
            save_project_vocal_polish_state(bundle_path.clone(), disabled_cfg).unwrap();
        assert!(!disabled_summary.use_polished_vocal);

        let render_outcome = handle.join().unwrap();
        // Stale render must abort with InvalidState (or, if it beat the wait, disable still won last).
        assert!(
            render_outcome == Err(BridgeError::InvalidState)
                || !load_project(bundle_path.clone())
                    .unwrap()
                    .use_polished_vocal
        );
        let final_loaded = load_project(bundle_path).unwrap();
        assert!(
            !final_loaded.use_polished_vocal,
            "stale render re-enabled usePolishedVocal on disk!"
        );
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn voxtune_v2_64dim_4000f_and_fcpe_aux_roundtrip() {
        let _guard = VOXGLUE_CACHE_TEST_LOCK
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        clear_voxtune_cache();

        let root = std::env::temp_dir().join(format!(
            "singee_bridge_voxtune_v2_test_{}_{}",
            std::process::id(),
            TEST_COUNTER.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = std::fs::remove_dir_all(&root);
        let projects_dir = root.join("projects");
        let recorder = TakeRecorder::start(
            projects_dir.to_string_lossy().into_owned(),
            "voxtune_v2_take_01".to_owned(),
            "2027-01-01T12:00:00Z".to_owned(),
            AccompanimentMode::FilePlayback,
            true,
        )
        .unwrap();

        let sr = 48_000_u32;
        let total = sr as usize; // 1.0 s -> 100 frames at 100 Hz
        let mut vocal = Vec::with_capacity(total);
        let mut bgm_inst = Vec::with_capacity(total * 2);
        let mut bgm_raw = Vec::with_capacity(total * 2);
        for i in 0..total {
            let t = i as f32 / sr as f32;
            let v = 0.16 * (std::f32::consts::TAU * 432.0 * t).sin();
            vocal.push(v);
            // Bass C2 (65.41 Hz) + harmony C4 (261.63 Hz) in instrumental, plus ref vocal A4 (440 Hz).
            let inst = 0.12 * (std::f32::consts::TAU * 65.406 * t).sin()
                + 0.10 * (std::f32::consts::TAU * 261.626 * t).sin();
            let orig_v = 0.12 * (std::f32::consts::TAU * 440.0 * t).sin();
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

        // 1. Commit synthetic FCPE 360-bin posteriors for vocal and ref, verifying aux persistence.
        let fcpe_job = prepare_project_fcpe_job_bytes(summary.bundle_path.clone(), false).unwrap();
        assert_eq!(fcpe_job.vocal_window_count, 1);
        assert_eq!(fcpe_job.ref_window_count, 1);

        let n_bins = singee_pitch::infra::FCPE_OUT_BINS;
        let win_f = singee_pitch::infra::FCPE_WINDOW_FRAMES;
        let mut vocal_probs = vec![0.0_f32; win_f * n_bins];
        let mut ref_probs = vec![0.0_f32; win_f * n_bins];
        // Vocal: bin 220 (~432 Hz) main peak + bin 281 (+61 octave contender) on frames 0..80,
        // and soft phrase tail (peak 0.003 in (0.0015..=0.006]) on frames 80..100.
        for t in 0..100 {
            let row = &mut vocal_probs[t * n_bins..(t + 1) * n_bins];
            if t < 80 {
                row[220] = 0.60;
                row[281] = 0.15;
                row[219] = 0.05;
                row[221] = 0.05;
            } else {
                row[220] = 0.003;
                row[219] = 0.001;
                row[221] = 0.001;
            }
            let r_row = &mut ref_probs[t * n_bins..(t + 1) * n_bins];
            r_row[222] = 0.72;
            r_row[221] = 0.06;
            r_row[223] = 0.06;
        }
        commit_project_fcpe_f0_bytes(
            summary.bundle_path.clone(),
            false,
            1,
            encode_f32_slice_le(&vocal_probs),
            1,
            encode_f32_slice_le(&ref_probs),
        )
        .unwrap();

        // Fresh FCPE cache with aux skips redundant FCPE extraction.
        let fcpe_job_again =
            prepare_project_fcpe_job_bytes(summary.bundle_path.clone(), false).unwrap();
        assert_eq!(fcpe_job_again.vocal_window_count, 0);
        assert_eq!(fcpe_job_again.ref_window_count, 0);

        // 2. Prepare VoxTune v2.0 [1, 4000, 64] features with explicit 4000/800 geometry.
        let cfg = preset_default_vocal_polish_config(VocalPolishPreset::PopKtv);
        let job_v2 = prepare_project_voxtune_job_bytes_v2(
            summary.bundle_path.clone(),
            cfg.clone(),
            Vec::new(),
            false,
            64,
            4000,
            800,
        )
        .unwrap();
        assert_eq!(job_v2.window_count, 1);
        assert_eq!(job_v2.total_frames, 100);
        assert_eq!(job_v2.window_frames, 4000);
        assert_eq!(job_v2.feature_dim, 64);
        assert_eq!(job_v2.features_f32_le.len(), 4000 * 64 * 4);

        let feats = crate::le_bytes::decode_f32_vec_le(&job_v2.features_f32_le).unwrap();
        assert!(feats.iter().all(|v| v.is_finite()));
        // Frame 40 should carry FCPE aux entropy (> 0), positive octave_alt_ratio (~0.25),
        // bass C2 chroma at ch 14 (pitch class 0), and ref confidence at ch 58.
        let f40 = &feats[40 * 64..41 * 64];
        assert!(f40[4] > 0.01 && f40[4] < 0.8, "expected valid FCPE entropy, got {}", f40[4]);
        assert!(
            f40[5] > 0.10,
            "expected positive +61 octave contender ratio, got {}",
            f40[5]
        );
        assert!(f40[14] > 0.3, "expected bass C2 chroma at ch 14, got {}", f40[14]);
        assert!(f40[58] > 0.5, "expected ref confidence at ch 58, got {}", f40[58]);
        // Frame 90 (soft tail 0.003) should still preserve non-zero soft pitch contour.
        let f90 = &feats[90 * 64..91 * 64];
        assert!(f90[3] >= 0.08 && f90[3] <= 0.52, "expected soft tail conf, got {}", f90[3]);
        assert!(f90[0].abs() > 0.01, "expected preserved soft tail pitch at ch 0");

        // Invalid geometry rejected cleanly.
        assert_eq!(
            prepare_project_voxtune_job_bytes_v2(
                summary.bundle_path.clone(),
                cfg.clone(),
                Vec::new(),
                false,
                64,
                32,
                8,
            )
            .unwrap_err(),
            BridgeError::InvalidArgument
        );
        assert_eq!(
            prepare_project_voxtune_job_bytes_v2(
                summary.bundle_path.clone(),
                cfg.clone(),
                Vec::new(),
                false,
                64,
                4000,
                4000,
            )
            .unwrap_err(),
            BridgeError::InvalidArgument
        );

        // 3. Commit 4000-frame curves (cached path) and verify cache-hit skips re-inference.
        let delta = vec![25.0_f32; 4000];
        let bnd = vec![0.0_f32; 4000];
        let center = vec![25.0_f32; 4000];
        commit_project_voxtune_curve_bytes(
            summary.bundle_path.clone(),
            cfg.clone(),
            Vec::new(),
            false,
            VoxTuneCurveInputBytes {
                window_count: 1,
                delta_cents_f32_le: encode_f32_slice_le(&delta),
                note_boundary_probs_f32_le: encode_f32_slice_le(&bnd),
                note_center_delta_cents_f32_le: encode_f32_slice_le(&center),
            },
        )
        .unwrap();
        let hit = prepare_project_voxtune_job_bytes_v2(
            summary.bundle_path.clone(),
            cfg.clone(),
            Vec::new(),
            false,
            64,
            4000,
            800,
        )
        .unwrap();
        assert_eq!(hit.window_count, 0);
        assert_eq!(hit.window_frames, 4000);

        // 4. Uncached commit infers 4000/800 geometry cleanly and renders without error.
        clear_voxtune_cache();
        commit_project_voxtune_curve_bytes(
            summary.bundle_path.clone(),
            cfg.clone(),
            Vec::new(),
            false,
            VoxTuneCurveInputBytes {
                window_count: 1,
                delta_cents_f32_le: encode_f32_slice_le(&delta),
                note_boundary_probs_f32_le: encode_f32_slice_le(&bnd),
                note_center_delta_cents_f32_le: encode_f32_slice_le(&center),
            },
        )
        .unwrap();
        let res = render_project_vocal_polish(
            summary.bundle_path.clone(),
            cfg,
            Vec::new(),
            Some(-22.0),
            false,
        )
        .unwrap();
        assert!(res.summary.has_polished_vocal);

        clear_voxtune_cache();
        let _ = std::fs::remove_dir_all(&root);
    }
}
