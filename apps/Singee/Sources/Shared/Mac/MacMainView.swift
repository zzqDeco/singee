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
    @State private var isHoveringSettings = false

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

                HStack(spacing: SingeeSpacing.s) {
                    Image(systemName: tab.systemImage)
                        .symbolRenderingMode(.monochrome)
                        .font(.callout.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? SingeeColor.brand : Color.primary)
                        .frame(width: 18, alignment: .center)
                        .accessibilityHidden(true)

                    Text(tab.title)
                        .font(.body.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? SingeeColor.brand : Color.primary)
                        .lineLimit(1)
                }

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
        SettingsLink {
            HStack(spacing: SingeeSpacing.s) {
                RoundedRectangle(cornerRadius: SingeeRadius.small, style: .continuous)
                    .fill(Color.clear)
                    .frame(width: 3, height: 16)
                    .accessibilityHidden(true)

                HStack(spacing: SingeeSpacing.s) {
                    Image(systemName: "gearshape")
                        .symbolRenderingMode(.monochrome)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(
                            isHoveringSettings
                                ? Color.primary
                                : Color.primary.opacity(SingeeOpacity.strong)
                        )
                        .frame(width: 18, alignment: .center)
                        .accessibilityHidden(true)

                    Text(L10n.tr("settings.title"))
                        .font(.body.weight(.regular))
                        .foregroundStyle(
                            isHoveringSettings
                                ? Color.primary
                                : Color.primary.opacity(SingeeOpacity.strong)
                        )
                        .lineLimit(1)
                }

                Spacer(minLength: SingeeSpacing.xs)

                if store.pendingLicensePackCount > 0 {
                    Circle()
                        .fill(SingeeColor.warning)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(isHoveringSettings ? Color.primary : Color.secondary)
            .padding(.leading, SingeeSpacing.xs)
            .padding(.trailing, SingeeSpacing.m)
            .padding(.vertical, SingeeSpacing.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
                    .fill(isHoveringSettings ? Color.primary.opacity(SingeeOpacity.subtle) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHoveringSettings = hovering
        }
        .help(L10n.tr("settings.title"))
        .accessibilityLabel(L10n.tr("settings.title"))
        .accessibilityIdentifier("btn-open-settings")
    }
}
#endif
