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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let minTouchTarget: CGFloat = SingeeSpacing.xxl + SingeeSpacing.m // 44pt

    var body: some View {
        let displayedTime = isScrubbing ? scrubDraftTime : store.playbackTime
        let safeDuration = max(store.playbackDuration, 0.1)
        let vocalMuted = (store.soloTrack == .none) ? store.mixVocalMuted : (store.soloTrack != .vocal)
        let bgmMuted = !project.hasBgm
            || ((store.soloTrack == .none) ? store.mixBgmMuted : (store.soloTrack != .bgm))

        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            if store.hasActiveTrim && !isTrimMode {
                HStack {
                    let clipDur = max(0, store.effectiveTrimEndSec - store.mixTrimStartSec)
                    SingeeStatusBadge(
                        L10n.fmt("shared.trim.badge_active", IOSSessionStore.formatDuration(seconds: clipDur)),
                        kind: .warning,
                        systemImage: "scissors"
                    )
                    Spacer(minLength: 0)
                }
            }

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
        .singeeStageSurface(.card, padding: SingeeSpacing.m)
    }

    private func transportRow(displayedTime: Double) -> some View {
        let playButton = Button {
            store.togglePlayback()
        } label: {
            Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
                .font(.headline.weight(.bold))
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .foregroundStyle(SingeeColor.onBrand)
                .frame(width: Self.minTouchTarget, height: Self.minTouchTarget)
                .background(SingeeColor.brand, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(store.isPlaying ? L10n.tr("action.pause") : L10n.tr("ios.player.play_preview"))

        let stopDisabled = !store.isPlaying && displayedTime <= 0.01
        let stopButton = Button {
            isScrubbing = false
            scrubDraftTime = 0
            store.stopPlayback()
        } label: {
            Image(systemName: "stop.fill")
                .font(.caption.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .foregroundStyle(
                    stopDisabled
                        ? Color.secondary.opacity(SingeeOpacity.disabled)
                        : Color.primary
                )
                .frame(width: SingeeSpacing.xxl + SingeeSpacing.xs, height: SingeeSpacing.xxl + SingeeSpacing.xs)
                .glassEffect(.regular.interactive(!stopDisabled), in: Circle())
                .frame(width: Self.minTouchTarget, height: Self.minTouchTarget)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(stopDisabled)
        .accessibilityLabel(L10n.tr("action.stop"))

        let transportButtons = GlassEffectContainer(spacing: SingeeSpacing.s) {
            HStack(spacing: SingeeSpacing.s) {
                playButton
                stopButton
            }
        }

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
                transportButtons
                timeReadout
                Spacer(minLength: SingeeSpacing.xs)
                trimToggleButton(fullWidth: false)
                if store.polishConfig.enabled && project.hasPolishedVocal {
                    compareDryButton(fullWidth: false)
                }
            }

            VStack(alignment: .leading, spacing: SingeeSpacing.s) {
                HStack(spacing: SingeeSpacing.s) {
                    transportButtons
                    timeReadout
                    Spacer(minLength: 0)
                }

                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: SingeeSpacing.s) {
                        trimToggleButton(fullWidth: true)
                        if store.polishConfig.enabled && project.hasPolishedVocal {
                            compareDryButton(fullWidth: true)
                        }
                    }
                } else {
                    HStack(spacing: SingeeSpacing.s) {
                        trimToggleButton(fullWidth: true)
                        if store.polishConfig.enabled && project.hasPolishedVocal {
                            compareDryButton(fullWidth: true)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func trimToggleButton(fullWidth: Bool) -> some View {
        let active = isTrimMode
        let hasTrim = store.hasActiveTrim
        let disabled = store.playbackDuration <= 0.25 || store.isExporting || store.isExportingVinylVideo
        let toggleAction = {
            if reduceMotion {
                isTrimMode.toggle()
            } else {
                withAnimation(.snappy(duration: 0.18)) {
                    isTrimMode.toggle()
                }
            }
        }
        let label = Label(
            active ? L10n.tr("action.done") : L10n.tr("shared.trim.button"),
            systemImage: active ? "checkmark" : "scissors"
        )
        .frame(maxWidth: fullWidth ? .infinity : nil)

        if active {
            Button(action: toggleAction) { label }
                .buttonStyle(.singeePrimary)
                .controlSize(.small)
                .frame(minHeight: Self.minTouchTarget)
                .contentShape(Rectangle())
                .disabled(disabled)
        } else {
            Button(action: toggleAction) { label }
                .buttonStyle(
                    .singeeSecondary(
                        isActive: hasTrim,
                        tint: SingeeColor.warning,
                        activeForeground: SingeeColor.warningText
                    )
                )
                .controlSize(.small)
                .frame(minHeight: Self.minTouchTarget)
                .contentShape(Rectangle())
                .disabled(disabled)
        }
    }

    private func compareDryButton(fullWidth: Bool) -> some View {
        let comparing = store.isComparingDryVocal
        return Button {
            store.setComparingDryVocal(!comparing)
        } label: {
            Label(
                comparing ? L10n.tr("editor.ab.comparing") : L10n.tr("editor.ab.compare"),
                systemImage: comparing ? "ear.fill" : "ear"
            )
            .frame(maxWidth: fullWidth ? .infinity : nil)
        }
        .buttonStyle(
            .singeeSecondary(
                isActive: comparing,
                tint: SingeeColor.warning,
                activeForeground: SingeeColor.warningText
            )
        )
        .controlSize(.small)
        .frame(minHeight: Self.minTouchTarget)
        .contentShape(Rectangle())
    }

    private func trimControlsBar(displayedTime: Double) -> some View {
        let total = store.playbackDuration
        let effectiveEnd = store.effectiveTrimEndSec
        let clipDur = max(0, effectiveEnd - store.mixTrimStartSec)

        let setStartButton = Button {
            let newStart = min(displayedTime, max(0, effectiveEnd - 0.25))
            store.updateTrimRange(startSec: newStart, endSec: store.mixTrimEndSec, commit: true)
        } label: {
            Text(L10n.tr("shared.trim.set_start"))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.singeeSecondary)
        .controlSize(.small)
        .frame(minHeight: Self.minTouchTarget)
        .contentShape(Rectangle())

        let setEndButton = Button {
            let newEnd = max(displayedTime, min(total, store.mixTrimStartSec + 0.25))
            store.updateTrimRange(startSec: store.mixTrimStartSec, endSec: newEnd, commit: true)
        } label: {
            Text(L10n.tr("shared.trim.set_end"))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.singeeSecondary)
        .controlSize(.small)
        .frame(minHeight: Self.minTouchTarget)
        .contentShape(Rectangle())

        let previewButton = Button {
            store.previewTrimRange()
        } label: {
            Text(L10n.tr("shared.trim.preview"))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.singeeSecondary)
        .controlSize(.small)
        .frame(minHeight: Self.minTouchTarget)
        .contentShape(Rectangle())

        let resetButton = Button {
            store.resetTrimRange()
        } label: {
            Text(L10n.tr("action.reset"))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.singeeSecondary)
        .controlSize(.small)
        .frame(minHeight: Self.minTouchTarget)
        .contentShape(Rectangle())
        .disabled(!store.hasActiveTrim)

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

            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: SingeeSpacing.s) {
                    HStack(spacing: SingeeSpacing.s) {
                        setStartButton
                        setEndButton
                    }
                    HStack(spacing: SingeeSpacing.s) {
                        previewButton
                        resetButton
                    }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: SingeeSpacing.s) {
                        setStartButton
                        setEndButton
                        previewButton
                        resetButton
                    }

                    VStack(spacing: SingeeSpacing.s) {
                        HStack(spacing: SingeeSpacing.s) {
                            setStartButton
                            setEndButton
                        }
                        HStack(spacing: SingeeSpacing.s) {
                            previewButton
                            resetButton
                        }
                    }
                }
            }
        }
        .singeeStageSurface(.inset, padding: SingeeSpacing.m)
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
