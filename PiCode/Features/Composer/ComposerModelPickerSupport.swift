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

extension String {
    /// Turns catalog identifiers into menu labels without damaging brand names
    /// which already contain intentional capitalization.
    var pickerCapitalized: String {
        let brands = [
            "openai": "OpenAI",
            "openrouter": "OpenRouter",
            "deepseek": "DeepSeek",
            "xai": "xAI",
            "lmstudio": "LM Studio"
        ]
        if let brand = brands[lowercased()] { return brand }
        guard self == lowercased() else { return self }
        return split(separator: "-", omittingEmptySubsequences: false)
            .map { String($0).localizedCapitalized }
            .joined(separator: " ")
    }

    /// Localized display label for a model's reasoning effort level.
    var localizedReasoningEffort: String {
        switch lowercased() {
        case "off": return L10n.string("Off")
        case "none": return L10n.string("None")
        case "minimal": return L10n.string("Minimal")
        case "low": return L10n.string("Low")
        case "medium": return L10n.string("Medium")
        case "high": return L10n.string("High")
        case "xhigh": return L10n.string("XHigh")
        case "max": return L10n.string("Max")
        case "ultra": return L10n.string("Ultra")
        default: return pickerCapitalized
        }
    }
}
