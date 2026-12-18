// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import Foundation
import SingeeApple
import SwiftUI

/// Modal sheet for importing, accepting license/attribution for, and removing the optional
/// offline CoreAI stem-separation model pack.
struct ModelPackSheet: View {
    let store: SingeeSessionStore

    @State private var didCopyCommand = false

    private var entry: ModelPackCatalogEntry {
        store.stemPackEntry
    }

    private var meta: InstalledModelPackMeta? {
        store.stemPackMetadata
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection

            Text(entry.summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            licenseCard

            if let errorMessage = store.modelPackErrorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.callout)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            stateSpecificBody

            Divider()

            footerActions
        }
        .padding(18)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(store.isImportingModelPack)
        .task(id: didCopyCommand) {
            guard didCopyCommand else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled {
                didCopyCommand = false
            }
        }
    }

    // MARK: - Sections

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "sparkles.rectangle.stack.fill")
                .font(.title2)
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.displayName)
                    .font(.headline)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text("v\(meta?.version ?? entry.descriptor.version)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())

                    statusPill
                }
            }

            Spacer(minLength: 0)
        }
    }

    private var statusPill: some View {
        let (label, tint): (String, Color) = switch store.stemPackState {
        case .ready:
            ("已就绪", .green)
        case .installedPendingLicense:
            ("待确认许可", .orange)
        case .notInstalled:
            ("未安装", .secondary)
        case .downloading:
            ("下载中", .accentColor)
        case .failed:
            ("状态异常", .red)
        }

        return Text(label)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint == .secondary ? .secondary : tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                tint == .secondary ? Color.primary.opacity(0.06) : tint.opacity(0.14),
                in: Capsule()
            )
    }

    private var licenseCard: some View {
        let licenseText = (meta?.weightsLicense.isEmpty == false)
            ? (meta?.weightsLicense ?? entry.descriptor.weightsLicense)
            : entry.descriptor.weightsLicense
        let attributionText = (meta?.attribution.isEmpty == false)
            ? (meta?.attribution ?? entry.descriptor.attribution)
            : entry.descriptor.attribution

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("许可与署名")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 6)
                if entry.descriptor.nonCommercialOnly {
                    Text("仅限非商业用途（保守标注）")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("权重许可")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.tertiary)
                Text(licenseText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("署名信息")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.tertiary)
                Text(attributionText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if store.stemPackState.isInstalled, let meta {
                Divider()
                    .opacity(0.6)

                HStack(spacing: 8) {
                    Text("模型大小")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: meta.sizeBytes, countStyle: .file))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("规范 SHA-256")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Text(meta.sha256)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var stateSpecificBody: some View {
        switch store.stemPackState {
        case .notInstalled:
            VStack(alignment: .leading, spacing: 6) {
                Text("可先在终端运行以下命令将模型转换为 CoreAI 格式并自动安装，或直接点击下方导入已准备好的本地 .aimodel：")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Text(entry.convertHintCommand)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button(didCopyCommand ? "已复制" : "复制命令") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(entry.convertHintCommand, forType: .string)
                        didCopyCommand = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

        case .installedPendingLicense:
            Text("模型文件已导入本地。启用离线 AI 去原唱前，请阅读并确认同意上方许可与署名条款。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

        case .ready:
            EmptyView()

        case let .downloading(progress):
            VStack(alignment: .leading, spacing: 6) {
                Text("正在下载模型包（\(Int((min(max(progress, 0), 1) * 100).rounded()))%）…")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                ProgressView(value: min(max(progress, 0), 1), total: 1.0)
            }

        case let .failed(message):
            Text(message.isEmpty ? "模型包状态异常，请尝试重新导入本地 .aimodel 或移除后重试。" : message)
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var footerActions: some View {
        switch store.stemPackState {
        case .notInstalled:
            HStack(spacing: 8) {
                importButton
                Spacer()
                Button("关闭") {
                    store.dismissModelPackSheet()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(store.isImportingModelPack)
                .accessibilityIdentifier("btn-close-model-sheet")
            }

        case .installedPendingLicense:
            HStack(spacing: 8) {
                Button("移除模型包", role: .destructive) {
                    store.removeStemPack()
                }
                .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)

                Spacer()

                Button("取消") {
                    store.dismissModelPackSheet()
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("btn-close-model-sheet")

                Button("同意许可并启用") {
                    store.acceptStemPackLicense()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("btn-accept-model-license")
            }

        case .ready:
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Button("移除模型包", role: .destructive) {
                        store.removeStemPack()
                    }
                    .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)

                    Text("移除不会影响任何已保存的作品")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("完成") {
                    store.dismissModelPackSheet()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("btn-close-model-sheet")
            }

        case .downloading:
            HStack {
                Spacer()
                Button("关闭") {
                    store.dismissModelPackSheet()
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("btn-close-model-sheet")
            }

        case .failed:
            HStack(spacing: 8) {
                importButton
                Button("移除模型包", role: .destructive) {
                    store.removeStemPack()
                }
                .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
                Spacer()
                Button("关闭") {
                    store.dismissModelPackSheet()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(store.isImportingModelPack)
                .accessibilityIdentifier("btn-close-model-sheet")
            }
        }
    }

    private var importButton: some View {
        Button {
            Task { await store.importLocalStemPack() }
        } label: {
            HStack(spacing: 6) {
                if store.isImportingModelPack {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(store.isImportingModelPack ? "正在导入…" : "导入本地 .aimodel")
            }
        }
        .buttonStyle(.borderedProminent)
        .disabled(store.isImportingModelPack)
        .accessibilityIdentifier("btn-import-model-pack")
    }
}
#endif
