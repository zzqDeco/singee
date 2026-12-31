// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import Foundation
import Observation
import SingeeApple
import SingeeCore
import SwiftUI
import XCTest
@testable import Singee

@MainActor
@Observable
private final class MacMatrixState {
    var scheme: ColorScheme = .light
    var canvasSize: NSSize = NSSize(width: 1280, height: 820)
    var token: Int = 0
}

private struct MacMatrixWrapper<Content: View>: View {
    let state: MacMatrixState
    @State private var localeController = SingeeLocaleController.shared
    let content: () -> Content

    var body: some View {
        content()
            .frame(width: state.canvasSize.width, height: state.canvasSize.height)
            .background(state.scheme == .dark ? Color(nsColor: .windowBackgroundColor) : Color.white)
            .environment(\.colorScheme, state.scheme)
            .environment(\.locale, localeController.activeLocale)
            .preferredColorScheme(state.scheme)
            .id("\(state.token)-\(localeController.revision)")
    }
}

/// Human-review screenshot matrix for macOS (decision D15).
///
/// Renders core screens across `{light, dark} × {zh-Hans, en} × {default (1280×820), compact (960×720)}`
/// at @2x with NO pixel assertions.
/// Uses `NSWindow` + `NSHostingView` (`cacheDisplay`) instead of `ImageRenderer` because
/// SwiftUI `ImageRenderer` emits prohibition placeholders for AppKit-backed controls
/// (`Menu`, `Picker`, `Toggle`, `TextField`, `ScrollView`) and traps on `AppKitTabView`.
/// Gated behind `SINGEE_SCREENSHOTS=1`.
@MainActor
final class SingeeMacScreenshotMatrixTests: XCTestCase {
    private static let renderScale: Int = 2

    private static let schemes: [(name: String, value: ColorScheme, appearance: SingeeAppearanceMode, nsAppearance: NSAppearance.Name)] = [
        ("light", .light, .light, .aqua),
        ("dark", .dark, .dark, .darkAqua),
    ]
    private static let locales: [(name: String, language: SingeeAppLanguage)] = [
        ("zh-Hans", .zhHans),
        ("en", .en),
    ]
    private static let windowSizes: [(name: String, size: NSSize)] = [
        ("default", NSSize(width: 1280, height: 820)),
        ("compact", NSSize(width: 960, height: 720)),
    ]

    private func requireScreenshotMode() throws {
        guard ProcessInfo.processInfo.environment["SINGEE_SCREENSHOTS"] == "1" else {
            throw XCTSkip("Set SINGEE_SCREENSHOTS=1 to generate the macOS screenshot matrix.")
        }
    }

    private func outputDirectory() throws -> URL {
        let envDir = ProcessInfo.processInfo.environment["SINGEE_SCREENSHOT_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let root: URL
        if let envDir, !envDir.isEmpty {
            root = URL(fileURLWithPath: envDir, isDirectory: true)
        } else {
            // apps/Singee/Tests/SingeeMacTests/SingeeMacScreenshotMatrixTests.swift -> repo root
            let repoRoot = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            root = repoRoot.appendingPathComponent(".runtime/screenshots", isDirectory: true)
        }
        let platformDir = root.appendingPathComponent("macos", isDirectory: true)
        try FileManager.default.createDirectory(at: platformDir, withIntermediateDirectories: true)
        return platformDir
    }

    func testGenerateMacScreenshotMatrix() throws {
        try requireScreenshotMode()
        let outDir = try outputDirectory()
        let fm = FileManager.default

        let workDir = fm.temporaryDirectory.appendingPathComponent(
            "singee-mac-matrix-\(UUID().uuidString)",
            isDirectory: true
        )
        let projectsDir = workDir.appendingPathComponent("Projects", isDirectory: true)
        try fm.createDirectory(at: projectsDir, withIntermediateDirectories: true)

        let defaults = UserDefaults.standard
        let priorAppearance = defaults.object(forKey: SingeeAppearanceMode.storageKey)
        let priorLanguage = defaults.string(forKey: SingeeAppLanguage.storageKey)

        defer {
            if let priorLanguage {
                SingeeLocaleController.shared.setLanguage(SingeeAppLanguage(rawValue: priorLanguage) ?? .system)
            } else {
                SingeeLocaleController.shared.setLanguage(.system)
                defaults.removeObject(forKey: SingeeAppLanguage.storageKey)
            }
            if let priorAppearance {
                defaults.set(priorAppearance, forKey: SingeeAppearanceMode.storageKey)
            } else {
                defaults.removeObject(forKey: SingeeAppearanceMode.storageKey)
            }
            try? fm.removeItem(at: workDir)
        }

        let baseTake = try SingeePreviewFixtures.makeSyntheticTake(
            in: projectsDir,
            projectId: SingeePreviewFixtures.primaryProjectID,
            createdAt: SingeePreviewFixtures.primaryCreatedAt,
            displayName: SingeePreviewFixtures.primaryDisplayName,
            mode: .filePlayback,
            durationSeconds: 2.0,
            alignmentOffsetMs: -67.0
        )
        var warmFolkCfg = SingeeCore.presetDefaultVocalPolishConfig(preset: .warmFolk)
        warmFolkCfg.enabled = true
        let primaryTake = SingeeCore.ProjectSummary(
            projectId: baseTake.projectId,
            bundlePath: baseTake.bundlePath,
            createdAt: baseTake.createdAt,
            sampleRateHz: baseTake.sampleRateHz,
            accompanimentMode: baseTake.accompanimentMode,
            alignmentOffsetMs: -67.0,
            hasBgm: true,
            vocalGainDb: 14.5,
            bgmGainDb: 9.5,
            vocalDurationMs: baseTake.vocalDurationMs,
            bgmDurationMs: baseTake.bgmDurationMs,
            originalVocalMix: 0.0,
            useCleanVocal: true,
            hasBgmInstrumental: true,
            hasCleanVocal: true,
            displayName: baseTake.displayName,
            usePolishedVocal: true,
            hasPolishedVocal: true,
            polishConfig: warmFolkCfg,
            trimStartMs: 0.0,
            trimEndMs: nil
        )
        let secondaryTake = try SingeePreviewFixtures.makeSyntheticTake(
            in: projectsDir,
            projectId: SingeePreviewFixtures.secondaryProjectID,
            createdAt: SingeePreviewFixtures.secondaryCreatedAt,
            displayName: SingeePreviewFixtures.secondaryDisplayName,
            mode: .systemPassthrough,
            durationSeconds: 1.5,
            alignmentOffsetMs: 4.0
        )
        let rawPolishResult = SingeePreviewFixtures.makeSyntheticPolishResult(for: primaryTake)
        let polishResult = SingeeCore.VocalPolishResult(
            summary: primaryTake,
            detectedKeyRootPitchClass: 9,
            detectedScale: .major,
            detectedKeyConfidence: rawPolishResult.detectedKeyConfidence,
            medianAbsCentsBefore: rawPolishResult.medianAbsCentsBefore,
            medianAbsCentsAfter: rawPolishResult.medianAbsCentsAfter,
            activeVocalRmsDb: rawPolishResult.activeVocalRmsDb,
            bgmRmsDb: rawPolishResult.bgmRmsDb,
            recommendedVocalGainDb: rawPolishResult.recommendedVocalGainDb,
            recommendedBgmGainDb: rawPolishResult.recommendedBgmGainDb,
            usedF0Cache: rawPolishResult.usedF0Cache,
            usedCleanVocalSource: true,
            renderDurationMs: rawPolishResult.renderDurationMs,
            notes: rawPolishResult.notes,
            contour: rawPolishResult.contour
        )

        let builtInMic = AudioDeviceInfo(
            id: 77,
            uid: "preview-mic",
            name: "MacBook Pro Microphone",
            isBluetooth: false,
            isBuiltInSpeaker: false,
            nominalSampleRate: 48_000,
            latencyFrames: 32,
            safetyOffsetFrames: 32,
            streamLatencyFrames: 0
        )
        let builtInSpeaker = AudioDeviceInfo(
            id: 84,
            uid: "preview-speaker",
            name: "MacBook Pro Speakers",
            isBluetooth: false,
            isBuiltInSpeaker: true,
            nominalSampleRate: 48_000,
            latencyFrames: 48,
            safetyOffsetFrames: 32,
            streamLatencyFrames: 0
        )
        let speakerHealth = HardwareHealthSnapshot(
            inputDevice: builtInMic,
            outputDevice: builtInSpeaker,
            isBluetoothOutput: false,
            isBuiltInSpeakerOutput: true,
            isBluetoothInput: false,
            monitoringLockedOff: true,
            estimatedRoundTripMs: 8.5,
            tapToMixMs: 0.0,
            warnings: []
        )

        let screens: [(name: String, title: String, customSizes: [(name: String, size: NSSize)]?, makeScreen: @MainActor () -> (store: SingeeSessionStore, view: AnyView))] = [
            ("record", "Record (Full Shell)", nil, {
                let store = SingeeSessionStore()
                store.markBootstrappedForTesting()
                store.activeTab = .record
                store.inputDevices = [builtInMic]
                store.outputDevices = [builtInSpeaker]
                store.selectedInputID = builtInMic.id
                store.selectedOutputID = builtInSpeaker.id
                store.health = speakerHealth
                store.monitorEnabled = false
                store.projects = [primaryTake, secondaryTake]
                store.selectedProjectID = primaryTake.instanceKey
                store.refreshLocalizedIdleStrings()
                return (store, AnyView(MacMainView(store: store)))
            }),
            ("projects_editor", "Projects & Editor (Full Shell)", [
                ("default", NSSize(width: 1280, height: 1060)),
                ("compact", NSSize(width: 960, height: 1060)),
            ], {
                let store = SingeeSessionStore()
                store.markBootstrappedForTesting()
                store.activeTab = .projects
                store.inputDevices = [builtInMic]
                store.outputDevices = [builtInSpeaker]
                store.selectedInputID = builtInMic.id
                store.selectedOutputID = builtInSpeaker.id
                store.health = speakerHealth
                store.projects = [primaryTake, secondaryTake]
                store.selectedProjectID = primaryTake.instanceKey
                store.playbackDuration = 2.0
                store.mixVocalGainDb = 14.5
                store.mixBgmGainDb = 9.5
                store.mixAlignmentOffsetMs = -67.0
                store.mixOriginalVocalMix = 0.0
                store.mixUseCleanVocal = true
                store.polishConfig = warmFolkCfg
                store.lastPolishResults[primaryTake.instanceKey] = polishResult
                store.refreshLocalizedIdleStrings()
                return (store, AnyView(MacMainView(store: store)))
            }),
            ("projects_editor_expanded", "Projects Editor (All Drawers Expanded)", [
                ("default", NSSize(width: 960, height: 1400)),
                ("compact", NSSize(width: 680, height: 1400)),
            ], {
                let store = SingeeSessionStore()
                store.markBootstrappedForTesting()
                store.activeTab = .projects
                store.projects = [primaryTake, secondaryTake]
                store.selectedProjectID = primaryTake.instanceKey
                store.playbackDuration = 2.0
                store.mixVocalGainDb = 14.5
                store.mixBgmGainDb = 9.5
                store.mixAlignmentOffsetMs = -67.0
                store.mixOriginalVocalMix = 0.0
                store.mixUseCleanVocal = true
                store.polishConfig = warmFolkCfg
                store.lastPolishResults[primaryTake.instanceKey] = polishResult
                store.refreshLocalizedIdleStrings()
                return (
                    store,
                    AnyView(
                        MacEditorDetail(
                            store: store,
                            isScrubbing: .constant(false),
                            scrubDraftTime: .constant(0),
                            showPolishDetails: .constant(true),
                            showVocalDetails: .constant(true),
                            showBgmDetails: .constant(true),
                            wideAlignmentRange: .constant(false),
                            isTrimMode: .constant(false),
                            showVinylExportSheet: .constant(false),
                            onRename: { _ in },
                            onDelete: { _ in }
                        )
                    )
                )
            }),
            ("settings", "Settings", nil, {
                let store = SingeeSessionStore()
                store.markBootstrappedForTesting()
                store.inputDevices = [builtInMic]
                store.outputDevices = [builtInSpeaker]
                store.selectedInputID = builtInMic.id
                store.selectedOutputID = builtInSpeaker.id
                store.health = speakerHealth
                store.refreshLocalizedIdleStrings()
                return (store, AnyView(MacSettingsView(store: store)))
            }),
            ("model_pack_sheet", "Model Pack Sheet", nil, {
                let store = SingeeSessionStore()
                store.markBootstrappedForTesting()
                store.showModelPackSheet = true
                store.refreshLocalizedIdleStrings()
                return (store, AnyView(ModelPackSheet(store: store)))
            }),
            ("note_tuning_sheet", "Note Tuning Sheet", nil, {
                let store = SingeeSessionStore()
                store.markBootstrappedForTesting()
                store.projects = [primaryTake]
                store.selectedProjectID = primaryTake.instanceKey
                store.playbackDuration = 3.5
                store.lastPolishResults[primaryTake.instanceKey] = polishResult
                store.refreshLocalizedIdleStrings()
                return (store, AnyView(NoteTuningSheet(store: store)))
            }),
        ]

        var generatedByScreen: [String: [String]] = [:]
        let initialBounds = NSRect(origin: .zero, size: Self.windowSizes[0].size)

        let window = NSWindow(
            contentRect: initialBounds,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        window.setFrame(initialBounds, display: false)
        defer { window.close() }

        for screen in screens {
            var screenFiles: [String] = []
            let state = MacMatrixState()
            let built = screen.makeScreen()
            let sizesForScreen = screen.customSizes ?? Self.windowSizes

            let hosting = NSHostingView(
                rootView: MacMatrixWrapper(state: state) {
                    built.view
                }
            )
            hosting.frame = initialBounds
            window.contentView = hosting
            window.orderBack(nil)

            for scheme in Self.schemes {
                defaults.set(scheme.appearance.rawValue, forKey: SingeeAppearanceMode.storageKey)
                let nsAppearance = NSAppearance(named: scheme.nsAppearance)
                window.appearance = nsAppearance
                hosting.appearance = nsAppearance
                window.backgroundColor = scheme.value == .dark ? .windowBackgroundColor : .white

                for locale in Self.locales {
                    SingeeLocaleController.shared.setLanguage(locale.language)
                    built.store.refreshLocalizedIdleStrings()

                    for winSize in sizesForScreen {
                        let bounds = NSRect(origin: .zero, size: winSize.size)
                        window.setFrame(bounds, display: false)
                        hosting.frame = bounds
                        state.scheme = scheme.value
                        state.canvasSize = winSize.size
                        state.token &+= 1

                        hosting.needsLayout = true
                        hosting.layoutSubtreeIfNeeded()
                        RunLoop.main.run(until: Date().addingTimeInterval(0.18))
                        hosting.displayIfNeeded()

                        guard let rep = NSBitmapImageRep(
                            bitmapDataPlanes: nil,
                            pixelsWide: Int(winSize.size.width) * Self.renderScale,
                            pixelsHigh: Int(winSize.size.height) * Self.renderScale,
                            bitsPerSample: 8,
                            samplesPerPixel: 4,
                            hasAlpha: true,
                            isPlanar: false,
                            colorSpaceName: .deviceRGB,
                            bytesPerRow: 0,
                            bitsPerPixel: 0
                        ) else {
                            XCTFail("Failed to allocate bitmap rep for macos/\(screen.name)__\(scheme.name)__\(locale.name)__\(winSize.name)")
                            continue
                        }
                        rep.size = winSize.size

                        hosting.cacheDisplay(in: bounds, to: rep)

                        guard let pngData = rep.representation(using: .png, properties: [:]), !pngData.isEmpty else {
                            XCTFail("Failed to encode PNG for macos/\(screen.name)__\(scheme.name)__\(locale.name)__\(winSize.name)")
                            continue
                        }

                        let filename = "\(screen.name)__\(scheme.name)__\(locale.name)__\(winSize.name).png"
                        let outURL = outDir.appendingPathComponent(filename)
                        try pngData.write(to: outURL)
                        screenFiles.append(filename)
                    }
                }
            }

            generatedByScreen[screen.name] = screenFiles
            try Self.writeScreenContactSheet(
                platform: "macOS",
                screenName: screen.name,
                screenTitle: screen.title,
                files: screenFiles,
                in: outDir
            )
        }

        try Self.writeIndexHTML(
            platform: "macOS",
            screens: screens.map { ($0.name, $0.title) },
            skipped: [],
            in: outDir
        )

        let totalCount = generatedByScreen.values.reduce(0) { $0 + $1.count }
        print("SINGEE_SCREENSHOT_MATRIX_MAC_COUNT=\(totalCount)")
        print("SINGEE_SCREENSHOT_MATRIX_MAC_DIR=\(outDir.path(percentEncoded: false))")
        XCTAssertGreaterThan(totalCount, 0)
    }

    private static func writeScreenContactSheet(
        platform: String,
        screenName: String,
        screenTitle: String,
        files: [String],
        in directory: URL
    ) throws {
        var cards = ""
        for filename in files {
            let label = filename.replacingOccurrences(of: ".png", with: "")
                .replacingOccurrences(of: "\(screenName)__", with: "")
                .replacingOccurrences(of: "__", with: " · ")
            cards += """
              <figure class="card">
                <a href="\(filename)"><img src="\(filename)" alt="\(label)" loading="lazy"></a>
                <figcaption>\(label)</figcaption>
              </figure>

            """
        }

        let html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>\(platform) — \(screenTitle)</title>
          <style>
            :root { color-scheme: light dark; font-family: -apple-system, BlinkMacSystemFont, sans-serif; }
            body { margin: 24px; background: Canvas; color: CanvasText; }
            header { display: flex; align-items: baseline; gap: 12px; margin-bottom: 16px; }
            header a { font-size: 14px; }
            .grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(420px, 1fr)); gap: 16px; }
            .card { margin: 0; border: 1px solid rgba(128,128,128,0.3); border-radius: 10px; overflow: hidden; }
            .card img { display: block; width: 100%; height: auto; }
            .card figcaption { padding: 8px 10px; font-size: 12px; font-family: ui-monospace, monospace; }
          </style>
        </head>
        <body>
          <header>
            <a href="index.html">← All \(platform) Screens</a>
            <h1>\(platform): \(screenTitle) (<code>\(screenName)</code>)</h1>
          </header>
          <div class="grid">
        \(cards)  </div>
        </body>
        </html>
        """

        let url = directory.appendingPathComponent("\(screenName).index.html")
        try html.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func writeIndexHTML(
        platform: String,
        screens: [(name: String, title: String)],
        skipped: [(name: String, reason: String)],
        in directory: URL
    ) throws {
        var items = ""
        for screen in screens {
            items += "    <li><a href=\"\(screen.name).index.html\">\(screen.title) (<code>\(screen.name)</code>)</a></li>\n"
        }
        var skippedSection = ""
        if !skipped.isEmpty {
            var skippedItems = ""
            for item in skipped {
                skippedItems += "    <li><code>\(item.name)</code>: \(item.reason)</li>\n"
            }
            skippedSection = """
              <h2>Skipped Screens</h2>
              <ul>
            \(skippedItems)  </ul>
            """
        }

        let html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>Singee \(platform) Screenshot Matrix</title>
          <style>
            :root { color-scheme: light dark; font-family: -apple-system, BlinkMacSystemFont, sans-serif; }
            body { margin: 32px; line-height: 1.5; }
            code { font-family: ui-monospace, monospace; }
          </style>
        </head>
        <body>
          <h1>Singee \(platform) Screenshot Matrix</h1>
          <p>Human-review visual matrix (no pixel assertions): light/dark × zh-Hans/en × default (1280×820) / compact (960×720).</p>
          <h2>Rendered Screens</h2>
          <ul>
        \(items)  </ul>
        \(skippedSection)
        </body>
        </html>
        """

        let url = directory.appendingPathComponent("index.html")
        try html.write(to: url, atomically: true, encoding: .utf8)
    }
}
#endif
