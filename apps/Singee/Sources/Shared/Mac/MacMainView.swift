// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import SwiftUI

/// Root macOS Phase 1 workspace shell with Record and Mix/Export sidebar tabs plus a status sheet.
struct MacMainView: View {
    @State private var store = SingeeSessionStore()
    @State private var showStatusSheet = false
    @State private var hoveredTab: MacWorkspaceTab?

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(MacWorkspaceTab.allCases, id: \.self) { tab in
                    sidebarButton(for: tab)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .navigationSplitViewColumnWidth(min: 170, ideal: 186, max: 210)
        } detail: {
            Group {
                switch store.activeTab {
                case .record:
                    RecordView(store: store)
                case .projects:
                    MixExportView(store: store)
                }
            }
            .id(store.activeTab)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 960, minHeight: 720)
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
        .sheet(
            isPresented: Binding(
                get: { store.showModelPackSheet },
                set: { isPresented in
                    if !isPresented {
                        store.dismissModelPackSheet()
                    } else {
                        store.showModelPackSheet = true
                    }
                }
            )
        ) {
            ModelPackSheet(store: store)
        }
        .sheet(
            isPresented: Binding(
                get: { store.showSpeakerCalibrationSheet },
                set: { isPresented in
                    if !isPresented && !store.isCalibratingSpeaker {
                        store.showSpeakerCalibrationSheet = false
                    } else if isPresented {
                        store.showSpeakerCalibrationSheet = true
                    }
                }
            )
        ) {
            SpeakerCalibrationSheet(store: store)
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

    private func sidebarButton(for tab: MacWorkspaceTab) -> some View {
        let isSelected = store.activeTab == tab
        let isHovered = hoveredTab == tab
        return Button {
            store.selectTab(tab)
        } label: {
            HStack(spacing: 8) {
                Label(tab.title, systemImage: tab.systemImage)
                    .font(.body.weight(isSelected ? .medium : .regular))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if tab == .record && store.isRecording {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
                if tab == .projects && !store.projects.isEmpty {
                    Text("\(store.projects.count)")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.08),
                            in: Capsule()
                        )
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.accentColor.opacity(0.16)
                            : (isHovered ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredTab = tab
            } else if hoveredTab == tab {
                hoveredTab = nil
            }
        }
        .keyboardShortcut(tab == .record ? KeyEquivalent("1") : KeyEquivalent("2"), modifiers: .command)
        .accessibilityIdentifier("sidebar-tab-\(tab.rawValue)")
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
#endif
