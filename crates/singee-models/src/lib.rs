//! Optional downloadable model pack manifest metadata, license gating, and store ports.

pub mod adapter;
pub mod app;
pub mod domain;
pub mod infra;

#[cfg(test)]
mod tests {
    use crate::adapter::{
        ModelError, ModelPackDescriptor, ModelPackId, ModelPackStatus, ModelStorePort, pack_status,
        validate_sha256_hex, verify_pack_readiness,
    };
    use crate::infra::NoopModelStore;
    use singee_core_shared::errors::ErrorCode;

    const SAMPLE_SHA: &str = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

    struct MockStore {
        result: Result<ModelPackStatus, ModelError>,
    }

    impl ModelStorePort for MockStore {
        fn status(&self, _pack_id: &ModelPackId) -> Result<ModelPackStatus, ModelError> {
            self.result
        }
    }

    fn sample_descriptor(requires_license_acceptance: bool) -> ModelPackDescriptor {
        ModelPackDescriptor {
            id: ModelPackId("mix-voxglue-v4".to_owned()),
            license_id: "CC-BY-NC-SA-4.0".to_owned(),
            requires_license_acceptance,
            sha256_hex: SAMPLE_SHA.to_owned(),
            expected_size_bytes: 12_345_678,
        }
    }

    #[test]
    fn validate_sha256_hex_enforces_exact_64_hex_digits() {
        assert!(validate_sha256_hex(SAMPLE_SHA).is_ok());
        assert!(validate_sha256_hex(&SAMPLE_SHA.to_uppercase()).is_ok());
        assert_eq!(
            validate_sha256_hex("deadbeef"),
            Err(ModelError::ChecksumMismatch)
        );
        assert_eq!(
            validate_sha256_hex(&"z".repeat(64)),
            Err(ModelError::ChecksumMismatch)
        );
    }

    #[test]
    fn verify_pack_readiness_enforces_license_checksum_and_store_status() {
        let ready_store = MockStore {
            result: Ok(ModelPackStatus::Ready),
        };
        let desc = sample_descriptor(true);

        // License acceptance required when flagged.
        let err = verify_pack_readiness(&ready_store, &desc, false, Some(SAMPLE_SHA)).unwrap_err();
        assert_eq!(err.code, ErrorCode::PermissionDenied);

        // Checksum mismatch rejected even when license is accepted.
        let wrong_sha = "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff";
        let err = verify_pack_readiness(&ready_store, &desc, true, Some(wrong_sha)).unwrap_err();
        assert_eq!(err.code, ErrorCode::ChecksumMismatch);

        // Case-insensitive checksum match passes and returns store readiness.
        let status =
            verify_pack_readiness(&ready_store, &desc, true, Some(&SAMPLE_SHA.to_uppercase()))
                .unwrap();
        assert_eq!(status, ModelPackStatus::Ready);

        // Packs that do not require license acceptance pass with license_accepted=false.
        let apache_desc = sample_descriptor(false);
        assert_eq!(
            verify_pack_readiness(&NoopModelStore, &apache_desc, false, None).unwrap(),
            ModelPackStatus::NotInstalled
        );
    }

    #[test]
    fn verify_pack_readiness_rejects_invalid_descriptors_and_maps_store_errors() {
        let mut bad_id = sample_descriptor(false);
        bad_id.id = ModelPackId("../escape".to_owned());
        assert_eq!(
            verify_pack_readiness(&NoopModelStore, &bad_id, true, None)
                .unwrap_err()
                .code,
            ErrorCode::InvalidArgument
        );

        let mut zero_size = sample_descriptor(false);
        zero_size.expected_size_bytes = 0;
        assert_eq!(
            verify_pack_readiness(&NoopModelStore, &zero_size, true, None)
                .unwrap_err()
                .code,
            ErrorCode::InvalidArgument
        );

        let unavailable = MockStore {
            result: Err(ModelError::StoreUnavailable),
        };
        assert_eq!(
            pack_status(&unavailable, &ModelPackId("mix-voxglue-v4".to_owned()))
                .unwrap_err()
                .code,
            ErrorCode::IoFailure
        );
    }
}
