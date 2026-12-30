// SPDX-License-Identifier: Apache-2.0

import SingeeApple

/// Canonical section ordering shared by the macOS and iOS project editors (D10).
enum SingeeEditorSection: String, CaseIterable, Identifiable, Sendable {
    case playbackStage
    case quickOptimize
    case vocal
    case accompaniment
    case export

    var id: String { rawValue }

    var title: String {
        L10n.tr("editor.section.\(rawValue)")
    }

    var systemImage: String {
        switch self {
        case .playbackStage: "waveform"
        case .quickOptimize: "wand.and.stars"
        case .vocal: "mic.fill"
        case .accompaniment: "music.note"
        case .export: "square.and.arrow.up"
        }
    }
}
