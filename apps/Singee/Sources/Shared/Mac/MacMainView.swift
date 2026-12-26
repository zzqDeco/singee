// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import SingeeApple
import SwiftUI

/// Root macOS studio workspace shell with Record and Mix/Export sidebar tabs,
/// system/light/dark appearance switching, and quick status footer.
struct MacMainView: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    @State private var store = SingeeSessionStore()
    @State private var localeController = SingeeLocaleController.shared
    @State private var showStatusSheet = false
    @State private var hoveredTab: MacWorkspaceTab?

    private var appearanceMode: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    var body: some View {
        NavigationSplitView {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 196, ideal: 212, max: 240)
        } detail: {
            ZStack(alignment: .top) {
                Group {
                    switch store.activeTab {
                    case .record:
                        RecordView(store: store)
                    case .projects:
                        MixExportView(store: store)
                    case .settings:
                        MacSettingsView(store: store, showStatusSheet: $showStatusSheet)
                    }
                }
                .id(store.activeTab)

                if let message = store.bannerMessage {
                    MacToastBannerView(
                        message: message,
                        isError: store.bannerIsError,
                        onDismiss: { store.dismissBanner() }
                    )
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                    .zIndex(100)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.22), value: store.bannerMessage)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 960, minHeight: 720)
        .preferredColorScheme(appearanceMode.preferredColorScheme)
        .environment(\.locale, localeController.activeLocale)
        .onChange(of: localeController.revision) { _, _ in
            store.refreshLocalizedIdleStrings()
        }
        .sheet(isPresented: $showStatusSheet) {
            VStack(spacing: 0) {
                RootView()
                Divider()
                HStack {
                    Text(L10n.fmt("mac.main.core_version", store.coreVersionText))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.tr("mac.common.done")) {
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
            .environment(\.locale, localeController.activeLocale)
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
                .environment(\.locale, localeController.activeLocale)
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
                .environment(\.locale, localeController.activeLocale)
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

            VStack(alignment: .leading, spacing: 1) {
                Text("Singee")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)

                Text(L10n.tr("mac.main.brand_subtitle"))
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
        let accent: Color = switch tab {
        case .record: SingeePalette.vocalAccent
        case .projects: SingeePalette.bgmAccent
        case .settings: SingeePalette.bgmAccent
        }
        let shortcutKey: KeyEquivalent = switch tab {
        case .record: KeyEquivalent("1")
        case .projects: KeyEquivalent("2")
        case .settings: KeyEquivalent("3")
        }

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

                if tab == .settings && store.pendingLicensePackCount > 0 {
                    Circle()
                        .fill(SingeePalette.warnAmber)
                        .frame(width: 7, height: 7)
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
        .keyboardShortcut(shortcutKey, modifiers: .command)
        .accessibilityIdentifier("sidebar-tab-\(tab.rawValue)")
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var sidebarFooter: some View {
        let ms = store.health.estimatedRoundTripMs
        let isBluetooth = store.health.isBluetoothOutput || store.health.isBluetoothInput
        let msText = String(format: "%.1f", ms)
        let (dotColor, latencyText): (Color, String) = if ms <= 0 {
            (.secondary, L10n.tr("mac.latency.pending"))
        } else if isBluetooth {
            (SingeePalette.warnAmber, L10n.fmt("mac.sidebar.latency.bluetooth", msText))
        } else if ms <= 12 {
            (SingeePalette.okGreen, L10n.fmt("mac.sidebar.latency.ultra_low", msText))
        } else if ms <= 25 {
            (SingeePalette.bgmAccent, L10n.fmt("mac.sidebar.latency.good", msText))
        } else {
            (SingeePalette.warnAmber, L10n.fmt("mac.sidebar.latency.high", msText))
        }

        return HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(latencyText)
                .font(.caption2.weight(.medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .studioInset(cornerRadius: 10, padding: 9)
    }
}

/// Studio-styled floating status toast overlaying the detail workspace so banners never shift layout.
private struct MacToastBannerView: View {
    let message: String
    let isError: Bool
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var statusColor: Color {
        isError ? SingeePalette.dangerRed : SingeePalette.okGreen
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(statusColor)
                .font(.subheadline.weight(.semibold))

            Text(message)
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.tr("mac.toast.dismiss"))
            .accessibilityLabel(L10n.tr("mac.toast.dismiss"))
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: 460)
        .background(
            SingeePalette.cardBackground(colorScheme),
            in: Capsule()
        )
        .overlay(
            Capsule()
                .strokeBorder(statusColor.opacity(colorScheme == .dark ? 0.55 : 0.36), lineWidth: 1)
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.12),
            radius: 10,
            y: 4
        )
        .contentShape(Capsule())
        .onTapGesture {
            onDismiss()
        }
    }
}
#endif
