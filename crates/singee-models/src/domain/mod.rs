//! Pure domain types and outbound storage port for optional downloadable model packs.

use std::fmt;

/// Opaque identifier matching a model pack entry in the manifest.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct ModelPackId(pub String);

/// Local installation lifecycle status of an optional model pack.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ModelPackStatus {
    NotInstalled,
    Installing,
    Ready,
}

/// Domain error returned by model pack verification or storage operations.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ModelError {
    LicenseNotAccepted,
    ChecksumMismatch,
    StoreUnavailable,
}

impl fmt::Display for ModelError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::LicenseNotAccepted => f.write_str("model pack license has not been accepted"),
            Self::ChecksumMismatch => f.write_str("model pack checksum verification failed"),
            Self::StoreUnavailable => f.write_str("model pack store is unavailable"),
        }
    }
}

impl std::error::Error for ModelError {}

/// Outbound port for querying locally cached optional model packs.
pub trait ModelStorePort {
    fn status(&self, pack_id: &ModelPackId) -> Result<ModelPackStatus, ModelError>;
}
