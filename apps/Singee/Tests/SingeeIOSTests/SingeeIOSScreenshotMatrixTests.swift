// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import Observation
import SingeeApple
import SingeeCore
import SwiftUI
import UIKit
import XCTest
@testable import Singee

@MainActor
@Observable
private final class IOSMatrixState {
    var scheme: ColorScheme = .light
    var dynamicType: DynamicTypeSize = .large
    var token: Int = 0
}

private struct IOSMatrixWrapper<Content: View>: View {
    let state: IOSMatrixState
    @State private var localeController = SingeeLocaleController.shared
    let content: () -> Content

    var body: some View {
        content()
            .environment(\.colorScheme, state.scheme)
            .environment(\.locale, localeController.activeLocale)
            .environment(\.dynamicTypeSize, state.dynamicType)
            .environment(\.horizontalSizeClass, .compact)
            .preferredColorScheme(state.scheme)
            .id("\(state.token)-\(localeController.revision)")
    }
}

/// Human-review screenshot matrix for iOS (decision D15).
///
/// Renders core screens across `{light, dark} × {zh-Hans, en} × {default, .accessibility3}`
/// at 402×874 pt @3x (1206×2622 px) with NO pixel assertions.
/// Uses `UIWindow` + `UIHostingController` (`drawHierarchy`) instead of `ImageRenderer`
/// because SwiftUI `ImageRenderer` cannot render UIKit-backed `NavigationStack`, `List`,
/// `Picker`, or `UIViewRepresentable` views cleanly.
/// Gated behind `SINGEE_SCREENSHOTS=1`.
@MainActor
final class SingeeIOSScreenshotMatrixTests: XCTestCase {
    private static let canvasSize = CGSize(width: 402, height: 874)
    private static let renderScale: CGFloat = 3.0

    private static let schemes: [(name: String, value: ColorScheme, appearance: SingeeAppearanceMode, uiStyle: UIUserInterfaceStyle)] = [
        ("light", .light, .light, .light),
        ("dark", .dark, .dark, .dark),
    ]
    private static let locales: [(name: String, language: SingeeAppLanguage)] = [
        ("zh-Hans", .zhHans),
        ("en", .en),
    ]
    private static let dynamicTypes: [(name: String, value: DynamicTypeSize)] = [
        ("default", .large),
        ("ax3", .accessibility3),
    ]

    private func requireScreenshotMode() throws {
        guard ProcessInfo.processInfo.environment["SINGEE_SCREENSHOTS"] == "1" else {
            throw XCTSkip("Set SINGEE_SCREENSHOTS=1 to generate the iOS screenshot matrix.")
        }
    }

    private func outputDirectory() throws -> URL {
        let envDir = ProcessInfo.processInfo.environment["SINGEE_SCREENSHOT_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let root: URL
        if let envDir, !envDir.isEmpty {
            root = URL(fileURLWithPath: envDir, isDirectory: true)
        } else {
            // apps/Singee/Tests/SingeeIOSTests/SingeeIOSScreenshotMatrixTests.swift -> repo root
            let repoRoot = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            root = repoRoot.appendingPathComponent(".runtime/screenshots", isDirectory: true)
        }
        let platformDir = root.appendingPathComponent("ios", isDirectory: true)
        try FileManager.default.createDirectory(at: platformDir, withIntermediateDirectories: true)
        return platformDir
    }

    func testGenerateIOSScreenshotMatrix() throws {
        try requireScreenshotMode()
        let outDir = try outputDirectory()
        let fm = FileManager.default

        let workDir = fm.temporaryDirectory.appendingPathComponent(
            "singee-ios-matrix-\(UUID().uuidString)",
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

        let primaryTake = try SingeePreviewFixtures.makeSyntheticTake(
            in: projectsDir,
            projectId: SingeePreviewFixtures.primaryProjectID,
            createdAt: SingeePreviewFixtures.primaryCreatedAt,
            displayName: SingeePreviewFixtures.primaryDisplayName,
            mode: .replaykitBroadcast,
            durationSeconds: 2.0,
            alignmentOffsetMs: -18.0
        )
        let secondaryTake = try SingeePreviewFixtures.makeSyntheticTake(
            in: projectsDir,
            projectId: SingeePreviewFixtures.secondaryProjectID,
            createdAt: SingeePreviewFixtures.secondaryCreatedAt,
            displayName: SingeePreviewFixtures.secondaryDisplayName,
            mode: .filePlayback,
            durationSeconds: 1.5,
            alignmentOffsetMs: 6.0
        )
        let polishResult = SingeePreviewFixtures.makeSyntheticPolishResult(for: primaryTake)

        let screens: [(name: String, title: String, makeScreen: @MainActor () -> (store: IOSSessionStore, view: AnyView))] = [
            ("record", "Record Tab", {
                let store = IOSSessionStore()
                store.projects = [primaryTake, secondaryTake]
                store.selectedProjectID = primaryTake.projectId
                store.refreshLocalizedIdleStrings()
                return (store, AnyView(IOSRecordView(store: store)))
            }),
            ("projects_empty", "Projects List (Empty)", {
                let store = IOSSessionStore()
                store.projects = []
                store.selectedProjectID = nil
                store.projectEditorPath = []
                store.refreshLocalizedIdleStrings()
                return (store, AnyView(IOSProjectsView(store: store)))
            }),
            ("projects_list", "Projects List (Fixtures)", {
                let store = IOSSessionStore()
                store.projects = [primaryTake, secondaryTake]
                store.selectedProjectID = primaryTake.projectId
                store.projectEditorPath = []
                store.playbackDuration = 2.0
                store.mixAlignmentOffsetMs = -18.0
                store.refreshLocalizedIdleStrings()
                return (store, AnyView(IOSProjectsView(store: store)))
            }),
            ("project_editor", "Project Editor", {
                let store = IOSSessionStore()
                store.projects = [primaryTake, secondaryTake]
                store.selectedProjectID = primaryTake.projectId
                store.projectEditorPath = [primaryTake.projectId]
                store.playbackDuration = 2.0
                store.mixAlignmentOffsetMs = -18.0
                store.lastPolishResults[primaryTake.projectId] = polishResult
                store.refreshLocalizedIdleStrings()
                return (store, AnyView(IOSProjectsView(store: store)))
            }),
            ("settings", "Settings", {
                let store = IOSSessionStore()
                store.refreshLocalizedIdleStrings()
                return (store, AnyView(IOSSettingsView(store: store)))
            }),
            ("export_sheet", "Export Sheet", {
                let store = IOSSessionStore()
                store.projects = [primaryTake, secondaryTake]
                store.selectedProjectID = primaryTake.projectId
                store.playbackDuration = 2.0
                store.mixAlignmentOffsetMs = -18.0
                store.refreshLocalizedIdleStrings()
                return (store, AnyView(IOSExportShareSheet(store: store)))
            }),
            ("model_pack_sheet", "Model Pack Sheet", {
                let store = IOSSessionStore()
                store.refreshLocalizedIdleStrings()
                return (store, AnyView(IOSModelPackSheet(store: store)))
            }),
            ("note_tuning_sheet", "Note Tuning Sheet", {
                let store = IOSSessionStore()
                store.projects = [primaryTake]
                store.selectedProjectID = primaryTake.projectId
                store.playbackDuration = 3.5
                store.lastPolishResults[primaryTake.projectId] = polishResult
                store.refreshLocalizedIdleStrings()
                return (store, AnyView(IOSNoteTuningSheet(store: store)))
            }),
        ]

        let viewport = CGRect(origin: .zero, size: Self.canvasSize)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first
        {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: viewport)
        }
        window.frame = viewport
        window.backgroundColor = .systemBackground

        let format = UIGraphicsImageRendererFormat()
        format.scale = Self.renderScale
        format.opaque = true

        var generatedByScreen: [String: [String]] = [:]

        for screen in screens {
            var screenFiles: [String] = []
            let state = IOSMatrixState()
            let built = screen.makeScreen()

            let host = UIHostingController(
                rootView: IOSMatrixWrapper(state: state) {
                    built.view
                }
            )
            host.view.frame = viewport
            window.rootViewController = host
            window.makeKeyAndVisible()

            for scheme in Self.schemes {
                defaults.set(scheme.appearance.rawValue, forKey: SingeeAppearanceMode.storageKey)
                window.overrideUserInterfaceStyle = scheme.uiStyle

                for locale in Self.locales {
                    SingeeLocaleController.shared.setLanguage(locale.language)
                    built.store.refreshLocalizedIdleStrings()

                    for dt in Self.dynamicTypes {
                        host.traitOverrides.preferredContentSizeCategory =
                            (dt.value == .accessibility3 ? .accessibilityExtraExtraExtraLarge : .large)
                        state.scheme = scheme.value
                        state.dynamicType = dt.value
                        state.token &+= 1

                        host.view.setNeedsLayout()
                        host.view.layoutIfNeeded()
                        RunLoop.main.run(until: Date().addingTimeInterval(0.22))

                        let renderer = UIGraphicsImageRenderer(bounds: viewport, format: format)
                        let image = renderer.image { _ in
                            window.drawHierarchy(in: viewport, afterScreenUpdates: true)
                        }
                        guard let pngData = image.pngData(), !pngData.isEmpty else {
                            XCTFail("Failed to encode PNG for ios/\(screen.name)__\(scheme.name)__\(locale.name)__\(dt.name)")
                            continue
                        }

                        let filename = "\(screen.name)__\(scheme.name)__\(locale.name)__\(dt.name).png"
                        let outURL = outDir.appendingPathComponent(filename)
                        try pngData.write(to: outURL)
                        screenFiles.append(filename)
                    }
                }
            }

            generatedByScreen[screen.name] = screenFiles
            try Self.writeScreenContactSheet(
                platform: "iOS",
                screenName: screen.name,
                screenTitle: screen.title,
                files: screenFiles,
                in: outDir
            )
        }

        try Self.writeIndexHTML(
            platform: "iOS",
            screens: screens.map { ($0.name, $0.title) },
            skipped: [],
            in: outDir
        )

        let totalCount = generatedByScreen.values.reduce(0) { $0 + $1.count }
        print("SINGEE_SCREENSHOT_MATRIX_IOS_COUNT=\(totalCount)")
        print("SINGEE_SCREENSHOT_MATRIX_IOS_DIR=\(outDir.path(percentEncoded: false))")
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
            .grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(260px, 1fr)); gap: 16px; }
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
          <p>Human-review visual matrix (no pixel assertions): light/dark × zh-Hans/en × default/.accessibility3.</p>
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
