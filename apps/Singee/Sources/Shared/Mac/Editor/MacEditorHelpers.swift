// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI

@MainActor
enum MacEditorFormatting {
    static func compactDate(_ isoString: String) -> String {
        let full = SingeeSessionStore.formatCreatedAt(isoString)
        if full.count == 14 {
            return String(full.prefix(11))
        }
        return full
    }

    static func detectedKeyLabel(store: SingeeSessionStore) -> String? {
        if let res = store.selectedProjectPolishResult {
            return SingeeSessionStore.formatKeyLabel(
                root: res.detectedKeyRootPitchClass,
                scale: res.detectedScale
            )
        }
        if let root = store.polishConfig.keyRoot {
            return SingeeSessionStore.formatKeyLabel(root: root, scale: store.polishConfig.scale)
        }
        return nil
    }

    static func activeBgmTrackURL(
        for project: SingeeCore.ProjectSummary,
        mixOriginalVocalMix: Double
    ) -> URL? {
        guard project.hasBgm else { return nil }
        let bundleURL = URL(fileURLWithPath: project.bundlePath, isDirectory: true)
        if project.hasBgmInstrumental && mixOriginalVocalMix < 0.5 {
            return bundleURL.appendingPathComponent("render_cache/bgm_inst.wav")
        }
        return bundleURL.appendingPathComponent("bgm_raw.wav")
    }
}

struct MacTrackMuteButton: View {
    let isMuted: Bool
    let identifier: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2")
                .font(.caption.weight(.medium))
                .foregroundStyle(isMuted ? SingeeColor.danger : Color.secondary)
                .frame(width: SingeeSpacing.xl, height: SingeeSpacing.l + SingeeSpacing.xs)
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .tint(isMuted ? SingeeColor.danger : nil)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isMuted ? .isSelected : [])
        .help(label)
    }
}

struct MacTrackSoloButton: View {
    let isSolo: Bool
    let identifier: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(L10n.tr("mac.common.solo"))
                .singeeTextStyle(.captionEmphasized)
                .foregroundStyle(isSolo ? SingeeColor.warning : Color.secondary)
                .frame(minWidth: SingeeSpacing.xl, minHeight: SingeeSpacing.l + SingeeSpacing.xs)
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .tint(isSolo ? SingeeColor.warning : nil)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSolo ? .isSelected : [])
        .help(label)
    }
}

struct MacEditorNoticeRow: View {
    let icon: String
    let color: Color
    let text: String
    let buttonTitle: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: SingeeSpacing.s) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .font(.caption)
                .accessibilityHidden(true)

            Text(text)
                .singeeTextStyle(.caption)
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: SingeeSpacing.xs)

            Button(buttonTitle, action: action)
                .buttonStyle(.bordered)
                .controlSize(.mini)
        }
        .padding(.horizontal, SingeeSpacing.s)
        .padding(.vertical, SingeeSpacing.xs)
        .background(
            color.opacity(SingeeOpacity.subtle),
            in: RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
        )
    }
}

struct MacPolishSliderCell: View {
    let title: String
    let value: Double
    let identifier: String
    var tint: Color = SingeeColor.brand
    var tooltip: String? = nil
    let disabled: Bool
    let onChange: (Double) -> Void

    var body: some View {
        let cell = VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
            HStack(spacing: SingeeSpacing.xs) {
                Text(title)
                    .singeeTextStyle(.stageLabel)
                    .foregroundStyle(.secondary)
                Spacer(minLength: SingeeSpacing.xs)
                Text("\(Int((min(max(value, 0), 1) * 100).rounded()))%")
                    .singeeTextStyle(.stageValue)
                    .foregroundStyle(disabled ? HierarchicalShapeStyle.tertiary : HierarchicalShapeStyle.secondary)
            }

            StudioFaderSlider(
                value: Binding(
                    get: { min(max(value, 0), 1) },
                    set: { onChange($0) }
                ),
                range: 0.0...1.0,
                defaultMark: nil,
                snapEpsilon: 0.0,
                tint: tint,
                isEnabled: !disabled,
                accessibilityId: identifier,
                accessibilityTitle: title
            )
        }
        .frame(maxWidth: .infinity)

        if let tooltip {
            cell.help(tooltip)
        } else {
            cell
        }
    }
}
#endif
