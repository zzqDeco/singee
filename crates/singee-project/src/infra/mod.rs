//! Outbound driven implementations for `.singee` project persistence and WAV I/O.

pub mod fs;
pub mod wav;

use crate::domain::{ProjectError, ProjectId, ProjectMetadata, ProjectStorePort};

/// Phase 0 stub project store reporting storage as unavailable.
#[derive(Debug, Default, Clone, Copy)]
pub struct NoopProjectStore;

impl ProjectStorePort for NoopProjectStore {
    fn load_metadata(&self, _project_id: &ProjectId) -> Result<ProjectMetadata, ProjectError> {
        Err(ProjectError::StorageUnavailable)
    }
}
