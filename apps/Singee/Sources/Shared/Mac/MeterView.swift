// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Foundation
import SingeeApple
import SwiftUI

/// Horizontal audio level meter with perceptual dB scaling, peak-hold marker, and clip indicator.
struct LevelMeterView: View {
    let level: Float
    let peakHold: Float
    var rms: Float = 0
    var clipped: Bool = false

    private static let floorDb: Double = -54.0

    var body: some View {
        HStack(spacing: 8) {
            Canvas { context, size in
                let trackRect = CGRect(origin: .zero, size: size)
                let radius = size.height / 2
                let trackPath = Path(roundedRect: trackRect, cornerRadius: radius)

                context.fill(trackPath, with: .color(.primary.opacity(0.08)))

                let meterGradient = Gradient(stops: [
                    .init(color: Color(red: 0.18, green: 0.77, blue: 0.42), location: 0.0),
                    .init(color: Color(red: 0.25, green: 0.80, blue: 0.38), location: 0.62),
                    .init(color: Color(red: 0.92, green: 0.76, blue: 0.18), location: 0.78),
                    .init(color: Color(red: 0.95, green: 0.54, blue: 0.16), location: 0.90),
                    .init(color: Color(red: 0.91, green: 0.27, blue: 0.27), location: 1.0),
                ])

                let peakNorm = Self.normalized(level)
                let rmsNorm = Self.normalized(rms)
                let holdNorm = Self.normalized(peakHold)

                if peakNorm > 0.002 {
                    let fillWidth = max(size.height * 0.5, size.width * peakNorm)
                    let fillRect = CGRect(x: 0, y: 0, width: min(fillWidth, size.width), height: size.height)
                    context.drawLayer { layer in
                        layer.clip(to: trackPath)
                        layer.fill(
                            Path(fillRect),
                            with: .linearGradient(
                                meterGradient,
                                startPoint: CGPoint(x: 0, y: size.height / 2),
                                endPoint: CGPoint(x: size.width, y: size.height / 2)
                            )
                        )
                        if rmsNorm > 0.002 && rmsNorm < peakNorm {
                            let tailX = size.width * rmsNorm
                            let tailRect = CGRect(
                                x: tailX,
                                y: 0,
                                width: min(fillWidth, size.width) - tailX,
                                height: size.height
                            )
                            layer.fill(Path(tailRect), with: .color(.black.opacity(0.22)))
                        }
                    }
                }

                // Subtle reference ticks at -24 dB, -12 dB, and -6 dB.
                for refDb in [-24.0, -12.0, -6.0] {
                    let x = size.width * CGFloat(max(0, (refDb - Self.floorDb) / -Self.floorDb))
                    let tick = CGRect(x: x, y: 1.5, width: 1, height: max(0, size.height - 3))
                    context.fill(Path(tick), with: .color(.primary.opacity(0.16)))
                }

                if holdNorm > 0.02 {
                    let markerX = min(max(size.width * holdNorm - 1.5, 0), max(0, size.width - 2.5))
                    let markerRect = CGRect(x: markerX, y: 1, width: 2.5, height: max(0, size.height - 2))
                    let markerColor: Color = clipped || holdNorm > 0.94
                        ? Color(red: 0.94, green: 0.24, blue: 0.24)
                        : .primary.opacity(0.72)
                    context.fill(Path(roundedRect: markerRect, cornerRadius: 1), with: .color(markerColor))
                }
            }
            .frame(height: 11)

            Circle()
                .fill(clipped ? Color.red : Color.primary.opacity(0.12))
                .frame(width: 8, height: 8)
                .help(clipped ? L10n.tr("mac.meter.clipping") : L10n.tr("mac.meter.normal"))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.tr("mac.meter.accessibility_label"))
        .accessibilityValue(clipped ? L10n.tr("mac.meter.clipped_short") : Self.accessibilityDbText(level))
    }

    private static func normalized(_ linear: Float) -> CGFloat {
        guard linear > 0.0001 else { return 0 }
        let clamped = min(Double(linear), 1.0)
        let db = 20.0 * log10(clamped)
        let norm = (db - floorDb) / -floorDb
        return CGFloat(min(max(norm, 0), 1))
    }

    private static func accessibilityDbText(_ linear: Float) -> String {
        guard linear > 0.0001 else { return L10n.tr("mac.common.mute") }
        let db = 20.0 * log10(min(Double(linear), 1.0))
        return L10n.fmt("mac.meter.db_value", String(format: "%.0f", db))
    }
}
#endif
