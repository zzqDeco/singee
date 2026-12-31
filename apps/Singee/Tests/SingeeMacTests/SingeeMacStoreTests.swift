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
}
#endif
