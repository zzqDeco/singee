// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeApple
import SwiftUI
import UniformTypeIdentifiers

/// Root touch-first iOS 27 workspace with native tabs for recording and project studio,
/// system/light/studio-dark appearance support, top status toast, and modal sheets.
struct IOSMainView: View {
    @State private var store = IOSSessionStore()
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    private var appearanceMode: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    private var activeTabBinding: Binding<IOSWorkspaceTab> {
        Binding(
            get: { store.activeTab },
            set: { store.selectTab($0) }
        )
    }

    var body: some View {
        ZStack(alignment: .top) {
            TabView(selection: activeTabBinding) {
                Tab("录音", systemImage: "mic.fill", value: IOSWorkspaceTab.record) {
                    IOSRecordView(store: store)
                }

                Tab("作品", systemImage: "music.note.list", value: IOSWorkspaceTab.projects) {
                    IOSProjectsView(store: store)
                }

                Tab("设置", systemImage: "gearshape.fill", value: IOSWorkspaceTab.settings) {
                    IOSSettingsView(store: store)
                }
                .badge(store.pendingLicensePackCount)
            }
            .tint(SingeePalette.vocalAccent)

            if let message = store.bannerMessage {
                IOSToastBannerView(
                    message: message,
                    isError: store.bannerIsError,
                    onDismiss: { store.dismissBanner() }
                )
                .padding(.horizontal, 14)
                .padding(.top, 52)
                .zIndex(100)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.22), value: store.bannerMessage)
        .preferredColorScheme(appearanceMode.preferredColorScheme)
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
}

/// Studio-styled floating status toast inheriting the resolved Light / Studio Dark color scheme.
/// Clears the inline navigation bar and supports tap, 44x44 close button, and swipe-up dismissal.
private struct IOSToastBannerView: View {
    let message: String
    let isError: Bool
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var statusColor: Color {
        isError ? SingeePalette.dangerRed : SingeePalette.okGreen
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(statusColor)
                .font(.subheadline.weight(.semibold))

            Text(message)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(
            SingeePalette.cardBackground(colorScheme),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(statusColor.opacity(colorScheme == .dark ? 0.55 : 0.38), lineWidth: 1)
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.12),
            radius: 10,
            y: 4
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture {
            onDismiss()
        }
        .gesture(
            DragGesture(minimumDistance: 10)
                .onEnded { value in
                    if value.translation.height < -8 {
                        onDismiss()
                    }
                }
        )
    }
}

/// Touch-first modal sheet for importing, accepting license & attribution for,
/// scanning pre-staged files, and removing optional CoreAI model packs on iOS 27.
struct IOSModelPackSheet: View {
    let store: IOSSessionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    @State private var importTargetPackID: String?
    @State private var showFileImporter = false
    @State private var isScanning = false

    private var appearanceMode: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    private var entries: [ModelPackCatalogEntry] {
        [
            store.stemPackEntry,
            store.denoisePackEntry,
            store.voxglueGeneralPackEntry,
            store.voxglueDfnet3PackEntry,
        ]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    coreIndependenceNotice

                    if let errorMessage = store.modelPackErrorMessage {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(SingeePalette.dangerRed)
                                .padding(.top, 1)
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(12)
                        .background(
                            SingeePalette.dangerRed.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(SingeePalette.dangerRed.opacity(0.32), lineWidth: 1)
                        )
                    }

                    ForEach(entries) { entry in
                        packCard(for: entry)
                    }

                    scanDocumentsCard
                }
                .padding(16)
            }
            .background(SingeePalette.canvasBackground(colorScheme))
            .navigationTitle("离线 AI 模型管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        store.dismissModelPackSheet()
                        dismiss()
                    }
                    .fontWeight(.semibold)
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
        .preferredColorScheme(appearanceMode.preferredColorScheme)
        .interactiveDismissDisabled(store.isImportingModelPack)
    }

    private var coreIndependenceNotice: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.shield.fill")
                .foregroundStyle(SingeePalette.bgmAccent)
                .font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text("零模型包也可完整使用核心功能")
                    .font(.subheadline.weight(.semibold))
                Text("低延迟耳返、分轨录音、混音、自动修音与导出完全内置，移除任何模型包均不会隐藏或损坏已保存作品。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(cornerRadius: 14, padding: 14)
    }

    private var scanDocumentsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "folder.badge.gearshape")
                    .foregroundStyle(SingeePalette.bgmAccent)
                Text("从「文件」预置目录扫描")
                    .font(.subheadline.weight(.semibold))
            }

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
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isScanning || store.isImportingModelPack)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(cornerRadius: 14, padding: 14)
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
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.displayName)
                        .font(.headline)
                    HStack(spacing: 6) {
                        Text("v\(meta?.version ?? entry.descriptor.version)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(SingeePalette.insetBackground(colorScheme), in: Capsule())

                        statusPill(for: packState)

                        if entry.descriptor.nonCommercialOnly {
                            Text("仅非商业")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(SingeePalette.warnAmber)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(SingeePalette.warnAmber.opacity(0.14), in: Capsule())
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
            .frame(maxWidth: .infinity, alignment: .leading)
            .studioInset(cornerRadius: 10, padding: 10)

            packActions(for: entry, state: packState, isImportingThis: isImportingThis)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(cornerRadius: 14, padding: 14)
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
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.vocalAccent)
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
                    .foregroundStyle(SingeePalette.warnAmber)

                HStack(spacing: 10) {
                    Button {
                        store.acceptLicense(packID: entry.id)
                    } label: {
                        Text("同意协议并启用")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SingeePalette.okGreen)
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
                    .foregroundStyle(SingeePalette.okGreen)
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
                .tint(SingeePalette.bgmAccent)
        }
    }

    private func statusPill(for state: ModelPackInstallState) -> some View {
        let (label, tint, isNeutral): (String, Color, Bool) = switch state {
        case .ready:
            ("已就绪", SingeePalette.okGreen, false)
        case .installedPendingLicense:
            ("待确认许可", SingeePalette.warnAmber, false)
        case .notInstalled:
            ("未安装", .secondary, true)
        case .downloading:
            ("下载中", SingeePalette.bgmAccent, false)
        case .failed:
            ("异常", SingeePalette.dangerRed, false)
        }
        return Text(label)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                isNeutral ? SingeePalette.insetBackground(colorScheme) : tint.opacity(0.14),
                in: Capsule()
            )
    }
}
#endif
