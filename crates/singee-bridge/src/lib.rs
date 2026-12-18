//! Composition root and UniFFI control-plane bridge for Singee.

use std::fmt;
use std::path::Path;
use std::sync::Arc;

use singee_audio::adapter as audio_adapter;
use singee_project::adapter as project_adapter;
use singee_project::infra::fs::{FsProjectRepository, FsTakeRecorder, export_mix_wav as fs_export_mix_wav};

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
}

/// Accompaniment capture and monitoring routing mode for a recording session.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum AccompanimentMode {
    FilePlayback,
    SystemPassthrough,
    SystemManagedMix,
    ExternalMixVocalOnly,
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
        }
    }
}

fn mode_from_project_record(
    kind: project_adapter::AccompanimentModeKind,
    has_bgm: bool,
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
            if has_bgm {
                AccompanimentMode::FilePlayback
            } else {
                AccompanimentMode::ExternalMixVocalOnly
            }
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

impl From<ExportRequest> for project_adapter::ExportConfig {
    fn from(req: ExportRequest) -> Self {
        Self {
            vocal_gain_db: req.vocal_gain_db,
            bgm_gain_db: req.bgm_gain_db,
            alignment_offset_ms: req.alignment_offset_ms,
            include_bgm: req.include_bgm,
            original_vocal_mix: req.original_vocal_mix,
            use_clean_vocal: req.use_clean_vocal,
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

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};

    static TEST_COUNTER: AtomicU64 = AtomicU64::new(0);

    #[test]
    fn core_version_matches_workspace() {
        assert_eq!(core_version(), "0.1.0");
    }

    #[test]
    fn bridge_capabilities_delegate_to_audio_core() {
        let mac = platform_capabilities(TargetPlatform::MacOS);
        let ios = platform_capabilities(TargetPlatform::IOS);
        assert!(mac.system_passthrough);
        assert!(mac.system_managed_mix);
        assert!(!mac.replaykit_broadcast);
        assert!(!ios.system_passthrough);
        assert!(!ios.system_managed_mix);
        assert!(!ios.replaykit_broadcast);
        assert!(ios.file_playback);
        assert!(ios.external_mix_vocal_only);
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
}
