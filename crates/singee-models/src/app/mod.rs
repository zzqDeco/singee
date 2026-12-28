//! Use-case orchestration for querying and verifying optional model pack availability.

use crate::domain::{
    ModelError, ModelPackDescriptor, ModelPackId, ModelPackStatus, ModelStorePort,
    validate_pack_descriptor, verify_checksum_match,
};
use singee_core_shared::errors::{ErrorCode, SafeError};

/// Returns the installation status of `pack_id` from the supplied store port.
pub fn get_pack_status(
    store: &dyn ModelStorePort,
    pack_id: &ModelPackId,
) -> Result<ModelPackStatus, SafeError> {
    if !pack_id.is_valid() {
        return Err(map_model_error(ModelError::InvalidDescriptor));
    }
    store.status(pack_id).map_err(map_model_error)
}

/// Validates pack metadata, enforces license acceptance and optional checksum verification,
/// and returns the pack's local status from `store`.
pub fn verify_pack_readiness(
    store: &dyn ModelStorePort,
    descriptor: &ModelPackDescriptor,
    license_accepted: bool,
    observed_sha256_hex: Option<&str>,
) -> Result<ModelPackStatus, SafeError> {
    validate_pack_descriptor(descriptor).map_err(map_model_error)?;
    if descriptor.requires_license_acceptance && !license_accepted {
        return Err(map_model_error(ModelError::LicenseNotAccepted));
    }
    if let Some(observed) = observed_sha256_hex {
        verify_checksum_match(&descriptor.sha256_hex, observed).map_err(map_model_error)?;
    }
    store.status(&descriptor.id).map_err(map_model_error)
}

const fn map_model_error(err: ModelError) -> SafeError {
    match err {
        ModelError::InvalidDescriptor => SafeError::new(
            ErrorCode::InvalidArgument,
            "model pack descriptor is invalid",
        ),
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
