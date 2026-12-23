//
//  ComposerModelPickerSupport.swift
//  PiCode
//
//  Small presentation types and sizing rules for the composer's drill-down
//  picker. Keeping these outside the view makes the layout policy explicit.
//

import CoreGraphics
import Foundation

enum ComposerModelPickerLevel: Equatable {
    case root
    case harness
    case provider
    case model
}

enum ComposerModelPickerLayout {
    static let width: CGFloat = 376
    static let maximumHeight: CGFloat = 440

    static func height(for level: ComposerModelPickerLevel,
                       harnessCount: Int,
                       providerCount: Int,
                       reasoningCount: Int,
                       modelCount: Int,
                       modelGroupCount: Int) -> CGFloat {
        let height: CGFloat

        switch level {
        case .root:
            let harnessRowHeight: CGFloat = harnessCount > 1 ? 41 : 0
            let reasoningCardHeight: CGFloat = reasoningCount >= 2 ? 96 : 48
            // Outer vertical padding (24) + selection card (2 rows: 89 + optional harness) + gap (10) + reasoning card.
            height = 24 + 89 + harnessRowHeight + 10 + reasoningCardHeight
        case .harness:
            // Header + rows (with subtitles) + inset explanatory card.
            height = 48 + 12 + CGFloat(max(harnessCount, 1)) * 50 + 78
        case .provider:
            height = 48 + 12 + CGFloat(max(providerCount, 1)) * 38
        case .model:
            // Header + capsule search bar + optional provider section headers + model rows.
            if modelCount == 0 {
                height = 236
            } else {
                let sectionHeadersHeight = modelGroupCount > 1 ? CGFloat(modelGroupCount) * 28 : 0
                height = 98
                    + sectionHeadersHeight
                    + CGFloat(modelCount) * 44
                    + 12
            }
        }

        return min(maximumHeight, max(height, 140))
    }
}
