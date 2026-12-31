// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import SingeeApple
import SingeeCore
import SwiftUI

struct MacQuickOptimizeSection: View {
    let store: SingeeSessionStore
    let project: SingeeCore.ProjectSummary

    var body: some View {
        let isSep = store.isSeparating(projectID: project.instanceKey)
        let isEcho = store.isCancellingEcho(projectID: project.instanceKey)
        let isPolishing = store.isPolishing(projectID: project.instanceKey)

        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            if isSep || isEcho || isPolishing {
                SingeeSectionHeader(SingeeEditorSection.quickOptimize.title)

                let activeStageIndex: Int = if isSep {
                    0
                } else if isEcho {
                    1
                } else {
                    2
                }

                let (statusText, combinedProgress): (String, Double?) = {
                    if isSep && isEcho {
                        let sepPct = Int((store.stemProgress * 100).rounded())
                        let echoPct = Int((store.echoProgress * 100).rounded())
                        return (
                            L10n.fmt("mac.projects.ai.both_progress", String(sepPct), String(echoPct)),
                            (store.stemProgress + store.echoProgress) / 2.0
                        )
                    } else if isSep {
                        return (
                            store.stemStatusText.isEmpty
                                ? L10n.tr("mac.projects.ai.separating_default")
                                : store.stemStatusText,
                            store.stemProgress
                        )
                    } else if isEcho {
                        return (
                            store.echoStatusText.isEmpty
                                ? L10n.tr("stage.ai.extracting_clean_vocal")
                                : store.echoStatusText,
                            store.echoProgress
                        )
                    } else {
                        return (L10n.tr("mac.projects.ai.polishing_default"), nil)
                    }
                }()

                AIStageStepperBar(
                    activeStageIndex: activeStageIndex,
                    progress: combinedProgress,
                    statusText: statusText,
                    cancelAccessibilityId: "btn-ai-cancel-all",
                    onCancel: {
                        store.cancelAllAIForSelectedProject()
                    }
                )
            } else {
                let alreadyProcessed = project.hasBgmInstrumental || project.hasCleanVocal || project.hasPolishedVocal
                let otherAIBusy = store.isSeparatingStem || store.isCancellingEcho || store.polishingProjectID != nil

                SingeeSectionHeader(
                    SingeeEditorSection.quickOptimize.title,
                    subtitle: store.supportsCoreAI
                        ? L10n.tr("mac.projects.ai.subtitle_coreai")
                        : L10n.tr("mac.projects.ai.subtitle_dsp")
                ) {
                    Button(
                        alreadyProcessed
                            ? L10n.tr("editor.optimize.rerun")
                            : L10n.tr("editor.optimize.action")
                    ) {
                        store.requestProcessAllAIForSelectedProject()
                    }
                    .buttonStyle(.singeePrimary)
                    .controlSize(.small)
                    .disabled(store.exportingProjectID == project.instanceKey || otherAIBusy)
                    .accessibilityIdentifier("btn-ai-process-all")
                    .help(
                        otherAIBusy
                            ? L10n.tr("mac.projects.ai.other_busy_help")
                            : L10n.tr("mac.projects.ai.optimize_help")
                    )
                }
            }
        }
        .singeeStageSurface(.card, padding: SingeeSpacing.m)
    }
}
#endif
