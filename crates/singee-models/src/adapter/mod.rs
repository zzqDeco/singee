//! Inbound driving boundary for optional model pack queries.

use crate::app;
pub use crate::domain::{ModelPackId, ModelPackStatus, ModelStorePort};
use singee_core_shared::errors::SafeError;

/// Queries the local status of `pack_id` through the supplied store port.
pub fn pack_status(
    store: &dyn ModelStorePort,
    pack_id: &ModelPackId,
) -> Result<ModelPackStatus, SafeError> {
    app::get_pack_status(store, pack_id)
}
