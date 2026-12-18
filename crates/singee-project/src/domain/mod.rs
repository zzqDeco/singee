//! Pure domain types and outbound persistence port for `.singee` project bundles.

use std::fmt;

/// Opaque identifier for a persisted Singee project bundle.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct ProjectId(pub String);

/// Minimal project manifest metadata exposed in Phase 0.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProjectMetadata {
    pub id: ProjectId,
    pub schema_version: u32,
    pub sample_rate_hz: u32,
}

/// Domain error returned by project persistence operations.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProjectError {
    NotFound,
    UnsupportedSchema,
    StorageUnavailable,
}

impl fmt::Display for ProjectError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NotFound => f.write_str("project was not found"),
            Self::UnsupportedSchema => f.write_str("unsupported project schema version"),
            Self::StorageUnavailable => f.write_str("project storage is unavailable"),
        }
    }
}

impl std::error::Error for ProjectError {}

/// Outbound port for loading and storing `.singee` project manifests.
pub trait ProjectStorePort {
    fn load_metadata(&self, project_id: &ProjectId) -> Result<ProjectMetadata, ProjectError>;
}
