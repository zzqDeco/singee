// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import SwiftUI

/// Root macOS Phase 1 workspace shell with Record and Mix/Export sidebar tabs plus a status sheet.
struct MacMainView: View {
    @State private var store = SingeeSessionStore()
    @State private var showStatusSheet = false

    var body: some View {
        NavigationSplitView {
            List(selection: tabSelectionBinding) {
                ForEach(MacWorkspaceTab.allCases, id: \.rawValue) { tab in
                    HStack {
                        Label(tab.title, systemImage: tab.systemImage)
                        if tab == .record && store.isRecording {
                            Spacer()
                            Circle()
                                .fill(Color.red)
                                .frame(width: 7, height: 7)
                        }
                    }
                    .tag(tab)
                    .badge(tab == .projects ? store.projects.count : 0)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 186, max: 210)
        } detail: {
            switch store.activeTab {
            case .record:
                RecordView(store: store)
            case .projects:
                MixExportView(store: store)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    showStatusSheet = true
                } label: {
                    Label("状态", systemImage: "info.circle")
                }
                .help("查看核心版本与平台能力状态")
            }
        }
        .sheet(isPresented: $showStatusSheet) {
            VStack(spacing: 0) {
                RootView()
                Divider()
                HStack {
                    Text("核心版本 \(store.coreVersionText)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("完成") {
                        showStatusSheet = false
                    }
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(nsColor: .windowBackgroundColor))
            }
            .frame(minWidth: 520, idealWidth: 560, minHeight: 520, idealHeight: 580)
        }
        .onAppear {
            store.bootstrap()
        }
        .onDisappear {
            store.shutdown()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            store.shutdown()
        }
    }

    private var tabSelectionBinding: Binding<MacWorkspaceTab?> {
        Binding(
            get: { store.activeTab },
            set: { newTab in
                if let newTab {
                    store.selectTab(newTab)
                }
            }
        )
    }
}
#endif
