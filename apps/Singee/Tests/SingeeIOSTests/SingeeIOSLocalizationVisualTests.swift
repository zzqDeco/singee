// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI
import UIKit
import XCTest
@testable import Singee

/// Wrapper view observing `SingeeLocaleController.shared` so changing language at runtime
/// updates both `L10n` lookups and SwiftUI's `\.locale` environment on the same mounted host.
private struct LiveIOSLocaleWrapper<Content: View>: View {
    @State private var localeController = SingeeLocaleController.shared
    let content: () -> Content

    var body: some View {
        content()
            .environment(\.locale, localeController.activeLocale)
            .environment(\.horizontalSizeClass, .compact)
            .preferredColorScheme(.light)
            .id(localeController.revision)
    }
}

@MainActor
final class SingeeIOSLocalizationVisualTests: XCTestCase {
    private let rawKeyRegex = try! NSRegularExpression(
        pattern: #"^(mac|ios|common|shared|audio|models|root|action|editor|record|settings|stage|feedback|track|preset)\.[A-Za-z0-9_.]+$"#
    )

    func testIOSBundleDeclaresAudioAndScreenCaptureBackgroundModes() throws {
        let modes = try XCTUnwrap(
            Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String],
            "SingeeIOS Info.plist must declare UIBackgroundModes"
        )
        XCTAssertTrue(modes.contains("audio"), "Missing 'audio' in UIBackgroundModes: \(modes)")
        XCTAssertTrue(
            modes.contains("screen-capture"),
            "Missing 'screen-capture' in UIBackgroundModes (required for iOS 27 SCStream in background): \(modes)"
        )
    }

    func testAllSixLanguagesRenderCleanlyAcrossIOSScreensWithoutRestart() throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent(
            "singee-ios-i18n-work-\(UUID().uuidString)",
            isDirectory: true
        )
        let projectsDir = workDir.appendingPathComponent("Projects", isDirectory: true)
        let shotDir = fm.temporaryDirectory.appendingPathComponent(
            "singee-ios-i18n-shots",
            isDirectory: true
        )
        try fm.createDirectory(at: projectsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: shotDir, withIntermediateDirectories: true)

        defer {
            SingeeLocaleController.shared.setLanguage(.system)
            try? fm.removeItem(at: workDir)
        }

        // Create a real synthetic 1-second split-track take so the full iOS Project Studio renders.
        let recorder = try SingeeCore.TakeRecorder.start(
            parentDir: projectsDir.path(percentEncoded: false),
            projectId: "take-20261224-202159",
            createdAt: "2026-12-24T12:21:59Z",
            mode: .replaykitBroadcast,
            hasBgm: true
        )
        try recorder.appendVocalPcm(samples: [Float](repeating: 0.12, count: 48_000))
        try recorder.appendBgmPcm(interleavedStereo: [Float](repeating: 0.10, count: 96_000))
        let project = try recorder.finish(alignmentOffsetMs: -24.0)

        let store = IOSSessionStore()
        store.projects = [project]
        store.selectedProjectID = project.projectId
        store.playbackDuration = 1.0
        store.mixAlignmentOffsetMs = -24.0

        let viewport = CGRect(x: 0, y: 0, width: 393, height: 980)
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

        let languages: [SingeeAppLanguage] = [.zhHans, .zhHant, .en, .ja, .ko, .fr, .de]

        let screens: [(name: String, makeView: @MainActor () -> AnyView)] = [
            ("record", {
                AnyView(IOSRecordView(store: store))
            }),
            ("editor", {
                store.projectEditorPath = [project.projectId]
                return AnyView(IOSProjectsView(store: store))
            }),
            ("settings", {
                AnyView(IOSSettingsView(store: store))
            }),
            ("offline_ai", {
                AnyView(NavigationStack { IOSOfflineModelsView(store: store) })
            }),
        ]

        print("IOS_VISUAL_SCREENSHOTS_DIR=\(shotDir.path)")

        for screen in screens {
            // Mount ONE UIHostingController per screen and switch all 6 languages LIVE without restart.
            let host = UIHostingController(
                rootView: LiveIOSLocaleWrapper {
                    screen.makeView()
                }
            )
            host.view.frame = viewport
            window.rootViewController = host
            window.makeKeyAndVisible()

            for lang in languages {
                SingeeLocaleController.shared.setLanguage(lang)
                store.refreshLocalizedIdleStrings()
                XCTAssertEqual(SingeeL10n.resolvedLanguageCode, lang.rawValue)

                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.22))

                let renderer = UIGraphicsImageRenderer(bounds: viewport)
                let image = renderer.image { _ in
                    window.drawHierarchy(in: viewport, afterScreenUpdates: true)
                }
                let pngData = try XCTUnwrap(image.pngData())
                XCTAssertGreaterThan(
                    pngData.count,
                    8_000,
                    "Rendered PNG suspiciously small for ios_\(lang.rawValue)_\(screen.name)"
                )

                let outURL = shotDir.appendingPathComponent("ios_\(lang.rawValue)_\(screen.name).png")
                try pngData.write(to: outURL)

                let attachment = XCTAttachment(
                    uniformTypeIdentifier: "public.png",
                    name: "ios_\(lang.rawValue)_\(screen.name).png",
                    payload: pngData,
                    userInfo: nil
                )
                attachment.lifetime = .keepAlways
                add(attachment)

                let rawKeys = findRawKeys(in: window)
                XCTAssertTrue(
                    rawKeys.isEmpty,
                    "Found raw i18n keys in ios_\(lang.rawValue)_\(screen.name): \(rawKeys)"
                )
            }
        }
    }

    private func findRawKeys(in view: UIView) -> [String] {
        var found: [String] = []
        collectRawKeys(in: view, into: &found)
        return found
    }

    private func collectRawKeys(in view: UIView, into found: inout [String]) {
        var candidates: [String] = []
        if let label = view as? UILabel, let text = label.text {
            candidates.append(text)
        }
        if let button = view as? UIButton, let title = button.currentTitle {
            candidates.append(title)
        }
        if let a11yLabel = view.accessibilityLabel {
            candidates.append(a11yLabel)
        }
        if let a11yValue = view.accessibilityValue {
            candidates.append(a11yValue)
        }
        for raw in candidates {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if rawKeyRegex.firstMatch(in: trimmed, range: range) != nil {
                found.append(trimmed)
            }
        }
        for subview in view.subviews {
            collectRawKeys(in: subview, into: &found)
        }
    }
}
#endif
