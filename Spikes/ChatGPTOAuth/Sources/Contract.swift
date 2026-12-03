#if DEBUG || CLIO_OAUTH_STANDALONE
import Foundation

struct OAuthFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum OAuthContract {
    static let resource = "https://api.openai.com/v1"
    static let issuer = "https://auth.openai.com"
    static let initial = "dynamic_agent_client"
    static let direct = "chatgpt.tokens.use.direct"
    static let identity = "openid profile email"

    static func form(_ fields: [String: String]) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        func encode(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: safe)! }
        return fields.sorted { $0.key < $1.key }.map { encode($0.key) + "=" + encode($0.value) }.joined(separator: "&")
    }

    static func callback(target: String, state: String, registered: String?) throws -> (code: String, client: String) {
        guard target.hasPrefix("/auth/callback?"), !target.contains("#"),
              let parts = URLComponents(string: target), let items = parts.queryItems else {
            throw OAuthFailure("回调路径错误")
        }
        var values = [String: String]()
        for item in items {
            guard values[item.name] == nil, let value = item.value else { throw OAuthFailure("回调参数错误") }
            values[item.name] = value
        }
        guard values["state"] == state else { throw OAuthFailure("回调 state 不匹配") }
        if let error = values["error"] { throw OAuthFailure(error == "access_denied" ? "已取消授权" : "授权失败") }
        guard let code = values["code"], !code.isEmpty,
              let client = values["client_id"] ?? registered, !client.isEmpty, client != initial,
              registered == nil || registered == client else { throw OAuthFailure("授权码或注册标识错误") }
        return (code, client)
    }

    struct Model: Codable, Hashable {
        let slug: String
        let display_name: String
        let visibility: String
    }
    struct Catalog: Decodable {
        let models: [Model]
        var visible: [Model] { models.filter { $0.visibility == "list" } }
    }
    static func body(model: String, text: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["model": model, "input": [["role": "user", "content": text]],
                                                   "store": false, "stream": true])
    }
    struct Stream {
        private var fields: [String] = []
        private(set) var completed = false
        mutating func line(_ line: String) throws -> String? {
            if line.hasPrefix("data:") {
                fields.append(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces))
            }
            guard line.isEmpty, !fields.isEmpty else { return nil }
            defer { fields.removeAll() }
            let data = fields.joined(separator: "\n")
            if data == "[DONE]" { try finish(); return nil }
            guard let event = try JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any],
                  let type = event["type"] as? String else { throw OAuthFailure("流事件格式错误") }
            switch type {
            case "response.completed": completed = true
            case "response.output_text.delta": return event["delta"] as? String
            case "response.failed", "response.incomplete", "error":
                let response = event["response"] as? [String: Any]
                let error = (response?["error"] ?? event["error"]) as? [String: Any]
                throw OAuthFailure(error?["code"] as? String ?? event["code"] as? String ?? type)
            default: break
            }
            return nil
        }
        func finish() throws {
            guard completed else { throw OAuthFailure("流中断，回复未完成") }
        }
    }
}
#endif
