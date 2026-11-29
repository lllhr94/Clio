import SwiftUI
import UIKit

/// Single unified clipboard copy helper ensuring consistent invisible-character stripping,
/// tactile feedback, and a floating confirmation toast across prose, tables, formulas, and menus.
enum ClipboardFeedback {
    /// Strips zero-width layout artifacts (`\u{200B}`, `\u{FEFF}`) and optionally normalizes NBSP.
    nonisolated static func cleanedText(
        _ raw: String,
        stripInvisible: Bool = true,
        normalizeSpaces: Bool = false
    ) -> String {
        var result = raw
        if stripInvisible {
            result = result
                .replacingOccurrences(of: "\u{200B}", with: "")
                .replacingOccurrences(of: "\u{FEFF}", with: "")
        }
        if normalizeSpaces {
            result = result.replacingOccurrences(of: "\u{00A0}", with: " ")
        }
        return result
    }

    @MainActor
    @discardableResult
    static func copy(
        _ raw: String,
        stripInvisible: Bool = true,
        normalizeSpaces: Bool = false,
        toast: String? = nil,
        showToast: Bool = true
    ) -> String {
        let cleaned = cleanedText(raw, stripInvisible: stripInvisible, normalizeSpaces: normalizeSpaces)
        UIPasteboard.general.string = cleaned
        Haptics.tick(0.5)
        if showToast {
            ToastCenter.shared.show(toast ?? L.t("actions.copied"), symbol: "doc.on.doc", tint: Ink.ok)
        }
        return cleaned
    }
}
