// SPDX-License-Identifier: Apache-2.0

import SwiftUI
#if os(macOS)
import AppKit

@MainActor
final class SingeeMacAppDelegate: NSObject, NSApplicationDelegate {
    var openMainWindow: (@MainActor () -> Void)?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openMainWindow?()
        }
        sender.activate()
        return true
    }
}

private struct SingeeMacWindowRoot: View {
    @Environment(\.openWindow) private var openWindow
    let onBindOpenWindow: (@escaping @MainActor () -> Void) -> Void

    var body: some View {
        MacMainView()
            .onAppear {
                let action = openWindow
                onBindOpenWindow {
                    action(id: "main")
                }
            }
    }
}
#endif

@main
struct SingeeApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(SingeeMacAppDelegate.self) private var appDelegate
    #endif

    var body: some Scene {
        #if os(macOS)
        Window("Singee", id: "main") {
            SingeeMacWindowRoot { handler in
                appDelegate.openMainWindow = handler
            }
        }
        .defaultSize(width: 1080, height: 780)
        .windowResizability(.contentMinSize)
        #else
        WindowGroup {
            IOSMainView()
        }
        #endif
    }
}
