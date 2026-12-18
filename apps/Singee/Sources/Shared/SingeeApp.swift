// SPDX-License-Identifier: Apache-2.0

import SwiftUI

@main
struct SingeeApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
        #if os(macOS)
        .defaultSize(width: 680, height: 640)
        #endif
    }
}
