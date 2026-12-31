// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import SingeeApple
import SingeeCore
import SwiftUI

struct MacPlaybackStageSection: View {
    let store: SingeeSessionStore
    let project: SingeeCore.ProjectSummary
    @Binding var isScrubbing: Bool
    @Binding var scrubDraftTime: Double
    @Binding var isTrimMode: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let total = max(store.playbackDuration.isFinite ? store.playbackDuration : 0, 0)
        let displayedTime = min(max(isScrubbing ? scrubDraftTime : store.playbackTime, 0), max(total, 0))
        let vocalAudible = (store.soloTrack == .none) ? !store.mixVocalMuted : (store.soloTrack == .vocal)
        let bgmAudible = project.hasBgm
            && ((store.soloTrack == .none) ? !store.mixBgmMuted : (store.soloTrack == .bgm))
        let isEcho = store.isCancellingEcho(projectID: project.instanceKey)
        let isExportingThis = store.exportingProjectID == project.instanceKey
        let abEnabled = !(isEcho || isExportingThis) && store.polishConfig.enabled && project.hasPolishedVocal

        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            SingeeSectionHeader(SingeeEditorSection.playbackStage.title) {
                if store.hasActiveTrim && !isTrimMode {
                    let clipDur = max(0, store.effectiveTrimEndSec - store.mixTrimStartSec)
                    SingeeStatusBadge(
                        L10n.fmt("shared.trim.badge_active", SingeeSessionStore.formatDuration(seconds: clipDur)),
                        kind: .warning,
                        systemImage: "scissors"
                    )
                }
            }

            MultiTrackWaveformTimeline(
                vocalURL: store.activeVocalTrackURL(for: project),
                bgmURL: MacEditorFormatting.activeBgmTrackURL(
                    for: project,
                    mixOriginalVocalMix: store.mixOriginalVocalMix
                ),
                currentTime: isScrubbing ? scrubDraftTime : store.playbackTime,
                duration: total,
                alignmentOffsetMs: store.mixAlignmentOffsetMs,
                vocalMuted: !vocalAudible,
                bgmMuted: !bgmAudible,
                isComparingDry: store.isComparingDryVocal,
                isEnabled: total > 0.01,
                compact: false,
                seekAccessibilityId: "slider-seek",
                trimStartSec: store.mixTrimStartSec,
                trimEndSec: store.mixTrimEndSec,
                isTrimEditing: isTrimMode,
                onChangeTrim: { startSec, endSec in
                    store.updateTrimRange(startSec: startSec, endSec: endSec, commit: false)
                },
                onCommitTrim: { startSec, endSec in
                    store.updateTrimRange(startSec: startSec, endSec: endSec, commit: true)
                },
                onScrub: { target in
                    isScrubbing = true
                    scrubDraftTime = target
                },
                onCommit: { target in
                    isScrubbing = false
                    scrubDraftTime = target
                    store.seekPlayback(to: target)
                }
            )

            HStack(spacing: SingeeSpacing.s) {
                Button {
                    store.togglePlayback()
                } label: {
                    Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(SingeeColor.onBrand)
                        .frame(width: SingeeSpacing.xxl, height: SingeeSpacing.xxl)
                        .background(SingeeColor.brand, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("btn-play-toggle")
                .accessibilityLabel(store.isPlaying ? L10n.tr("action.pause") : L10n.tr("mac.common.play"))
                .help(store.isPlaying ? L10n.tr("action.pause") : L10n.tr("mac.common.play"))

                Button {
                    isScrubbing = false
                    scrubDraftTime = 0
                    store.stopPlayback()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.caption.weight(.semibold))
                        .frame(width: SingeeSpacing.l + SingeeSpacing.xs, height: SingeeSpacing.l + SingeeSpacing.xs)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .disabled(!store.isPlaying && displayedTime <= 0.01)
                .accessibilityIdentifier("btn-stop-playback")
                .accessibilityLabel(L10n.tr("mac.common.stop"))
                .help(L10n.tr("mac.playback.stop_help"))

                Text(
                    "\(SingeeSessionStore.formatDuration(seconds: displayedTime)) / \(SingeeSessionStore.formatDuration(seconds: total))"
                )
                .singeeTextStyle(.stageValue)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("label-playback-time")

                Spacer(minLength: SingeeSpacing.s)

                trimToggleButton(total: total, isExportingThis: isExportingThis)
                abCompareButton(abEnabled: abEnabled)
            }

            if isTrimMode && total > 0.25 {
                trimRangeBar(displayedTime: displayedTime, total: total)
            }
        }
        .singeeStageSurface(.card, padding: SingeeSpacing.m)
    }

    @ViewBuilder
    private func trimToggleButton(total: Double, isExportingThis: Bool) -> some View {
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
            isTrimMode ? L10n.tr("action.done") : L10n.tr("shared.trim.button"),
            systemImage: "scissors"
        )
        .singeeTextStyle(.captionEmphasized)

        if isTrimMode {
            Button(action: toggleAction) { label }
                .buttonStyle(.singeePrimary)
                .controlSize(.small)
                .disabled(total <= 0.25 || isExportingThis || store.isExportingVinylVideo)
                .accessibilityIdentifier("btn-toggle-trim")
        } else {
            Button(action: toggleAction) { label }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(store.hasActiveTrim ? SingeeColor.warning : nil)
                .disabled(total <= 0.25 || isExportingThis || store.isExportingVinylVideo)
                .accessibilityIdentifier("btn-toggle-trim")
        }
    }

    @ViewBuilder
    private func abCompareButton(abEnabled: Bool) -> some View {
        let toggleAction = {
            store.setComparingDryVocal(!store.isComparingDryVocal)
        }
        let title = store.isComparingDryVocal
            ? L10n.tr("editor.ab.comparing")
            : L10n.tr("editor.ab.compare")

        if store.isComparingDryVocal {
            Button(action: toggleAction) {
                Label(title, systemImage: "waveform.path.ecg")
                    .singeeTextStyle(.captionEmphasized)
                    .foregroundStyle(SingeeColor.onWarning)
                    .padding(.horizontal, SingeeSpacing.s)
                    .padding(.vertical, SingeeSpacing.xs)
                    .background(
                        SingeeColor.warning,
                        in: RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(!abEnabled)
            .opacity(abEnabled ? 1.0 : SingeeOpacity.disabled)
            .accessibilityIdentifier("btn-ab-dry-compare")
            .help(L10n.tr("mac.projects.ab.help"))
        } else {
            Button(action: toggleAction) {
                Text(title)
                    .singeeTextStyle(.captionEmphasized)
            }
            .buttonStyle(.bordered)
            .tint(abEnabled ? SingeeColor.warning : nil)
            .controlSize(.small)
            .disabled(!abEnabled)
            .accessibilityIdentifier("btn-ab-dry-compare")
            .help(L10n.tr("mac.projects.ab.help"))
        }
    }

    private func trimRangeBar(displayedTime: Double, total: Double) -> some View {
        let effectiveEnd = store.effectiveTrimEndSec
        let clipDur = max(0, effectiveEnd - store.mixTrimStartSec)

        return HStack(spacing: SingeeSpacing.s) {
            Text("\(L10n.tr("shared.trim.start_label")) \(SingeeSessionStore.formatDuration(seconds: store.mixTrimStartSec))")
                .singeeTextStyle(.stageValue)
                .foregroundStyle(.secondary)
            Text("→")
                .singeeTextStyle(.stageLabel)
                .foregroundStyle(.tertiary)
            Text("\(L10n.tr("shared.trim.end_label")) \(SingeeSessionStore.formatDuration(seconds: effectiveEnd))")
                .singeeTextStyle(.stageValue)
                .foregroundStyle(.secondary)
            Text("· \(L10n.tr("shared.trim.duration_label")) \(SingeeSessionStore.formatDuration(seconds: clipDur))")
                .singeeTextStyle(.stageValue)
                .foregroundStyle(SingeeColor.warning)

            Spacer(minLength: SingeeSpacing.s)

            Button(L10n.tr("shared.trim.set_start")) {
                let newStart = min(displayedTime, max(0, effectiveEnd - 0.25))
                store.updateTrimRange(startSec: newStart, endSec: store.mixTrimEndSec, commit: true)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)

            Button(L10n.tr("shared.trim.set_end")) {
                let newEnd = max(displayedTime, min(total, store.mixTrimStartSec + 0.25))
                store.updateTrimRange(startSec: store.mixTrimStartSec, endSec: newEnd, commit: true)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)

            Button(L10n.tr("shared.trim.preview")) {
                store.previewTrimRange()
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)

            Button(L10n.tr("action.reset")) {
                store.resetTrimRange()
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .disabled(!store.hasActiveTrim)
        }
        .singeeStageSurface(.inset, padding: SingeeSpacing.s)
    }
}
#endif
