//! Use-case orchestration for loading, updating, and listing `.singee` project bundles.

pub use crate::domain::validate_display_name;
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
}
