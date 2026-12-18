//! Inbound driving boundary for `.singee` project operations.

use crate::app;
pub use crate::app::{
    list_manifests, load_manifest, rename_manifest, save_manifest, validate_display_name,
    validate_mix_params,
};
pub use crate::domain::{
    AccompanimentModeKind, ExportConfig, ExportStats, ProjectError, ProjectId, ProjectMetadata,
    ProjectRecord, ProjectRepositoryPort, ProjectStorePort,
};
use singee_core_shared::errors::SafeError;

/// Loads validated project metadata through the supplied store port.
pub fn load_project(
    store: &dyn ProjectStorePort,
    project_id: &ProjectId,
) -> Result<ProjectMetadata, SafeError> {
    app::load_project_metadata(store, project_id)
}
