// SPDX-License-Identifier: Apache-2.0

import SwiftUI

@main
struct SingeeApp: App {
    var body: some Scene {
        WindowGroup {
            #if os(macOS)
            MacMainView()
            #else
            RootView()
            #endif
        }
        #if os(macOS)
        .defaultSize(width: 980, height: 700)
        #endif
    }
}
