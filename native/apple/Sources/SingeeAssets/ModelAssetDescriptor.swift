// SPDX-License-Identifier: Apache-2.0

import BackgroundAssets
import Foundation

/// Distribution channel used to fetch optional downloadable model packs.
public enum ModelPackDeliveryChannel: String, CaseIterable, Sendable, Equatable, Codable {
    /// Apple-hosted asset packs via App Store Connect `BackgroundAssets`.
    case appleBackgroundAssets = "apple_background_assets"
    /// Direct HTTPS mirror verified with SHA-256 (e.g. Developer ID DMG distribution).
    case httpsMirror = "https_mirror"
}

/// Serialized model artifact format matching `contracts/schema/model-manifest.schema.json`.
public enum ModelPackFormat: String, CaseIterable, Sendable, Equatable, Codable {
    case aimodel
    case aimodelc
    case onnx
}

/// Metadata descriptor for an optional downloadable model pack.
public struct ModelAssetDescriptor: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let version: String
    public let format: ModelPackFormat
    public let sha256: String
    public let sizeBytes: Int64
    public let weightsLicense: String
    public let attribution: String
    public let minOsVersion: String
    public let nonCommercialOnly: Bool
    public let deliveryChannel: ModelPackDeliveryChannel

    public init(
        id: String,
        version: String,
        format: ModelPackFormat,
        sha256: String,
        sizeBytes: Int64,
        weightsLicense: String,
        attribution: String,
        minOsVersion: String,
        nonCommercialOnly: Bool,
        deliveryChannel: ModelPackDeliveryChannel
    ) {
        self.id = id
        self.version = version
        self.format = format
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
        self.weightsLicense = weightsLicense
        self.attribution = attribution
        self.minOsVersion = minOsVersion
        self.nonCommercialOnly = nonCommercialOnly
        self.deliveryChannel = deliveryChannel
    }

    /// Returns `true` when `sha256` is 64 lowercase hexadecimal ASCII characters.
    public var hasValidSHA256Format: Bool {
        let bytes = sha256.utf8
        guard bytes.count == 64 else { return false }
        return bytes.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x66)
        }
    }
}
