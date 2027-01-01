// SPDX-License-Identifier: Apache-2.0

import SingeeApple
import SwiftUI

/// Canonical audio track identity across Singee views.
enum SingeeTrack: String, CaseIterable, Identifiable, Sendable {
    case vocal
    case bgm

    var id: String { rawValue }

    var localizedName: String {
        switch self {
        case .vocal: L10n.tr("track.vocal")
        case .bgm: L10n.tr("track.bgm")
        }
    }

    var systemImage: String {
        switch self {
        case .vocal: "mic.fill"
        case .bgm: "music.note"
        }
    }

    var graphicColor: Color {
        switch self {
        case .vocal: SingeeColor.vocal
        case .bgm: SingeeColor.bgm
        }
    }

    var textColor: Color {
        switch self {
        case .vocal: SingeeColor.vocalText
        case .bgm: SingeeColor.bgmText
        }
    }
}

/// Displays a track's icon, localized name, and WCAG-compliant track color together.
struct SingeeTrackLabel: View {
    let track: SingeeTrack

    init(_ track: SingeeTrack) {
        self.track = track
    }

    var body: some View {
        HStack(spacing: SingeeSpacing.xs) {
            Image(systemName: track.systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(track.graphicColor)
                .accessibilityHidden(true)

            Text(track.localizedName)
                .singeeTextStyle(.captionEmphasized)
                .foregroundStyle(track.textColor)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .accessibilityElement(children: .combine)
    }
}
