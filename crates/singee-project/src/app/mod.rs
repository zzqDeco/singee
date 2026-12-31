//! Use-case orchestration for loading, updating, and listing `.singee` project bundles.

pub use crate::domain::{
    NoteEditModeKind, NoteEditRecord, PolishPresetKind, ScaleModeKind, VocalPolishSettings,
    validate_display_name, validate_polish_settings, validate_trim_bounds,
};
use crate::domain::{
    ProjectError, ProjectId, ProjectMetadata, ProjectRecord, ProjectRepositoryPort,
    ProjectStorePort,
};
use singee_core_shared::errors::{ErrorCode, SafeError};
use singee_core_shared::limits::{
    INTERNAL_SAMPLE_RATE_HZ, MAX_ALIGNMENT_OFFSET_MS, MAX_DISPLAY_NAME_CHARS, MAX_GAIN_DB,
    MAX_ORIGINAL_VOCAL_MIX, MIN_ALIGNMENT_OFFSET_MS, MIN_GAIN_DB, MIN_ORIGINAL_VOCAL_MIX,
};
use singee_core_shared::schema::PROJECT_SCHEMA_V1;

const _: () = assert!(crate::domain::MAX_DISPLAY_NAME_CHARS == MAX_DISPLAY_NAME_CHARS);

/// Loads metadata for `project_id` and verifies it matches the supported schema version.
pub fn load_project_metadata(
    store: &dyn ProjectStorePort,
    project_id: &ProjectId,
) -> Result<ProjectMetadata, SafeError> {
    let metadata = store.load_metadata(project_id).map_err(map_project_error)?;
    if metadata.schema_version != PROJECT_SCHEMA_V1 {
        return Err(SafeError::new(
            ErrorCode::SchemaMismatch,
            "unsupported project schema version",
        ));
    }
    Ok(metadata)
}

/// Validates mix gains, alignment offset, and original-vocal blend bounds.
pub fn validate_mix_params(
    vocal_gain_db: f64,
    bgm_gain_db: f64,
    alignment_offset_ms: f64,
    original_vocal_mix: f64,
) -> Result<(), ProjectError> {
    if !vocal_gain_db.is_finite()
        || !(MIN_GAIN_DB..=MAX_GAIN_DB).contains(&vocal_gain_db)
        || !bgm_gain_db.is_finite()
        || !(MIN_GAIN_DB..=MAX_GAIN_DB).contains(&bgm_gain_db)
        || !alignment_offset_ms.is_finite()
        || !(MIN_ALIGNMENT_OFFSET_MS..=MAX_ALIGNMENT_OFFSET_MS).contains(&alignment_offset_ms)
        || !original_vocal_mix.is_finite()
        || !(MIN_ORIGINAL_VOCAL_MIX..=MAX_ORIGINAL_VOCAL_MIX).contains(&original_vocal_mix)
    {
        return Err(ProjectError::InvalidArgument);
    }
    Ok(())
}

/// Loads a project manifest through `repo` and verifies core invariants.
pub fn load_manifest(
    repo: &dyn ProjectRepositoryPort,
    bundle_path: &str,
) -> Result<(String, ProjectRecord), ProjectError> {
    let (path, record) = repo.load_manifest(bundle_path)?;
    if record.schema_version != PROJECT_SCHEMA_V1
        || record.sample_rate_hz != INTERNAL_SAMPLE_RATE_HZ
    {
        return Err(ProjectError::UnsupportedSchema);
    }
    Ok((path, record))
}

/// Validates bounds and persists updated mix settings via `repo`.
pub fn save_manifest(
    repo: &dyn ProjectRepositoryPort,
    bundle_path: &str,
    vocal_gain_db: f64,
    bgm_gain_db: f64,
    alignment_offset_ms: f64,
    original_vocal_mix: f64,
    use_clean_vocal: bool,
) -> Result<ProjectRecord, ProjectError> {
    validate_mix_params(
        vocal_gain_db,
        bgm_gain_db,
        alignment_offset_ms,
        original_vocal_mix,
    )?;
    repo.save_manifest(
        bundle_path,
        vocal_gain_db,
        bgm_gain_db,
        alignment_offset_ms,
        original_vocal_mix,
        use_clean_vocal,
    )
}

/// Validates `display_name` and atomically persists it via `repo` without renaming the bundle.
pub fn rename_manifest(
    repo: &dyn ProjectRepositoryPort,
    bundle_path: &str,
    display_name: &str,
) -> Result<ProjectRecord, ProjectError> {
    let cleaned = validate_display_name(display_name)?;
    repo.rename_manifest(bundle_path, &cleaned)
}

/// Validates `polish` settings and atomically persists vocal polish state via `repo`.
pub fn save_manifest_polish(
    repo: &dyn ProjectRepositoryPort,
    bundle_path: &str,
    use_polished_vocal: bool,
    polish: &VocalPolishSettings,
) -> Result<ProjectRecord, ProjectError> {
    validate_polish_settings(polish)?;
    repo.save_manifest_polish(bundle_path, use_polished_vocal, polish)
}

/// Validates non-destructive trim bounds and atomically persists them via `repo`.
pub fn save_manifest_trim(
    repo: &dyn ProjectRepositoryPort,
    bundle_path: &str,
    trim_start_ms: f64,
    trim_end_ms: Option<f64>,
) -> Result<ProjectRecord, ProjectError> {
    let (start, end) = validate_trim_bounds(trim_start_ms, trim_end_ms)?;
    repo.save_manifest_trim(bundle_path, start, end)
}

/// Lists valid `.singee` project manifests in `parent_dir` via `repo`.
pub fn list_manifests(
    repo: &dyn ProjectRepositoryPort,
    parent_dir: &str,
) -> Result<Vec<(String, ProjectRecord)>, ProjectError> {
    repo.list_manifests(parent_dir)
}

const fn map_project_error(err: ProjectError) -> SafeError {
    match err {
        ProjectError::InvalidArgument | ProjectError::NotFound => {
            SafeError::new(ErrorCode::InvalidArgument, "invalid or missing project")
        }
        ProjectError::InvalidState => {
            SafeError::new(ErrorCode::InvalidState, "invalid project state")
        }
        ProjectError::UnsupportedSchema => SafeError::new(
            ErrorCode::SchemaMismatch,
            "unsupported project schema version",
        ),
        ProjectError::IoFailure | ProjectError::StorageUnavailable => {
            SafeError::new(ErrorCode::IoFailure, "project storage operation failed")
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validate_mix_params_enforces_original_vocal_mix_bounds() {
        assert_eq!(validate_mix_params(0.0, 0.0, 0.0, 0.0), Ok(()));
        assert_eq!(validate_mix_params(0.0, 0.0, 0.0, 0.5), Ok(()));
        assert_eq!(validate_mix_params(0.0, 0.0, 0.0, 1.0), Ok(()));
        for bad in [-0.001, 1.001, f64::NAN, f64::INFINITY, f64::NEG_INFINITY] {
            assert_eq!(
                validate_mix_params(0.0, 0.0, 0.0, bad),
                Err(ProjectError::InvalidArgument)
            );
        }
    }

    #[test]
    fn save_manifest_polish_rejects_invalid_settings_before_calling_repo() {
        struct PanicRepo;
        impl ProjectRepositoryPort for PanicRepo {
            fn load_manifest(&self, _: &str) -> Result<(String, ProjectRecord), ProjectError> {
                unreachable!()
            }
            fn save_manifest(
                &self,
                _: &str,
                _: f64,
                _: f64,
                _: f64,
                _: f64,
                _: bool,
            ) -> Result<ProjectRecord, ProjectError> {
                unreachable!()
            }
            fn rename_manifest(&self, _: &str, _: &str) -> Result<ProjectRecord, ProjectError> {
                unreachable!()
            }
            fn save_manifest_polish(
                &self,
                _: &str,
                _: bool,
                _: &VocalPolishSettings,
            ) -> Result<ProjectRecord, ProjectError> {
                unreachable!("repo must not be called for invalid polish settings")
            }
            fn save_manifest_trim(
                &self,
                _: &str,
                _: f64,
                _: Option<f64>,
            ) -> Result<ProjectRecord, ProjectError> {
                unreachable!()
            }
            fn list_manifests(
                &self,
                _: &str,
            ) -> Result<Vec<(String, ProjectRecord)>, ProjectError> {
                unreachable!()
            }
        }

        for bad in [
            VocalPolishSettings {
                key_root: Some(12),
                ..Default::default()
            },
            VocalPolishSettings {
                high_note_support: 1.01,
                ..Default::default()
            },
            VocalPolishSettings {
                room_clarity: -0.01,
                ..Default::default()
            },
            VocalPolishSettings {
                mix_glue: 1.05,
                ..Default::default()
            },
        ] {
            assert_eq!(
                save_manifest_polish(&PanicRepo, "/unused", true, &bad),
                Err(ProjectError::InvalidArgument)
            );
        }
    }
}
