//! Shared technical mechanisms across Singee crates (never domain state or schemas).
//! Strictly restricted to 6 submodules enforced by `ops/check-architecture.sh`.

pub mod errors;
pub mod limits;
pub mod observability;
pub mod ringbuf;
pub mod schema;
pub mod timebase;
