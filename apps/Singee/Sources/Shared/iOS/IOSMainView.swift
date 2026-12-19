// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeApple
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Root touch-first iOS 27 workspace with native tabs for recording and project studio,
/// top status toast, and modal sheets for model packs and manual note tuning.
struct IOSMainView: View {
    @State private var store = IOSSessionStore()

    private var activeTabBinding: Binding<IOSWorkspaceTab> {
        Binding(
            get: { store.activeTab },
            set: { store.selectTab($0) }
        )
    }

    var body: some View {
        TabView(selection: activeTabBinding) {
            Tab("录音", systemImage: "mic.fill", value: IOSWorkspaceTab.record) {
                IOSRecordView(store: store)
            }

            Tab("作品", systemImage: "music.note.list", value: IOSWorkspaceTab.projects) {
                IOSProjectsView(store: store)
            }
        }
        .overlay(alignment: .top) {
            if let message = store.bannerMessage {
                toastBanner(message: message, isError: store.bannerIsError)
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.22), value: store.bannerMessage)
        .sheet(
            isPresented: Binding(
                get: { store.showModelPackSheet },
                set: { if !$0 { store.dismissModelPackSheet() } }
            )
        ) {
            IOSModelPackSheet(store: store)
        }
        .sheet(
            isPresented: Binding(
                get: { store.showNoteTuningSheet },
                set: { store.showNoteTuningSheet = $0 }
            )
        ) {
            IOSNoteTuningSheet(store: store)
        }
        .task {
            await store.bootstrap()
        }
    }

    private func toastBanner(message: String, isError: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.red : Color.accentColor)
                .font(.subheadline.weight(.semibold))
                .padding(.top, 1)

            Text(message)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                store.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .padding(4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder((isError ? Color.red : Color.accentColor).opacity(0.32), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
    }
}

/// Touch-first modal sheet for importing, accepting license & attribution for,
/// scanning pre-staged files, and removing optional CoreAI model packs on iOS 27.
struct IOSModelPackSheet: View {
    let store: IOSSessionStore
    @Environment(\.dismiss) private var dismiss

    @State private var importTargetPackID: String?
    @State private var showFileImporter = false
    @State private var isScanning = false

    private var entries: [ModelPackCatalogEntry] {
        [store.stemPackEntry, store.denoisePackEntry]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    coreIndependenceNotice

                    if let errorMessage = store.modelPackErrorMessage {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(12)
                        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    ForEach(entries) { entry in
                        packCard(for: entry)
                    }

                    scanDocumentsCard
                }
                .padding(16)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("离线 AI 模型管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        store.dismissModelPackSheet()
                        dismiss()
                    }
                    .disabled(store.isImportingModelPack)
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.item, .folder]
            ) { result in
                guard let targetID = importTargetPackID else { return }
                importTargetPackID = nil
                switch result {
                case let .success(url):
                    Task {
                        await store.importModelPack(packID: targetID, from: url)
                    }
                case .failure:
                    break
                }
            }
        }
        .interactiveDismissDisabled(store.isImportingModelPack)
    }

    private var coreIndependenceNotice: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.shield.fill")
                .foregroundStyle(.blue)
                .font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text("零模型包也可完整使用核心功能")
                    .font(.subheadline.weight(.semibold))
                Text("低延迟耳返、分轨录音、混音、自动修音与导出完全内置，移除任何模型包均不会隐藏或损坏已保存作品。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var scanDocumentsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("从「文件」预置目录扫描")
                .font(.subheadline.weight(.semibold))
            Text("将转换好的模型放入「文件 → 我的 iPhone → Singee → Models/<模型ID>/」后，点此一键发现并等待许可确认。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button {
                isScanning = true
                Task {
                    await store.scanPreStagedModelPacks()
                    isScanning = false
                }
            } label: {
                HStack(spacing: 6) {
                    if isScanning {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text(isScanning ? "正在扫描…" : "扫描文件目录")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isScanning || store.isImportingModelPack)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func packCard(for entry: ModelPackCatalogEntry) -> some View {
        let packState = store.state(for: entry.id)
        let meta = store.metadata(for: entry.id)
        let licenseText = (meta?.weightsLicense.isEmpty == false)
            ? (meta?.weightsLicense ?? entry.descriptor.weightsLicense)
            : entry.descriptor.weightsLicense
        let attributionText = (meta?.attribution.isEmpty == false)
            ? (meta?.attribution ?? entry.descriptor.attribution)
            : entry.descriptor.attribution
        let isImportingThis = store.isImportingModelPack && store.importingPackID == entry.id

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.displayName)
                        .font(.headline)
                    HStack(spacing: 6) {
                        Text("v\(meta?.version ?? entry.descriptor.version)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.06), in: Capsule())

                        statusPill(for: packState)

                        if entry.descriptor.nonCommercialOnly {
                            Text("仅非商业")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.14), in: Capsule())
                        }
                    }
                }
                Spacer(minLength: 0)
            }

            Text(entry.summary)
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text("权重许可")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                Text(licenseText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Text("署名信息")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
                Text(attributionText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if packState.isInstalled, let meta {
                    Divider()
                        .padding(.vertical, 2)
                    HStack {
                        Text("模型大小")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: meta.sizeBytes, countStyle: .file))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .tertiarySystemFill).opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            packActions(for: entry, state: packState, isImportingThis: isImportingThis)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private func packActions(
        for entry: ModelPackCatalogEntry,
        state: ModelPackInstallState,
        isImportingThis: Bool
    ) -> some View {
        switch state {
        case .notInstalled, .failed:
            HStack(spacing: 10) {
                Button {
                    importTargetPackID = entry.id
                    showFileImporter = true
                } label: {
                    HStack(spacing: 6) {
                        if isImportingThis {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "square.and.arrow.down")
                        }
                        Text(isImportingThis ? "正在导入…" : "导入 .aimodel / 文件夹")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isImportingModelPack)

                if case .failed = state {
                    Button("移除", role: .destructive) {
                        store.removeModelPack(packID: entry.id)
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
                }
            }

        case .installedPendingLicense:
            VStack(alignment: .leading, spacing: 8) {
                Text("模型已导入，启用前请确认已阅读并同意上方权重许可与署名条款。")
                    .font(.caption)
                    .foregroundStyle(.orange)

                HStack(spacing: 10) {
                    Button {
                        store.acceptLicense(packID: entry.id)
                    } label: {
                        Text("同意协议并启用")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.isImportingModelPack)

                    Button("移除", role: .destructive) {
                        store.removeModelPack(packID: entry.id)
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
                }
            }

        case .ready:
            HStack(spacing: 10) {
                Label("已启用并可离线推理", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
                Spacer()
                Button("移除模型包", role: .destructive) {
                    store.removeModelPack(packID: entry.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
            }

        case let .downloading(progress):
            ProgressView(value: min(max(progress, 0), 1), total: 1.0)
        }
    }

    private func statusPill(for state: ModelPackInstallState) -> some View {
        let (label, tint): (String, Color) = switch state {
        case .ready:
            ("已就绪", .green)
        case .installedPendingLicense:
            ("待确认许可", .orange)
        case .notInstalled:
            ("未安装", .secondary)
        case .downloading:
            ("下载中", .blue)
        case .failed:
            ("异常", .red)
        }
        return Text(label)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint == .secondary ? .secondary : tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                tint == .secondary ? Color.primary.opacity(0.06) : tint.opacity(0.14),
                in: Capsule()
            )
    }
}
#endif
