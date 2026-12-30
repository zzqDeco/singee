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

        VStack(alignment: .leading, spacing: SingeeSpacing.s) {
            SingeeSectionHeader(SingeeEditorSection.quickOptimize.title)

            if store.isAnyAIBusyForSelectedProject {
                let stageInfo = activeAIStageInfo(for: project.projectId)
                AIStageStepperBar(
                    activeStageIndex: stageInfo.index,
                    progress: stageInfo.progress,
                    statusText: store.selectedProjectAIStatusText,
                    cancelAccessibilityId: "ios-ai-cancel",
                    onCancel: { store.cancelAllAIForSelectedProject() }
                )
            } else {
                HStack(spacing: SingeeSpacing.m) {
                    Image(systemName: "wand.and.stars")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(SingeeColor.brand)
                        .frame(width: 36, height: 36)
                        .background(SingeeColor.brand.opacity(SingeeOpacity.subtle), in: Circle())
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                        Text(L10n.tr("ios.editor.smart_optimize.title"))
                            .singeeTextStyle(.bodyEmphasized)
                        Text(L10n.tr("ios.editor.smart_optimize.subtitle"))
                            .singeeTextStyle(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: SingeeSpacing.s)

                    if alreadyProcessed {
                        Button(L10n.tr("ios.editor.smart_optimize.rerun")) {
                            store.processAllAIForSelectedProject()
                        }
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                        .disabled(store.isExporting)
                    } else {
                        Button(L10n.tr("ios.editor.smart_optimize.run")) {
                            store.processAllAIForSelectedProject()
                        }
                        .buttonStyle(.borderedProminent)
                        .frame(minHeight: 44)
                        .disabled(store.isExporting)
                    }
                }
                .singeeStageSurface(.card)
            }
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
