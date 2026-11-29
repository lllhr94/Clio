import AgentKit
import Foundation

public enum SecretEnvError: LocalizedError, Equatable, Sendable {
    case notObject
    case tooMany(Int)
    case invalidVarName(String)
    case reservedVarName(String)
    case emptyReference(String)

    public var errorDescription: String? {
        switch self {
        case .notObject:
            return "secret_env 必须是 {\"环境变量名\": \"信匣编号\"} 的对象格式。"
        case .tooMany(let limit):
            return "单次命令最多注入 \(limit) 个信匣环境变量。"
        case .invalidVarName(let name):
            return "环境变量名「\(name)」不合法（仅允许字母、数字和下划线，且不能以数字开头）。"
        case .reservedVarName(let name):
            return "出于安全隔离，禁止通过 secret_env 覆盖系统或代理变量「\(name)」。"
        case .emptyReference(let name):
            return "环境变量「\(name)」对应的信匣编号不能为空。"
        }
    }
}

public enum SecretEnvSpec {
    public static let maxBindings = 4

    public struct Binding: Equatable, Sendable {
        public let envVar: String
        public let secretID: String

        public init(envVar: String, secretID: String) {
            self.envVar = envVar
            self.secretID = secretID
        }
    }

    private static let reservedUpper: Set<String> = [
        "PATH", "IFS", "ENV", "BASH_ENV", "PROMPT_COMMAND", "SHELL", "HOME",
        "USER", "LOGNAME", "TERM", "TZ", "LD_PRELOAD", "LD_LIBRARY_PATH", "LD_AUDIT",
        "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
    ]

    public static func isValidEnvVarName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 64 else { return false }
        var scalars = name.unicodeScalars.makeIterator()
        guard let first = scalars.next() else { return false }
        let isLetterOrUnderscore: (UnicodeScalar) -> Bool = { s in
            (s.value >= 65 && s.value <= 90) || (s.value >= 97 && s.value <= 122) || s.value == 95
        }
        let isDigit: (UnicodeScalar) -> Bool = { s in
            s.value >= 48 && s.value <= 57
        }
        guard isLetterOrUnderscore(first) else { return false }
        while let next = scalars.next() {
            if !isLetterOrUnderscore(next) && !isDigit(next) { return false }
        }
        return true
    }

    public static func isReservedEnvVarName(_ name: String) -> Bool {
        let upper = name.uppercased()
        if reservedUpper.contains(upper) { return true }
        if upper.hasPrefix("DYLD_") || upper.hasPrefix("LD_") || upper.hasPrefix("CLIO_") { return true }
        return false
    }

    /// Parses and strictly validates an optional `secret_env` JSON object (`{"VAR": "vault_id"}`).
    public static func parse(_ raw: JSONValue?) -> Result<[Binding], SecretEnvError> {
        guard let raw, raw != .null else { return .success([]) }
        guard case .object(let dict) = raw else { return .failure(.notObject) }
        guard !dict.isEmpty else { return .success([]) }
        guard dict.count <= maxBindings else { return .failure(.tooMany(maxBindings)) }
        var bindings: [Binding] = []
        for (rawKey, rawVal) in dict {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidEnvVarName(key) else { return .failure(.invalidVarName(rawKey)) }
            guard !isReservedEnvVarName(key) else { return .failure(.reservedVarName(key)) }
            guard let refText = rawVal.string else { return .failure(.emptyReference(key)) }
            var cleaned = refText.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.lowercased().hasPrefix("secret:") {
                cleaned = String(cleaned.dropFirst("secret:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !cleaned.isEmpty else { return .failure(.emptyReference(key)) }
            bindings.append(Binding(envVar: key, secretID: cleaned))
        }
        bindings.sort { $0.envVar < $1.envVar }
        return .success(bindings)
    }

    public static func hasAny(_ raw: JSONValue?) -> Bool {
        guard let raw, case .object(let dict) = raw else { return false }
        return !dict.isEmpty
    }
}

public enum Shell {
    /// Words safe to put inside a shell command as one argument.
    public static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Wraps a POSIX command with safe single-quoted `export` statements and disables shell history.
    public static func prependExportedEnvironment(_ env: [String: String], to command: String) -> String {
        let valid = env.filter { SecretEnvSpec.isValidEnvVarName($0.key) && !SecretEnvSpec.isReservedEnvVarName($0.key) }
        guard !valid.isEmpty else { return command }
        let assignments = valid.keys.sorted().map { key in
            "\(key)=\(quote(valid[key] ?? ""))"
        }.joined(separator: " ")
        return "unset HISTFILE; export \(assignments); \(command)"
    }

    /// Long output keeps its head and its tail, half of `max` each; the middle is left out and counted.
    public static func clip(_ text: String, max: Int = 20_000) -> String {
        guard text.count > max else { return text }
        let half = max / 2
        return String(text.prefix(half)) + "\n……（中间省略 \(text.count - half * 2) 字）……\n" + String(text.suffix(half))
    }

    /// What stands in for a secret.
    public static let hidden = "[已隐去机密]"

    /// Every kept secret that shows up in the text is replaced, longest first, so a model never reads one.
    /// Very short values are left alone: they would match ordinary words.
    public static func mask(_ text: String, secrets: [String]) -> String {
        let valid = Set(secrets).filter { $0.count >= 6 }.sorted { $0.count > $1.count }
        return maskSorted(text, sortedSecrets: valid)
    }

    /// Redacts both general vault secrets (`>= 6` chars) and explicitly injected command secrets (`>= 3` chars).
    public static func mask(_ text: String, secrets: [String], injectedSecrets: [String]) -> String {
        var combined = Set(secrets.filter { $0.count >= 6 })
        for s in injectedSecrets where s.count >= 3 {
            combined.insert(s)
        }
        let sorted = combined.sorted { $0.count > $1.count }
        return maskSorted(text, sortedSecrets: sorted)
    }

    private static func maskSorted(_ text: String, sortedSecrets: [String]) -> String {
        var out = text
        for secret in sortedSecrets where out.contains(secret) {
            out = out.replacingOccurrences(of: secret, with: hidden)
        }
        return out
    }

    /// Masks secrets before clipping so a secret straddling the clip boundary never leaks, while staying O(max) on huge text.
    public static func maskedClip(_ text: String, max: Int = 20_000, secrets: [String], injectedSecrets: [String] = []) -> String {
        let limit = Swift.max(2, max)
        var combined = Set(secrets.filter { $0.count >= 6 })
        for s in injectedSecrets where s.count >= 3 {
            combined.insert(s)
        }
        let valid = combined.sorted { $0.count > $1.count }
        guard let longest = valid.first?.count else {
            return clip(text, max: limit)
        }
        if text.count <= limit * 2 + longest * 2 {
            return clip(maskSorted(text, sortedSecrets: valid), max: limit)
        }
        let half = limit / 2
        // Masking shortens the window; a secret cut at its edge must still end up outside the kept part,
        // so grow the window until the masked text is at least half + longest.
        func masked(_ take: (Int) -> Substring) -> String {
            var extra = longest
            while true {
                let window = half + extra
                let out = maskSorted(String(take(window)), sortedSecrets: valid)
                if out.count >= half + longest || window >= text.count { return out }
                extra *= 2
            }
        }
        let maskedHead = masked { text.prefix($0) }
        let maskedTail = masked { text.suffix($0) }
        let headKept = String(maskedHead.prefix(half))
        let tailKept = String(maskedTail.suffix(half))
        let omitted = Swift.max(1, text.count - half * 2)
        return headKept + "\n……（中间省略 \(omitted) 字）……\n" + tailKept
    }
}
