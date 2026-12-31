// SPDX-License-Identifier: Apache-2.0

import Foundation
import SingeeApple
import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Live SwiftUI spinning vinyl turntable preview mirroring the exported 1080x1080 MP4 video layout.
struct SpinningVinylPreviewView: View {
    let coverImageData: Data?
    let title: String
    var isSpinning: Bool = true
    var size: CGFloat = 216

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startDate = Date()

    var body: some View {
        let shouldSpin = isSpinning && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !shouldSpin)) { timeline in
            let elapsed = max(0, timeline.date.timeIntervalSince(startDate))
            let angleDeg = shouldSpin ? (elapsed * 200.0).truncatingRemainder(dividingBy: 360.0) : 0.0

            ZStack {
                backdropLayer
                    .frame(width: size, height: size)

                // Soft turntable shadow
                Circle()
                    .fill(Color.black.opacity(SingeeOpacity.strong)) // ds-allow: vinyl turntable drop shadow matching dark MP4 export frame
                    .frame(width: size * 0.70, height: size * 0.70)
                    .blur(radius: size * 0.03)
                    .offset(y: size * 0.015)

                // Rotating vinyl disc + circular album cover
                vinylDiscLayer
                    .frame(width: size * 0.68, height: size * 0.68)
                    .rotationEffect(.degrees(angleDeg))
                    .offset(y: -size * 0.03)

                // Stationary specular sheen over disc
                Circle()
                    .fill(
                        AngularGradient(
                            gradient: Gradient(stops: [
                                .init(color: .white.opacity(0.0), location: 0.00), // ds-allow: vinyl disc specular reflection stop
                                .init(color: .white.opacity(0.14), location: 0.11), // ds-allow: vinyl disc specular reflection stop
                                .init(color: .white.opacity(0.0), location: 0.24), // ds-allow: vinyl disc specular reflection stop
                                .init(color: .white.opacity(0.0), location: 0.50), // ds-allow: vinyl disc specular reflection stop
                                .init(color: .white.opacity(0.11), location: 0.62), // ds-allow: vinyl disc specular reflection stop
                                .init(color: .white.opacity(0.0), location: 0.76), // ds-allow: vinyl disc specular reflection stop
                                .init(color: .white.opacity(0.0), location: 1.00), // ds-allow: vinyl disc specular reflection stop
                            ]),
                            center: .center
                        )
                    )
                    .frame(width: size * 0.68, height: size * 0.68)
                    .offset(y: -size * 0.03)
                    .allowsHitTesting(false)

                // Stationary turntable tonearm on top-right
                tonearmOverlay
                    .frame(width: size, height: size)
                    .allowsHitTesting(false)

                // Title caption along bottom edge
                if !title.isEmpty {
                    VStack {
                        Spacer()
                        Text(title)
                            .font(.system(size: max(10, size * 0.056), weight: .semibold)) // ds-allow: miniature MP4 video frame caption scales proportionally with preview size
                            .foregroundStyle(.white.opacity(0.94)) // ds-allow: exported MP4 dark video frame title foreground
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .shadow(color: .black.opacity(0.6), radius: 3, y: 1) // ds-allow: exported MP4 video title legibility shadow
                            .padding(.horizontal, size * 0.08)
                            .padding(.bottom, size * 0.06)
                    }
                    .frame(width: size, height: size)
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.08, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.08, style: .continuous)
                    .strokeBorder(Color.white.opacity(SingeeOpacity.muted), lineWidth: 1) // ds-allow: dark vinyl preview frame inner rim highlight
            )
        }
    }

    @ViewBuilder
    private var backdropLayer: some View {
        ZStack {
            if let img = decodedCoverImage {
                img
                    .resizable()
                    .scaledToFill()
                    .blur(radius: size * 0.09)
                    .scaleEffect(1.18)
                    .overlay(Color.black.opacity(SingeeOpacity.strong)) // ds-allow: dark vinyl backdrop scrim matching MP4 export
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.14, green: 0.07, blue: 0.12), // ds-allow: exported MP4 vinyl backdrop dark gradient stop
                        Color(red: 0.07, green: 0.07, blue: 0.10), // ds-allow: exported MP4 vinyl backdrop dark gradient stop
                        Color(red: 0.04, green: 0.05, blue: 0.08), // ds-allow: exported MP4 vinyl backdrop dark gradient stop
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }

            RadialGradient(
                colors: [Color.clear, Color.black.opacity(SingeeOpacity.medium)], // ds-allow: exported MP4 vinyl radial vignette
                center: .center,
                startRadius: size * 0.18,
                endRadius: size * 0.65
            )
        }
    }

    private var vinylDiscLayer: some View {
        let discSize = size * 0.68
        let coverSize = discSize * 0.50
        return ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color(white: 0.16), // ds-allow: physical vinyl disc dark surface pigment
                            Color(white: 0.08), // ds-allow: physical vinyl disc dark surface pigment
                            Color(white: 0.05), // ds-allow: physical vinyl disc dark surface pigment
                            Color(white: 0.11), // ds-allow: physical vinyl disc dark surface pigment
                        ],
                        center: .center,
                        startRadius: discSize * 0.12,
                        endRadius: discSize * 0.50
                    )
                )

            // Subtle vinyl micro-grooves
            ForEach(0..<9, id: \.self) { idx in
                let ratio = 0.57 + CGFloat(idx) * 0.045
                Circle()
                    .stroke(Color.white.opacity(idx % 2 == 0 ? 0.07 : 0.04), lineWidth: 0.7) // ds-allow: vinyl disc micro-groove ring reflection
                    .frame(width: discSize * ratio, height: discSize * ratio)
            }

            // Outer rim highlight
            Circle()
                .stroke(Color.white.opacity(SingeeOpacity.muted), lineWidth: 1) // ds-allow: vinyl disc outer rim highlight

            // Center album cover artwork
            Group {
                if let img = decodedCoverImage {
                    img
                        .resizable()
                        .scaledToFill()
                } else {
                    LinearGradient(
                        colors: [SingeeColor.vocal, Color(red: 0.45, green: 0.10, blue: 0.28)], // ds-allow: default album art vinyl center label gradient stop
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .overlay(
                        Image(systemName: "music.note")
                            .font(.system(size: coverSize * 0.34, weight: .bold)) // ds-allow: center album artwork glyph scales proportionally with disc size
                            .foregroundStyle(.white.opacity(0.92)) // ds-allow: default album artwork glyph on vinyl center label
                    )
                }
            }
            .frame(width: coverSize, height: coverSize)
            .clipShape(Circle())
            .overlay(Circle().stroke(Color.black.opacity(SingeeOpacity.strong), lineWidth: 1.5)) // ds-allow: vinyl center label border ring

            // Center spindle hole
            Circle()
                .fill(Color(white: 0.14)) // ds-allow: physical vinyl center spindle metallic surface
                .frame(width: discSize * 0.075, height: discSize * 0.075)
                .overlay(Circle().stroke(Color.white.opacity(SingeeOpacity.medium), lineWidth: 1)) // ds-allow: vinyl spindle hole rim highlight
        }
    }

    private var tonearmOverlay: some View {
        Canvas { ctx, sz in
            let pivot = CGPoint(x: sz.width * 0.85, y: sz.height * 0.15)
            let elbow = CGPoint(x: sz.width * 0.80, y: sz.height * 0.43)
            let head = CGPoint(x: sz.width * 0.71, y: sz.height * 0.50)

            var arm = Path()
            arm.move(to: pivot)
            arm.addLine(to: elbow)
            arm.addLine(to: head)
            ctx.stroke(
                arm,
                with: .color(Color.black.opacity(SingeeOpacity.medium)), // ds-allow: tonearm cast shadow on turntable canvas
                style: StrokeStyle(lineWidth: sz.width * 0.026, lineCap: .round, lineJoin: .round)
            )
            ctx.stroke(
                arm,
                with: .color(Color(white: 0.86)), // ds-allow: turntable tonearm brushed metal finish
                style: StrokeStyle(lineWidth: sz.width * 0.017, lineCap: .round, lineJoin: .round)
            )

            // Headshell tip
            let headRect = CGRect(
                x: head.x - sz.width * 0.022,
                y: head.y - sz.width * 0.015,
                width: sz.width * 0.044,
                height: sz.width * 0.030
            )
            ctx.fill(Path(roundedRect: headRect, cornerRadius: sz.width * 0.012), with: .color(Color(white: 0.20))) // ds-allow: turntable headshell dark finish

            // Pivot base
            let baseR = sz.width * 0.052
            let baseRect = CGRect(x: pivot.x - baseR, y: pivot.y - baseR, width: baseR * 2, height: baseR * 2)
            ctx.fill(Path(ellipseIn: baseRect), with: .color(Color(white: 0.24))) // ds-allow: turntable pivot base dark finish
            ctx.stroke(Path(ellipseIn: baseRect), with: .color(Color.white.opacity(SingeeOpacity.medium)), lineWidth: 1) // ds-allow: tonearm pivot metallic rim highlight
            let innerR = baseR * 0.45
            ctx.fill(
                Path(ellipseIn: CGRect(x: pivot.x - innerR, y: pivot.y - innerR, width: innerR * 2, height: innerR * 2)),
                with: .color(Color(white: 0.75)) // ds-allow: turntable pivot screw metallic highlight
            )
        }
    }

    private var decodedCoverImage: Image? {
        guard let data = coverImageData else { return nil }
        #if os(macOS)
        guard let nsImage = NSImage(data: data) else { return nil }
        return Image(nsImage: nsImage)
        #elseif os(iOS)
        guard let uiImage = UIImage(data: data) else { return nil }
        return Image(uiImage: uiImage)
        #else
        return nil
        #endif
    }
}
