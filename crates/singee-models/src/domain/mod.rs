//! Pure domain types and outbound storage port for optional downloadable model packs.

use std::fmt;

/// Opaque identifier matching a model pack entry in the manifest.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct ModelPackId(pub String);

impl ModelPackId {
    /// Returns `true` when the pack identifier is non-empty and uses safe manifest characters.
    pub fn is_valid(&self) -> bool {
        !self.0.is_empty()
            && self.0.len() <= 128
            && self
                .0
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.'))
    }
}

/// Static manifest metadata describing an optional downloadable model pack.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ModelPackDescriptor {
    pub id: ModelPackId,
    pub license_id: String,
    pub requires_license_acceptance: bool,
    pub sha256_hex: String,
    pub expected_size_bytes: u64,
}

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
    InvalidDescriptor,
    LicenseNotAccepted,
    ChecksumMismatch,
    StoreUnavailable,
}

impl fmt::Display for ModelError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidDescriptor => f.write_str("model pack descriptor is invalid"),
            Self::LicenseNotAccepted => f.write_str("model pack license has not been accepted"),
            Self::ChecksumMismatch => f.write_str("model pack checksum verification failed"),
            Self::StoreUnavailable => f.write_str("model pack store is unavailable"),
        }
    }
}

impl std::error::Error for ModelError {}

/// Validates that `hex` is a 64-character hexadecimal SHA-256 digest.
pub fn validate_sha256_hex(hex: &str) -> Result<(), ModelError> {
    if hex.len() == 64 && hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        Ok(())
    } else {
        Err(ModelError::ChecksumMismatch)
    }
}

/// Validates a model pack descriptor's identifier, license label, expected size, and SHA-256 format.
pub fn validate_pack_descriptor(descriptor: &ModelPackDescriptor) -> Result<(), ModelError> {
    if !descriptor.id.is_valid()
        || descriptor.license_id.trim().is_empty()
        || descriptor.license_id.len() > 128
        || descriptor.expected_size_bytes == 0
    {
        return Err(ModelError::InvalidDescriptor);
    }
    validate_sha256_hex(&descriptor.sha256_hex)
}

/// Validates both digests and checks case-insensitive equality between expected and observed SHA-256 digests.
pub fn verify_checksum_match(expected_hex: &str, observed_hex: &str) -> Result<(), ModelError> {
    validate_sha256_hex(expected_hex)?;
    validate_sha256_hex(observed_hex)?;
    if expected_hex.eq_ignore_ascii_case(observed_hex) {
        Ok(())
    } else {
        Err(ModelError::ChecksumMismatch)
    }
}

/// Outbound port for querying locally cached optional model packs.
pub trait ModelStorePort {
    fn status(&self, pack_id: &ModelPackId) -> Result<ModelPackStatus, ModelError>;
}
