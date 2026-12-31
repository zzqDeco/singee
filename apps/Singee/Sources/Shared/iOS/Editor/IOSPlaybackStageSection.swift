// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI

/// Stage section for multi-track waveform playback, A/B dry comparison, and non-destructive trim range editing.
struct IOSPlaybackStageSection: View {
    let store: IOSSessionStore
    let project: SingeeCore.ProjectSummary

    @Binding var isScrubbing: Bool
    @Binding var scrubDraftTime: Double
    @Binding var isTrimMode: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let displayedTime = isScrubbing ? scrubDraftTime : store.playbackTime
        let safeDuration = max(store.playbackDuration, 0.1)
        let vocalMuted = (store.soloTrack == .none) ? store.mixVocalMuted : (store.soloTrack != .vocal)
        let bgmMuted = !project.hasBgm
            || ((store.soloTrack == .none) ? store.mixBgmMuted : (store.soloTrack != .bgm))

        VStack(alignment: .leading, spacing: SingeeSpacing.s) {
            SingeeSectionHeader(SingeeEditorSection.playbackStage.title)

            VStack(spacing: SingeeSpacing.s) {
                MultiTrackWaveformTimeline(
                    vocalURL: store.activeVocalTrackURL(for: project),
                    bgmURL: activeBgmTrackURL(for: project),
                    currentTime: displayedTime,
                    duration: safeDuration,
                    alignmentOffsetMs: store.mixAlignmentOffsetMs,
                    vocalMuted: vocalMuted,
                    bgmMuted: bgmMuted,
                    isComparingDry: store.isComparingDryVocal,
                    isEnabled: true,
                    compact: true,
                    seekAccessibilityId: "ios-slider-seek",
                    trimStartSec: store.mixTrimStartSec,
                    trimEndSec: store.mixTrimEndSec,
                    isTrimEditing: isTrimMode,
                    onChangeTrim: { startSec, endSec in
                        store.updateTrimRange(startSec: startSec, endSec: endSec, commit: false)
                    },
                    onCommitTrim: { startSec, endSec in
                        store.updateTrimRange(startSec: startSec, endSec: endSec, commit: true)
                    },
                    onScrub: { newTime in
                        isScrubbing = true
                        scrubDraftTime = newTime
                    },
                    onCommit: { committedTime in
                        isScrubbing = false
                        scrubDraftTime = committedTime
                        store.seekPlayback(to: committedTime)
                    }
                )

                transportRow(displayedTime: displayedTime)

                if isTrimMode && store.playbackDuration > 0.25 {
                    trimControlsBar(displayedTime: displayedTime)
                }
            }
            .singeeStageSurface(.card)
        }
    }

    private func transportRow(displayedTime: Double) -> some View {
        let playButton = Button {
            store.togglePlayback()
        } label: {
            Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
                .font(.headline.weight(.bold))
                .foregroundStyle(SingeeColor.onBrand)
                .frame(width: 44, height: 44)
                .background(SingeeColor.brand, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(store.isPlaying ? L10n.tr("action.pause") : L10n.tr("ios.player.play_preview"))

        let timeReadout = Text(
            "\(IOSSessionStore.formatDuration(seconds: displayedTime)) / \(IOSSessionStore.formatDuration(seconds: store.playbackDuration))"
        )
        .singeeTextStyle(.stageValue)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: SingeeSpacing.s) {
                playButton
                timeReadout
                Spacer(minLength: SingeeSpacing.xs)
                trimToggleButton
                if store.polishConfig.enabled && project.hasPolishedVocal {
                    compareDryButton
                }
            }

            VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                HStack(spacing: SingeeSpacing.s) {
                    playButton
                    timeReadout
                    Spacer(minLength: 0)
                }

                HStack(spacing: SingeeSpacing.s) {
                    trimToggleButton
                    if store.polishConfig.enabled && project.hasPolishedVocal {
                        compareDryButton
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var trimToggleButton: some View {
        let active = isTrimMode
        let hasTrim = store.hasActiveTrim
        return Button {
            if reduceMotion {
                isTrimMode.toggle()
            } else {
                withAnimation(.snappy(duration: 0.18)) {
                    isTrimMode.toggle()
                }
            }
        } label: {
            HStack(spacing: SingeeSpacing.xs) {
                Image(systemName: active ? "checkmark" : "scissors")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
                Text(active ? L10n.tr("action.done") : L10n.tr("shared.trim.button"))
                    .singeeTextStyle(.captionEmphasized)
                    .lineLimit(1)
            }
            .foregroundStyle(
                active
                    ? SingeeColor.onWarning
                    : (hasTrim ? Color.primary : Color.secondary)
            )
            .padding(.horizontal, SingeeSpacing.s)
            .padding(.vertical, SingeeSpacing.s)
            .background(
                active
                    ? SingeeColor.warning
                    : (hasTrim
                        ? SingeeColor.warning.opacity(SingeeOpacity.muted)
                        : SingeeColor.stageInset),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        hasTrim && !active ? SingeeColor.warning : Color.clear,
                        lineWidth: 1
                    )
            )
            .frame(minHeight: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(store.playbackDuration <= 0.25 || store.isExporting || store.isExportingVinylVideo)
    }

    private var compareDryButton: some View {
        let comparing = store.isComparingDryVocal
        return Button {
            store.setComparingDryVocal(!comparing)
        } label: {
            HStack(spacing: SingeeSpacing.xs) {
                Image(systemName: comparing ? "ear.fill" : "ear")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
                Text(comparing ? L10n.tr("editor.ab.comparing") : L10n.tr("editor.ab.compare"))
                    .singeeTextStyle(.captionEmphasized)
                    .lineLimit(1)
            }
            .foregroundStyle(comparing ? SingeeColor.onWarning : Color.primary)
            .padding(.horizontal, SingeeSpacing.s)
            .padding(.vertical, SingeeSpacing.s)
            .background(
                comparing
                    ? SingeeColor.warning
                    : SingeeColor.warning.opacity(SingeeOpacity.muted),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        comparing ? Color.clear : SingeeColor.warning,
                        lineWidth: 1
                    )
            )
            .frame(minHeight: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func trimControlsBar(displayedTime: Double) -> some View {
        let total = store.playbackDuration
        let effectiveEnd = store.effectiveTrimEndSec
        let clipDur = max(0, effectiveEnd - store.mixTrimStartSec)

        return VStack(spacing: SingeeSpacing.s) {
            HStack(spacing: SingeeSpacing.xs) {
                Text("\(L10n.tr("shared.trim.start_label")) \(IOSSessionStore.formatDuration(seconds: store.mixTrimStartSec))")
                    .singeeTextStyle(.stageValue)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Text("→")
                    .singeeTextStyle(.stageLabel)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Text("\(L10n.tr("shared.trim.end_label")) \(IOSSessionStore.formatDuration(seconds: effectiveEnd))")
                    .singeeTextStyle(.stageValue)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer(minLength: SingeeSpacing.xs)
                Text("\(L10n.tr("shared.trim.duration_label")) \(IOSSessionStore.formatDuration(seconds: clipDur))")
                    .singeeTextStyle(.stageValue)
                    .monospacedDigit()
                    .foregroundStyle(SingeeColor.warningText)
            }

            HStack(spacing: SingeeSpacing.s) {
                Button {
                    let newStart = min(displayedTime, max(0, effectiveEnd - 0.25))
                    store.updateTrimRange(startSec: newStart, endSec: store.mixTrimEndSec, commit: true)
                } label: {
                    Text(L10n.tr("shared.trim.set_start"))
                        .singeeTextStyle(.captionEmphasized)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)

                Button {
                    let newEnd = max(displayedTime, min(total, store.mixTrimStartSec + 0.25))
                    store.updateTrimRange(startSec: store.mixTrimStartSec, endSec: newEnd, commit: true)
                } label: {
                    Text(L10n.tr("shared.trim.set_end"))
                        .singeeTextStyle(.captionEmphasized)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)

                Button {
                    store.previewTrimRange()
                } label: {
                    Text(L10n.tr("shared.trim.preview"))
                        .singeeTextStyle(.captionEmphasized)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)

                Button {
                    store.resetTrimRange()
                } label: {
                    Text(L10n.tr("action.reset"))
                        .singeeTextStyle(.captionEmphasized)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(!store.hasActiveTrim)
            }
        }
        .singeeStageSurface(.inset)
    }

    private func activeBgmTrackURL(for project: SingeeCore.ProjectSummary) -> URL? {
        guard project.hasBgm else { return nil }
        let bundleURL = URL(fileURLWithPath: project.bundlePath, isDirectory: true)
        if project.hasBgmInstrumental && store.mixOriginalVocalMix < 0.5 {
            return bundleURL.appendingPathComponent("render_cache/bgm_inst.wav")
        }
        return bundleURL.appendingPathComponent("bgm_raw.wav")
    }
}
#endif
