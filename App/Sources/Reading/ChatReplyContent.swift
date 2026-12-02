import Foundation

enum ChatReplyContent {
    /// Only explicitly local or document-shaped relative links are candidates for the workspace reader.
    static func localPath(for url: URL) -> String? {
        let scheme = url.scheme?.lowercased()
        if scheme == "file" {
            guard url.host == nil || url.host == "" || url.host == "localhost" else { return nil }
            return url.absoluteString
        }

        guard scheme == nil || scheme == "sandbox",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.host == nil, !components.path.isEmpty else { return nil }
        let path = components.path
        if scheme == "sandbox" { return path }
        let prefixes = ["书案/", "/书案/", "/root/desk/", "文件/", "/文件/", "挂载/"]
        if prefixes.contains(where: path.hasPrefix) { return path }
        let suffix = (path as NSString).pathExtension.lowercased()
        let documentSuffixes: Set<String> = [
            "txt", "md", "markdown", "pub", "log", "rtf", "csv", "tsv", "pdf", "docx", "xlsx",
            "pptx", "zip", "tar", "tgz", "gz", "json", "yaml", "yml", "html", "htm", "png", "jpg",
        ]
        return documentSuffixes.contains(suffix) ? path : nil
    }

    /// Some model links mix literal Unicode with percent escapes. Try the literal path first so
    /// an actual file name containing a percent escape keeps its identity.
    static func localPaths(for url: URL) -> [String] {
        guard let path = localPath(for: url) else { return [] }
        guard !url.isFileURL, let alternate = path.removingPercentEncoding, alternate != path else { return [path] }
        return [path, alternate]
    }

    private static let sshTypes: Set<Substring> = [
        "ssh-ed25519", "ssh-rsa", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521",
    ]

    /// Returns the sole complete OpenSSH public key, without any surrounding Markdown or prose.
    static func singleSSHPublicKey(in reply: String) -> String? {
        var key: String?
        for line in reply.split(whereSeparator: \.isNewline) {
            let fields = keyFields(line)
            guard fields.count >= 2, sshTypes.contains(fields[0]),
                  validPublicKey(type: fields[0], payload: fields[1]) else { continue }
            let line = "\(fields[0]) \(fields[1])"
            if let key, key != line { return nil }
            key = line
        }
        return key
    }

    static func isElidedPublicKey(_ text: String) -> Bool {
        let lines = text.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
        guard lines.count == 1 else { return false }
        let fields = keyFields(lines[0])
        guard fields.count >= 2, sshTypes.contains(fields[0]) else { return false }
        let payload = fields[1]
        return payload.contains("…") || payload.contains("...") || payload == "[已隐去机密]" || payload == "〔隐去〕"
    }

    private static func keyFields(_ line: Substring) -> [Substring] {
        line.trimmingCharacters(in: CharacterSet(charactersIn: "`").union(.whitespaces))
            .split(maxSplits: 2, whereSeparator: \.isWhitespace)
    }

    private static func validPublicKey(type: Substring, payload: Substring) -> Bool {
        guard let blob = Data(base64Encoded: String(payload)) else { return false }
        var rest = blob[...]
        func field() -> Data.SubSequence? {
            guard rest.count >= 4 else { return nil }
            let length = rest.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
            rest = rest.dropFirst(4)
            guard rest.count >= length else { return nil }
            let field = rest.prefix(length)
            rest = rest.dropFirst(length)
            return field
        }
        guard field()?.elementsEqual(type.utf8) == true, let first = field() else { return false }
        if type == "ssh-ed25519" { return first.count == 32 && rest.isEmpty }
        guard let second = field(), rest.isEmpty else { return false }
        if type == "ssh-rsa" { return !first.isEmpty && !second.isEmpty }
        let curve = type.dropFirst("ecdsa-sha2-".count)
        let pointLengths: [Substring: Int] = ["nistp256": 65, "nistp384": 97, "nistp521": 133]
        return first.elementsEqual(curve.utf8) && second.first == 4 && second.count == pointLengths[curve]
    }
}
