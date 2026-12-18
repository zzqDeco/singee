#!/usr/bin/env swift
// SPDX-License-Identifier: Apache-2.0
// Real macOS Accessibility (AXUIElement) + screenshot regression harness for Singee.app.
// Requires an active logged-in desktop session with Accessibility permission granted.
// Usage:
//   SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift ops/check-macos-ui.swift [app_path] [out_dir]

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

struct CheckResult {
    let name: String
    let passed: Bool
    let detail: String
}

let args = CommandLine.arguments
let rawAppPath = args.count > 1 ? args[1] : ".runtime/DerivedData/Build/Products/Debug/Singee.app"
let appPath = URL(fileURLWithPath: rawAppPath).standardizedFileURL.path
let outDir = args.count > 2 ? args[2] : ".runtime/regression"
let bundleID = "dev.singee.mac"

try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func attr(_ el: AXUIElement, _ key: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(el, key as CFString, &value) == .success ? value : nil
}

func stringAttr(_ el: AXUIElement, _ key: String) -> String {
    if let s = attr(el, key) as? String { return s }
    return ""
}

func frameOf(_ el: AXUIElement) -> CGRect {
    var pos = CGPoint.zero
    var size = CGSize.zero
    if let p = attr(el, kAXPositionAttribute) {
        AXValueGetValue(p as! AXValue, .cgPoint, &pos)
    }
    if let s = attr(el, kAXSizeAttribute) {
        AXValueGetValue(s as! AXValue, .cgSize, &size)
    }
    return CGRect(origin: pos, size: size)
}

func walk(_ el: AXUIElement, _ visit: (AXUIElement) -> Void) {
    visit(el)
    if let kids = attr(el, kAXChildrenAttribute) as? [AXUIElement] {
        for kid in kids {
            walk(kid, visit)
        }
    }
}

func findByIdentifier(_ root: AXUIElement, _ id: String) -> AXUIElement? {
    var found: AXUIElement?
    walk(root) { el in
        if found == nil && stringAttr(el, kAXIdentifierAttribute) == id {
            found = el
        }
    }
    return found
}

func findAllMatching(_ root: AXUIElement, _ predicate: (AXUIElement) -> Bool) -> [AXUIElement] {
    var result: [AXUIElement] = []
    walk(root) { el in
        if predicate(el) { result.append(el) }
    }
    return result
}

func press(_ el: AXUIElement) -> Bool {
    AXUIElementPerformAction(el, kAXPressAction as CFString) == .success
}

func setWindowSize(_ win: AXUIElement, width: CGFloat, height: CGFloat) {
    var sz = CGSize(width: width, height: height)
    if let val = AXValueCreate(.cgSize, &sz) {
        _ = AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, val)
    }
}

func captureWindow(pid: pid_t, to path: String) -> Bool {
    guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
        return false
    }
    for w in list {
        guard (w[kCGWindowOwnerPID as String] as? Int32) == pid,
              (w[kCGWindowLayer as String] as? Int) == 0,
              let bounds = w[kCGWindowBounds as String] as? [String: Any],
              (bounds["Height"] as? Double ?? 0) > 200,
              let wid = w[kCGWindowNumber as String] as? UInt32 else {
            continue
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = ["-l", "\(wid)", "-x", "-o", path]
        try? proc.run()
        proc.waitUntilExit()
        return proc.terminationStatus == 0 && FileManager.default.fileExists(atPath: path)
    }
    return false
}

func runShell(_ executable: String, _ arguments: [String]) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: executable)
    proc.arguments = arguments
    try? proc.run()
    proc.waitUntilExit()
}

func waitForWindow(axApp: AXUIElement, timeoutSec: TimeInterval = 6.0) -> AXUIElement? {
    let deadline = Date().addingTimeInterval(timeoutSec)
    while Date() < deadline {
        if let wins = attr(axApp, kAXWindowsAttribute) as? [AXUIElement], let w = wins.first {
            if frameOf(w).height > 200 {
                return w
            }
        }
        Thread.sleep(forTimeInterval: 0.15)
    }
    return nil
}

// Terminate any prior Singee instance so we start cleanly.
for existing in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
    existing.forceTerminate()
}
Thread.sleep(forTimeInterval: 0.5)

runShell("/usr/bin/open", [appPath])

var runningApp: NSRunningApplication?
let launchDeadline = Date().addingTimeInterval(6.0)
while Date() < launchDeadline {
    runningApp = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    if runningApp != nil { break }
    Thread.sleep(forTimeInterval: 0.15)
}

guard let app = runningApp else {
    fputs("FAIL: Singee.app did not launch.\n", stderr)
    exit(1)
}
app.activate()
let axApp = AXUIElementCreateApplication(app.processIdentifier)

guard let win = waitForWindow(axApp: axApp) else {
    fputs("FAIL: No Singee main window appeared (ensure Accessibility permission is granted).\n", stderr)
    app.terminate()
    exit(1)
}
Thread.sleep(forTimeInterval: 0.6)

var results: [CheckResult] = []
func record(_ name: String, _ ok: Bool, _ detail: String) {
    results.append(CheckResult(name: name, passed: ok, detail: detail))
    print(String(format: "[%@] %-38@ %@", ok ? "PASS" : "FAIL", name as NSString, detail as NSString))
}

let wf = frameOf(win)
record("default-window-size", wf.width >= 960 && wf.height >= 720, "\(Int(wf.width))x\(Int(wf.height))")

// 1. Record tab checks
let title0 = stringAttr(win, kAXTitleAttribute)
record("initial-tab-record", title0 == "录音" || title0 == "Singee", "title=\(title0)")

let allTexts = findAllMatching(win) { stringAttr($0, kAXRoleAttribute) == "AXStaticText" }
    .map { stringAttr($0, kAXValueAttribute) }
let hasRawEnglishWarning = allTexts.contains {
    $0.contains("Bluetooth output adds") || $0.contains("Live monitoring is disabled") || $0.contains("triggers low-quality")
}
record("no-duplicate-english-warnings", !hasRawEnglishWarning, hasRawEnglishWarning ? "found raw English warning" : "clean Chinese only")

let recordBtn = findByIdentifier(win, "btn-record-toggle")
let waveformEl = findByIdentifier(win, "waveform-dual")
if let rb = recordBtn, let we = waveformEl {
    let rbf = frameOf(rb)
    let wef = frameOf(we)
    let waveformVisible = wef.height >= 80 && wef.maxY <= rbf.minY + 4 && wef.maxY <= wf.maxY
    record(
        "waveform-fits-above-transport",
        waveformVisible,
        "wave=\(Int(wef.minY))..\(Int(wef.maxY)) (h=\(Int(wef.height))) transportMinY=\(Int(rbf.minY)) winMaxY=\(Int(wf.maxY))"
    )
} else {
    record("waveform-fits-above-transport", false, "recordBtn=\(recordBtn != nil) waveform=\(waveformEl != nil)")
}

// Check Bluetooth auto-disable monitoring if Bluetooth badge is shown.
let btActive = allTexts.contains { $0.contains("蓝牙高延迟") }
if let monToggle = findByIdentifier(win, "toggle-monitor") {
    let val = (attr(monToggle, kAXValueAttribute) as? NSNumber)?.intValue ?? -1
    if btActive {
        record("bluetooth-monitor-default-off", val == 0, "toggleValue=\(val)")
    } else {
        record("monitor-toggle-present", val == 0 || val == 1, "toggleValue=\(val) (non-BT)")
    }
} else {
    record("monitor-toggle-present", false, "toggle-monitor not found")
}

// Capture Record tab screenshot.
let recShot = "\(outDir)/record.png"
record("capture-record-screenshot", captureWindow(pid: app.processIdentifier, to: recShot), recShot)

// 2. Switch to Projects tab via sidebar button.
if let projTab = findByIdentifier(win, "sidebar-tab-projects") {
    let pressed = press(projTab)
    Thread.sleep(forTimeInterval: 0.6)
    let newTitle = stringAttr(win, kAXTitleAttribute)
    let playBtn = findByIdentifier(win, "btn-play-toggle")
    let projRows = findAllMatching(win) { stringAttr($0, kAXIdentifierAttribute).hasPrefix("project-row-") }
    record(
        "switch-to-projects-tab",
        pressed && (newTitle == "作品与导出" || playBtn != nil || !projRows.isEmpty),
        "pressed=\(pressed) title=\(newTitle) rows=\(projRows.count)"
    )

    if projRows.count >= 2 {
        let label0 = findByIdentifier(win, "label-alignment-ms").map { stringAttr($0, kAXValueAttribute) } ?? ""
        let p2 = press(projRows[1])
        Thread.sleep(forTimeInterval: 0.45)
        let label1 = findByIdentifier(win, "label-alignment-ms").map { stringAttr($0, kAXValueAttribute) } ?? ""
        let row2Shot = "\(outDir)/projects_row2.png"
        _ = captureWindow(pid: app.processIdentifier, to: row2Shot)
        let refreshedRows = findAllMatching(win) { stringAttr($0, kAXIdentifierAttribute).hasPrefix("project-row-") }
        let p1 = refreshedRows.isEmpty ? false : press(refreshedRows[0])
        Thread.sleep(forTimeInterval: 0.45)
        record("select-multiple-project-rows", p1 && p2, "rows=\(projRows.count) offset0=\(label0) offset1=\(label1)")
    }

    if let seek = findByIdentifier(win, "slider-seek"),
       let alignSlider = findByIdentifier(win, "slider-alignment"),
       let alignLabel = findByIdentifier(win, "label-alignment-ms"),
       let plus10 = findByIdentifier(win, "btn-align-plus-10"),
       let minus10 = findByIdentifier(win, "btn-align-minus-10")
    {
        record("projects-controls-present", frameOf(seek).width > 80 && frameOf(alignSlider).width > 80, "seekW=\(Int(frameOf(seek).width)) alignW=\(Int(frameOf(alignSlider).width))")
        let before = stringAttr(alignLabel, kAXValueAttribute)
        _ = press(plus10)
        Thread.sleep(forTimeInterval: 0.2)
        let after = stringAttr(alignLabel, kAXValueAttribute)
        _ = press(minus10)
        Thread.sleep(forTimeInterval: 0.2)
        let restored = stringAttr(alignLabel, kAXValueAttribute)
        record("alignment-stepper-updates", before != after && before == restored, "before=\(before) after=\(after) restored=\(restored)")
    } else if !projRows.isEmpty {
        record("projects-controls-present", false, "missing seek/alignment controls")
    }

    let projShot = "\(outDir)/projects.png"
    record("capture-projects-screenshot", captureWindow(pid: app.processIdentifier, to: projShot), projShot)

    if !projRows.isEmpty {
        let extractBtn = findByIdentifier(win, "btn-extract-vocal")
        let separateBtn = findByIdentifier(win, "btn-separate-bgm")
        let origMixSlider = findByIdentifier(win, "slider-orig-vocal-mix")
        record(
            "ai-processing-controls-present",
            extractBtn != nil && (separateBtn != nil || origMixSlider != nil),
            "extract=\(extractBtn != nil) separate=\(separateBtn != nil) slider=\(origMixSlider != nil)"
        )

        if let modelPackBtn = findByIdentifier(win, "btn-model-pack") {
            let opened = press(modelPackBtn)
            Thread.sleep(forTimeInterval: 0.4)
            var closeBtn: AXUIElement?
            if let sheets = attr(win, "AXSheets") as? [AXUIElement] {
                for sheet in sheets where closeBtn == nil {
                    closeBtn = findByIdentifier(sheet, "btn-close-model-sheet")
                }
            }
            if closeBtn == nil {
                closeBtn = findByIdentifier(win, "btn-close-model-sheet")
            }
            if closeBtn == nil, let wins = attr(axApp, kAXWindowsAttribute) as? [AXUIElement] {
                for candidate in wins where closeBtn == nil {
                    closeBtn = findByIdentifier(candidate, "btn-close-model-sheet")
                }
            }
            if closeBtn == nil {
                closeBtn = findByIdentifier(axApp, "btn-close-model-sheet")
            }
            let sheetShot = "\(outDir)/model_sheet.png"
            var captured = false
            var closed = false
            if let cb = closeBtn {
                captured = captureWindow(pid: app.processIdentifier, to: sheetShot)
                closed = press(cb)
                Thread.sleep(forTimeInterval: 0.3)
            }
            record(
                "model-pack-sheet-opens-and-closes",
                opened && closeBtn != nil && closed,
                "opened=\(opened) foundClose=\(closeBtn != nil) closed=\(closed) shot=\(captured ? sheetShot : "none")"
            )
        } else {
            record("model-pack-sheet-opens-and-closes", false, "btn-model-pack not found")
        }
    }
} else {
    record("switch-to-projects-tab", false, "sidebar-tab-projects not found")
}

// 3. Switch back to Record tab.
if let recTab = findByIdentifier(win, "sidebar-tab-record") {
    let pressed = press(recTab)
    Thread.sleep(forTimeInterval: 0.5)
    let backTitle = stringAttr(win, kAXTitleAttribute)
    record("switch-back-to-record-tab", pressed && backTitle == "录音", "pressed=\(pressed) title=\(backTitle)")
} else {
    record("switch-back-to-record-tab", false, "sidebar-tab-record not found")
}

// 4. Resize down to 960x720 and confirm waveform remains visible above transport bar.
setWindowSize(win, width: 960, height: 720)
Thread.sleep(forTimeInterval: 0.5)
let minWf = frameOf(win)
if let rb = findByIdentifier(win, "btn-record-toggle"), let we = findByIdentifier(win, "waveform-dual") {
    let rbf = frameOf(rb)
    let wef = frameOf(we)
    record(
        "waveform-fits-at-960x720",
        wef.maxY <= rbf.minY + 4 && wef.maxY <= minWf.maxY,
        "win=\(Int(minWf.width))x\(Int(minWf.height)) waveMaxY=\(Int(wef.maxY)) transportMinY=\(Int(rbf.minY))"
    )
}
setWindowSize(win, width: 1080, height: 780)
Thread.sleep(forTimeInterval: 0.3)

// 5. Close window and verify `open` re-opens a single main window cleanly (whether app stayed alive or auto-terminated).
if let closeBtn = attr(win, kAXCloseButtonAttribute) {
    _ = press(closeBtn as! AXUIElement)
    Thread.sleep(forTimeInterval: 0.6)
    runShell("/usr/bin/open", ["-a", appPath])
    var reopened = false
    var appCount = 0
    var winCount = 0
    let reopenDeadline = Date().addingTimeInterval(5.0)
    while Date() < reopenDeadline {
        let currentApps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        appCount = currentApps.count
        var totalWins = 0
        for candidate in currentApps {
            let candidateAx = AXUIElementCreateApplication(candidate.processIdentifier)
            if let wins = attr(candidateAx, kAXWindowsAttribute) as? [AXUIElement] {
                totalWins += wins.filter { frameOf($0).height > 200 }.count
            }
        }
        winCount = totalWins
        if appCount == 1 && winCount == 1 {
            reopened = true
            break
        }
        Thread.sleep(forTimeInterval: 0.15)
    }
    record("reopen-single-window-after-close", reopened, "reopened=\(reopened) apps=\(appCount) wins=\(winCount)")
}

for remaining in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
    remaining.terminate()
}
Thread.sleep(forTimeInterval: 0.4)
for remaining in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
    if !remaining.isTerminated { remaining.forceTerminate() }
}

let failures = results.filter { !$0.passed }.count
print("UI Regression Summary: \(results.count - failures)/\(results.count) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
