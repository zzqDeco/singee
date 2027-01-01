// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import CoreAudio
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

    func testDeviceAutoRefreshFollowsSystemDefaultUpdatesSpeakerLockAndHandlesManualOverride() {
        let builtInMic = AudioDeviceInfo(
            id: 77,
            uid: "builtin-mic",
            name: "MacBook Pro Microphone",
            isBluetooth: false,
            isBuiltInSpeaker: false,
            nominalSampleRate: 48_000,
            latencyFrames: 32,
            safetyOffsetFrames: 32,
            streamLatencyFrames: 0
        )
        let usbMic = AudioDeviceInfo(
            id: 79,
            uid: "usb-mic",
            name: "Studio USB Mic",
            isBluetooth: false,
            isBuiltInSpeaker: false,
            nominalSampleRate: 48_000,
            latencyFrames: 24,
            safetyOffsetFrames: 24,
            streamLatencyFrames: 0
        )
        let btMic = AudioDeviceInfo(
            id: 106,
            uid: "bt-airpods",
            name: "AirPods Pro",
            isBluetooth: true,
            isBuiltInSpeaker: false,
            nominalSampleRate: 24_000,
            latencyFrames: 120,
            safetyOffsetFrames: 48,
            streamLatencyFrames: 0
        )

        var builtInOut = AudioDeviceInfo(
            id: 84,
            uid: "builtin-out",
            name: "MacBook Pro Speakers",
            isBluetooth: false,
            isBuiltInSpeaker: true,
            nominalSampleRate: 48_000,
            latencyFrames: 48,
            safetyOffsetFrames: 32,
            streamLatencyFrames: 0
        )
        let wiredHeadphones = AudioDeviceInfo(
            id: 92,
            uid: "wired-headphones",
            name: "External Headphones",
            isBluetooth: false,
            isBuiltInSpeaker: false,
            nominalSampleRate: 48_000,
            latencyFrames: 32,
            safetyOffsetFrames: 32,
            streamLatencyFrames: 0
        )
        let usbInterfaceOut = AudioDeviceInfo(
            id: 95,
            uid: "usb-dac",
            name: "Studio USB Interface",
            isBluetooth: false,
            isBuiltInSpeaker: false,
            nominalSampleRate: 48_000,
            latencyFrames: 24,
            safetyOffsetFrames: 24,
            streamLatencyFrames: 0
        )
        let btOut = AudioDeviceInfo(
            id: 105,
            uid: "bt-airpods",
            name: "AirPods Pro",
            isBluetooth: true,
            isBuiltInSpeaker: false,
            nominalSampleRate: 48_000,
            latencyFrames: 480,
            safetyOffsetFrames: 64,
            streamLatencyFrames: 0
        )

        var currentInputs: [AudioDeviceInfo] = [builtInMic]
        var currentOutputs: [AudioDeviceInfo] = [builtInOut]
        var sysDefaultIn: AudioObjectID? = builtInMic.id
        var sysDefaultOut: AudioObjectID? = builtInOut.id

        let store = SingeeSessionStore()
        store.inputDevicesProvider = { currentInputs }
        store.outputDevicesProvider = { currentOutputs }
        store.defaultInputDeviceIDProvider = { sysDefaultIn }
        store.defaultOutputDeviceIDProvider = { sysDefaultOut }
        store.healthSnapshotProvider = { inID, outID, _ in
            let inDev = inID.flatMap { id in currentInputs.first(where: { $0.id == id }) }
            let outDev = outID.flatMap { id in currentOutputs.first(where: { $0.id == id }) }
            let isSpeaker = outDev?.isBuiltInSpeaker ?? false
            let isBtOut = outDev?.isBluetooth ?? false
            let isBtIn = inDev?.isBluetooth ?? false
            let rtl = isBtOut ? 140.0 : 8.5
            return HardwareHealthSnapshot(
                inputDevice: inDev,
                outputDevice: outDev,
                isBluetoothOutput: isBtOut,
                isBuiltInSpeakerOutput: isSpeaker,
                isBluetoothInput: isBtIn,
                monitoringLockedOff: isSpeaker,
                estimatedRoundTripMs: (inDev != nil && outDev != nil) ? rtl : 0.0,
                tapToMixMs: 0.0,
                warnings: []
            )
        }

        // 1. Launch on built-in speakers: monitoring is locked off.
        store.refreshDevices()
        XCTAssertTrue(store.followsSystemDefaultOutput)
        XCTAssertTrue(store.followsSystemDefaultInput)
        XCTAssertEqual(store.selectedOutputID, builtInOut.id)
        XCTAssertEqual(store.selectedInputID, builtInMic.id)
        XCTAssertTrue(store.health.isBuiltInSpeakerOutput)
        XCTAssertTrue(store.health.monitoringLockedOff)
        XCTAssertFalse(store.monitorEnabled)

        // 2. Plug in wired headphones (system default switches while built-in speakers remain listed).
        currentOutputs = [builtInOut, wiredHeadphones]
        sysDefaultOut = wiredHeadphones.id
        store.refreshDevices()
        XCTAssertEqual(store.selectedOutputID, wiredHeadphones.id)
        XCTAssertFalse(store.health.isBuiltInSpeakerOutput)
        XCTAssertFalse(store.health.monitoringLockedOff)
        XCTAssertTrue(store.monitorEnabled, "Leaving built-in speakers for wired headphones must restore live monitoring")

        // 3. Connect AirPods as system default output + input: output follows AirPods, input auto-pairs to 48 kHz built-in mic, monitor disables for BT.
        currentInputs = [builtInMic, btMic]
        currentOutputs = [builtInOut, wiredHeadphones, btOut]
        sysDefaultOut = btOut.id
        sysDefaultIn = btMic.id
        store.refreshDevices()
        XCTAssertEqual(store.selectedOutputID, btOut.id)
        XCTAssertEqual(store.selectedInputID, builtInMic.id)
        XCTAssertTrue(store.health.isBluetoothOutput)
        XCTAssertFalse(store.monitorEnabled)

        // 4. Shared-codec 3.5mm jack transition (same AudioDeviceID 84, isBuiltInSpeaker flips true -> false).
        sysDefaultIn = builtInMic.id
        sysDefaultOut = builtInOut.id
        currentOutputs = [builtInOut]
        store.refreshDevices()
        XCTAssertTrue(store.health.isBuiltInSpeakerOutput)
        XCTAssertFalse(store.monitorEnabled)

        builtInOut = AudioDeviceInfo(
            id: 84,
            uid: "builtin-out",
            name: "External Headphones",
            isBluetooth: false,
            isBuiltInSpeaker: false,
            nominalSampleRate: 48_000,
            latencyFrames: 32,
            safetyOffsetFrames: 32,
            streamLatencyFrames: 0
        )
        currentOutputs = [builtInOut]
        store.refreshDevices()
        XCTAssertEqual(store.selectedOutputID, 84)
        XCTAssertFalse(store.health.isBuiltInSpeakerOutput)
        XCTAssertFalse(store.health.monitoringLockedOff)
        XCTAssertTrue(store.monitorEnabled)

        // 5. Manual non-default selection pins device across unrelated refreshes, recovers on unplug, and follows explicit OS default change.
        currentInputs = [builtInMic, usbMic]
        currentOutputs = [builtInOut, usbInterfaceOut, wiredHeadphones]
        store.refreshDevices()
        store.selectOutputDevice(usbInterfaceOut.id)
        store.selectInputDevice(usbMic.id)
        XCTAssertFalse(store.followsSystemDefaultOutput)
        XCTAssertFalse(store.followsSystemDefaultInput)
        XCTAssertEqual(store.selectedOutputID, usbInterfaceOut.id)
        XCTAssertEqual(store.selectedInputID, usbMic.id)

        // Unrelated refresh without OS default change preserves manual selection.
        store.refreshDevices()
        XCTAssertEqual(store.selectedOutputID, usbInterfaceOut.id)
        XCTAssertEqual(store.selectedInputID, usbMic.id)

        // Unplugging pinned USB devices falls back to system default cleanly.
        currentInputs = [builtInMic]
        currentOutputs = [builtInOut, wiredHeadphones]
        store.refreshDevices()
        XCTAssertTrue(store.followsSystemDefaultOutput)
        XCTAssertTrue(store.followsSystemDefaultInput)
        XCTAssertEqual(store.selectedOutputID, builtInOut.id)
        XCTAssertEqual(store.selectedInputID, builtInMic.id)

        // Re-pin wired headphones, then actively switch OS system default -> Singee follows OS switch immediately.
        store.selectOutputDevice(wiredHeadphones.id)
        XCTAssertFalse(store.followsSystemDefaultOutput)
        XCTAssertEqual(store.selectedOutputID, wiredHeadphones.id)

        currentOutputs = [builtInOut, wiredHeadphones, usbInterfaceOut]
        sysDefaultOut = usbInterfaceOut.id
        store.refreshDevices()
        XCTAssertTrue(store.followsSystemDefaultOutput)
        XCTAssertEqual(store.selectedOutputID, usbInterfaceOut.id)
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

    // MARK: - P1 Reliability Regression Tests (SG-001, SG-003, SG-004, SG-007)

    func testSG001ShutdownPreservesActiveAndInFlightRecordingAcrossDoubleShutdown() throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("singee-sg001-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        // 1. Active recording when window closes / app terminates (including double shutdown).
        let recorder1 = try SingeeCore.TakeRecorder.start(
            parentDir: workDir.path(percentEncoded: false),
            projectId: "sg001_active_01",
            createdAt: "2026-12-31T12:00:00Z",
            mode: .filePlayback,
            hasBgm: true
        )
        let sink1 = AppleRecorderPcmSink(recorder: recorder1)
        sink1.onVocalPcm([Float](repeating: 0.15, count: 48_000))
        sink1.onBgmPcm([Float](repeating: 0.08, count: 96_000))

        let store = SingeeSessionStore()
        store.attachActiveRecordingForTesting(sink: sink1)
        store.shutdown()
        // Consecutive second shutdown (e.g. window close immediately followed by willTerminate) is idempotent.
        store.shutdown()

        let bundle1 = workDir.appendingPathComponent("sg001_active_01.singee", isDirectory: true)
        XCTAssertTrue(fm.fileExists(atPath: bundle1.appendingPathComponent("vocal_raw.wav").path))
        let loaded1 = try SingeeCore.loadProject(bundlePath: bundle1.path(percentEncoded: false))
        XCTAssertEqual(loaded1.vocalDurationMs, 1_000)
        XCTAssertEqual(loaded1.bgmDurationMs, 1_000)

        // 2. Shutdown racing mid-save (inFlightRecordingFinalize) waits and preserves encapsulated take.
        let recorder2 = try SingeeCore.TakeRecorder.start(
            parentDir: workDir.path(percentEncoded: false),
            projectId: "sg001_inflight_02",
            createdAt: "2026-12-31T12:01:00Z",
            mode: .filePlayback,
            hasBgm: true
        )
        let sink2 = AppleRecorderPcmSink(recorder: recorder2)
        sink2.onVocalPcm([Float](repeating: 0.2, count: 24_000))
        sink2.onBgmPcm([Float](repeating: 0.1, count: 48_000))
        store.attachInFlightFinalizeForTesting(sink: sink2, offsetMs: -15.0)
        store.shutdown()

        let bundle2 = workDir.appendingPathComponent("sg001_inflight_02.singee", isDirectory: true)
        let loaded2 = try SingeeCore.loadProject(bundlePath: bundle2.path(percentEncoded: false))
        XCTAssertEqual(loaded2.vocalDurationMs, 500)
        XCTAssertEqual(loaded2.alignmentOffsetMs, -15.0, accuracy: 1e-6)
    }

    func testSG003StoreM4AExportReplacesLongFilenameAtomicallyAndKeepsOldOnError() async throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("singee-sg003-store-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let rec = try SingeeCore.TakeRecorder.start(
            parentDir: workDir.path(percentEncoded: false),
            projectId: "sg003_take_01",
            createdAt: "2026-12-31T12:02:00Z",
            mode: .filePlayback,
            hasBgm: true
        )
        try rec.appendVocalPcm(samples: [Float](repeating: 0.12, count: 24_000))
        try rec.appendBgmPcm(interleavedStereo: [Float](repeating: 0.08, count: 48_000))
        let summary = try rec.finish(alignmentOffsetMs: 0.0)

        let store = SingeeSessionStore()
        store.projects = [summary]
        store.selectProject(id: summary.instanceKey, reloadPlayer: false)

        // 225-'a' + .m4a target pre-populated with sentinel bytes must be replaced cleanly.
        let longTarget = workDir.appendingPathComponent(String(repeating: "a", count: 225) + ".m4a")
        let sentinel = Data("EXISTING_PREVIOUS_M4A".utf8)
        try sentinel.write(to: longTarget)

        await store.exportSelectedProject(format: .m4a, destinationURL: longTarget)
        XCTAssertEqual(store.lastExportedURL, longTarget)
        let exportedBytes = try Data(contentsOf: longTarget)
        XCTAssertNotEqual(exportedBytes, sentinel)
        XCTAssertGreaterThan(exportedBytes.count, 100)

        // Exporting into a read-only/unwritable failure target (e.g. a directory path) must not destroy it.
        let dirTarget = workDir.appendingPathComponent("cannot_overwrite_dir.m4a", isDirectory: true)
        try fm.createDirectory(at: dirTarget, withIntermediateDirectories: true)
        let innerFile = dirTarget.appendingPathComponent("keep.txt")
        try sentinel.write(to: innerFile)
        await store.exportSelectedProject(format: .m4a, destinationURL: dirTarget)
        XCTAssertEqual(try Data(contentsOf: innerFile), sentinel)
    }

    func testSG004SpecificAppMissingNeverWidensTapTargetToAllSystemAudio() {
        let store = SingeeSessionStore()
        let spotify = RunningAudioAppInfo(
            id: 4242,
            pid: 99999,
            name: "Spotify",
            bundleID: "com.spotify.client"
        )
        var simulatedApps: [RunningAudioAppInfo] = [spotify]
        store.runningAppsProvider = { simulatedApps }
        store.selectedMode = .systemPassthrough
        store.refreshRunningApps()
        store.tapTarget = .specificApp(spotify.id)
        store.refreshRunningApps()
        XCTAssertEqual(store.tapTarget, .specificApp(spotify.id))
        XCTAssertFalse(store.isSelectedTapTargetMissing)
        XCTAssertEqual(store.selectedSpecificAppName, "Spotify")

        // Transient empty process list must NOT widen tapTarget to .allSystemExcludingSelf.
        simulatedApps = []
        store.refreshRunningApps()
        XCTAssertEqual(store.tapTarget, .specificApp(spotify.id))
        XCTAssertTrue(store.isSelectedTapTargetMissing)
        XCTAssertEqual(store.selectedSpecificAppName, "Spotify")
        XCTAssertTrue(store.feedback.issues.contains(where: { $0.id == "tap_target_missing" }))

        // When target app reappears, selection remains intact and warning auto-resolves.
        simulatedApps = [spotify]
        store.refreshRunningApps()
        XCTAssertEqual(store.tapTarget, .specificApp(spotify.id))
        XCTAssertFalse(store.isSelectedTapTargetMissing)
        XCTAssertFalse(store.feedback.issues.contains(where: { $0.id == "tap_target_missing" }))

        // Explicit user switch to All Computer Audio clears the specific-app target.
        store.switchTapTargetByAppID(nil)
        XCTAssertEqual(store.tapTarget, .allSystemExcludingSelf)
        XCTAssertFalse(store.isSelectedTapTargetMissing)
    }

    func testSG007DuplicatedBundlesWithIdenticalProjectIdSelectRenameAndOperateIndependently() throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("singee-sg007-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let rec = try SingeeCore.TakeRecorder.start(
            parentDir: workDir.path(percentEncoded: false),
            projectId: "dup_shared_id",
            createdAt: "2026-12-31T12:05:00Z",
            mode: .filePlayback,
            hasBgm: true
        )
        try rec.appendVocalPcm(samples: [Float](repeating: 0.15, count: 24_000))
        try rec.appendBgmPcm(interleavedStereo: [Float](repeating: 0.10, count: 48_000))
        let firstSummary = try rec.finish(alignmentOffsetMs: 0.0)

        let firstURL = URL(fileURLWithPath: firstSummary.bundlePath, isDirectory: true)
        let copyURL = workDir.appendingPathComponent("dup_shared_id_copy.singee", isDirectory: true)
        try fm.copyItem(at: firstURL, to: copyURL)

        let loaded = try SingeeCore.listProjects(parentDir: workDir.path(percentEncoded: false))
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded[0].projectId, "dup_shared_id")
        XCTAssertEqual(loaded[1].projectId, "dup_shared_id")
        XCTAssertNotEqual(loaded[0].instanceKey, loaded[1].instanceKey)

        let store = SingeeSessionStore()
        store.projects = loaded

        // Select the SECOND row by its unique instanceKey and verify only row 2 is selected.
        store.selectProject(id: loaded[1].instanceKey, reloadPlayer: false)
        XCTAssertEqual(store.selectedProject?.bundlePath, loaded[1].bundlePath)
        XCTAssertFalse(store.isProjectSelected(loaded[0]))
        XCTAssertTrue(store.isProjectSelected(loaded[1]))

        // Renaming the second row must modify ONLY the second bundle's manifest.
        XCTAssertTrue(store.renameProject(id: loaded[1].instanceKey, newName: "Second Copy Title"))
        let reloadedFirst = try SingeeCore.loadProject(bundlePath: loaded[0].bundlePath)
        let reloadedSecond = try SingeeCore.loadProject(bundlePath: loaded[1].bundlePath)
        XCTAssertNil(reloadedFirst.displayName)
        XCTAssertEqual(reloadedSecond.displayName, "Second Copy Title")
    }

    private func writeConstantFloatWav(
        url: URL,
        channels: Int,
        frames: Int,
        value: Float
    ) throws {
        let sampleRate: UInt32 = 48_000
        let blockAlign = UInt16(channels * 4)
        let byteRate = sampleRate * UInt32(blockAlign)
        let dataBytes = UInt32(frames * channels * 4)
        var data = Data(capacity: 44 + Int(dataBytes))
        func appendLE<T: FixedWidthInteger>(_ v: T) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        appendLE(UInt32(36) + dataBytes)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        appendLE(UInt32(16))
        appendLE(UInt16(3)) // IEEE float32
        appendLE(UInt16(channels))
        appendLE(sampleRate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(UInt16(32))
        data.append(contentsOf: Array("data".utf8))
        appendLE(dataBytes)
        var sample = value.bitPattern.littleEndian
        for _ in 0..<(frames * channels) {
            withUnsafeBytes(of: &sample) { data.append(contentsOf: $0) }
        }
        try data.write(to: url, options: .atomic)
    }

    func testSG011LastUserPolishActionWinsAcrossDisablePresetSwitchAndProjectSwitch() async throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("singee-sg011-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        func makeProject(id: String, seconds: Int, createdAt: String) throws -> SingeeCore.ProjectSummary {
            let rec = try SingeeCore.TakeRecorder.start(
                parentDir: workDir.path(percentEncoded: false),
                projectId: id,
                createdAt: createdAt,
                mode: .externalMixVocalOnly,
                hasBgm: false
            )
            let frames = 48_000 * seconds
            var samples = [Float](repeating: 0, count: frames)
            for i in 0..<frames {
                let t = Float(i) / 48_000.0
                samples[i] = 0.25 * sinf(2.0 * Float.pi * 265.0 * t)
            }
            try rec.appendVocalPcm(samples: samples)
            return try rec.finish(alignmentOffsetMs: 0.0)
        }

        let projA = try makeProject(id: "sg011_proj_a", seconds: 6, createdAt: "2026-12-31T12:10:00Z")
        let projB = try makeProject(id: "sg011_proj_b", seconds: 2, createdAt: "2026-12-31T12:11:00Z")

        let store = SingeeSessionStore()
        store.projects = [projB, projA]
        store.selectProject(id: projA.instanceKey, reloadPlayer: false)

        // 1. Apply PopKtv, wait until F0 cache appears mid-render, then disable polish.
        store.applyPolishPreset(.popKtv)
        let f0Path = URL(fileURLWithPath: projA.bundlePath).appendingPathComponent("render_cache/pitch_f0_cache.json")
        let f0Deadline = ContinuousClock.now + .seconds(10)
        while !fm.fileExists(atPath: f0Path.path) && ContinuousClock.now < f0Deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        store.setPolishDisabled()
        XCTAssertFalse(store.polishConfig.enabled)
        let immediateReload = try SingeeCore.loadProject(bundlePath: projA.bundlePath)
        XCTAssertFalse(immediateReload.usePolishedVocal)

        // Wait until any background polish render settles; disk must stay disabled.
        let settleDeadline = ContinuousClock.now + .seconds(15)
        while store.polishingProjectID != nil && ContinuousClock.now < settleDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        try await Task.sleep(for: .milliseconds(150))
        let finalReloadAfterDisable = try SingeeCore.loadProject(bundlePath: projA.bundlePath)
        XCTAssertFalse(finalReloadAfterDisable.usePolishedVocal)
        XCTAssertFalse(store.polishConfig.enabled)

        // 2. Rapid preset switch: PopKtv -> WarmFolk; last preset (WarmFolk) must win on disk & memory.
        store.applyPolishPreset(.popKtv)
        try await Task.sleep(for: .milliseconds(15))
        store.applyPolishPreset(.warmFolk)
        let presetDeadline = ContinuousClock.now + .seconds(15)
        while store.polishingProjectID != nil && ContinuousClock.now < presetDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        let reloadedPreset = try SingeeCore.loadProject(bundlePath: projA.bundlePath)
        XCTAssertTrue(reloadedPreset.usePolishedVocal)
        XCTAssertEqual(reloadedPreset.polishConfig.preset, .warmFolk)
        XCTAssertEqual(store.polishConfig.preset, .warmFolk)

        // 3. Switching projects while A renders must never clobber B's polish state.
        store.applyPolishPreset(.studio)
        store.selectProject(id: projB.instanceKey, reloadPlayer: false)
        XCTAssertFalse(store.polishConfig.enabled)
        let switchDeadline = ContinuousClock.now + .seconds(15)
        while store.polishingProjectID != nil && ContinuousClock.now < switchDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(store.selectedProject?.instanceKey, projB.instanceKey)
        XCTAssertFalse(store.polishConfig.enabled)
        let reloadedB = try SingeeCore.loadProject(bundlePath: projB.bundlePath)
        XCTAssertFalse(reloadedB.usePolishedVocal)
    }

    func testSG012SpeakerCalibrationRestoresSeparatedInstrumentalAndClearsStimulusOnMissingFile() throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("singee-sg012-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let origURL = workDir.appendingPathComponent("original.wav")
        let instURL = workDir.appendingPathComponent("separated_inst.wav")
        let stimURL = workDir.appendingPathComponent("calibration_stimulus.wav")
        try writeConstantFloatWav(url: origURL, channels: 2, frames: 2_400, value: 0.125)
        try writeConstantFloatWav(url: instURL, channels: 2, frames: 2_400, value: 0.25)
        try writeConstantFloatWav(url: stimURL, channels: 2, frames: 2_400, value: 0.375)

        let store = SingeeSessionStore()

        // Case 1: Separated instrumental (0.25) active -> load calibration stimulus (0.375) -> restore -> must restore 0.25 (NOT 0.125!).
        try store.loadAccompanimentFileForTesting(originalURL: origURL, instrumentalURL: instURL)
        XCTAssertTrue(store.loadedFileUsingInstrumental)
        XCTAssertEqual(store.engine.loadedFileBgmPreviewSampleForTesting() ?? -1, 0.25, accuracy: 1e-4)

        let snap1 = store.snapshotPreCalibrationState()
        _ = try store.engine.loadAccompanimentFile(url: stimURL)
        XCTAssertEqual(store.engine.loadedFileBgmPreviewSampleForTesting() ?? -1, 0.375, accuracy: 1e-4)

        store.restoreAfterSpeakerCalibration(snapshot: snap1, startedRecording: false)
        XCTAssertEqual(store.engine.loadedFileBgmPreviewSampleForTesting() ?? -1, 0.25, accuracy: 1e-4)
        XCTAssertTrue(store.loadedFileUsingInstrumental)
        XCTAssertEqual(store.loadedFileName, "original.wav")
        XCTAssertNil(store.speakerCalibrationErrorMessage)

        // Case 2: Original file removed before restore -> must unload stimulus (0.375), reset UI state, and raise actionable error.
        let snap2 = store.snapshotPreCalibrationState()
        _ = try store.engine.loadAccompanimentFile(url: stimURL)
        XCTAssertEqual(store.engine.loadedFileBgmPreviewSampleForTesting() ?? -1, 0.375, accuracy: 1e-4)
        try fm.removeItem(at: origURL)

        store.restoreAfterSpeakerCalibration(snapshot: snap2, startedRecording: false)
        XCTAssertNil(store.engine.loadedFileBgmPreviewSampleForTesting(), "Calibration stimulus must be unloaded on restore failure")
        XCTAssertFalse(store.engine.hasLoadedAccompanimentFile)
        XCTAssertFalse(store.loadedFileUsingInstrumental)
        XCTAssertNil(store.loadedFileName)
        XCTAssertNil(store.loadedFileDurationSec)
        XCTAssertNotNil(store.speakerCalibrationErrorMessage)
        XCTAssertFalse(store.feedback.issues.isEmpty)
    }

    func testSG014FailedProjectLoadUnloadsPreviousPlayerAudioAndRecoversOnValidSelection() throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("singee-sg014-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let recA = try SingeeCore.TakeRecorder.start(
            parentDir: workDir.path(percentEncoded: false),
            projectId: "sg014_take_a",
            createdAt: "2026-12-31T12:15:00Z",
            mode: .filePlayback,
            hasBgm: true
        )
        try recA.appendVocalPcm(samples: [Float](repeating: 0.2, count: 48_000)) // 1.0 s
        try recA.appendBgmPcm(interleavedStereo: [Float](repeating: 0.1, count: 96_000))
        let projA = try recA.finish(alignmentOffsetMs: 0.0)

        let recB = try SingeeCore.TakeRecorder.start(
            parentDir: workDir.path(percentEncoded: false),
            projectId: "sg014_take_b",
            createdAt: "2026-12-31T12:16:00Z",
            mode: .filePlayback,
            hasBgm: true
        )
        try recB.appendVocalPcm(samples: [Float](repeating: 0.2, count: 96_000)) // 2.0 s
        try recB.appendBgmPcm(interleavedStereo: [Float](repeating: 0.1, count: 192_000))
        let projB = try recB.finish(alignmentOffsetMs: 0.0)

        let store = SingeeSessionStore()
        store.projects = [projB, projA]

        // 1. Load valid 1.0 s project A.
        store.selectProject(id: projA.instanceKey, reloadPlayer: true)
        XCTAssertTrue(store.isPlayerReady)
        XCTAssertEqual(store.playbackDuration, 1.0, accuracy: 0.02)

        // 2. Break listed 2.0 s project B by removing bgm_raw.wav, then select B.
        let brokenBgmURL = URL(fileURLWithPath: projB.bundlePath).appendingPathComponent("bgm_raw.wav")
        try fm.removeItem(at: brokenBgmURL)
        store.selectProject(id: projB.instanceKey, reloadPlayer: true)
        XCTAssertEqual(store.selectedProject?.instanceKey, projB.instanceKey)
        XCTAssertFalse(store.isPlayerReady)
        XCTAssertFalse(store.isPlaying)
        XCTAssertEqual(store.mixPlayer.duration, 0.0, accuracy: 1e-6)
        XCTAssertEqual(store.playbackDuration, 0.0, accuracy: 1e-6)
        XCTAssertEqual(store.playbackTime, 0.0, accuracy: 1e-6)

        // Play & scrub must remain disabled (never playing A's audio).
        store.seekPlayback(to: 0.5)
        XCTAssertEqual(store.playbackTime, 0.0, accuracy: 1e-6)
        store.togglePlayback()
        XCTAssertFalse(store.isPlaying)
        XCTAssertFalse(store.isPlayerReady)

        // 3. Re-selecting valid project A recovers cleanly.
        store.selectProject(id: projA.instanceKey, reloadPlayer: true)
        XCTAssertTrue(store.isPlayerReady)
        XCTAssertEqual(store.playbackDuration, 1.0, accuracy: 0.02)
    }

    func testSG018DroppedFrameCountConvertsStereoBgmSamplesToFramesAccurately() {
        let store = SingeeSessionStore()

        // 1 dropped 128-frame stereo BGM block = 256 samples -> must report 128 frames.
        store.telemetry = LiveTelemetrySnapshot(
            vocalPeak: 0,
            vocalRms: 0,
            bgmPeak: 0,
            bgmRms: 0,
            vocalClipped: false,
            tapSilentWarning: false,
            feedbackTripped: false,
            vocalDroppedSamples: 0,
            bgmDroppedSamples: 256,
            recordedVocalFrames: 131_200,
            recordedBgmFrames: 131_072,
            isRecording: true,
            isMonitoring: true,
            activeMode: .systemPassthrough
        )
        XCTAssertEqual(store.vocalDroppedFrames, 0)
        XCTAssertEqual(store.bgmDroppedFrames, 128)
        XCTAssertEqual(store.totalDroppedFrames, 128)

        // 1 dropped 128-frame mono vocal block = 128 samples -> must also report 128 frames.
        store.telemetry = LiveTelemetrySnapshot(
            vocalPeak: 0,
            vocalRms: 0,
            bgmPeak: 0,
            bgmRms: 0,
            vocalClipped: false,
            tapSilentWarning: false,
            feedbackTripped: false,
            vocalDroppedSamples: 128,
            bgmDroppedSamples: 0,
            recordedVocalFrames: 131_072,
            recordedBgmFrames: 131_200,
            isRecording: true,
            isMonitoring: true,
            activeMode: .systemPassthrough
        )
        XCTAssertEqual(store.vocalDroppedFrames, 128)
        XCTAssertEqual(store.bgmDroppedFrames, 0)
        XCTAssertEqual(store.totalDroppedFrames, 128)

        // Combined drop across both tracks: 128 mono frames + 128 stereo frames = 256 total frames.
        store.telemetry = LiveTelemetrySnapshot(
            vocalPeak: 0,
            vocalRms: 0,
            bgmPeak: 0,
            bgmRms: 0,
            vocalClipped: false,
            tapSilentWarning: false,
            feedbackTripped: false,
            vocalDroppedSamples: 128,
            bgmDroppedSamples: 256,
            recordedVocalFrames: 131_072,
            recordedBgmFrames: 131_072,
            isRecording: true,
            isMonitoring: true,
            activeMode: .systemPassthrough
        )
        XCTAssertEqual(store.vocalDroppedFrames, 128)
        XCTAssertEqual(store.bgmDroppedFrames, 128)
        XCTAssertEqual(store.totalDroppedFrames, 256)
    }
}
#endif
