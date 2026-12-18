//! Use-case orchestration for loading and validating `.singee` project metadata.

use crate::domain::{ProjectError, ProjectId, ProjectMetadata, ProjectStorePort};
use singee_core_shared::errors::{ErrorCode, SafeError};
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

const fn map_project_error(err: ProjectError) -> SafeError {
    match err {
        ProjectError::NotFound => {
            SafeError::new(ErrorCode::InvalidArgument, "project was not found")
        }
        ProjectError::UnsupportedSchema => SafeError::new(
            ErrorCode::SchemaMismatch,
            "unsupported project schema version",
        ),
        ProjectError::StorageUnavailable => {
            SafeError::new(ErrorCode::IoFailure, "project storage is unavailable")
        }
    }
}
