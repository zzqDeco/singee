//! Owned, safe diagnostic error codes that never echo private user paths or audio data.

use std::fmt;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ErrorCode {
    InvalidArgument,
    InvalidState,
    UnsupportedCapability,
    SelfExclusionRequired,
    PermissionDenied,
    IoFailure,
    SchemaMismatch,
    ChecksumMismatch,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SafeError {
    pub code: ErrorCode,
    pub message: &'static str,
}

impl SafeError {
    pub const fn new(code: ErrorCode, message: &'static str) -> Self {
        Self { code, message }
    }
}

impl fmt::Display for SafeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{:?}: {}", self.code, self.message)
    }
}

impl std::error::Error for SafeError {}
