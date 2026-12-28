//! Inbound driving boundary for optional model pack queries and readiness validation.

use crate::app;
pub use crate::domain::{
    ModelError, ModelPackDescriptor, ModelPackId, ModelPackStatus, ModelStorePort,
    validate_pack_descriptor, validate_sha256_hex, verify_checksum_match,
};
use singee_core_shared::errors::SafeError;

/// Queries the local status of `pack_id` through the supplied store port.
pub fn pack_status(
    store: &dyn ModelStorePort,
    pack_id: &ModelPackId,
) -> Result<ModelPackStatus, SafeError> {
    app::get_pack_status(store, pack_id)
}

/// Validates descriptor metadata, license acceptance, and optional SHA-256 digest, then queries `store`.
pub fn verify_pack_readiness(
    store: &dyn ModelStorePort,
    descriptor: &ModelPackDescriptor,
    license_accepted: bool,
    observed_sha256_hex: Option<&str>,
) -> Result<ModelPackStatus, SafeError> {
    app::verify_pack_readiness(store, descriptor, license_accepted, observed_sha256_hex)
}
