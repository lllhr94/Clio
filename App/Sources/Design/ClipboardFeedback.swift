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

    /// Builds `UIPasteboard` write options for privacy-sensitive copies (e.g. local-only or auto-expiring secrets).
    nonisolated static func pasteboardOptions(
        localOnly: Bool,
        expireAfter: TimeInterval?,
        now: Date = Date()
    ) -> [UIPasteboard.OptionsKey: Any] {
        var options: [UIPasteboard.OptionsKey: Any] = [:]
        if localOnly {
            options[.localOnly] = true
        }
        if let expireAfter, expireAfter > 0 {
            options[.expirationDate] = now.addingTimeInterval(expireAfter)
        }
        return options
    }

    @MainActor
    static func copyCode(_ raw: String) -> Bool {
        guard !ChatReplyContent.isElidedPublicKey(raw) else {
            ToastCenter.shared.show(L.t("chat.incompleteSSHPublicKey"), symbol: "key", tint: Ink.warn)
            return false
        }
        // Normalize NBSP / strip zero-width layout artifacts so pasted shell commands and SSH keys work verbatim on VPS.
        copy(raw, stripInvisible: true, normalizeSpaces: true, showToast: false)
        return true
    }

    @MainActor
    @discardableResult
    static func copy(
        _ raw: String,
        stripInvisible: Bool = true,
        normalizeSpaces: Bool = false,
        toast: String? = nil,
        showToast: Bool = true,
        localOnly: Bool = false,
        expireAfter: TimeInterval? = nil,
        haptic: Bool = true
    ) -> String {
        let cleaned = cleanedText(raw, stripInvisible: stripInvisible, normalizeSpaces: normalizeSpaces)
        let options = pasteboardOptions(localOnly: localOnly, expireAfter: expireAfter)
        if options.isEmpty {
            UIPasteboard.general.string = cleaned
        } else {
            UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: cleaned]], options: options)
        }
        if haptic {
            Haptics.tick(0.5)
        }
        if showToast {
            ToastCenter.shared.show(toast ?? L.t("actions.copied"), symbol: "doc.on.doc", tint: Ink.ok)
        }
        return cleaned
    }
}
