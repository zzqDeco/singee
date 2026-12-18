//! Outbound driven stub implementations for optional model pack storage.

use crate::domain::{ModelError, ModelPackId, ModelPackStatus, ModelStorePort};

/// Phase 0 stub model store reporting every optional pack as not installed.
#[derive(Debug, Default, Clone, Copy)]
pub struct NoopModelStore;

impl ModelStorePort for NoopModelStore {
    fn status(&self, _pack_id: &ModelPackId) -> Result<ModelPackStatus, ModelError> {
        Ok(ModelPackStatus::NotInstalled)
    }
}
