// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeApple
import SwiftUI
import UniformTypeIdentifiers

/// Clean, minimalist iOS 27 studio recording screen backed by `IOSAudioEngine`
/// (RemoteIO + SingeeRT + iOS 27 `ScreenCaptureKit` background audio capture).
///
/// Renders ONLY iOS-capable accompaniment modes from `store.availableModes` and omits
/// mobile vocal ear-return controls per authoritative `PlatformCapabilities.liveVocalMonitoring == false`.
struct IOSRecordView: View {
    let store: IOSSessionStore

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale

    @State private var showAccompanimentImporter = false
    @State private var showBgmVolumeSheet = false
    @State private var vocalWaveHistory: [Float] = Array(repeating: 0, count: 64)
    @State private var bgmWaveHistory: [Float] = Array(repeating: 0, count: 64)

    private static let minTouchTarget: CGFloat = SingeeSpacing.xxl + SingeeSpacing.m // 44pt
    private static let transportCircleSize: CGFloat = SingeeSpacing.xxl * 2 // 64pt (matches SingeeRecordButtonStyle on iOS)
    private static let sideCircleSize: CGFloat = SingeeSpacing.xxl + SingeeSpacing.l // 48pt

    private var hasBgmCaptureLane: Bool {
        store.selectedMode == .filePlayback || store.selectedMode == .replaykitBroadcast
    }

    private var isLiveStageActive: Bool {
        store.isMonitoring || store.isRecording || store.isSystemBroadcastActive
    }

    private var displayedDurationText: String {
        store.isRecording ? store.recordedDurationText : "00:00.0"
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 0) {
                        topContextBar
                            .padding(.horizontal, SingeeSpacing.l)
                            .padding(.top, SingeeSpacing.s)

                        modeContextStrip
                            .padding(.horizontal, SingeeSpacing.l)
                            .padding(.top, SingeeSpacing.s)

                        Spacer(minLength: SingeeSpacing.l)

                        heroTimerAndWaveform
                            .padding(.horizontal, SingeeSpacing.l)

                        Spacer(minLength: SingeeSpacing.l)

                        bottomTransportBar
                            .padding(.horizontal, SingeeSpacing.xl)
                            .padding(.bottom, SingeeSpacing.l)
                    }
                    .frame(maxWidth: .infinity, minHeight: geo.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .background(SingeeColor.stageCanvas)
            .navigationTitle(L10n.tr("record.title"))
            .navigationBarTitleDisplayMode(.inline)
            .fileImporter(
                isPresented: $showAccompanimentImporter,
                allowedContentTypes: [.audio, .movie, .mpeg4Movie, .quickTimeMovie]
            ) { result in
                switch result {
                case let .success(url):
                    Task {
                        await store.loadAccompaniment(url: url)
                    }
                case .failure:
                    break
                }
            }
            .sheet(isPresented: $showBgmVolumeSheet) {
                IOSBgmVolumeSheet(store: store)
            }
            .task(id: isLiveStageActive) {
                guard isLiveStageActive else {
                    vocalWaveHistory = Array(repeating: 0, count: 64)
                    bgmWaveHistory = Array(repeating: 0, count: 64)
                    return
                }
                while !Task.isCancelled {
                    let rawVocal = store.telemetry.vocalPeak
                    let vocalSample = min(max(rawVocal.isFinite ? rawVocal : 0, 0), 1)
                    let bgmSample: Float
                    if hasBgmCaptureLane {
                        let rawBgm = store.telemetry.bgmPeak
                        bgmSample = min(max(rawBgm.isFinite ? rawBgm : 0, 0), 1)
                    } else {
                        bgmSample = 0
                    }

                    if vocalWaveHistory.count >= 64 {
                        vocalWaveHistory.removeFirst(vocalWaveHistory.count - 63)
                    }
                    vocalWaveHistory.append(vocalSample)

                    if bgmWaveHistory.count >= 64 {
                        bgmWaveHistory.removeFirst(bgmWaveHistory.count - 63)
                    }
                    bgmWaveHistory.append(bgmSample)

                    try? await Task.sleep(for: .milliseconds(60))
                }
            }
        }
    }

    // MARK: - Minimal Top Bar (Audio Output Pill + Tucked Mode Menu)

    private var topContextBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: SingeeSpacing.s) {
                routeStatusBadge
                    .fixedSize()

                if store.telemetry.vocalClipped && (store.isRecording || store.isMonitoring) {
                    clippingStatusBadge
                        .fixedSize()
                }

                Spacer(minLength: SingeeSpacing.s)

                if store.availableModes.count > 1 {
                    modeSelectorMenu
                        .fixedSize()
                }
            }

            VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                HStack(spacing: SingeeSpacing.s) {
                    routeStatusBadge
                    if store.telemetry.vocalClipped && (store.isRecording || store.isMonitoring) {
                        clippingStatusBadge
                    }
                    Spacer(minLength: 0)
                }

                if store.availableModes.count > 1 {
                    modeSelectorMenu
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var routeStatusBadge: some View {
        SingeeStatusBadge(
            cleanRouteName,
            kind: routeBadgeKind,
            systemImage: routeSystemImage
        )
        .lineLimit(1)
        .frame(minHeight: Self.minTouchTarget)
    }

    private var clippingStatusBadge: some View {
        SingeeStatusBadge(
            L10n.tr("ios.record.volume_clipping"),
            kind: .danger,
            systemImage: "exclamationmark.octagon.fill"
        )
        .lineLimit(1)
        .frame(minHeight: Self.minTouchTarget)
    }

    private var modeSelectorMenu: some View {
        let isDefaultMode = (store.selectedMode == .replaykitBroadcast)
        let chipTitle = store.selectedMode.shortSegmentTitle
        let modeIcon: String = switch store.selectedMode {
        case .replaykitBroadcast: "waveform"
        case .filePlayback: "music.note.list"
        case .externalMixVocalOnly: "mic.fill"
        }

        return Menu {
            ForEach(store.availableModes) { mode in
                Button {
                    store.switchMode(mode)
                } label: {
                    let itemTitle = mode == .replaykitBroadcast
                        ? L10n.tr("ios.record.mode.system_capture_default")
                        : mode.shortSegmentTitle
                    if store.selectedMode == mode {
                        Label(itemTitle, systemImage: "checkmark")
                    } else {
                        Text(itemTitle)
                    }
                }
            }
        } label: {
            HStack(spacing: SingeeSpacing.xs) {
                Image(systemName: modeIcon)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isDefaultMode ? Color.secondary : SingeeColor.brand)
                    .accessibilityHidden(true)

                Text(chipTitle)
                    .singeeTextStyle(.captionEmphasized)
                    .foregroundStyle(isDefaultMode ? Color.primary : SingeeColor.brand)
                    .lineLimit(1)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, SingeeSpacing.m)
            .padding(.vertical, SingeeSpacing.xs)
            .frame(minHeight: SingeeSpacing.xxl)
            .background(
                isDefaultMode
                    ? SingeeColor.stageSurface
                    : SingeeColor.brand.opacity(SingeeOpacity.subtle),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isDefaultMode
                            ? SingeeColor.stageBorder
                            : SingeeColor.brand.opacity(SingeeOpacity.muted),
                        lineWidth: 1
                    )
            )
            .frame(minHeight: Self.minTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.isRecording || store.isLoadingAccompaniment)
        .opacity((store.isRecording || store.isLoadingAccompaniment) ? SingeeOpacity.disabled : 1.0)
        .accessibilityIdentifier("ios-mode-menu")
        .accessibilityLabel(L10n.tr("ios.record.mode_menu_a11y"))
    }

    // MARK: - Lightweight Contextual Strip

    @ViewBuilder
    private var modeContextStrip: some View {
        switch store.selectedMode {
        case .replaykitBroadcast:
            EmptyView()

        case .filePlayback:
            filePlaybackStrip

        case .externalMixVocalOnly:
            Text(L10n.tr("ios.record.external_vocal_only_hint"))
                .singeeTextStyle(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, SingeeSpacing.xs)
        }
    }

    private var filePlaybackStrip: some View {
        VStack(spacing: SingeeSpacing.s) {
            if let fileName = store.loadedFileName {
                let fileMeta = HStack(spacing: SingeeSpacing.m) {
                    Image(systemName: "music.note")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SingeeColor.bgm)
                        .frame(width: SingeeSpacing.xl + SingeeSpacing.xs, height: SingeeSpacing.xl + SingeeSpacing.xs)
                        .background(SingeeColor.bgm.opacity(SingeeOpacity.subtle), in: Circle())
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                        Text(fileName)
                            .singeeTextStyle(.footnote)
                            .fontWeight(.semibold)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        HStack(spacing: SingeeSpacing.s) {
                            if let dur = store.loadedFileDurationSec {
                                Text(IOSSessionStore.formatDuration(seconds: dur))
                                    .singeeTextStyle(.stageValue)
                                    .foregroundStyle(.secondary)
                            }
                            if store.loadedFileUsingInstrumental {
                                SingeeStatusBadge(
                                    L10n.tr("record.badge.instrumental"),
                                    kind: .success,
                                    systemImage: "checkmark.circle.fill"
                                )
                            }
                        }
                    }
                }

                let fileActionButtons = HStack(spacing: SingeeSpacing.s) {
                    if store.supportsCoreAI && !store.isSeparatingLoadedFile {
                        if store.loadedFileUsingInstrumental {
                            Button {
                                Task { await store.restoreOriginalLoadedFile() }
                            } label: {
                                Text(L10n.tr("record.track.original"))
                            }
                            .buttonStyle(.singeeSecondary)
                            .controlSize(.small)
                            .frame(minHeight: Self.minTouchTarget)
                            .contentShape(Rectangle())
                            .disabled(store.isRecording)
                        } else {
                            Button {
                                store.requestSeparateLoadedFile()
                            } label: {
                                Text(L10n.tr("editor.accompaniment.remove_vocals"))
                            }
                            .buttonStyle(.singeePrimary)
                            .controlSize(.small)
                            .frame(minHeight: Self.minTouchTarget)
                            .contentShape(Rectangle())
                            .disabled(store.isRecording || store.isSeparatingStem)
                        }
                    }

                    Button {
                        showAccompanimentImporter = true
                    } label: {
                        Text(L10n.tr("action.change"))
                    }
                    .buttonStyle(.singeeSecondary)
                    .controlSize(.small)
                    .frame(minHeight: Self.minTouchTarget)
                    .contentShape(Rectangle())
                    .disabled(store.isRecording || store.isLoadingAccompaniment || store.isSeparatingLoadedFile)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: SingeeSpacing.s) {
                        fileMeta
                        Spacer(minLength: SingeeSpacing.xs)
                        fileActionButtons
                            .fixedSize()
                    }

                    VStack(alignment: .leading, spacing: SingeeSpacing.s) {
                        fileMeta
                        HStack(spacing: SingeeSpacing.s) {
                            Spacer(minLength: 0)
                            fileActionButtons
                        }
                    }
                }
                .singeeStageSurface(.card, padding: SingeeSpacing.m)

                if store.isSeparatingLoadedFile {
                    HStack(spacing: SingeeSpacing.s) {
                        ProgressView(value: min(max(store.stemProgress, 0), 1), total: 1.0)
                        Button {
                            store.cancelStemSeparation()
                        } label: {
                            Text(L10n.tr("action.cancel"))
                        }
                        .buttonStyle(.singeeSecondary)
                        .controlSize(.small)
                        .frame(minHeight: Self.minTouchTarget)
                        .contentShape(Rectangle())
                    }
                    .singeeStageSurface(.inset, padding: SingeeSpacing.s)
                }
            } else {
                VStack(spacing: SingeeSpacing.s) {
                    Button {
                        showAccompanimentImporter = true
                    } label: {
                        HStack(spacing: SingeeSpacing.s) {
                            if store.isLoadingAccompaniment {
                                ProgressView().controlSize(.small)
                                Text(L10n.tr("ios.record.parsing_audio"))
                            } else {
                                Image(systemName: "plus.circle.fill")
                                Text(L10n.tr("ios.record.import_bgm_button"))
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.singeePrimary)
                    .disabled(store.isRecording || store.isLoadingAccompaniment)

                    Button {
                        Task {
                            await store.loadDemoAccompaniment()
                        }
                    } label: {
                        Label(L10n.tr("ios.record.try_demo_button"), systemImage: "waveform.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.singeeSecondary)
                    .disabled(store.isRecording || store.isLoadingAccompaniment)
                    .accessibilityIdentifier("ios-btn-try-demo-bgm")
                }
                .singeeStageSurface(.card, padding: SingeeSpacing.m)
            }
        }
    }

    // MARK: - Center Hero Timer & Calm Waveform

    private var heroTimerAndWaveform: some View {
        VStack(spacing: SingeeSpacing.l) {
            VStack(spacing: SingeeSpacing.s) {
                if store.isRecording {
                    SingeeStatusBadge(
                        L10n.tr("ios.record.status_recording"),
                        kind: .danger,
                        systemImage: "record.circle.fill"
                    )
                } else if store.isMonitoring {
                    SingeeStatusBadge(
                        L10n.tr("ios.record.status_mic_check"),
                        kind: .success,
                        systemImage: "mic.fill"
                    )
                } else {
                    Text(" ")
                        .singeeTextStyle(.caption)
                        .accessibilityHidden(true)
                }

                Text(displayedDurationText)
                    .singeeTextStyle(.heroTimer)
                    .foregroundStyle(store.isRecording ? SingeeColor.record : Color.primary)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .accessibilityLabel(L10n.tr("record.timer.a11y_label"))
                    .accessibilityValue(spokenElapsedTime(from: displayedDurationText))
                    .accessibilityAddTraits(.updatesFrequently)
            }

            IOSCleanLiveWaveformView(
                vocalSamples: vocalWaveHistory,
                bgmSamples: bgmWaveHistory,
                isActive: isLiveStageActive,
                isRecording: store.isRecording,
                showBgmLane: hasBgmCaptureLane
            )
            .frame(height: hasBgmCaptureLane ? 172 : 120)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(
                hasBgmCaptureLane
                    ? L10n.tr("record.waveform_accessibility")
                    : L10n.tr("record.waveform.a11y_label")
            )
        }
    }

    // MARK: - Balanced Studio Transport Cluster

    private var bottomTransportBar: some View {
        let sideSlotWidth: CGFloat = dynamicTypeSize.isAccessibilitySize ? 104 : 84
        let clusterSpacing: CGFloat = dynamicTypeSize.isAccessibilitySize ? SingeeSpacing.m : SingeeSpacing.xl

        return VStack(spacing: SingeeSpacing.xs) {
            HStack(alignment: .center, spacing: clusterSpacing) {
                // Left: Mic level preview
                iosTransportSideButton(
                    systemImage: store.isMonitoring ? "mic.fill" : "mic",
                    isActive: store.isMonitoring,
                    activeTint: SingeeColor.successText,
                    activeFill: SingeeColor.success.opacity(SingeeOpacity.muted),
                    isDisabled: !store.canToggleAudio || store.isRecording,
                    accessibilityId: "ios-btn-mic-check",
                    accessibilityLabel: store.isMonitoring
                        ? L10n.tr("ios.record.mic_check_active")
                        : L10n.tr("record.mic_check")
                ) {
                    Task { await store.toggleMonitoring() }
                }
                .frame(width: sideSlotWidth, height: Self.transportCircleSize)

                // Center: Hardware Record / Stop button (directly initiates capture in broadcast mode)
                Button {
                    Task { await store.toggleRecording() }
                } label: {
                    Text(
                        store.isRecording
                            ? L10n.tr("ios.record.stop_recording_a11y")
                            : L10n.tr("ios.record.start_recording_a11y")
                    )
                }
                .buttonStyle(.singeeRecord(isRecording: store.isRecording))
                .overlay {
                    if store.isFinishingRecording {
                        ProgressView()
                            .tint(.white)
                            .allowsHitTesting(false)
                    }
                }
                .disabled(!store.canToggleAudio)
                .accessibilityIdentifier("ios-btn-record-toggle")
                .accessibilityLabel(
                    store.isRecording
                        ? L10n.tr("ios.record.stop_recording_a11y")
                        : L10n.tr("ios.record.start_recording_a11y")
                )

                // Right: Contextual control (symmetric spacer in system capture & vocal-only modes)
                rightTransportControl
                    .frame(width: sideSlotWidth, height: Self.transportCircleSize)
            }
            .frame(maxWidth: .infinity, alignment: .center)

            HStack(alignment: .top, spacing: clusterSpacing) {
                Text(store.isMonitoring ? L10n.tr("ios.record.mic_check_active") : L10n.tr("record.mic_check"))
                    .singeeTextStyle(.captionEmphasized)
                    .foregroundStyle(store.isMonitoring ? SingeeColor.successText : Color.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .frame(width: sideSlotWidth)

                Color.clear
                    .frame(width: Self.transportCircleSize, height: 1)
                    .accessibilityHidden(true)

                if store.selectedMode == .filePlayback {
                    Text(L10n.tr("ios.record.bgm_volume"))
                        .singeeTextStyle(.captionEmphasized)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .frame(width: sideSlotWidth)
                } else {
                    Color.clear
                        .frame(width: sideSlotWidth, height: 1)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func iosTransportSideButton(
        systemImage: String,
        isActive: Bool,
        activeTint: Color,
        activeFill: Color,
        idleTint: Color = .primary,
        isDisabled: Bool = false,
        accessibilityId: String,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(
                    (isActive ? activeTint : idleTint)
                        .opacity(isDisabled ? SingeeOpacity.disabled : 1.0)
                )
                .frame(width: Self.sideCircleSize, height: Self.sideCircleSize)
                .background(
                    isActive ? activeFill : SingeeColor.stageSurface,
                    in: Circle()
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            isActive ? activeTint : SingeeColor.stageBorder,
                            lineWidth: 1
                        )
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityIdentifier(accessibilityId)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    @ViewBuilder
    private var rightTransportControl: some View {
        switch store.selectedMode {
        case .filePlayback:
            iosTransportSideButton(
                systemImage: "speaker.wave.2.fill",
                isActive: false,
                activeTint: SingeeColor.bgm,
                activeFill: SingeeColor.bgm.opacity(SingeeOpacity.subtle),
                idleTint: SingeeColor.bgm,
                accessibilityId: "ios-btn-bgm-volume",
                accessibilityLabel: L10n.tr("ios.record.bgm_volume_a11y")
            ) {
                showBgmVolumeSheet = true
            }

        case .replaykitBroadcast, .externalMixVocalOnly:
            Color.clear
                .accessibilityHidden(true)
        }
    }

    // MARK: - Helpers

    private func spokenElapsedTime(from stopwatch: String) -> String {
        let parts = stopwatch.split(separator: ":")
        guard parts.count == 2, let minutes = Int(parts[0]) else {
            return stopwatch
        }
        let secParts = parts[1].split(separator: ".")
        guard let seconds = secParts.first.flatMap({ Int($0) }) else {
            return stopwatch
        }
        let totalSeconds = minutes * 60 + seconds
        let allowedUnits: Set<Duration.UnitsFormatStyle.Unit> = minutes > 0 ? [.minutes, .seconds] : [.seconds]
        return Duration.seconds(totalSeconds)
            .formatted(
                .units(allowed: allowedUnits, width: .wide)
                    .locale(locale)
            )
    }

    private var routeSystemImage: String {
        switch store.health.routeKind {
        case .wiredHeadphones: "headphones"
        case .bluetooth: "airpodspro"
        case .builtInSpeaker: "speaker.wave.2.fill"
        }
    }

    private var routeBadgeKind: SingeeStatusBadge.Kind {
        switch store.health.routeKind {
        case .wiredHeadphones: .success
        case .bluetooth: .warning
        case .builtInSpeaker: .neutral
        }
    }

    private var cleanRouteName: String {
        IOSSessionStore.localizedOutputRouteName(for: store.health, detailedBuiltIn: false)
    }
}

/// Calm, minimalist iOS live waveform on the studio stage surface with icon+text
/// `SingeeTrackLabel` track identity.
private struct IOSCleanLiveWaveformView: View {
    let vocalSamples: [Float]
    let bgmSamples: [Float]
    let isActive: Bool
    let isRecording: Bool
    let showBgmLane: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SingeeRadius.large, style: .continuous)

        VStack(spacing: 0) {
            waveformLane(
                track: .vocal,
                samples: vocalSamples
            )

            if showBgmLane {
                Rectangle()
                    .fill(SingeeColor.stageDivider)
                    .frame(height: 1)
                    .padding(.horizontal, SingeeSpacing.m)

                waveformLane(
                    track: .bgm,
                    samples: bgmSamples
                )
            }
        }
        .singeeStageSurface(.card, padding: 0)
        .overlay {
            if isRecording {
                shape.strokeBorder(
                    SingeeColor.vocal.opacity(SingeeOpacity.medium),
                    lineWidth: 1.5
                )
            }
        }
    }

    private func waveformLane(track: SingeeTrack, samples: [Float]) -> some View {
        let scheme = colorScheme
        let active = isActive
        let tint = track.graphicColor

        return ZStack(alignment: .topLeading) {
            Canvas { context, size in
                guard size.width > 0, size.height > 0 else { return }
                let midY = size.height / 2
                let count = samples.count
                guard count > 0 else { return }

                let horizInset: CGFloat = SingeeSpacing.m
                let usableW = max(1, size.width - horizInset * 2)
                let step = usableW / CGFloat(count)
                let barW = max(2.0, min(3.4, step * 0.56))
                let maxHalf = max(3, (size.height - SingeeSpacing.xl) / 2)

                let axisRect = CGRect(x: horizInset, y: midY - 0.5, width: usableW, height: 1)
                context.fill(
                    Path(axisRect),
                    with: .color(Color.primary.opacity(scheme == .dark ? 0.08 : 0.06))
                )

                for i in 0..<count {
                    let s = samples[i]
                    let raw = s.isFinite ? Double(min(max(s, 0), 1)) : 0
                    let shaped = sqrt(raw)
                    let halfH = max(1.8, CGFloat(shaped) * maxHalf)
                    let x = horizInset + CGFloat(i) * step + (step - barW) / 2
                    let rect = CGRect(x: x, y: midY - halfH, width: barW, height: halfH * 2)
                    let alpha: Double = raw < 0.006
                        ? (scheme == .dark ? 0.24 : SingeeOpacity.muted)
                        : (active ? 0.90 : SingeeOpacity.medium)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: barW / 2),
                        with: .color(tint.opacity(alpha))
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(true)

            SingeeTrackLabel(track)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .padding(.horizontal, SingeeSpacing.m)
                .padding(.top, SingeeSpacing.s)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Compact native sheet for local file accompaniment playback volume only.
/// Vocal ear-return is authoritatively disabled on mobile platforms.
private struct IOSBgmVolumeSheet: View {
    let store: IOSSessionStore

    @Environment(\.dismiss) private var dismiss
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    private var currentAppearance: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    private var bgmGainBinding: Binding<Double> {
        Binding(
            get: { Double(store.bgmMonitorGain) },
            set: { store.setBgmMonitorGain(Float($0)) }
        )
    }

    var body: some View {
        SingeeSheetScaffold(
            title: L10n.tr("ios.record.bgm_volume"),
            content: {
                Form {
                    Section {
                        SingeeParameterRow(
                            L10n.tr("ios.record.bgm_playback_volume_title"),
                            value: "\(Int((store.bgmMonitorGain * 100).rounded()))%"
                        ) {
                            StudioFaderSlider(
                                value: bgmGainBinding,
                                range: 0...2.0,
                                defaultMark: 1.0,
                                snapEpsilon: 0.04,
                                tint: SingeeColor.bgm,
                                isEnabled: true,
                                accessibilityId: "ios-slider-bgm-monitor-gain",
                                accessibilityTitle: L10n.tr("ios.record.bgm_playback_volume_title")
                            )
                        }
                    } header: {
                        SingeeTrackLabel(.bgm)
                    } footer: {
                        Text(L10n.tr("ios.record.bgm_playback_volume_subtitle"))
                    }
                }
            },
            primary: SingeeSheetAction(L10n.tr("action.done")) {
                dismiss()
            }
        )
        .preferredColorScheme(currentAppearance.preferredColorScheme)
        .presentationDetents([.height(260), .medium])
        .presentationDragIndicator(.visible)
    }
}
#endif
