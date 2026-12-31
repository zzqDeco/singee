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

// MARK: - Isolated Process Ownership Controller (SG-010)

protocol UIRegressionProcessHandle {
    var processIdentifier: pid_t { get }
    var isTerminated: Bool { get }
    @discardableResult func terminate() -> Bool
    @discardableResult func forceTerminate() -> Bool
}

extension NSRunningApplication: UIRegressionProcessHandle {}

struct UIRegressionProcessController {
    let preExistingPIDs: Set<pid_t>
    private(set) var ownedPIDs: Set<pid_t> = []

    init(runningProcesses: [any UIRegressionProcessHandle]) {
        self.preExistingPIDs = Set(runningProcesses.map(\.processIdentifier))
    }

    var hasPreExistingInstances: Bool {
        !preExistingPIDs.isEmpty
    }

    mutating func registerOwned(pid: pid_t) {
        guard !preExistingPIDs.contains(pid), pid > 0 else { return }
        ownedPIDs.insert(pid)
    }

    mutating func adoptNewlySpawned(from runningProcesses: [any UIRegressionProcessHandle]) {
        for proc in runningProcesses where !preExistingPIDs.contains(proc.processIdentifier) {
            ownedPIDs.insert(proc.processIdentifier)
        }
    }

    func cleanupOwned(
        runningProcesses: () -> [any UIRegressionProcessHandle],
        graceWait: () -> Void
    ) {
        guard !ownedPIDs.isEmpty else { return }
        let targets = runningProcesses().filter {
            ownedPIDs.contains($0.processIdentifier) && !preExistingPIDs.contains($0.processIdentifier)
        }
        for proc in targets {
            _ = proc.terminate()
        }
        guard !targets.isEmpty else { return }
        graceWait()
        for proc in runningProcesses() where
            ownedPIDs.contains(proc.processIdentifier)
            && !preExistingPIDs.contains(proc.processIdentifier)
            && !proc.isTerminated
        {
            _ = proc.forceTerminate()
        }
    }
}

final class MockProcessHandle: UIRegressionProcessHandle {
    let processIdentifier: pid_t
    var isTerminated: Bool = false
    var terminateCalls: Int = 0
    var forceTerminateCalls: Int = 0
    let resistGracefulTerminate: Bool

    init(pid: pid_t, resistGracefulTerminate: Bool = false) {
        self.processIdentifier = pid
        self.resistGracefulTerminate = resistGracefulTerminate
    }

    func terminate() -> Bool {
        terminateCalls += 1
        if !resistGracefulTerminate {
            isTerminated = true
        }
        return true
    }

    func forceTerminate() -> Bool {
        forceTerminateCalls += 1
        isTerminated = true
        return true
    }
}

func runProcessIsolationSelfTest() -> Int32 {
    // 1. Pre-existing user Singee instance must prevent launch and NEVER receive terminate/forceTerminate.
    let existing = MockProcessHandle(pid: 1001)
    let c1 = UIRegressionProcessController(runningProcesses: [existing])
    guard c1.hasPreExistingInstances else {
        fputs("SELF-TEST FAIL: expected preExistingInstances == true\n", stderr)
        return 1
    }
    c1.cleanupOwned(runningProcesses: { [existing] }, graceWait: {})
    guard existing.terminateCalls == 0 && existing.forceTerminateCalls == 0 && !existing.isTerminated else {
        fputs("SELF-TEST FAIL: pre-existing process was touched!\n", stderr)
        return 1
    }

    // 2. Clean launch + reopen spawns new PID; cleanup terminates ONLY owned + reopened PIDs.
    var c2 = UIRegressionProcessController(runningProcesses: [])
    let launched = MockProcessHandle(pid: 2001)
    c2.registerOwned(pid: launched.processIdentifier)
    let reopened = MockProcessHandle(pid: 2002, resistGracefulTerminate: true)
    c2.adoptNewlySpawned(from: [launched, reopened])
    c2.cleanupOwned(runningProcesses: { [launched, reopened] }, graceWait: {})
    guard launched.terminateCalls == 1 && launched.forceTerminateCalls == 0 && launched.isTerminated else {
        fputs("SELF-TEST FAIL: launched process cleanup mismatch\n", stderr)
        return 1
    }
    guard reopened.terminateCalls == 1 && reopened.forceTerminateCalls == 1 && reopened.isTerminated else {
        fputs("SELF-TEST FAIL: reopened stubborn process cleanup mismatch\n", stderr)
        return 1
    }

    // 3. Mid-test failure: even if an unowned process exists, cleanup kills ONLY owned PID.
    let bystander = MockProcessHandle(pid: 3001)
    var c3 = UIRegressionProcessController(runningProcesses: [bystander])
    let owned = MockProcessHandle(pid: 3002)
    c3.registerOwned(pid: owned.processIdentifier)
    c3.registerOwned(pid: bystander.processIdentifier) // must be ignored!
    c3.cleanupOwned(runningProcesses: { [bystander, owned] }, graceWait: {})
    guard bystander.terminateCalls == 0 && bystander.forceTerminateCalls == 0 && !bystander.isTerminated else {
        fputs("SELF-TEST FAIL: bystander process was terminated!\n", stderr)
        return 1
    }
    guard owned.terminateCalls == 1 && owned.isTerminated else {
        fputs("SELF-TEST FAIL: owned process not terminated on failure cleanup\n", stderr)
        return 1
    }

    print("check-macos-ui process isolation self-test: PASS")
    return 0
}

if args.contains("--self-test") {
    exit(runProcessIsolationSelfTest())
}

let defaultReleasePath = ".runtime/DerivedData/Build/Products/Release/Singee.app"
let defaultDebugPath = ".runtime/DerivedData/Build/Products/Debug/Singee.app"
let rawAppPath = args.count > 1
    ? args[1]
    : (FileManager.default.fileExists(atPath: defaultReleasePath) ? defaultReleasePath : defaultDebugPath)
let appPath = URL(fileURLWithPath: rawAppPath).standardizedFileURL.path
let outDir = args.count > 2 ? args[2] : ".runtime/regression"
let bundleID = Bundle(path: appPath)?.bundleIdentifier ?? "dev.singee.app"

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

func boolAttr(_ el: AXUIElement, _ key: String) -> Bool? {
    (attr(el, key) as? NSNumber)?.boolValue
}

func doubleAttr(_ el: AXUIElement, _ key: String) -> Double? {
    (attr(el, key) as? NSNumber)?.doubleValue
}

func allStaticTexts(_ root: AXUIElement) -> [String] {
    findAllMatching(root) { stringAttr($0, kAXRoleAttribute) == "AXStaticText" }
        .map { stringAttr($0, kAXValueAttribute) }
}

func clickPoint(_ pt: CGPoint) -> Bool {
    guard let src = CGEventSource(stateID: .hidSystemState),
          let move = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left),
          let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left),
          let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)
    else {
        return false
    }
    move.post(tap: .cghidEventTap)
    Thread.sleep(forTimeInterval: 0.05)
    down.post(tap: .cghidEventTap)
    Thread.sleep(forTimeInterval: 0.05)
    up.post(tap: .cghidEventTap)
    return true
}

func parseClockSeconds(_ mmss: String) -> Int? {
    let trimmed = mmss.trimmingCharacters(in: .whitespacesAndNewlines)
    let parts = trimmed.split(separator: ":")
    guard parts.count == 2, let m = Int(parts[0]), let s = Int(parts[1]) else { return nil }
    return m * 60 + s
}

func parseTotalDurationSeconds(_ label: String) -> Int? {
    let parts = label.split(separator: "/")
    guard parts.count == 2 else { return nil }
    return parseClockSeconds(String(parts[1]))
}

func findInSheetsOrModals(_ win: AXUIElement, _ axApp: AXUIElement, _ predicate: (AXUIElement) -> Bool) -> AXUIElement? {
    if let sheets = attr(win, "AXSheets") as? [AXUIElement] {
        for sheet in sheets {
            if let hit = findAllMatching(sheet, predicate).first { return hit }
        }
    }
    if let wins = attr(axApp, kAXWindowsAttribute) as? [AXUIElement] {
        for candidate in wins where !CFEqual(candidate, win) {
            if let hit = findAllMatching(candidate, predicate).first { return hit }
        }
    }
    if let hit = findAllMatching(win, { stringAttr($0, kAXRoleAttribute) == "AXSheet" }).first {
        if let inner = findAllMatching(hit, predicate).first { return inner }
    }
    return nil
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

let candidateBundleIDs = Set([bundleID, "dev.singee.app", "dev.singee.mac"])

func runningSingeeApps() -> [NSRunningApplication] {
    var seen = Set<pid_t>()
    var list: [NSRunningApplication] = []
    for bid in candidateBundleIDs {
        for proc in NSRunningApplication.runningApplications(withBundleIdentifier: bid) {
            if seen.insert(proc.processIdentifier).inserted {
                list.append(proc)
            }
        }
    }
    return list
}

// Never terminate pre-existing user Singee instances (SG-010).
var processController = UIRegressionProcessController(runningProcesses: runningSingeeApps())
if processController.hasPreExistingInstances {
    let pids = processController.preExistingPIDs.sorted().map(String.init).joined(separator: ",")
    fputs("SKIP: existing Singee instance(s) already running (pids=\(pids)); refusing to terminate active user session.\n", stderr)
    exit(2)
}

// Isolate projects directory so regression runs never touch user recordings.
let isolatedProjectsDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("singee-ui-regression-\(UUID().uuidString)", isDirectory: true)
try? FileManager.default.createDirectory(at: isolatedProjectsDir, withIntermediateDirectories: true)

func cleanupIsolatedRun() {
    processController.cleanupOwned(
        runningProcesses: { runningSingeeApps() },
        graceWait: { Thread.sleep(forTimeInterval: 0.4) }
    )
    try? FileManager.default.removeItem(at: isolatedProjectsDir)
}

let launchLocaleArgs = [
    "-AppleLanguages", "(zh-Hans)",
    "-singee.ui.appLanguage", "zh-Hans",
]

func launchIsolatedSingee() -> NSRunningApplication? {
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.activates = true
    cfg.createsNewApplicationInstance = true
    cfg.arguments = launchLocaleArgs
    cfg.environment = ["SINGEE_PROJECTS_DIR": isolatedProjectsDir.path]
    let sem = DispatchSemaphore(value: 0)
    var launchedApp: NSRunningApplication?
    NSWorkspace.shared.openApplication(
        at: URL(fileURLWithPath: appPath),
        configuration: cfg
    ) { opened, _ in
        launchedApp = opened
        sem.signal()
    }
    _ = sem.wait(timeout: .now() + 6.0)
    if let opened = launchedApp {
        processController.registerOwned(pid: opened.processIdentifier)
    } else {
        processController.adoptNewlySpawned(from: runningSingeeApps())
        launchedApp = runningSingeeApps().first { processController.ownedPIDs.contains($0.processIdentifier) }
    }
    return launchedApp
}

guard let app = launchIsolatedSingee() else {
    cleanupIsolatedRun()
    fputs("FAIL: Singee.app did not launch.\n", stderr)
    exit(1)
}
app.activate()
let axApp = AXUIElementCreateApplication(app.processIdentifier)

guard let win = waitForWindow(axApp: axApp) else {
    cleanupIsolatedRun()
    fputs("FAIL: No Singee main window appeared (ensure Accessibility permission is granted).\n", stderr)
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
record("initial-tab-record", title0 == "录音" || title0 == "Record" || title0 == "Singee", "title=\(title0)")

let allTexts = allStaticTexts(win)
let hasRawEnglishWarning = allTexts.contains {
    $0.contains("Bluetooth output adds") || $0.contains("Live monitoring is disabled") || $0.contains("triggers low-quality")
}
record("no-duplicate-english-warnings", !hasRawEnglishWarning, hasRawEnglishWarning ? "found raw English warning" : "clean localized warnings")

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
let btActive = allTexts.contains { $0.contains("蓝牙高延迟") || $0.contains("Bluetooth") }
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
        pressed && (
            newTitle == "作品与导出" ||
            newTitle == "作品" ||
            newTitle == "Projects & Export" ||
            newTitle == "Projects" ||
            playBtn != nil ||
            !projRows.isEmpty
        ),
        "pressed=\(pressed) title=\(newTitle) rows=\(projRows.count)"
    )

    if projRows.count >= 2 {
        let titleBefore = findByIdentifier(win, "label-project-title").map { stringAttr($0, kAXValueAttribute) } ?? ""
        let p2 = press(projRows[1])
        Thread.sleep(forTimeInterval: 0.45)
        let titleAfter = findByIdentifier(win, "label-project-title").map { stringAttr($0, kAXValueAttribute) } ?? ""
        let row2Shot = "\(outDir)/projects_row2.png"
        _ = captureWindow(pid: app.processIdentifier, to: row2Shot)
        let refreshedRows = findAllMatching(win) { stringAttr($0, kAXIdentifierAttribute).hasPrefix("project-row-") }
        let p1 = refreshedRows.isEmpty ? false : press(refreshedRows[0])
        Thread.sleep(forTimeInterval: 0.45)
        record("select-multiple-project-rows", p1 && p2, "rows=\(projRows.count) title0=\(titleBefore) title1=\(titleAfter)")
    }

    // Capture collapsed default Projects tab screenshot BEFORE expanding drawers.
    let projShot = "\(outDir)/projects.png"
    record("capture-projects-screenshot", captureWindow(pid: app.processIdentifier, to: projShot), projShot)

    if !projRows.isEmpty {
        // 2a. Scrubber click seeks and does not snap back to 00:00.
        if let seek = findByIdentifier(win, "slider-seek"),
           let timeLabel = findByIdentifier(win, "label-playback-time")
        {
            let sf = frameOf(seek)
            if let stopBtn = findByIdentifier(win, "btn-stop-playback"), boolAttr(stopBtn, kAXEnabledAttribute) == true {
                _ = press(stopBtn)
                Thread.sleep(forTimeInterval: 0.15)
            }
            let before = stringAttr(timeLabel, kAXValueAttribute)
            let totalSec = parseTotalDurationSeconds(before) ?? 0
            if sf.width > 80 && totalSec >= 4 {
                runShell("/usr/bin/osascript", ["-e", "tell application id \"\(bundleID)\" to activate"])
                _ = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                Thread.sleep(forTimeInterval: 0.35)
                let midPt = CGPoint(x: sf.midX, y: sf.midY)
                let posted = clickPoint(midPt)
                Thread.sleep(forTimeInterval: 0.18)
                let afterClick = findByIdentifier(win, "label-playback-time").map { stringAttr($0, kAXValueAttribute) } ?? ""
                Thread.sleep(forTimeInterval: 0.35)
                let afterHold = findByIdentifier(win, "label-playback-time").map { stringAttr($0, kAXValueAttribute) } ?? ""
                let cgMoved = posted && !afterClick.hasPrefix("00:00") && !afterHold.hasPrefix("00:00")

                var axDetail = ""
                var axOK = false
                if let seekFresh = findByIdentifier(win, "slider-seek"),
                   let maxVal = doubleAttr(seekFresh, kAXMaxValueAttribute), maxVal >= 8
                {
                    let half = maxVal * 0.50
                    let errHalf = AXUIElementSetAttributeValue(seekFresh, kAXValueAttribute as CFString, NSNumber(value: half))
                    Thread.sleep(forTimeInterval: 0.15)
                    let afterHalf = findByIdentifier(win, "label-playback-time").map { stringAttr($0, kAXValueAttribute) } ?? ""
                    Thread.sleep(forTimeInterval: 0.35)
                    let afterHalfHold = findByIdentifier(win, "label-playback-time").map { stringAttr($0, kAXValueAttribute) } ?? ""
                    let quarter = maxVal * 0.25
                    let errQ = AXUIElementSetAttributeValue(seekFresh, kAXValueAttribute as CFString, NSNumber(value: quarter))
                    Thread.sleep(forTimeInterval: 0.15)
                    let afterQ = findByIdentifier(win, "label-playback-time").map { stringAttr($0, kAXValueAttribute) } ?? ""
                    if errHalf == .success && errQ == .success {
                        axOK = !afterHalf.hasPrefix("00:00") && afterHalf == afterHalfHold && !afterQ.hasPrefix("00:00") && afterQ != afterHalf
                        axDetail = " axHalf=\(afterHalf) axHold=\(afterHalfHold) axQuarter=\(afterQ)"
                    } else {
                        axDetail = " axErr=\(errHalf.rawValue)/\(errQ.rawValue)"
                    }
                }

                if let stopBtn = findByIdentifier(win, "btn-stop-playback") {
                    _ = press(stopBtn)
                    Thread.sleep(forTimeInterval: 0.15)
                }
                let isFrontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
                record(
                    "scrubber-click-seeks-and-stays",
                    axOK && (cgMoved || !isFrontmost),
                    "seekW=\(Int(sf.width)) frontmost=\(isFrontmost) before=\(before) cgClick=\(afterClick) cgHold=\(afterHold)\(axDetail)"
                )
            } else {
                record(
                    "scrubber-click-seeks-and-stays",
                    false,
                    "seekW=\(Int(sf.width)) before=\(before) totalSec=\(totalSec)"
                )
            }
        } else {
            record("scrubber-click-seeks-and-stays", false, "missing slider-seek or label-playback-time")
        }

        // 2b. Solo & mute buttons present and solo pill toggles cleanly.
        let soloVocal = findByIdentifier(win, "btn-solo-vocal")
        let muteVocal = findByIdentifier(win, "btn-mute-vocal")
        let soloBgm = findByIdentifier(win, "btn-solo-bgm")
        let muteBgm = findByIdentifier(win, "btn-mute-bgm")
        if let sv = soloVocal, muteVocal != nil, soloBgm != nil, muteBgm != nil {
            let isSoloPill: (String) -> Bool = { text in
                text.contains("独奏中") || (
                    text.localizedCaseInsensitiveContains("solo") &&
                    (text.localizedCaseInsensitiveContains("preview") ||
                     text.localizedCaseInsensitiveContains("active") ||
                     text.localizedCaseInsensitiveContains("soloing"))
                )
            }
            let pOn = press(sv)
            Thread.sleep(forTimeInterval: 0.25)
            let pillOn = allStaticTexts(win).contains(where: isSoloPill)
            let pOff = press(findByIdentifier(win, "btn-solo-vocal") ?? sv)
            Thread.sleep(forTimeInterval: 0.25)
            let pillOff = !allStaticTexts(win).contains(where: isSoloPill)
            record(
                "solo-and-mute-buttons-present",
                pOn && pOff && pillOn && pillOff,
                "pillOn=\(pillOn) pillOff=\(pillOff)"
            )
        } else {
            record(
                "solo-and-mute-buttons-present",
                false,
                "soloV=\(soloVocal != nil) muteV=\(muteVocal != nil) soloB=\(soloBgm != nil) muteB=\(muteBgm != nil)"
            )
        }

        // 2c. One-click AI bar & collapsible track drawers.
        let aiAllBtn = findByIdentifier(win, "btn-ai-process-all")
        let aiCancelBtn = findByIdentifier(win, "btn-ai-cancel-all")
        let expandVocal = findByIdentifier(win, "btn-expand-vocal")
        let expandBgm = findByIdentifier(win, "btn-expand-bgm")
        if let ev = expandVocal {
            _ = press(ev)
            Thread.sleep(forTimeInterval: 0.35)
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
            let after = stringAttr(findByIdentifier(win, "label-alignment-ms") ?? alignLabel, kAXValueAttribute)
            _ = press(minus10)
            Thread.sleep(forTimeInterval: 0.2)
            let restored = stringAttr(findByIdentifier(win, "label-alignment-ms") ?? alignLabel, kAXValueAttribute)
            record("alignment-stepper-updates", before != after && before == restored, "before=\(before) after=\(after) restored=\(restored)")
        } else {
            record("projects-controls-present", false, "missing seek/alignment controls after expanding vocal drawer")
        }

        if let eb = expandBgm {
            _ = press(eb)
            Thread.sleep(forTimeInterval: 0.35)
        }
        let extractBtn = findByIdentifier(win, "btn-extract-vocal")
        let separateBtn = findByIdentifier(win, "btn-separate-bgm")
        let origMixSlider = findByIdentifier(win, "slider-orig-vocal-mix")
        let expandedShot = "\(outDir)/projects_expanded.png"
        let capturedExpanded = captureWindow(pid: app.processIdentifier, to: expandedShot)
        record(
            "one-click-ai-and-drawers",
            (aiAllBtn != nil || aiCancelBtn != nil)
                && (extractBtn != nil || aiCancelBtn != nil)
                && (separateBtn != nil || origMixSlider != nil || aiCancelBtn != nil),
            "aiAll=\(aiAllBtn != nil) cancelAll=\(aiCancelBtn != nil) extract=\(extractBtn != nil) separate=\(separateBtn != nil) origSlider=\(origMixSlider != nil) shot=\(capturedExpanded ? expandedShot : "none")"
        )

        // 2d. Rename & delete native alerts open and cancel cleanly without mutating takes.
        var renameOK = false
        var renameDetail = ""
        if let renameBtn = findByIdentifier(win, "btn-rename-project") {
            let opened = press(renameBtn)
            Thread.sleep(forTimeInterval: 0.45)
            let textField = findInSheetsOrModals(win, axApp) { stringAttr($0, kAXRoleAttribute) == "AXTextField" }
                ?? findAllMatching(win) { stringAttr($0, kAXRoleAttribute) == "AXTextField" }.first
            let cancelBtn = findInSheetsOrModals(win, axApp) {
                let title = stringAttr($0, kAXTitleAttribute)
                let desc = stringAttr($0, kAXDescriptionAttribute)
                return stringAttr($0, kAXRoleAttribute) == "AXButton"
                    && (title == "取消" || desc == "取消" || title == "Cancel" || desc == "Cancel")
            }
            var closed = false
            if let cb = cancelBtn {
                let pressedOK = press(cb)
                Thread.sleep(forTimeInterval: 0.45)
                let stillOpen = findInSheetsOrModals(win, axApp) { stringAttr($0, kAXRoleAttribute) == "AXSheet" } != nil
                closed = pressedOK || !stillOpen
            }
            renameOK = opened && textField != nil && closed
            renameDetail = "rename(open=\(opened) field=\(textField != nil) cancel=\(closed))"
        } else {
            renameDetail = "rename(missing)"
        }

        var deleteOK = false
        var deleteDetail = ""
        if let deleteBtn = findByIdentifier(win, "btn-delete-project") {
            let enabled = boolAttr(deleteBtn, kAXEnabledAttribute) ?? true
            if enabled {
                let opened = press(deleteBtn)
                Thread.sleep(forTimeInterval: 0.45)
                let trashBtn = findInSheetsOrModals(win, axApp) {
                    let title = stringAttr($0, kAXTitleAttribute)
                    let desc = stringAttr($0, kAXDescriptionAttribute)
                    let acceptedTitles: Set<String> = ["移至废纸篓", "Move to Trash", "Move to Bin"]
                    return stringAttr($0, kAXRoleAttribute) == "AXButton"
                        && (acceptedTitles.contains(title) || acceptedTitles.contains(desc))
                }
                let cancelBtn = findInSheetsOrModals(win, axApp) {
                    let title = stringAttr($0, kAXTitleAttribute)
                    let desc = stringAttr($0, kAXDescriptionAttribute)
                    return stringAttr($0, kAXRoleAttribute) == "AXButton"
                        && (title == "取消" || desc == "取消" || title == "Cancel" || desc == "Cancel")
                }
                var closed = false
                if let cb = cancelBtn {
                    let pressedOK = press(cb)
                    Thread.sleep(forTimeInterval: 0.45)
                    let stillOpen = findInSheetsOrModals(win, axApp) { stringAttr($0, kAXRoleAttribute) == "AXSheet" } != nil
                    closed = pressedOK || !stillOpen
                }
                deleteOK = opened && trashBtn != nil && closed
                deleteDetail = "delete(open=\(opened) trash=\(trashBtn != nil) cancel=\(closed))"
            } else {
                deleteDetail = "delete(disabled-processing)"
            }
        } else {
            deleteDetail = "delete(missing)"
        }
        record("rename-and-delete-alerts-work", renameOK && deleteOK, "\(renameDetail) \(deleteDetail)")

        // 2e. Auto-tune & vocal polish preset strip present and interactive.
        let presetIDs = [
            "btn-preset-off",
            "btn-preset-natural",
            "btn-preset-pop-ktv",
            "btn-preset-studio",
            "btn-preset-warm-folk",
            "btn-preset-light-electro",
        ]
        let missingPresets = presetIDs.filter { findByIdentifier(win, $0) == nil }
        let keyMenu = findByIdentifier(win, "menu-polish-key")
        let abBtn = findByIdentifier(win, "btn-ab-dry-compare")
        let balanceBtn = findByIdentifier(win, "btn-auto-balance")
        let expandPolish = findByIdentifier(win, "btn-expand-polish")
        var abToggled = true
        if let ab = abBtn, boolAttr(ab, kAXEnabledAttribute) == true {
            let p1 = press(ab)
            Thread.sleep(forTimeInterval: 0.2)
            let p2 = press(findByIdentifier(win, "btn-ab-dry-compare") ?? ab)
            Thread.sleep(forTimeInterval: 0.2)
            abToggled = p1 && p2
        }
        record(
            "polish-presets-present-and-interactive",
            missingPresets.isEmpty && keyMenu != nil && abBtn != nil && balanceBtn != nil && expandPolish != nil && abToggled,
            "missing=\(missingPresets) key=\(keyMenu != nil) ab=\(abBtn != nil) abToggle=\(abToggled) bal=\(balanceBtn != nil) expand=\(expandPolish != nil)"
        )

        // 2f. Note tuning sheet opens from collapsible polish drawer and closes cleanly.
        if let ep = expandPolish {
            _ = press(ep)
            Thread.sleep(forTimeInterval: 0.35)
            if let openNoteBtn = findByIdentifier(win, "btn-open-note-editor") {
                let opened = press(openNoteBtn)
                var closeNoteBtn: AXUIElement?
                let deadline = Date().addingTimeInterval(2.5)
                while Date() < deadline && closeNoteBtn == nil {
                    closeNoteBtn = findInSheetsOrModals(win, axApp) {
                        stringAttr($0, kAXIdentifierAttribute) == "btn-close-note-sheet"
                    } ?? findByIdentifier(axApp, "btn-close-note-sheet")
                    if closeNoteBtn == nil {
                        Thread.sleep(forTimeInterval: 0.15)
                    }
                }
                Thread.sleep(forTimeInterval: 0.8)
                let noteShot = "\(outDir)/note_sheet.png"
                var captured = false
                var closed = false
                if let cb = closeNoteBtn {
                    captured = captureWindow(pid: app.processIdentifier, to: noteShot)
                    closed = press(cb)
                    Thread.sleep(forTimeInterval: 0.35)
                }
                record(
                    "note-tuning-sheet-opens-and-closes",
                    opened && closeNoteBtn != nil && closed,
                    "opened=\(opened) foundClose=\(closeNoteBtn != nil) closed=\(closed) shot=\(captured ? noteShot : "none")"
                )
            } else {
                record("note-tuning-sheet-opens-and-closes", false, "btn-open-note-editor not found after expanding polish drawer")
            }
            if let epClose = findByIdentifier(win, "btn-expand-polish") {
                _ = press(epClose)
                Thread.sleep(forTimeInterval: 0.2)
            }
        } else {
            record("note-tuning-sheet-opens-and-closes", false, "btn-expand-polish not found")
        }
    }
} else {
    record("switch-to-projects-tab", false, "sidebar-tab-projects not found")
}

// 2g. Verify sidebar keeps only Record + Projects (Decision 1A) and open the native Settings window.
let hasLegacySettingsTab = findByIdentifier(win, "sidebar-tab-settings") != nil
record(
    "sidebar-has-no-settings-tab",
    !hasLegacySettingsTab,
    hasLegacySettingsTab ? "unexpected sidebar-tab-settings found" : "clean 2-tab sidebar"
)

func openSettingsWindow() -> AXUIElement? {
    if let settingsBtn = findByIdentifier(win, "btn-open-settings") {
        _ = press(settingsBtn)
    }
    let deadline = Date().addingTimeInterval(3.0)
    while Date() < deadline {
        if let wins = attr(axApp, kAXWindowsAttribute) as? [AXUIElement] {
            for candidate in wins where !CFEqual(candidate, win) {
                if frameOf(candidate).height > 200 {
                    return candidate
                }
            }
        }
        Thread.sleep(forTimeInterval: 0.15)
    }
    return nil
}

func captureSpecificWindow(pid: pid_t, frame: CGRect, to path: String) -> Bool {
    guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
        return false
    }
    var bestWid: UInt32?
    var bestDist = Double.greatestFiniteMagnitude
    for w in list {
        guard (w[kCGWindowOwnerPID as String] as? Int32) == pid,
              (w[kCGWindowLayer as String] as? Int) == 0,
              let bounds = w[kCGWindowBounds as String] as? [String: Any],
              let wid = w[kCGWindowNumber as String] as? UInt32 else {
            continue
        }
        let bw = bounds["Width"] as? Double ?? 0
        let bh = bounds["Height"] as? Double ?? 0
        guard bh > 200 else { continue }
        let dist = abs(bw - Double(frame.width)) + abs(bh - Double(frame.height))
        if dist < bestDist {
            bestDist = dist
            bestWid = wid
        }
    }
    guard let wid = bestWid else { return false }
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    proc.arguments = ["-l", "\(wid)", "-x", "-o", path]
    try? proc.run()
    proc.waitUntilExit()
    return proc.terminationStatus == 0 && FileManager.default.fileExists(atPath: path)
}

func selectSettingsTab(_ settingsWin: AXUIElement, titles: [String]) -> Bool {
    let candidates = findAllMatching(settingsWin) { el in
        let role = stringAttr(el, kAXRoleAttribute)
        guard role == "AXButton" || role == "AXRadioButton" else { return false }
        let title = stringAttr(el, kAXTitleAttribute)
        let desc = stringAttr(el, kAXDescriptionAttribute)
        return titles.contains(title) || titles.contains(desc)
    }
    if let target = candidates.first {
        let ok = press(target)
        Thread.sleep(forTimeInterval: 0.35)
        return ok
    }
    return false
}

if let settingsWin = openSettingsWindow() {
    Thread.sleep(forTimeInterval: 0.4)
    let appearancePicker = findByIdentifier(settingsWin, "menu-appearance-mode")
    let langPicker = findByIdentifier(settingsWin, "picker-app-language")
    let settingsShot = "\(outDir)/settings.png"
    _ = captureSpecificWindow(pid: app.processIdentifier, frame: frameOf(settingsWin), to: settingsShot)
    record(
        "native-settings-window-opens-general",
        appearancePicker != nil && langPicker != nil,
        "appearance=\(appearancePicker != nil) language=\(langPicker != nil) shot=\(settingsShot)"
    )

    // Studio & Audio tab: verify speaker calibration sheet attaches to Settings window and closes cleanly.
    let switchedStudio = selectSettingsTab(settingsWin, titles: ["录音室", "錄音室", "Studio", "スタジオ", "스튜디오"])
    let studioShot = "\(outDir)/settings_studio.png"
    _ = captureSpecificWindow(pid: app.processIdentifier, frame: frameOf(settingsWin), to: studioShot)
    if let calBtn = findByIdentifier(settingsWin, "btn-open-speaker-calibration") {
        let opened = press(calBtn)
        Thread.sleep(forTimeInterval: 0.45)
        let startCal = findInSheetsOrModals(settingsWin, axApp) {
            stringAttr($0, kAXIdentifierAttribute) == "btn-start-speaker-calibration"
        } ?? findByIdentifier(axApp, "btn-start-speaker-calibration")
        let closeCal = findInSheetsOrModals(settingsWin, axApp) {
            stringAttr($0, kAXIdentifierAttribute) == "btn-close-calibration-sheet"
        } ?? findByIdentifier(axApp, "btn-close-calibration-sheet")
        var closed = false
        if let cb = closeCal {
            closed = press(cb)
            Thread.sleep(forTimeInterval: 0.35)
        }
        record(
            "speaker-calibration-sheet-opens-and-closes",
            switchedStudio && opened && startCal != nil && closeCal != nil && closed,
            "switched=\(switchedStudio) opened=\(opened) hasStart=\(startCal != nil) hasClose=\(closeCal != nil) closed=\(closed)"
        )
    } else {
        record("speaker-calibration-sheet-opens-and-closes", false, "btn-open-speaker-calibration not found (switchedStudio=\(switchedStudio))")
    }

    // Offline AI tab: verify unified VoxGlue v4 capability (Decision 2A).
    let switchedAI = selectSettingsTab(settingsWin, titles: ["离线 AI", "離線 AI", "Offline AI", "オフライン AI", "오프라인 AI", "IA hors ligne", "Offline-KI"])
    let voxglueRow = findByIdentifier(settingsWin, "row-capability-voxglue")
    let aiShot = "\(outDir)/settings_offline_ai.png"
    let capturedAI = captureSpecificWindow(pid: app.processIdentifier, frame: frameOf(settingsWin), to: aiShot)
    record(
        "offline-ai-tab-shows-unified-voxglue",
        switchedAI && voxglueRow != nil,
        "switched=\(switchedAI) hasVoxGlueBundle=\(voxglueRow != nil) shot=\(capturedAI ? aiShot : "none")"
    )

    // About tab (Storage, Support & Diagnostics): verify purified RootView status sheet opens and closes.
    let switchedStorage = selectSettingsTab(settingsWin, titles: ["关于", "關於", "About", "このアプリについて", "정보", "À propos", "Über", "存储与关于", "儲存與關於", "Storage & About", "ストレージと情報", "저장 및 정보", "Stockage et à propos", "Speicher & Über"])
    let storageShot = "\(outDir)/settings_storage.png"
    _ = captureSpecificWindow(pid: app.processIdentifier, frame: frameOf(settingsWin), to: storageShot)
    if let statusBtn = findByIdentifier(settingsWin, "btn-open-status-sheet") {
        let opened = press(statusBtn)
        Thread.sleep(forTimeInterval: 0.4)
        let closeStatus = findInSheetsOrModals(settingsWin, axApp) {
            stringAttr($0, kAXIdentifierAttribute) == "btn-close-status-sheet"
        } ?? findByIdentifier(axApp, "btn-close-status-sheet")
        var closed = false
        if let cb = closeStatus {
            closed = press(cb)
            Thread.sleep(forTimeInterval: 0.3)
        }
        record(
            "capabilities-diagnostics-sheet-opens-and-closes",
            switchedStorage && opened && closeStatus != nil && closed,
            "switched=\(switchedStorage) opened=\(opened) hasClose=\(closeStatus != nil) closed=\(closed)"
        )
    } else {
        record("capabilities-diagnostics-sheet-opens-and-closes", false, "btn-open-status-sheet not found (switchedStorage=\(switchedStorage))")
    }

    if let closeSettings = attr(settingsWin, kAXCloseButtonAttribute) {
        _ = press(closeSettings as! AXUIElement)
        Thread.sleep(forTimeInterval: 0.35)
    }
} else {
    record("native-settings-window-opens-general", false, "Settings window did not open via btn-open-settings")
}

// 3. Switch back to Record tab.
if let recTab = findByIdentifier(win, "sidebar-tab-record") {
    let pressed = press(recTab)
    Thread.sleep(forTimeInterval: 0.5)
    let backTitle = stringAttr(win, kAXTitleAttribute)
    record("switch-back-to-record-tab", pressed && (backTitle == "录音" || backTitle == "Record"), "pressed=\(pressed) title=\(backTitle)")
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
    let runningBeforeReopen = runningSingeeApps().filter { processController.ownedPIDs.contains($0.processIdentifier) }
    if let existingApp = runningBeforeReopen.first {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        let sem = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(
            at: existingApp.bundleURL ?? URL(fileURLWithPath: appPath),
            configuration: cfg
        ) { opened, _ in
            if let opened {
                processController.registerOwned(pid: opened.processIdentifier)
            }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 3.0)
    } else {
        _ = launchIsolatedSingee()
    }
    var reopened = false
    var appCount = 0
    var winCount = 0
    let reopenDeadline = Date().addingTimeInterval(5.0)
    while Date() < reopenDeadline {
        processController.adoptNewlySpawned(from: runningSingeeApps())
        let currentApps = runningSingeeApps().filter { processController.ownedPIDs.contains($0.processIdentifier) }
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

cleanupIsolatedRun()

let failures = results.filter { !$0.passed }.count
print("UI Regression Summary: \(results.count - failures)/\(results.count) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
