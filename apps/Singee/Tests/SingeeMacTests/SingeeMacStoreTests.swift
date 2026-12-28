// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Foundation
import Observation
import os
import SingeeApple
import SingeeCore
import XCTest
@testable import Singee

@MainActor
final class SingeeMacStoreTests: XCTestCase {
    private func makeTelemetry(
        vocalPeak: Float = 0,
        bgmPeak: Float = 0,
        isRecording: Bool = false,
        isMonitoring: Bool = false
    ) -> LiveTelemetrySnapshot {
        LiveTelemetrySnapshot(
            vocalPeak: vocalPeak,
            vocalRms: vocalPeak * 0.5,
            bgmPeak: bgmPeak,
            bgmRms: bgmPeak * 0.5,
            vocalClipped: false,
            tapSilentWarning: false,
            feedbackTripped: false,
            vocalDroppedSamples: 0,
            bgmDroppedSamples: 0,
            recordedVocalFrames: isRecording ? 48_000 : 0,
            recordedBgmFrames: isRecording ? 48_000 : 0,
            isRecording: isRecording,
            isMonitoring: isMonitoring,
            activeMode: .systemPassthrough
        )
    }

    func testObservableIsRecordingDoesNotInvalidateOnUnchangedTelemetryTick() {
        let store = SingeeSessionStore()
        XCTAssertFalse(store.isRecording)
        XCTAssertFalse(store.isMonitoring)

        let recordingChangedCount = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = store.isRecording
        } onChange: {
            recordingChangedCount.withLock { $0 += 1 }
        }

        // 30 Hz meter ticks with unchanged isRecording must NOT invalidate observers of isRecording.
        for step in 1...10 {
            store.telemetry = makeTelemetry(
                vocalPeak: Float(step) * 0.05,
                bgmPeak: Float(step) * 0.03,
                isRecording: false,
                isMonitoring: false
            )
        }
        XCTAssertEqual(recordingChangedCount.withLock { $0 }, 0)
        XCTAssertFalse(store.isRecording)

        // Flipping isRecording from false -> true MUST notify observers once.
        store.telemetry = makeTelemetry(vocalPeak: 0.4, bgmPeak: 0.2, isRecording: true, isMonitoring: true)
        XCTAssertEqual(recordingChangedCount.withLock { $0 }, 1)
        XCTAssertTrue(store.isRecording)
        XCTAssertTrue(store.isMonitoring)
        XCTAssertEqual(store.currentRecordingState, .recording)

        // Subsequent ticks while recording stays true must NOT re-trigger observers of isRecording.
        let whileRecordingChanged = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = store.isRecording
        } onChange: {
            whileRecordingChanged.withLock { $0 += 1 }
        }
        store.telemetry = makeTelemetry(vocalPeak: 0.85, bgmPeak: 0.65, isRecording: true, isMonitoring: true)
        XCTAssertEqual(whileRecordingChanged.withLock { $0 }, 0)
    }

    func testDescribeEchoErrorMapsDenoiseStemEchoAndBridgeErrors() {
        XCTAssertEqual(
            SingeeSessionStore.describeEchoError(VocalDenoiseError.modelLoadFailed("corrupt")),
            L10n.tr("mac.err.stem.model_load_failed")
        )
        XCTAssertEqual(
            SingeeSessionStore.describeEchoError(VocalDenoiseError.inferenceFailed("oom")),
            L10n.tr("mac.err.stem.inference_failed")
        )
        XCTAssertEqual(
            SingeeSessionStore.describeEchoError(VocalDenoiseError.invalidAudio("empty")),
            L10n.tr("mac.err.echo.invalid_audio")
        )
        XCTAssertEqual(
            SingeeSessionStore.describeEchoError(VocalDenoiseError.invalidConfig("bad")),
            L10n.tr("mac.err.stem.invalid_config")
        )
        XCTAssertEqual(
            SingeeSessionStore.describeEchoError(StemSeparationError.modelLoadFailed("missing")),
            L10n.tr("mac.err.stem.model_load_failed")
        )
        XCTAssertEqual(
            SingeeSessionStore.describeEchoError(StemSeparationError.inferenceFailed("fail")),
            L10n.tr("mac.err.stem.inference_failed")
        )
        XCTAssertEqual(
            SingeeSessionStore.describeEchoError(EchoCancellationError.invalidAudio("short")),
            L10n.tr("mac.err.echo.invalid_audio")
        )
        XCTAssertEqual(
            SingeeSessionStore.describeEchoError(SingeeCore.BridgeError.IoFailure),
            L10n.tr("mac.err.bridge.io_failure")
        )
    }

    func testFormatCreatedAtParsesFractionalAndStandardISO8601AndPreservesInvalid() {
        let fractional = SingeeSessionStore.formatCreatedAt("2026-12-28T10:15:30.250Z")
        let standard = SingeeSessionStore.formatCreatedAt("2026-12-28T10:15:30Z")
        XCTAssertEqual(fractional, standard)
        XCTAssertNotEqual(fractional, "2026-12-28T10:15:30Z")
        XCTAssertNotNil(
            fractional.range(of: #"^\d{2}-\d{2} \d{2}:\d{2}:\d{2}$"#, options: .regularExpression),
            "Unexpected timestamp format: \(fractional)"
        )
        XCTAssertEqual(SingeeSessionStore.formatCreatedAt("not-a-timestamp"), "not-a-timestamp")
    }
}
#endif
