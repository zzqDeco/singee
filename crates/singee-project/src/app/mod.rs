//! Use-case orchestration for loading, updating, and listing `.singee` project bundles.

use crate::domain::{
    ProjectError, ProjectId, ProjectMetadata, ProjectRecord, ProjectRepositoryPort,
    ProjectStorePort,
};
use singee_core_shared::errors::{ErrorCode, SafeError};
use singee_core_shared::limits::{
    INTERNAL_SAMPLE_RATE_HZ, MAX_ALIGNMENT_OFFSET_MS, MAX_GAIN_DB, MIN_ALIGNMENT_OFFSET_MS,
    MIN_GAIN_DB,
};
use singee_core_shared::schema::PROJECT_SCHEMA_V1;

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

/// Validates mix gains and alignment offset bounds.
pub fn validate_mix_params(
    vocal_gain_db: f64,
    bgm_gain_db: f64,
    alignment_offset_ms: f64,
) -> Result<(), ProjectError> {
    if !vocal_gain_db.is_finite()
        || !(MIN_GAIN_DB..=MAX_GAIN_DB).contains(&vocal_gain_db)
        || !bgm_gain_db.is_finite()
        || !(MIN_GAIN_DB..=MAX_GAIN_DB).contains(&bgm_gain_db)
        || !alignment_offset_ms.is_finite()
        || !(MIN_ALIGNMENT_OFFSET_MS..=MAX_ALIGNMENT_OFFSET_MS).contains(&alignment_offset_ms)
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
) -> Result<ProjectRecord, ProjectError> {
    validate_mix_params(vocal_gain_db, bgm_gain_db, alignment_offset_ms)?;
    repo.save_manifest(bundle_path, vocal_gain_db, bgm_gain_db, alignment_offset_ms)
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
