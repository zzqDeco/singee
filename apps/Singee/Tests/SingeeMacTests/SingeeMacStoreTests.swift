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
            L10n.tr("feedback.issue.stem_inference_failed")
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
            L10n.tr("feedback.issue.stem_inference_failed")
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

    func testBluetoothHeadphoneOutputAutoPairsWithNonBluetoothMic() {
        let btMic = AudioDeviceInfo(
            id: 101,
            uid: "bt-airpods",
            name: "AirPods Pro",
            isBluetooth: true,
            isBuiltInSpeaker: false,
            nominalSampleRate: 24_000,
            latencyFrames: 0,
            safetyOffsetFrames: 0,
            streamLatencyFrames: 0
        )
        let builtInMic = AudioDeviceInfo(
            id: 102,
            uid: "builtin-mic",
            name: "MacBook Pro Microphone",
            isBluetooth: false,
            isBuiltInSpeaker: false,
            nominalSampleRate: 48_000,
            latencyFrames: 0,
            safetyOffsetFrames: 0,
            streamLatencyFrames: 0
        )
        let btOut = AudioDeviceInfo(
            id: 201,
            uid: "bt-airpods",
            name: "AirPods Pro",
            isBluetooth: true,
            isBuiltInSpeaker: false,
            nominalSampleRate: 48_000,
            latencyFrames: 0,
            safetyOffsetFrames: 0,
            streamLatencyFrames: 0
        )

        // When Bluetooth headphones are output and user has not manually forced Bluetooth mic,
        // Singee auto-pairs with the 48 kHz built-in mic to keep A2DP stereo output + 48 kHz BGM tap.
        let autoPaired = SingeeSessionStore.resolvedInputDeviceIDForRoute(
            currentInputID: btMic.id,
            currentOutput: btOut,
            inputDevices: [btMic, builtInMic],
            preferredNonBluetoothMic: builtInMic,
            defaultInputID: btMic.id,
            userExplicitlyChoseBluetoothInput: false
        )
        XCTAssertEqual(autoPaired, builtInMic.id)

        // When the user explicitly selects the Bluetooth mic in the menu, respect their explicit choice.
        let explicitChoice = SingeeSessionStore.resolvedInputDeviceIDForRoute(
            currentInputID: btMic.id,
            currentOutput: btOut,
            inputDevices: [btMic, builtInMic],
            preferredNonBluetoothMic: builtInMic,
            defaultInputID: btMic.id,
            userExplicitlyChoseBluetoothInput: true
        )
        XCTAssertEqual(explicitChoice, btMic.id)
    }

    func testAppleStudioBundlePathsTrackSelectionAndGluedFallback() throws {
        let fm = FileManager.default
        let bundle = fm.temporaryDirectory
            .appendingPathComponent("singee-studio-paths-\(UUID().uuidString).singee", isDirectory: true)
        let renderCache = AppleStudioBundlePaths.renderCacheDirectoryURL(bundle)
        try fm.createDirectory(at: renderCache, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: bundle) }

        let summary = SingeeCore.ProjectSummary(
            projectId: "take_paths_01",
            bundlePath: bundle.path(percentEncoded: false),
            createdAt: "2026-12-28T12:00:00Z",
            sampleRateHz: 48_000,
            accompanimentMode: .filePlayback,
            alignmentOffsetMs: 0.0,
            hasBgm: true,
            vocalGainDb: 0.0,
            bgmGainDb: 0.0,
            vocalDurationMs: 1_000,
            bgmDurationMs: 1_000,
            originalVocalMix: 0.5,
            useCleanVocal: true,
            hasBgmInstrumental: true,
            hasCleanVocal: true,
            displayName: nil,
            usePolishedVocal: true,
            hasPolishedVocal: true,
            polishConfig: SingeeCore.presetDefaultVocalPolishConfig(preset: .popKtv),
            trimStartMs: 0.0,
            trimEndMs: nil
        )

        // Vocal selection precedence: polished -> clean -> raw (and dry A/B bypasses polished).
        XCTAssertEqual(
            AppleStudioBundlePaths.activeVocalTrackURL(
                for: summary,
                isComparingDryVocal: false,
                polishEnabled: true,
                useCleanVocal: true
            ),
            AppleStudioBundlePaths.vocalPolishedURL(bundle)
        )
        XCTAssertEqual(
            AppleStudioBundlePaths.activeVocalTrackURL(
                for: summary,
                isComparingDryVocal: true,
                polishEnabled: true,
                useCleanVocal: true
            ),
            AppleStudioBundlePaths.vocalCleanURL(bundle)
        )
        XCTAssertEqual(
            AppleStudioBundlePaths.activeVocalTrackURL(
                for: summary,
                isComparingDryVocal: false,
                polishEnabled: false,
                useCleanVocal: false
            ),
            AppleStudioBundlePaths.vocalRawURL(bundle)
        )

        // Glued BGM falls back to uncarved raw/inst when glued caches do not exist yet.
        let ungluedFallback = AppleStudioBundlePaths.activeBgmTrackURLs(
            for: summary,
            isComparingDryVocal: false,
            polishEnabled: true,
            mixGlue: 0.65,
            fileManager: fm
        )
        XCTAssertEqual(ungluedFallback.bgmURL, AppleStudioBundlePaths.bgmRawURL(bundle))
        XCTAssertEqual(ungluedFallback.bgmInstURL, AppleStudioBundlePaths.bgmInstrumentalURL(bundle))
        XCTAssertEqual(ungluedFallback.mixGlue, 0.65, accuracy: 1e-6)

        // Once glued caches exist, activeBgmTrackURLs resolves them; dry comparison disables glue.
        try Data([0x01]).write(to: AppleStudioBundlePaths.bgmRawGluedURL(bundle))
        try Data([0x02]).write(to: AppleStudioBundlePaths.bgmInstGluedURL(bundle))
        let glued = AppleStudioBundlePaths.activeBgmTrackURLs(
            for: summary,
            isComparingDryVocal: false,
            polishEnabled: true,
            mixGlue: 0.65,
            fileManager: fm
        )
        XCTAssertEqual(glued.bgmURL, AppleStudioBundlePaths.bgmRawGluedURL(bundle))
        XCTAssertEqual(glued.bgmInstURL, AppleStudioBundlePaths.bgmInstGluedURL(bundle))
        XCTAssertEqual(glued.mixGlue, 0.65, accuracy: 1e-6)

        let dryCompare = AppleStudioBundlePaths.activeBgmTrackURLs(
            for: summary,
            isComparingDryVocal: true,
            polishEnabled: true,
            mixGlue: 0.65,
            fileManager: fm
        )
        XCTAssertEqual(dryCompare.bgmURL, AppleStudioBundlePaths.bgmRawURL(bundle))
        XCTAssertEqual(dryCompare.bgmInstURL, AppleStudioBundlePaths.bgmInstrumentalURL(bundle))
        XCTAssertEqual(dryCompare.mixGlue, 0.0, accuracy: 1e-6)
    }

    func testAppleProgressGateEmitsMonotonically() {
        let gate = AppleProgressGate()
        XCTAssertTrue(gate.shouldEmit(progress: 0.0))
        XCTAssertFalse(gate.shouldEmit(progress: 0.004))
        XCTAssertTrue(gate.shouldEmit(progress: 0.01))
        XCTAssertFalse(gate.shouldEmit(progress: 0.005))
        XCTAssertFalse(gate.shouldEmit(progress: .nan))
        XCTAssertTrue(gate.shouldEmit(progress: 0.996))
        XCTAssertFalse(gate.shouldEmit(progress: 1.0))
    }
}
#endif
