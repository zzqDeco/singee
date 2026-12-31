// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import SingeeApple
import SwiftUI

/// Root macOS studio workspace shell with Record and Mix/Export sidebar tabs,
/// system/light/dark appearance switching, and quick status footer.
struct MacMainView: View {
    let store: SingeeSessionStore

    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    @State private var localeController = SingeeLocaleController.shared
    @State private var hoveredTab: MacWorkspaceTab?

    private var appearanceMode: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    var body: some View {
        NavigationSplitView {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 196, ideal: 212, max: 240)
        } detail: {
            VStack(spacing: 0) {
                if !store.feedback.issues.isEmpty {
                    VStack(spacing: SingeeSpacing.s) {
                        ForEach(store.feedback.issues) { issue in
                            SingeeInlineIssue(
                                issue,
                                actionAccessibilityIdentifier: "btn-inline-issue-action-\(issue.id)",
                                onAction: { action in
                                    if case .openSettings = action {
                                        openSettings()
                                    } else {
                                        store.handleRecoveryAction(action)
                                    }
                                },
                                onDismiss: {
                                    store.feedback.resolve(issueID: issue.id)
                                }
                            )
                        }
                    }
                    .padding(.horizontal, SingeeSpacing.l)
                    .padding(.top, SingeeSpacing.s)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }

                Group {
                    switch store.activeTab {
                    case .record:
                        RecordView(store: store)
                    case .projects:
                        MixExportView(store: store)
                    }
                }
                .id(store.activeTab)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .animation(
                reduceMotion ? .easeInOut(duration: 0.15) : .snappy(duration: 0.22),
                value: store.feedback.issues
            )
            .singeeToastHost(store.feedback)
            .singeeFatalAlertHost(store.feedback)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 960, minHeight: 720)
        .preferredColorScheme(appearanceMode.preferredColorScheme)
        .environment(\.locale, localeController.activeLocale)
        .onChange(of: localeController.revision) { _, _ in
            store.refreshLocalizedIdleStrings()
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
        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            brandHeader

            VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                ForEach(MacWorkspaceTab.allCases, id: \.self) { tab in
                    sidebarButton(for: tab)
                }
            }

            Spacer(minLength: 0)

            sidebarFooter
        }
        .padding(.horizontal, SingeeSpacing.s)
        .padding(.top, SingeeSpacing.s)
        .padding(.bottom, SingeeSpacing.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var brandHeader: some View {
        HStack(spacing: SingeeSpacing.s) {
            ZStack {
                RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
                    .fill(SingeeColor.brand)
                    .frame(width: 28, height: 28)

                Image(systemName: "waveform")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(SingeeColor.onBrand)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                Text("Singee")
                    .singeeTextStyle(.bodyEmphasized)
                    .foregroundStyle(.primary)

                Text(L10n.tr("mac.main.brand_subtitle"))
                    .singeeTextStyle(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, SingeeSpacing.xs)
        .padding(.vertical, SingeeSpacing.xs)
    }

    private func sidebarButton(for tab: MacWorkspaceTab) -> some View {
        let isSelected = store.activeTab == tab
        let isHovered = hoveredTab == tab
        let shortcutKey: KeyEquivalent = switch tab {
        case .record: KeyEquivalent("1")
        case .projects: KeyEquivalent("2")
        }

        return Button {
            store.selectTab(tab)
        } label: {
            HStack(spacing: SingeeSpacing.s) {
                RoundedRectangle(cornerRadius: SingeeRadius.small, style: .continuous)
                    .fill(isSelected ? SingeeColor.brand : Color.clear)
                    .frame(width: 3, height: 16)
                    .accessibilityHidden(true)

                Label(tab.title, systemImage: tab.systemImage)
                    .font(.body.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)

                Spacer(minLength: SingeeSpacing.xs)

                if tab == .record && store.isRecording {
                    Circle()
                        .fill(SingeeColor.record)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }

                if tab == .projects && !store.projects.isEmpty {
                    Text("\(store.projects.count)")
                        .singeeTextStyle(.captionEmphasized)
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? SingeeColor.brand : Color.secondary)
                        .padding(.horizontal, SingeeSpacing.s)
                        .padding(.vertical, SingeeSpacing.xxs)
                        .background(
                            isSelected
                                ? SingeeColor.brand.opacity(SingeeOpacity.muted)
                                : Color.primary.opacity(SingeeOpacity.subtle),
                            in: Capsule()
                        )
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(isSelected ? SingeeColor.brand : Color.primary)
            .padding(.leading, SingeeSpacing.xs)
            .padding(.trailing, SingeeSpacing.m)
            .padding(.vertical, SingeeSpacing.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
                    .fill(
                        isSelected
                            ? SingeeColor.brand.opacity(SingeeOpacity.muted)
                            : (isHovered ? Color.primary.opacity(SingeeOpacity.subtle) : Color.clear)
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
            (SingeeColor.warning, L10n.fmt("mac.sidebar.latency.bluetooth", msText))
        } else if ms <= 12 {
            (SingeeColor.success, L10n.fmt("mac.sidebar.latency.ultra_low", msText))
        } else if ms <= 25 {
            (SingeeColor.brand, L10n.fmt("mac.sidebar.latency.good", msText))
        } else {
            (SingeeColor.warning, L10n.fmt("mac.sidebar.latency.high", msText))
        }

        return HStack(spacing: SingeeSpacing.s) {
            HStack(spacing: SingeeSpacing.xs) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(latencyText)
                    .singeeTextStyle(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(SingeeSpacing.s)
            .background(
                Color.primary.opacity(SingeeOpacity.subtle),
                in: RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
            )

            SettingsLink {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "gearshape")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)

                    if store.pendingLicensePackCount > 0 {
                        Circle()
                            .fill(SingeeColor.warning)
                            .frame(width: 6, height: 6)
                            .offset(x: 3, y: -2)
                            .accessibilityHidden(true)
                    }
                }
                .padding(SingeeSpacing.s)
                .background(
                    Color.primary.opacity(SingeeOpacity.subtle),
                    in: RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.tr("settings.title"))
            .accessibilityLabel(L10n.tr("settings.title"))
            .accessibilityIdentifier("btn-open-settings")
        }
    }
}
#endif
