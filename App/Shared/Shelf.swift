import Foundation
import Security

/// What the home-screen widget shows: one companion, what it is doing, the last thing it said.
struct WidgetSnapshot: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Equatable, Sendable {
        case idle, working, waiting
    }

    var name: String
    /// Localized status text (空闲/闲坐 · 正在干活 · 等你确认/等你落款).
    var status: String
    var line: String
    /// Seconds since 1970.
    var at: Double
    /// The conversation a tap opens, bot-… or room-….
    var chat: String
    /// Structured status so the widget stays accurate across 日常 / 书卷 labels.
    var kind: Kind?
    /// Pure black dark mode preference synced from the app.
    var oled: Bool?
    /// True in 日常 mode, false in 书卷 mode.
    var plain: Bool?

    init(name: String, status: String, line: String, at: Double, chat: String, kind: Kind? = nil, oled: Bool? = nil, plain: Bool? = nil) {
        self.name = name
        self.status = status
        self.line = line
        self.at = at
        self.chat = chat
        self.kind = kind
        self.oled = oled
        self.plain = plain
    }
}

/// Payload handed off from `ClioShare` (system Share Extension) to the main Clio app.
struct SharedDraftPayload: Codable, Equatable, Sendable {
    var text: String
    var url: String?
    var title: String?
    var createdAt: Double

    init(text: String, url: String? = nil, title: String? = nil, createdAt: Double = Date().timeIntervalSince1970) {
        self.text = text
        self.url = url
        self.title = title
        self.createdAt = createdAt
    }

    var formattedDraft: String {
        var parts: [String] = []
        let cleanTitle = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanURL = (url ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanText.isEmpty {
            parts.append(cleanText)
        }
        if !cleanURL.isEmpty {
            if parts.isEmpty {
                if !cleanTitle.isEmpty && cleanTitle != cleanURL {
                    parts.append("请帮我看看这个链接（\(cleanTitle)）：\n\(cleanURL)")
                } else {
                    parts.append("请帮我看看这个链接：\n\(cleanURL)")
                }
            } else if !cleanText.contains(cleanURL) {
                parts.append(cleanURL)
            }
        } else if parts.isEmpty, !cleanTitle.isEmpty {
            parts.append(cleanTitle)
        }
        return parts.joined(separator: "\n\n")
    }
}

/// A small shelf both the app and its extensions can reach: a keychain item in a group shared by the team.
/// A signing profile with a wildcard app id usually allows any keychain group of its team, while App Groups need
/// an explicit id; this is why widget snapshots and share drafts travel through the keychain first.
enum Shelf {
    private static let account = "widget.snapshot"
    private static let shareAccount = "share.draft"
    static let appGroupIdentifier = "group.io.github.lllhr94.clio"

    /// The team prefix this copy was signed with (TEAMID.), probed once per process and cached thread-safely.
    private static let cachedPrefix: String? = {
        let probe: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: "shelf.probe",
            kSecAttrService as String: "clio.shelf",
            kSecReturnAttributes as String: true,
        ]
        var found: CFTypeRef?
        var status = SecItemCopyMatching(probe as CFDictionary, &found)
        if status == errSecItemNotFound {
            var add = probe
            add.removeValue(forKey: kSecReturnAttributes as String)
            add[kSecValueData as String] = Data()
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
            status = SecItemCopyMatching(probe as CFDictionary, &found)
        }
        guard status == errSecSuccess, let attributes = found as? [String: Any],
              let group = attributes[kSecAttrAccessGroup as String] as? String, let dot = group.firstIndex(of: ".") else { return nil }
        return String(group[...dot])
    }()

    private static var prefix: String? { cachedPrefix }

    private static var group: String? { prefix.map { $0 + "io.github.lllhr94.clio.shared" } }

    private static func query(account name: String = account) -> [String: Any]? {
        guard let group else { return nil }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "clio.shelf",
            kSecAttrAccount as String: name,
            kSecAttrAccessGroup as String: group,
        ]
    }

    /// False when the signing does not allow the shared group: the widget then says so instead of showing old news.
    @discardableResult
    static func put(_ snapshot: WidgetSnapshot) -> Bool {
        guard let base = query(), let data = try? JSONEncoder().encode(snapshot) else { return false }
        let update = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func take() -> WidgetSnapshot? {
        guard var base = query() else { return nil }
        base[kSecReturnData as String] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(base as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    /// Stores a one-shot shared draft from `ClioShare` into the team's shared Keychain group.
    @discardableResult
    static func putSharedDraft(_ payload: SharedDraftPayload) -> Bool {
        guard let base = query(account: shareAccount), let data = try? JSONEncoder().encode(payload) else { return false }
        let update = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    /// Reads and immediately clears any pending shared draft from `ClioShare`.
    static func takeSharedDraft() -> SharedDraftPayload? {
        guard var base = query(account: shareAccount) else { return nil }
        let deleteQuery = base
        base[kSecReturnData as String] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(base as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        SecItemDelete(deleteQuery as CFDictionary)
        return try? JSONDecoder().decode(SharedDraftPayload.self, from: data)
    }

    /// Optional App Group container for binary file sharing when signed with an explicit App Group profile.
    /// Returns `nil` cleanly on wildcard sideloaded certs without failing or crashing.
    static func appGroupSharedInboxURL() -> URL? {
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) else {
            return nil
        }
        return root.appendingPathComponent("SharedInbox", isDirectory: true)
    }
}
