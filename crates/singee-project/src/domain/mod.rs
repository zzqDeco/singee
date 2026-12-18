//! Pure domain types and outbound persistence ports for `.singee` project bundles.

use std::fmt;

/// Accompaniment capture mode serialized in `project.json` (`accompanimentMode`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AccompanimentModeKind {
    FilePlayback,
    SystemPassthrough,
    SystemManagedMix,
    ExternalMixVocalOnly,
    ReplaykitBroadcast,
}

impl AccompanimentModeKind {
    /// Returns the canonical `project.schema.json` string representation.
    pub const fn as_str(&self) -> &'static str {
        match self {
            Self::FilePlayback => "file_playback",
            Self::SystemPassthrough => "system_passthrough",
            Self::SystemManagedMix => "system_managed_mix",
            Self::ExternalMixVocalOnly => "external_mix_vocal_only",
            Self::ReplaykitBroadcast => "replaykit_broadcast",
        }
    }

    /// Parses a `project.schema.json` `accompanimentMode` string.
    pub fn parse(raw: &str) -> Result<Self, ProjectError> {
        match raw {
            "file_playback" => Ok(Self::FilePlayback),
            "system_passthrough" => Ok(Self::SystemPassthrough),
            "system_managed_mix" => Ok(Self::SystemManagedMix),
            "external_mix_vocal_only" => Ok(Self::ExternalMixVocalOnly),
            "replaykit_broadcast" => Ok(Self::ReplaykitBroadcast),
            _ => Err(ProjectError::InvalidArgument),
        }
    }
}

/// Validated opaque identifier for a persisted Singee project bundle.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct ProjectId(pub String);

impl ProjectId {
    /// Validates `raw` contains `1..=128` ASCII `[A-Za-z0-9_-]` characters.
    pub fn parse(raw: &str) -> Result<Self, ProjectError> {
        if raw.is_empty() || raw.len() > 128 {
            return Err(ProjectError::InvalidArgument);
        }
        if !raw
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_' || byte == b'-')
        {
            return Err(ProjectError::InvalidArgument);
        }
        Ok(Self(raw.to_owned()))
    }

    /// Returns the underlying validated identifier string.
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

/// Maximum allowed Unicode scalar value count for a trimmed project display name.
pub const MAX_DISPLAY_NAME_CHARS: usize = 120;

/// Trims leading/trailing whitespace and validates a user-editable project display name.
///
/// Rejects empty values, strings exceeding [`MAX_DISPLAY_NAME_CHARS`] Unicode scalar values,
/// and strings containing any ASCII or Unicode control character.
pub fn validate_display_name(raw: &str) -> Result<String, ProjectError> {
    let trimmed = raw.trim();
    if trimmed.is_empty()
        || trimmed.chars().count() > MAX_DISPLAY_NAME_CHARS
        || trimmed.chars().any(char::is_control)
    {
        return Err(ProjectError::InvalidArgument);
    }
    Ok(trimmed.to_owned())
}

/// Minimal project manifest metadata exposed in Phase 0.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProjectMetadata {
    pub id: ProjectId,
    pub schema_version: u32,
    pub sample_rate_hz: u32,
}

/// Full Phase 1 project summary derived from `project.json` and raw track headers.
#[derive(Debug, Clone, PartialEq)]
pub struct ProjectRecord {
    pub schema_version: u32,
    pub project_id: String,
    pub created_at: String,
    pub sample_rate_hz: u32,
    pub accompaniment_mode: AccompanimentModeKind,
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

/// Parameters controlling an offline stereo mixdown export.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ExportConfig {
    pub vocal_gain_db: f64,
    pub bgm_gain_db: f64,
    pub alignment_offset_ms: f64,
    pub include_bgm: bool,
    pub original_vocal_mix: f64,
    pub use_clean_vocal: bool,
}

/// Summary statistics returned after a successful stereo mixdown export.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ExportStats {
    pub output_frames: u64,
    pub duration_ms: u64,
    pub peak_linear: f32,
    pub sample_rate_hz: u32,
}

/// Domain error returned by project persistence and export operations.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProjectError {
    InvalidArgument,
    InvalidState,
    NotFound,
    UnsupportedSchema,
    IoFailure,
    StorageUnavailable,
}

impl fmt::Display for ProjectError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidArgument => f.write_str("invalid project argument"),
            Self::InvalidState => f.write_str("invalid project recorder or bundle state"),
            Self::NotFound => f.write_str("project was not found"),
            Self::UnsupportedSchema => f.write_str("unsupported project schema version"),
            Self::IoFailure => f.write_str("project I/O operation failed"),
            Self::StorageUnavailable => f.write_str("project storage is unavailable"),
        }
    }
}

impl std::error::Error for ProjectError {}

/// Outbound port for loading Phase 0 `.singee` project metadata.
pub trait ProjectStorePort {
    fn load_metadata(&self, project_id: &ProjectId) -> Result<ProjectMetadata, ProjectError>;
}

/// Outbound port for loading, updating, and listing `.singee` project manifests.
pub trait ProjectRepositoryPort {
    fn load_manifest(&self, bundle_path: &str) -> Result<(String, ProjectRecord), ProjectError>;

    fn save_manifest(
        &self,
        bundle_path: &str,
        vocal_gain_db: f64,
        bgm_gain_db: f64,
        alignment_offset_ms: f64,
        original_vocal_mix: f64,
        use_clean_vocal: bool,
    ) -> Result<ProjectRecord, ProjectError>;

    fn rename_manifest(
        &self,
        bundle_path: &str,
        display_name: &str,
    ) -> Result<ProjectRecord, ProjectError>;

    fn list_manifests(&self, parent_dir: &str) -> Result<Vec<(String, ProjectRecord)>, ProjectError>;
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn project_id_validation_accepts_safe_ids_and_rejects_traversal() {
        assert_eq!(ProjectId::parse("take-01_ABC").unwrap().as_str(), "take-01_ABC");
        assert!(ProjectId::parse(&"a".repeat(128)).is_ok());

        for bad in [
            "",
            ".",
            "..",
            "../escape",
            "a/b",
            "a\\b",
            "a b",
            "take.singee",
            "café",
            "null\0byte",
        ] {
            assert_eq!(ProjectId::parse(bad), Err(ProjectError::InvalidArgument), "for {bad:?}");
        }
        assert_eq!(
            ProjectId::parse(&"a".repeat(129)),
            Err(ProjectError::InvalidArgument)
        );
    }

    #[test]
    fn accompaniment_mode_kind_round_trips() {
        for mode in [
            AccompanimentModeKind::FilePlayback,
            AccompanimentModeKind::SystemPassthrough,
            AccompanimentModeKind::SystemManagedMix,
            AccompanimentModeKind::ExternalMixVocalOnly,
            AccompanimentModeKind::ReplaykitBroadcast,
        ] {
            assert_eq!(AccompanimentModeKind::parse(mode.as_str()), Ok(mode));
        }
        assert_eq!(
            AccompanimentModeKind::parse("unknown"),
            Err(ProjectError::InvalidArgument)
        );
    }

    #[test]
    fn display_name_validation_trims_and_enforces_bounds_and_control_chars() {
        assert_eq!(
            validate_display_name("  晴天（测试）  "),
            Ok("晴天（测试）".to_owned())
        );
        assert_eq!(
            validate_display_name("\u{3000}Take 1\u{3000}"),
            Ok("Take 1".to_owned())
        );
        assert_eq!(validate_display_name("a"), Ok("a".to_owned()));
        let max_utf8 = "晴".repeat(MAX_DISPLAY_NAME_CHARS);
        assert_eq!(validate_display_name(&format!("  {max_utf8}  ")), Ok(max_utf8));

        for bad in [
            "",
            "   ",
            "\t\r\n",
            "line1\nline2",
            "line1\rline2",
            "nul\0byte",
            "\0leading",
            "trailing\0",
            "tab\tinside",
            "del\u{007f}char",
            "esc\u{001b}seq",
            "nel\u{0085}char",
        ] {
            assert_eq!(
                validate_display_name(bad),
                Err(ProjectError::InvalidArgument),
                "expected InvalidArgument for {bad:?}"
            );
        }
        assert_eq!(
            validate_display_name(&"a".repeat(MAX_DISPLAY_NAME_CHARS + 1)),
            Err(ProjectError::InvalidArgument)
        );
        assert_eq!(
            validate_display_name(&"晴".repeat(MAX_DISPLAY_NAME_CHARS + 1)),
            Err(ProjectError::InvalidArgument)
        );
    }
}
