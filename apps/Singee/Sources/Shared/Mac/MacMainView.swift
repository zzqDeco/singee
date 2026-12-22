// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import SwiftUI

/// Root macOS studio workspace shell with Record and Mix/Export sidebar tabs,
/// system/light/dark appearance switching, and quick status footer.
struct MacMainView: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    @State private var store = SingeeSessionStore()
    @State private var showStatusSheet = false
    @State private var hoveredTab: MacWorkspaceTab?

    private var appearanceMode: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    var body: some View {
        NavigationSplitView {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 184, ideal: 200, max: 224)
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
        .preferredColorScheme(appearanceMode.preferredColorScheme)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Menu {
                    Picker("外观模式", selection: $appearanceRaw) {
                        ForEach(SingeeAppearanceMode.allCases) { mode in
                            Label(mode.title, systemImage: mode.iconName)
                                .tag(mode.rawValue)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Label("外观", systemImage: appearanceMode.iconName)
                }
                .help("切换外观模式（跟随系统 / 浅色 / 录音棚暗色）")
                .accessibilityIdentifier("menu-appearance-mode")
            }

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
                .background(SingeePalette.stageBackground(colorScheme))
            }
            .frame(minWidth: 520, idealWidth: 560, minHeight: 520, idealHeight: 580)
            .preferredColorScheme(appearanceMode.preferredColorScheme)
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
                .preferredColorScheme(appearanceMode.preferredColorScheme)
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
                .preferredColorScheme(appearanceMode.preferredColorScheme)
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

    // MARK: - Sidebar

    private var sidebarContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            brandHeader

            VStack(alignment: .leading, spacing: 4) {
                ForEach(MacWorkspaceTab.allCases, id: \.self) { tab in
                    sidebarButton(for: tab)
                }
            }

            Spacer(minLength: 0)

            sidebarFooter
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var brandHeader: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                SingeePalette.vocalAccent,
                                SingeePalette.bgmAccent,
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 28, height: 28)

                Image(systemName: "waveform")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text("Singee")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)

                    Text("v\(store.coreVersionText)")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                        .lineLimit(1)
                }

                Text("双轨无损录音棚")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
    }

    private func sidebarButton(for tab: MacWorkspaceTab) -> some View {
        let isSelected = store.activeTab == tab
        let isHovered = hoveredTab == tab
        let accent = tab == .record ? SingeePalette.vocalAccent : SingeePalette.bgmAccent

        return Button {
            store.selectTab(tab)
        } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(isSelected ? accent : Color.clear)
                    .frame(width: 3, height: 16)
                    .accessibilityHidden(true)

                Label(tab.title, systemImage: tab.systemImage)
                    .font(.body.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)

                Spacer(minLength: 4)

                if tab == .record && store.isRecording {
                    Circle()
                        .fill(SingeePalette.dangerRed)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }

                if tab == .projects && !store.projects.isEmpty {
                    Text("\(store.projects.count)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(isSelected ? accent : Color.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            isSelected ? accent.opacity(0.16) : Color.primary.opacity(0.08),
                            in: Capsule()
                        )
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(isSelected ? accent : Color.primary)
            .padding(.leading, 6)
            .padding(.trailing, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isSelected
                            ? accent.opacity(colorScheme == .dark ? 0.18 : 0.12)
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

    private var sidebarFooter: some View {
        let ms = store.health.estimatedRoundTripMs
        let isBluetooth = store.health.isBluetoothOutput || store.health.isBluetoothInput
        let (dotColor, latencyText): (Color, String) = if ms <= 0 {
            (.secondary, "延迟待检测")
        } else if isBluetooth {
            (SingeePalette.warnAmber, String(format: "%.1f ms · 蓝牙", ms))
        } else if ms <= 12 {
            (SingeePalette.okGreen, String(format: "%.1f ms · 极低", ms))
        } else if ms <= 25 {
            (SingeePalette.bgmAccent, String(format: "%.1f ms · 良好", ms))
        } else {
            (SingeePalette.warnAmber, String(format: "%.1f ms · 偏高", ms))
        }

        let readyCount = (store.stemPackState.isReady ? 1 : 0) + (store.denoisePackState.isReady ? 1 : 0)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                Text(latencyText)
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            if store.supportsCoreAI {
                Divider()
                    .opacity(0.5)

                Button {
                    store.openModelPackSheet()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles.rectangle.stack")
                            .font(.caption)
                            .foregroundStyle(readyCount > 0 ? SingeePalette.vocalAccent : Color.secondary)
                        Text("离线模型包")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 4)
                        Text("\(readyCount)/2")
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(readyCount == 2 ? SingeePalette.okGreen : Color.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("管理离线 CoreAI 伴奏分离与净声模型包")
                .accessibilityIdentifier("sidebar-btn-model-pack")
            }
        }
        .studioInset(cornerRadius: 10, padding: 9)
    }
}
#endif
