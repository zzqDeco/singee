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

/// Maximum allowed manual note-edit entries in a project's vocal polish settings.
pub const MAX_POLISH_NOTE_EDITS: usize = 4096;

/// Minimum allowed manual semitone transpose offset for a note edit.
pub const MIN_NOTE_SEMITONE_OFFSET: i32 = -24;

/// Maximum allowed manual semitone transpose offset for a note edit.
pub const MAX_NOTE_SEMITONE_OFFSET: i32 = 24;

/// Number of chromatic pitch classes (`0..12`, where `0` is C and `11` is B).
pub const PITCH_CLASS_COUNT: u8 = 12;

/// Vocal polish preset serialized in `project.json` (`polish.preset`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PolishPresetKind {
    Natural,
    PopKtv,
    Studio,
    WarmFolk,
    LightElectro,
    Custom,
}

/// Musical scale mode serialized in `project.json` (`polish.scale`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ScaleModeKind {
    Major,
    Minor,
    Chromatic,
}

/// Per-note pitch correction behavior serialized in `project.json` (`polish.noteEdits[].mode`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NoteEditModeKind {
    Auto,
    Flatten,
    Bypass,
}

/// Non-destructive manual pitch edit targeting a single detected vocal note.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct NoteEditRecord {
    pub note_id: u32,
    pub semitone_offset: i32,
    pub mode: NoteEditModeKind,
}

/// Non-destructive vocal polish configuration persisted in `project.json` (`polish`).
#[derive(Debug, Clone, PartialEq)]
pub struct VocalPolishSettings {
    pub preset: PolishPresetKind,
    pub key_root: Option<u8>,
    pub scale: ScaleModeKind,
    pub key_manual: bool,
    pub pitch_amount: f64,
    pub pitch_speed: f64,
    pub clarity: f64,
    pub reverb: f64,
    pub high_note_support: f64,
    pub room_clarity: f64,
    pub mix_glue: f64,
    pub note_edits: Vec<NoteEditRecord>,
}

impl VocalPolishSettings {
    /// Returns default normalized `[0.0, 1.0]` slider values for `preset` as
    /// `(pitch_amount, pitch_speed, clarity, reverb, high_note_support, room_clarity)`.
    pub const fn preset_slider_defaults(
        preset: PolishPresetKind,
    ) -> (f64, f64, f64, f64, f64, f64) {
        match preset {
            PolishPresetKind::Natural => (0.80, 0.32, 0.50, 0.28, 0.35, 0.45),
            PolishPresetKind::PopKtv | PolishPresetKind::Custom => {
                (0.88, 0.46, 0.62, 0.36, 0.65, 0.65)
            }
            PolishPresetKind::Studio => (0.92, 0.56, 0.72, 0.24, 0.60, 0.80),
            PolishPresetKind::WarmFolk => (0.78, 0.34, 0.44, 0.32, 0.45, 0.50),
            PolishPresetKind::LightElectro => (0.98, 0.92, 0.80, 0.44, 0.70, 0.70),
        }
    }

    /// Returns the default normalized `[0.0, 1.0]` accompaniment mix-glue depth for `preset`.
    pub const fn preset_default_mix_glue(preset: PolishPresetKind) -> f64 {
        match preset {
            PolishPresetKind::Natural => 0.55,
            PolishPresetKind::PopKtv | PolishPresetKind::Custom => 0.65,
            PolishPresetKind::Studio => 0.72,
            PolishPresetKind::WarmFolk => 0.68,
            PolishPresetKind::LightElectro => 0.60,
        }
    }
}

impl Default for VocalPolishSettings {
    fn default() -> Self {
        let (pitch_amount, pitch_speed, clarity, reverb, high_note_support, room_clarity) =
            Self::preset_slider_defaults(PolishPresetKind::PopKtv);
        Self {
            preset: PolishPresetKind::PopKtv,
            key_root: None,
            scale: ScaleModeKind::Major,
            key_manual: false,
            pitch_amount,
            pitch_speed,
            clarity,
            reverb,
            high_note_support,
            room_clarity,
            mix_glue: Self::preset_default_mix_glue(PolishPresetKind::PopKtv),
            note_edits: Vec::new(),
        }
    }
}

/// Validates vocal polish slider bounds, pitch class range, and manual note edit limits.
pub fn validate_polish_settings(polish: &VocalPolishSettings) -> Result<(), ProjectError> {
    let sliders_ok = [
        polish.pitch_amount,
        polish.pitch_speed,
        polish.clarity,
        polish.reverb,
        polish.high_note_support,
        polish.room_clarity,
        polish.mix_glue,
    ]
    .into_iter()
    .all(|value| value.is_finite() && (0.0..=1.0).contains(&value));

    if !sliders_ok
        || !polish.key_root.is_none_or(|root| root < PITCH_CLASS_COUNT)
        || polish.note_edits.len() > MAX_POLISH_NOTE_EDITS
        || !polish.note_edits.iter().all(|edit| {
            (MIN_NOTE_SEMITONE_OFFSET..=MAX_NOTE_SEMITONE_OFFSET).contains(&edit.semitone_offset)
        })
    {
        return Err(ProjectError::InvalidArgument);
    }
    Ok(())
}

/// Maximum allowed non-destructive trim timestamp in milliseconds (24 hours).
pub const MAX_TRIM_MS: f64 = 86_400_000.0;

/// Minimum allowed non-destructive trimmed clip span in milliseconds when saving project trim bounds.
pub const MIN_TRIM_SPAN_MS: f64 = 200.0;

/// Validates non-destructive project trim bounds (`trim_start_ms`, optional `trim_end_ms`).
pub fn validate_trim_bounds(
    trim_start_ms: f64,
    trim_end_ms: Option<f64>,
) -> Result<(f64, Option<f64>), ProjectError> {
    if !trim_start_ms.is_finite() || !(0.0..=MAX_TRIM_MS).contains(&trim_start_ms) {
        return Err(ProjectError::InvalidArgument);
    }
    let start = if trim_start_ms == 0.0 {
        0.0
    } else {
        trim_start_ms
    };
    let end = match trim_end_ms {
        None => None,
        Some(val) => {
            if !val.is_finite()
                || !(0.0..=MAX_TRIM_MS).contains(&val)
                || (val - start) < MIN_TRIM_SPAN_MS
            {
                return Err(ProjectError::InvalidArgument);
            }
            Some(if val == 0.0 { 0.0 } else { val })
        }
    };
    Ok((start, end))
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
    pub use_polished_vocal: bool,
    pub has_polished_vocal: bool,
    pub polish: VocalPolishSettings,
    pub trim_start_ms: f64,
    pub trim_end_ms: Option<f64>,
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
    pub use_polished_vocal: bool,
    pub trim_start_ms: f64,
    pub trim_end_ms: Option<f64>,
}

/// Summary statistics returned after a successful stereo mixdown export.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ExportStats {
    pub output_frames: u64,
    pub duration_ms: u64,
    pub peak_linear: f32,
    pub true_peak_linear: f32,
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

    fn save_manifest_polish(
        &self,
        bundle_path: &str,
        use_polished_vocal: bool,
        polish: &VocalPolishSettings,
    ) -> Result<ProjectRecord, ProjectError>;

    fn save_manifest_trim(
        &self,
        bundle_path: &str,
        trim_start_ms: f64,
        trim_end_ms: Option<f64>,
    ) -> Result<ProjectRecord, ProjectError>;

    fn list_manifests(
        &self,
        parent_dir: &str,
    ) -> Result<Vec<(String, ProjectRecord)>, ProjectError>;
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn project_id_validation_accepts_safe_ids_and_rejects_traversal() {
        assert_eq!(
            ProjectId::parse("take-01_ABC").unwrap().as_str(),
            "take-01_ABC"
        );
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
            assert_eq!(
                ProjectId::parse(bad),
                Err(ProjectError::InvalidArgument),
                "for {bad:?}"
            );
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
        assert_eq!(
            validate_display_name(&format!("  {max_utf8}  ")),
            Ok(max_utf8)
        );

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

    #[test]
    fn vocal_polish_settings_defaults_and_validation() {
        let defaults = VocalPolishSettings::default();
        assert_eq!(defaults.preset, PolishPresetKind::PopKtv);
        assert_eq!(defaults.key_root, None);
        assert_eq!(defaults.scale, ScaleModeKind::Major);
        assert!(!defaults.key_manual);
        assert_eq!(defaults.pitch_amount, 0.88);
        assert_eq!(defaults.pitch_speed, 0.46);
        assert_eq!(defaults.clarity, 0.62);
        assert_eq!(defaults.reverb, 0.36);
        assert_eq!(defaults.high_note_support, 0.65);
        assert_eq!(defaults.room_clarity, 0.65);
        assert_eq!(defaults.mix_glue, 0.65);
        assert!(defaults.note_edits.is_empty());
        assert_eq!(validate_polish_settings(&defaults), Ok(()));

        for (preset, expected) in [
            (
                PolishPresetKind::Natural,
                (0.80, 0.32, 0.50, 0.28, 0.35, 0.45),
            ),
            (
                PolishPresetKind::PopKtv,
                (0.88, 0.46, 0.62, 0.36, 0.65, 0.65),
            ),
            (
                PolishPresetKind::Custom,
                (0.88, 0.46, 0.62, 0.36, 0.65, 0.65),
            ),
            (
                PolishPresetKind::Studio,
                (0.92, 0.56, 0.72, 0.24, 0.60, 0.80),
            ),
            (
                PolishPresetKind::WarmFolk,
                (0.78, 0.34, 0.44, 0.32, 0.45, 0.50),
            ),
            (
                PolishPresetKind::LightElectro,
                (0.98, 0.92, 0.80, 0.44, 0.70, 0.70),
            ),
        ] {
            let actual = VocalPolishSettings::preset_slider_defaults(preset);
            assert_eq!(actual, expected);
            let preset_settings = VocalPolishSettings {
                preset,
                pitch_amount: actual.0,
                pitch_speed: actual.1,
                clarity: actual.2,
                reverb: actual.3,
                high_note_support: actual.4,
                room_clarity: actual.5,
                mix_glue: VocalPolishSettings::preset_default_mix_glue(preset),
                ..Default::default()
            };
            assert_eq!(validate_polish_settings(&preset_settings), Ok(()));
        }

        let mut valid = VocalPolishSettings {
            preset: PolishPresetKind::Custom,
            key_root: Some(11),
            scale: ScaleModeKind::Chromatic,
            key_manual: true,
            pitch_amount: 0.0,
            pitch_speed: 1.0,
            clarity: -0.0,
            reverb: 1.0,
            high_note_support: -0.0,
            room_clarity: 1.0,
            mix_glue: 0.65,
            note_edits: vec![
                NoteEditRecord {
                    note_id: 0,
                    semitone_offset: -24,
                    mode: NoteEditModeKind::Auto,
                },
                NoteEditRecord {
                    note_id: u32::MAX,
                    semitone_offset: 24,
                    mode: NoteEditModeKind::Bypass,
                },
            ],
        };
        assert_eq!(validate_polish_settings(&valid), Ok(()));

        for bad in [-0.001, 1.001, f64::NAN, f64::INFINITY, f64::NEG_INFINITY] {
            let mut s = defaults.clone();
            s.pitch_amount = bad;
            assert_eq!(
                validate_polish_settings(&s),
                Err(ProjectError::InvalidArgument)
            );
            let mut s = defaults.clone();
            s.pitch_speed = bad;
            assert_eq!(
                validate_polish_settings(&s),
                Err(ProjectError::InvalidArgument)
            );
            let mut s = defaults.clone();
            s.clarity = bad;
            assert_eq!(
                validate_polish_settings(&s),
                Err(ProjectError::InvalidArgument)
            );
            let mut s = defaults.clone();
            s.reverb = bad;
            assert_eq!(
                validate_polish_settings(&s),
                Err(ProjectError::InvalidArgument)
            );
            let mut s = defaults.clone();
            s.high_note_support = bad;
            assert_eq!(
                validate_polish_settings(&s),
                Err(ProjectError::InvalidArgument)
            );
            let mut s = defaults.clone();
            s.room_clarity = bad;
            assert_eq!(
                validate_polish_settings(&s),
                Err(ProjectError::InvalidArgument)
            );
            let mut s = defaults.clone();
            s.mix_glue = bad;
            assert_eq!(
                validate_polish_settings(&s),
                Err(ProjectError::InvalidArgument)
            );
        }

        valid.key_root = Some(12);
        assert_eq!(
            validate_polish_settings(&valid),
            Err(ProjectError::InvalidArgument)
        );
        valid.key_root = Some(0);

        valid.note_edits[0].semitone_offset = -25;
        assert_eq!(
            validate_polish_settings(&valid),
            Err(ProjectError::InvalidArgument)
        );
        valid.note_edits[0].semitone_offset = 25;
        assert_eq!(
            validate_polish_settings(&valid),
            Err(ProjectError::InvalidArgument)
        );

        valid.note_edits = vec![
            NoteEditRecord {
                note_id: 1,
                semitone_offset: 0,
                mode: NoteEditModeKind::Flatten,
            };
            MAX_POLISH_NOTE_EDITS
        ];
        assert_eq!(validate_polish_settings(&valid), Ok(()));

        valid.note_edits.push(NoteEditRecord {
            note_id: 2,
            semitone_offset: 0,
            mode: NoteEditModeKind::Auto,
        });
        assert_eq!(
            validate_polish_settings(&valid),
            Err(ProjectError::InvalidArgument)
        );
    }
}
