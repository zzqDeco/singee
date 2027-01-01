// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import SingeeApple
import SingeeCore
import SwiftUI

/// Native shell row representing a single recorded project inside `IOSProjectListView`.
struct IOSProjectRow: View {
    let project: SingeeCore.ProjectSummary
    let isBusy: Bool
    let onOpen: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var displayTitle: String {
        SingeeProjectTitleFormatter.displayTitle(IOSSessionStore.projectTitle(project))
    }

    private var durationText: String {
        IOSSessionStore.formatDuration(ms: max(project.vocalDurationMs, project.bgmDurationMs))
    }

    private var statusBadge: (title: String, kind: SingeeStatusBadge.Kind, symbol: String)? {
        if project.hasPolishedVocal && project.usePolishedVocal {
            (L10n.tr("editor.badge.tuned"), .vocal, "wand.and.stars")
        } else if project.hasCleanVocal || project.hasBgmInstrumental {
            (L10n.tr("editor.badge.cleaned"), .success, "checkmark.circle.fill")
        } else {
            nil
        }
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: SingeeSpacing.m) {
                if !dynamicTypeSize.isAccessibilitySize {
                    leadingArtworkBadge
                }

                VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                    if dynamicTypeSize.isAccessibilitySize {
                        HStack(alignment: .top, spacing: SingeeSpacing.s) {
                            Text(displayTitle)
                                .singeeTextStyle(.bodyEmphasized)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)

                            Spacer(minLength: SingeeSpacing.xs)

                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }

                        Text("\(durationText) · \(IOSSessionStore.formatCreatedAt(project.createdAt)) · \(project.accompanimentMode.iosShortLabel)")
                            .singeeTextStyle(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(2)

                        if isBusy {
                            ProgressView()
                                .controlSize(.mini)
                        } else if let badge = statusBadge {
                            SingeeStatusBadge(badge.title, kind: badge.kind, systemImage: badge.symbol)
                        }
                    } else {
                        HStack(spacing: SingeeSpacing.s) {
                            Text(displayTitle)
                                .singeeTextStyle(.bodyEmphasized)
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            Spacer(minLength: SingeeSpacing.s)

                            Text(durationText)
                                .singeeTextStyle(.footnote)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)

                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }

                        HStack(spacing: SingeeSpacing.s) {
                            Text("\(IOSSessionStore.formatCreatedAt(project.createdAt)) · \(project.accompanimentMode.iosShortLabel)")
                                .singeeTextStyle(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)

                            Spacer(minLength: SingeeSpacing.xs)

                            if isBusy {
                                ProgressView()
                                    .controlSize(.mini)
                            } else if let badge = statusBadge {
                                SingeeStatusBadge(badge.title, kind: badge.kind, systemImage: badge.symbol)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, SingeeSpacing.xs)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var leadingArtworkBadge: some View {
        let accent: Color = statusBadge != nil ? SingeeColor.brand : .secondary
        let shape = RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
        return ZStack {
            shape
                .fill(accent.opacity(SingeeOpacity.subtle))
                .frame(width: SingeeSpacing.xxl + SingeeSpacing.xs, height: SingeeSpacing.xxl + SingeeSpacing.xs)
            Image(systemName: project.hasBgm ? "waveform" : "mic.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(accent)
        }
        .accessibilityHidden(true)
    }
}
#endif
