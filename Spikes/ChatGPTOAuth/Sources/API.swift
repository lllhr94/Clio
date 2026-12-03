#if DEBUG || CLIO_OAUTH_STANDALONE
import Foundation

private final class OAuthNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum OAuthAPI {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 45
        return URLSession(configuration: config, delegate: OAuthNoRedirect(), delegateQueue: nil)
    }()
    static func request(_ address: String, access: String? = nil, form: [String: String]? = nil) -> URLRequest {
        var r = URLRequest(url: URL(string: address)!)
        if let access { r.setValue("Bearer " + access, forHTTPHeaderField: "Authorization") }
        if let form {
            r.httpMethod = "POST"
            r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            r.httpBody = Data(OAuthContract.form(form).utf8)
        }
        return r
    }
    static func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw OAuthFailure("无 HTTP 响应") }
        guard !(200..<300).contains(http.statusCode) else { return }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let error = object?["error"] as? [String: Any]
        let detail = error?["code"] as? String ?? object?["error"] as? String ?? object?["detail"] as? String ?? ""
        throw OAuthFailure("HTTP \(http.statusCode) \(detail) \(http.value(forHTTPHeaderField: "x-request-id") ?? "")")
    }
    static func fetch(_ r: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: r)
        try check(response, data)
        return data
    }
    struct Grant: Decodable {
        let access_token, token_type: String
        let scope, refresh_token, id_token: String?
        let expires_in: Int
    }
    static func token(_ fields: [String: String]) async throws -> Grant {
        let data = try await fetch(request(OAuthContract.issuer + "/api/accounts/oauth/token", form: fields))
        let grant = try JSONDecoder().decode(Grant.self, from: data)
        guard grant.token_type.lowercased() == "bearer", !grant.access_token.isEmpty, grant.expires_in > 0 else { throw OAuthFailure("令牌格式错误") }
        return grant
    }
    @MainActor static func stream(_ c: OAuthCredentials, model: String, text: String, delta: (String) -> Void) async throws {
        var r = request(OAuthContract.resource + "/responses", access: c.access)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        r.httpBody = try OAuthContract.body(model: model, text: text)
        let (bytes, response) = try await session.bytes(for: r)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            var body = Data()
            for try await byte in bytes { body.append(byte); if body.count >= 16384 { break } }
            try check(response, body)
            return
        }
        guard response.mimeType == "text/event-stream" else { throw OAuthFailure("响应不是事件流") }
        var parser = OAuthContract.Stream()
        var buffer = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            if byte == 10 {
                if buffer.last == 13 { buffer.removeLast() }
                guard let line = String(data: buffer, encoding: .utf8) else { throw OAuthFailure("流编码错误") }
                if let piece = try parser.line(line) { delta(piece) }
                buffer.removeAll(keepingCapacity: true)
                if parser.completed { return }
            } else {
                buffer.append(byte)
                if buffer.count > 1024 * 1024 { throw OAuthFailure("事件过大") }
            }
        }
        try parser.finish()
    }
    static func revoke(_ c: OAuthCredentials) async throws {
        guard let refresh = c.refresh else { return }
        let data = try await fetch(request(OAuthContract.issuer + "/.well-known/openid-configuration"))
        let meta = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let endpoint = meta?["revocation_endpoint"] as? String, let url = URL(string: endpoint),
              url.scheme == "https", url.host == "auth.openai.com", url.user == nil, url.password == nil, url.port == nil else {
            throw OAuthFailure("撤销端点错误")
        }
        _ = try await fetch(request(endpoint, form: ["token": refresh, "token_type_hint": "refresh_token", "client_id": c.client]))
    }
}
#endif
