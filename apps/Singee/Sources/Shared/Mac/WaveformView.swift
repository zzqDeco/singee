// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import Foundation
import SingeeApple
import SwiftUI

/// Dual-track scrolling waveform displaying dry vocal (top) and accompaniment (bottom) peaks.
struct DualWaveformView: View {
    let vocalSamples: [Float]
    let bgmSamples: [Float]
    let isActive: Bool
    let isRecording: Bool
    let bgmLabel: String

    var body: some View {
        VStack(spacing: 0) {
            lane(
                title: L10n.tr("mac.audio.dry_vocal"),
                samples: vocalSamples,
                tint: isRecording ? Color.red : (isActive ? Color.accentColor : Color.secondary)
            )

            Divider()
                .opacity(0.7)

            lane(
                title: bgmLabel,
                samples: bgmSamples,
                tint: isActive ? Color.indigo : Color.secondary
            )
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isRecording ? Color.red.opacity(0.35) : Color(nsColor: .separatorColor).opacity(0.65),
                    lineWidth: 1
                )
        )
    }

    private func lane(title: String, samples: [Float], tint: Color) -> some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, size in
                let midY = size.height / 2
                let centerLine = CGRect(x: 0, y: midY - 0.5, width: size.width, height: 1)
                context.fill(Path(centerLine), with: .color(.primary.opacity(0.08)))

                let count = samples.count
                guard count > 0, size.width > 0 else { return }

                let step = size.width / CGFloat(count)
                let barWidth = max(1.5, step * 0.62)
                let maxHalfHeight = max(2, (size.height - 12) / 2)

                for index in 0..<count {
                    let raw = Double(min(max(samples[index], 0), 1))
                    // Square-root curve keeps conversational and quiet singing phrases legible.
                    let shaped = sqrt(raw)
                    let halfHeight = max(1.0, CGFloat(shaped) * maxHalfHeight)
                    let x = CGFloat(index) * step + (step - barWidth) / 2
                    let rect = CGRect(
                        x: x,
                        y: midY - halfHeight,
                        width: barWidth,
                        height: halfHeight * 2
                    )
                    let alpha = raw < 0.005 ? 0.14 : (isActive ? 0.86 : 0.35)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: barWidth / 2),
                        with: .color(tint.opacity(alpha))
                    )
                }
            }
            .frame(height: 56)

            HStack(spacing: 5) {
                Circle()
                    .fill(tint.opacity(isActive ? 0.9 : 0.45))
                    .frame(width: 6, height: 6)
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(6)
        }
    }
}
#endif
