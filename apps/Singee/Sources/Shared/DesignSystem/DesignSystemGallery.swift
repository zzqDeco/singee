// SPDX-License-Identifier: Apache-2.0

import SwiftUI

/// Living catalog of Singee design tokens, reference components, and feedback patterns.
struct DesignSystemGallery: View {
    @State private var isRecording = false
    @State private var sliderValue: Double = 0.62
    @State private var isDrawerExpanded = true
    @State private var showSheetPreview = false
    @State private var feedbackCenter = SingeeFeedbackCenter()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SingeeSpacing.xl) {
                colorsSection
                typographySection
                spacingAndRadiusSection
                stageSurfaceSection
                controlsSection
                badgesAndTracksSection
                editorSectionsSection
                feedbackSection
                emptyStateSection
            }
            .padding(SingeeSpacing.l)
        }
        .singeeToastHost(feedbackCenter)
        .singeeFatalAlertHost(feedbackCenter)
        .sheet(isPresented: $showSheetPreview) {
            SingeeSheetScaffold(
                title: "Sheet Scaffold",
                content: {
                    Form {
                        Section {
                            SingeeTrackLabel(.vocal)
                            SingeeTrackLabel(.bgm)
                        }
                    }
                },
                primary: SingeeSheetAction("Apply", accessibilityIdentifier: "gallery-sheet-apply") {
                    showSheetPreview = false
                    feedbackCenter.show(SingeeToast(message: "Applied changes", kind: .success))
                },
                onCancel: {
                    showSheetPreview = false
                },
                cancelAccessibilityIdentifier: "gallery-sheet-cancel"
            )
            #if os(macOS)
            .frame(minWidth: 360, minHeight: 240)
            #endif
        }
    }

    private var colorsSection: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            SingeeSectionHeader("Colors", subtitle: "Semantic brand, track, status, and stage surface tokens")

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: SingeeSpacing.s)], spacing: SingeeSpacing.s) {
                swatch("brand", SingeeColor.brand)
                swatch("onBrand", SingeeColor.onBrand)
                swatch("vocal", SingeeColor.vocal)
                swatch("vocalText", SingeeColor.vocalText)
                swatch("bgm", SingeeColor.bgm)
                swatch("bgmText", SingeeColor.bgmText)
                swatch("record", SingeeColor.record)
                swatch("danger", SingeeColor.danger)
                swatch("success", SingeeColor.success)
                swatch("warning", SingeeColor.warning)
                swatch("onWarning", SingeeColor.onWarning)
                swatch("stageCanvas", SingeeColor.stageCanvas)
                swatch("stageSurface", SingeeColor.stageSurface)
                swatch("stageInset", SingeeColor.stageInset)
                swatch("stageBorder", SingeeColor.stageBorder)
                swatch("stageDivider", SingeeColor.stageDivider)
            }
        }
    }

    private func swatch(_ name: String, _ color: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
        return VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
            shape
                .fill(color)
                .frame(height: SingeeSpacing.xxl)
                .overlay(shape.strokeBorder(SingeeColor.stageBorder, lineWidth: 1))

            Text(name)
                .singeeTextStyle(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var typographySection: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            SingeeSectionHeader("Typography", subtitle: "Dynamic Type shell roles and capped stage readouts")

            VStack(alignment: .leading, spacing: SingeeSpacing.s) {
                Text("Screen Title").singeeTextStyle(.screenTitle)
                Text("Section Title").singeeTextStyle(.sectionTitle)
                Text("Body copy for primary content").singeeTextStyle(.body)
                Text("Body Emphasized").singeeTextStyle(.bodyEmphasized)
                Text("Caption text").singeeTextStyle(.caption)
                Text("Caption Emphasized").singeeTextStyle(.captionEmphasized)
                Text("Footnote text").singeeTextStyle(.footnote)
                Text("STAGE LABEL").singeeTextStyle(.stageLabel)
                Text("-12.4 dB · +14 ct").singeeTextStyle(.stageValue)
                Text("01:23.4").singeeTextStyle(.heroTimer)
            }

            VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                Text("Stage roles capped at .xxLarge (rendered under .accessibility3)")
                    .singeeTextStyle(.caption)
                    .foregroundStyle(.secondary)
                Text("STAGE LABEL").singeeTextStyle(.stageLabel)
                Text("-12.4 dB · +14 ct").singeeTextStyle(.stageValue)
                Text("01:23.4").singeeTextStyle(.heroTimer)
            }
            .dynamicTypeSize(.accessibility3)
            .singeeStageSurface(.inset)
        }
    }

    private var spacingAndRadiusSection: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            SingeeSectionHeader("Spacing, Radius & Opacity", subtitle: "4pt grid and concentric inner radii")

            VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                spacingBar("xxs (2)", SingeeSpacing.xxs)
                spacingBar("xs (4)", SingeeSpacing.xs)
                spacingBar("s (8)", SingeeSpacing.s)
                spacingBar("m (12)", SingeeSpacing.m)
                spacingBar("l (16)", SingeeSpacing.l)
                spacingBar("xl (24)", SingeeSpacing.xl)
                spacingBar("xxl (32)", SingeeSpacing.xxl)
            }

            HStack(spacing: SingeeSpacing.m) {
                let outer = RoundedRectangle(cornerRadius: SingeeRadius.large, style: .continuous)
                let innerRadius = SingeeRadius.concentric(outer: SingeeRadius.large, padding: SingeeSpacing.xs)
                let inner = RoundedRectangle(cornerRadius: innerRadius, style: .continuous)

                outer
                    .fill(SingeeColor.stageSurface)
                    .frame(width: 96, height: 64)
                    .overlay(outer.strokeBorder(SingeeColor.stageBorder, lineWidth: 1))
                    .overlay {
                        inner
                            .fill(SingeeColor.brand.opacity(SingeeOpacity.muted))
                            .padding(SingeeSpacing.xs)
                            .overlay(
                                Text("r=\(Int(innerRadius))")
                                    .singeeTextStyle(.stageValue)
                                    .foregroundStyle(.primary)
                            )
                    }

                VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                    Text("Opacity Scale").singeeTextStyle(.captionEmphasized)
                    HStack(spacing: SingeeSpacing.xs) {
                        opacityChip(SingeeOpacity.subtle)
                        opacityChip(SingeeOpacity.muted)
                        opacityChip(SingeeOpacity.medium)
                        opacityChip(SingeeOpacity.disabled)
                        opacityChip(SingeeOpacity.strong)
                    }
                }
            }
        }
    }

    private func spacingBar(_ label: String, _ value: CGFloat) -> some View {
        HStack(spacing: SingeeSpacing.s) {
            Text(label)
                .singeeTextStyle(.caption)
                .monospacedDigit()
                .frame(width: 64, alignment: .leading)
                .foregroundStyle(.secondary)

            RoundedRectangle(cornerRadius: SingeeRadius.small, style: .continuous)
                .fill(SingeeColor.brand)
                .frame(width: value * 4, height: SingeeSpacing.s)
        }
    }

    private func opacityChip(_ opacity: Double) -> some View {
        RoundedRectangle(cornerRadius: SingeeRadius.small, style: .continuous)
            .fill(SingeeColor.brand.opacity(opacity))
            .frame(width: SingeeSpacing.xl, height: SingeeSpacing.xl)
            .overlay(
                Text(String(format: "%.2f", opacity))
                    .singeeTextStyle(.stageValue)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
            )
    }

    private var stageSurfaceSection: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            SingeeSectionHeader("Stage Surfaces", subtitle: "Reserved for waveform, meter, and mixer stage regions")

            VStack(alignment: .leading, spacing: SingeeSpacing.s) {
                Text("Card surface (.card)")
                    .singeeTextStyle(.bodyEmphasized)

                Text("Inset surface (.inset)")
                    .singeeTextStyle(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .singeeStageSurface(.inset)
            }
            .singeeStageSurface(.card)
        }
    }

    private var controlsSection: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            SingeeSectionHeader("Buttons & Controls")

            HStack(spacing: SingeeSpacing.m) {
                Button {
                    isRecording.toggle()
                } label: {
                    Text(isRecording ? "Stop" : "Record")
                }
                .buttonStyle(.singeeRecord(isRecording: isRecording))
                .accessibilityLabel(isRecording ? "Stop Recording" : "Start Recording")

                Button("Primary (AA)") {
                    showSheetPreview = true
                }
                .buttonStyle(.singeePrimary)

                Button("Disabled") {}
                    .buttonStyle(.singeePrimary)
                    .disabled(true)

                Button("Secondary") {}
                    .buttonStyle(.bordered)

                Button("Delete", role: .destructive) {}
            }

            HStack(spacing: SingeeSpacing.s) {
                Label("Active Warning", systemImage: "exclamationmark.triangle.fill")
                    .singeeTextStyle(.captionEmphasized)
                    .foregroundStyle(SingeeColor.onWarning)
                    .padding(.horizontal, SingeeSpacing.m)
                    .padding(.vertical, SingeeSpacing.xs)
                    .background(SingeeColor.warning, in: Capsule())
            }

            SingeeParameterRow("Vocal Gain", value: String(format: "%+.1f dB", (sliderValue - 0.5) * 24)) {
                Slider(value: $sliderValue, in: 0...1)
            }

            SingeeDisclosureDrawer(
                "Advanced Parameters",
                isExpanded: $isDrawerExpanded,
                accessibilityIdentifier: "gallery-advanced-drawer"
            ) {
                SingeeParameterRow("Pitch Correction", value: "65%") {
                    Slider(value: .constant(0.65), in: 0...1)
                }
            }
        }
    }

    private var badgesAndTracksSection: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            SingeeSectionHeader("Status Badges & Track Labels")

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: SingeeSpacing.s)], spacing: SingeeSpacing.s) {
                SingeeStatusBadge("Neutral", kind: .neutral)
                SingeeStatusBadge("Brand", kind: .brand)
                SingeeStatusBadge("Success", kind: .success)
                SingeeStatusBadge("Warning", kind: .warning)
                SingeeStatusBadge("Danger", kind: .danger)
                SingeeStatusBadge("Vocal", kind: .vocal)
                SingeeStatusBadge("BGM", kind: .bgm)
            }

            HStack(spacing: SingeeSpacing.l) {
                SingeeTrackLabel(.vocal)
                SingeeTrackLabel(.bgm)
            }
        }
    }

    private var editorSectionsSection: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            SingeeSectionHeader("Editor Sections (D10)")

            VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                ForEach(SingeeEditorSection.allCases) { section in
                    Label(section.title, systemImage: section.systemImage)
                        .singeeTextStyle(.body)
                }
            }
        }
    }

    private var feedbackSection: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            SingeeSectionHeader("Feedback Tiers (D9)")

            SingeeInlineIssue(
                SingeeIssue(
                    id: "gallery_warning",
                    severity: .warning,
                    title: "Model pack required",
                    message: "Install the vocal polish pack to enable one-tap optimization.",
                    recovery: .downloadModelPack(id: "polish-v1")
                ),
                onAction: { action in
                    feedbackCenter.show(SingeeToast(message: action.title, kind: .info))
                },
                onDismiss: {}
            )

            SingeeInlineIssue(
                SingeeIssue(
                    id: "gallery_error",
                    severity: .error,
                    title: "Microphone access denied",
                    message: "Allow microphone access in Privacy Settings to record.",
                    recovery: .openSystemPrivacy(.microphone)
                ),
                onAction: { action in
                    feedbackCenter.show(SingeeToast(message: action.title, kind: .info))
                }
            )

            HStack(spacing: SingeeSpacing.s) {
                Button("Show Success Toast") {
                    feedbackCenter.show(SingeeToast(message: "Take saved", kind: .success))
                }
                .buttonStyle(.bordered)

                Button("Present Fatal Alert") {
                    feedbackCenter.presentFatal(
                        SingeeFatalAlert(
                            id: "gallery_fatal",
                            title: "Recording Interrupted",
                            message: "The active audio device disconnected unexpectedly."
                        )
                    )
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var emptyStateSection: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            SingeeSectionHeader("Empty State")

            SingeeEmptyState(
                "No Recordings Yet",
                systemImage: "waveform",
                description: "Tap Record to capture your first dry vocal and backing track."
            ) {
                Button("Start Recording") {
                    isRecording = true
                }
                .buttonStyle(.singeePrimary)
            }
            .frame(minHeight: 180)
        }
    }
}

#Preview("Light") {
    DesignSystemGallery()
        .preferredColorScheme(.light)
}

#Preview("Dark") {
    DesignSystemGallery()
        .preferredColorScheme(.dark)
}

#Preview("Accessibility 3") {
    DesignSystemGallery()
        .dynamicTypeSize(.accessibility3)
}
