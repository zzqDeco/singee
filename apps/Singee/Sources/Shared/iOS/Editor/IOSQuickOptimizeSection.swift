// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import SingeeApple
import SingeeCore
import SwiftUI

/// One-tap offline AI optimization section; delegates active progress rendering to `AIStageStepperBar`.
struct IOSQuickOptimizeSection: View {
    let store: IOSSessionStore
    let project: SingeeCore.ProjectSummary

    var body: some View {
        let alreadyProcessed = project.hasBgmInstrumental || project.hasCleanVocal || project.hasPolishedVocal

        Group {
            if store.separatingProjectID == project.projectId || store.echoProjectID == project.projectId {
                let stageInfo = activeAIStageInfo(for: project.projectId)
                VStack(alignment: .leading, spacing: SingeeSpacing.m) {
                    SingeeSectionHeader(SingeeEditorSection.quickOptimize.title)
                    AIStageStepperBar(
                        activeStageIndex: stageInfo.index,
                        progress: stageInfo.progress,
                        statusText: store.selectedProjectAIStatusText,
                        cancelAccessibilityId: "ios-ai-cancel",
                        onCancel: { store.cancelAllAIForSelectedProject() }
                    )
                }
                .singeeStageSurface(.card, padding: SingeeSpacing.m)
            } else if store.polishingProjectID == project.projectId {
                HStack(spacing: SingeeSpacing.m) {
                    ProgressView()
                        .controlSize(.small)
                    Text(store.selectedProjectAIStatusText)
                        .singeeTextStyle(.captionEmphasized)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(role: .destructive) {
                        store.cancelAllAIForSelectedProject()
                    } label: {
                        Text(L10n.tr("action.cancel"))
                    }
                    .buttonStyle(.singeeSecondary(isDestructive: true))
                    .controlSize(.small)
                    .frame(minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("ios-ai-cancel")
                }
                .singeeStageSurface(.card, padding: SingeeSpacing.m)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: SingeeSpacing.m) {
                        optimizeHeaderSummary
                        optimizeActionButton(alreadyProcessed: alreadyProcessed, fullWidth: false)
                    }

                    VStack(alignment: .leading, spacing: SingeeSpacing.m) {
                        optimizeHeaderSummary
                        optimizeActionButton(alreadyProcessed: alreadyProcessed, fullWidth: true)
                    }
                }
                .singeeStageSurface(.card, padding: SingeeSpacing.m)
            }
        }
    }

    private var optimizeHeaderSummary: some View {
        HStack(spacing: SingeeSpacing.m) {
            Image(systemName: "wand.and.stars")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(SingeeColor.brand)
                .frame(width: SingeeSpacing.xxl + SingeeSpacing.xs, height: SingeeSpacing.xxl + SingeeSpacing.xs)
                .background(SingeeColor.brand.opacity(SingeeOpacity.subtle), in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                Text(SingeeEditorSection.quickOptimize.title)
                    .singeeTextStyle(.sectionTitle)
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)

                Text(L10n.tr("ios.editor.smart_optimize.subtitle"))
                    .singeeTextStyle(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func optimizeActionButton(alreadyProcessed: Bool, fullWidth: Bool) -> some View {
        let title = alreadyProcessed
            ? L10n.tr("editor.optimize.rerun")
            : L10n.tr("editor.optimize.action")
        let label = Text(title)
            .fixedSize(horizontal: !fullWidth, vertical: false)
            .frame(maxWidth: fullWidth ? .infinity : nil)

        if alreadyProcessed {
            Button {
                store.processAllAIForSelectedProject()
            } label: {
                label
            }
            .buttonStyle(.singeeSecondary)
            .disabled(store.isExporting || store.isExportingVinylVideo || store.isRecording)
            .accessibilityIdentifier("ios-btn-ai-process-all")
        } else {
            Button {
                store.processAllAIForSelectedProject()
            } label: {
                label
            }
            .buttonStyle(.singeePrimary)
            .disabled(store.isExporting || store.isExportingVinylVideo || store.isRecording)
            .accessibilityIdentifier("ios-btn-ai-process-all")
        }
    }

    private func activeAIStageInfo(for projectID: String) -> (index: Int, progress: Double?) {
        if store.separatingProjectID == projectID {
            return (0, store.stemProgress)
        }
        if store.echoProjectID == projectID {
            return (1, store.echoProgress)
        }
        return (2, nil)
    }
}
#endif
