//! Inbound driving boundary for `.singee` project operations.

use crate::app;
pub use crate::domain::{ProjectId, ProjectMetadata, ProjectStorePort};
use singee_core_shared::errors::SafeError;

/// Loads validated project metadata through the supplied store port.
pub fn load_project(
    store: &dyn ProjectStorePort,
    project_id: &ProjectId,
) -> Result<ProjectMetadata, SafeError> {
    app::load_project_metadata(store, project_id)
}
