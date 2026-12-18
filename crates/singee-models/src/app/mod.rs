//! Use-case orchestration for querying optional model pack availability.

use crate::domain::{ModelError, ModelPackId, ModelPackStatus, ModelStorePort};
use singee_core_shared::errors::{ErrorCode, SafeError};

/// Returns the installation status of `pack_id` from the supplied store port.
pub fn get_pack_status(
    store: &dyn ModelStorePort,
    pack_id: &ModelPackId,
) -> Result<ModelPackStatus, SafeError> {
    store.status(pack_id).map_err(map_model_error)
}

const fn map_model_error(err: ModelError) -> SafeError {
    match err {
        ModelError::LicenseNotAccepted => SafeError::new(
            ErrorCode::PermissionDenied,
            "model pack license has not been accepted",
        ),
        ModelError::ChecksumMismatch => SafeError::new(
            ErrorCode::ChecksumMismatch,
            "model pack checksum verification failed",
        ),
        ModelError::StoreUnavailable => {
            SafeError::new(ErrorCode::IoFailure, "model pack store is unavailable")
        }
    }
}
