// SPDX-License-Identifier: Apache-2.0

import Foundation
import SingeeApple
import SingeeRT
import XCTest

#if os(macOS)
import CoreAudio
#endif

final class SingeeRTTests: XCTestCase {
    private let ceiling: Float = 0.94406086

    func testClampSampleWithinRange() {
        XCTAssertEqual(singee_apple_rt_clamp_sample(0.0), 0.0, accuracy: 1e-7)
        XCTAssertEqual(singee_apple_rt_clamp_sample(0.25), 0.25, accuracy: 1e-7)
        XCTAssertEqual(singee_apple_rt_clamp_sample(-0.75), -0.75, accuracy: 1e-7)
        XCTAssertEqual(singee_apple_rt_clamp_sample(ceiling), ceiling, accuracy: 1e-7)
        XCTAssertEqual(singee_apple_rt_clamp_sample(-ceiling), -ceiling, accuracy: 1e-7)
    }

    func testClampSampleLimitsOutOfRange() {
        XCTAssertEqual(singee_apple_rt_clamp_sample(1.0), ceiling, accuracy: 1e-7)
        XCTAssertEqual(singee_apple_rt_clamp_sample(4.5), ceiling, accuracy: 1e-7)
        XCTAssertEqual(singee_apple_rt_clamp_sample(-1.0), -ceiling, accuracy: 1e-7)
        XCTAssertEqual(singee_apple_rt_clamp_sample(-9.2), -ceiling, accuracy: 1e-7)
    }

    func testClampSampleNonFiniteMapsToZero() {
        XCTAssertEqual(singee_apple_rt_clamp_sample(.nan), 0.0)
        XCTAssertEqual(singee_apple_rt_clamp_sample(.signalingNaN), 0.0)
        XCTAssertEqual(singee_apple_rt_clamp_sample(.infinity), 0.0)
        XCTAssertEqual(singee_apple_rt_clamp_sample(-.infinity), 0.0)
    }

    func testMixFrameSumsAndClamps() {
        XCTAssertEqual(singee_apple_rt_mix_frame(0.4, 0.5, 0.3, 1.0), 0.5, accuracy: 1e-6)
        XCTAssertEqual(singee_apple_rt_mix_frame(0.8, 1.0, 0.8, 1.0), ceiling, accuracy: 1e-7)
        XCTAssertEqual(singee_apple_rt_mix_frame(-0.9, 1.0, -0.5, 1.0), -ceiling, accuracy: 1e-7)
    }

    func testMixFrameHandlesNonFiniteInputsAndOverflow() {
        XCTAssertEqual(singee_apple_rt_mix_frame(.nan, 1.0, 0.0, 1.0), 0.0, accuracy: 1e-7)
        XCTAssertEqual(singee_apple_rt_mix_frame(.infinity, 1.0, 0.25, 1.0), 0.25, accuracy: 1e-6)
        XCTAssertEqual(singee_apple_rt_mix_frame(0.5, .nan, -0.25, 1.0), -0.25, accuracy: 1e-6)
        XCTAssertEqual(singee_apple_rt_mix_frame(1e30, 1e30, 0.0, 1.0), 0.0, accuracy: 1e-7)
    }

    func testSmoothGainBoundariesAndStep() {
        XCTAssertEqual(singee_apple_rt_smooth_gain(0.2, 1.0, 0.0), 0.2, accuracy: 1e-7)
        XCTAssertEqual(singee_apple_rt_smooth_gain(0.2, 1.0, 1.0), 1.0, accuracy: 1e-7)
        XCTAssertEqual(singee_apple_rt_smooth_gain(0.2, 1.0, 0.25), 0.4, accuracy: 1e-6)
        XCTAssertEqual(singee_apple_rt_smooth_gain(0.2, 1.0, -0.5), 0.2, accuracy: 1e-7)
        XCTAssertEqual(singee_apple_rt_smooth_gain(0.2, 1.0, 2.0), 1.0, accuracy: 1e-7)
    }

    func testSmoothGainNonFiniteInputs() {
        XCTAssertEqual(singee_apple_rt_smooth_gain(0.5, .nan, 0.5), 0.0, accuracy: 1e-7)
        XCTAssertEqual(singee_apple_rt_smooth_gain(0.5, .infinity, 0.5), 0.0, accuracy: 1e-7)
        XCTAssertEqual(singee_apple_rt_smooth_gain(.nan, 0.75, 0.5), 0.75, accuracy: 1e-7)
        XCTAssertEqual(singee_apple_rt_smooth_gain(0.5, 1.0, .nan), 0.5, accuracy: 1e-7)
    }
}

#if os(macOS)
final class SingeeAudioMacTests: XCTestCase {
    func testValidateTapTargetListAcceptsDisjointTargets() throws {
        let targets: [AudioObjectID] = [10, 20, 30]
        let validated = try validateTapTargetList(targets: targets, selfObjectID: 42)
        XCTAssertEqual(validated, targets)
        XCTAssertEqual(try validateTapTargetList(targets: [], selfObjectID: 42), [])
    }

    func testValidateTapTargetListRejectsUnknownSelfObject() {
        XCTAssertThrowsError(
            try validateTapTargetList(
                targets: [10, 20],
                selfObjectID: AudioObjectID(kAudioObjectUnknown)
            )
        ) { error in
            XCTAssertEqual(error as? MacTapSafetyError, .selfProcessObjectUnavailable)
        }
    }

    func testValidateTapTargetListRejectsSelfProcess() {
        XCTAssertThrowsError(
            try validateTapTargetList(targets: [10, 42, 30], selfObjectID: 42)
        ) { error in
            XCTAssertEqual(error as? MacTapSafetyError, .selfProcessInTargetList)
        }
    }

    func testExpectedMuteBehaviorMatchesContract() {
        XCTAssertEqual(MacAccompanimentMode.systemPassthrough.expectedMuteBehavior, .unmuted)
        XCTAssertEqual(MacAccompanimentMode.systemManagedMix.expectedMuteBehavior, .mutedWhenTapped)
        XCTAssertNil(MacAccompanimentMode.filePlayback.expectedMuteBehavior)

        XCTAssertEqual(expectedMuteBehavior(for: .systemPassthrough), .unmuted)
        XCTAssertEqual(expectedMuteBehavior(for: .systemManagedMix), .mutedWhenTapped)
        XCTAssertNil(expectedMuteBehavior(for: .filePlayback))
    }
}
#endif

final class SingeeAppleMLTests: XCTestCase {
    func testCapabilitiesReflectCompiledApple27Frameworks() {
        let capabilities = AppleMLCapabilities.current
        XCTAssertTrue(capabilities.supportsMusicUnderstanding)
        XCTAssertTrue(capabilities.supportsBNNSGraph)
        XCTAssertTrue(capabilities.supportsSpeech)
        XCTAssertTrue(capabilities.supportsFoundationModels)

        #if canImport(CoreAI)
        XCTAssertTrue(capabilities.supportsCoreAI)
        #else
        XCTAssertFalse(capabilities.supportsCoreAI)
        #endif

        XCTAssertEqual(capabilities.adapters.count, AppleMLFramework.allCases.count)
        let rtSafeFrameworks = capabilities.adapters.filter(\.isRealTimeSafe).map(\.framework)
        XCTAssertEqual(rtSafeFrameworks, [.bnnsGraph])
    }
}

final class SingeeAssetsTests: XCTestCase {
    func testModelAssetDescriptorRoundTripAndSHA256Validation() throws {
        let validDigest = String(repeating: "a1b2c3d4", count: 8)
        let descriptor = ModelAssetDescriptor(
            id: "fcpe-v1",
            version: "1.0.0",
            format: .aimodelc,
            sha256: validDigest,
            sizeBytes: 12_345_678,
            weightsLicense: "MIT",
            attribution: "FCPE Authors",
            minOsVersion: "27.0",
            nonCommercialOnly: false,
            deliveryChannel: .appleBackgroundAssets
        )

        XCTAssertTrue(descriptor.hasValidSHA256Format)
        XCTAssertEqual(ModelPackDeliveryChannel.appleBackgroundAssets.rawValue, "apple_background_assets")
        XCTAssertEqual(ModelPackDeliveryChannel.httpsMirror.rawValue, "https_mirror")

        let encoded = try JSONEncoder().encode(descriptor)
        let decoded = try JSONDecoder().decode(ModelAssetDescriptor.self, from: encoded)
        XCTAssertEqual(decoded, descriptor)

        let invalidDescriptor = ModelAssetDescriptor(
            id: "fcpe-v1",
            version: "1.0.0",
            format: .aimodelc,
            sha256: validDigest.uppercased(),
            sizeBytes: 1,
            weightsLicense: "MIT",
            attribution: "FCPE Authors",
            minOsVersion: "27.0",
            nonCommercialOnly: false,
            deliveryChannel: .httpsMirror
        )
        XCTAssertFalse(invalidDescriptor.hasValidSHA256Format)
    }
}
