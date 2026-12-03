import AgentKit
import Craft
import CryptoKit
import Foundation
import Network
import SafariServices
import Security
import SwiftUI

enum ProviderOAuthCallbackMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case customScheme
    case loopback

    var id: String { rawValue }

    var title: String {
        switch self {
        case .customScheme: return L.t("services.oauthCallbackScheme")
        case .loopback: return L.t("services.oauthCallbackLoopback")
        }
    }
}

struct ProviderOAuthConfig: Codable, Equatable, Sendable {
    var authorizationURL: String
    var tokenURL: String
    var clientID: String
    var scope: String
    var callbackMode: ProviderOAuthCallbackMode
    var loopbackPort: Int?
    var callbackPath: String
    var resource: String?
    var requiredScope: String?

    init(
        authorizationURL: String,
        tokenURL: String,
        clientID: String,
        scope: String = "",
        callbackMode: ProviderOAuthCallbackMode = .customScheme,
        loopbackPort: Int? = nil,
        callbackPath: String = "/callback",
        resource: String? = nil,
        requiredScope: String? = nil
    ) {
        self.authorizationURL = authorizationURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.tokenURL = tokenURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.scope = scope.trimmingCharacters(in: .whitespacesAndNewlines)
        self.callbackMode = callbackMode
        self.loopbackPort = loopbackPort
        self.callbackPath = Self.normalizedPath(callbackPath)
        let trimmedResource = resource?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.resource = (trimmedResource?.isEmpty == false) ? trimmedResource : nil
        let trimmedRequired = requiredScope?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.requiredScope = (trimmedRequired?.isEmpty == false) ? trimmedRequired : nil
    }

    static func normalizedPath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "/callback" }
        return trimmed.hasPrefix("/") ? trimmed : "/" + trimmed
    }

    var previewRedirectURI: String {
        switch callbackMode {
        case .customScheme:
            return ProviderPKCEOAuth.customRedirectURI
        case .loopback:
            let path = Self.normalizedPath(callbackPath)
            if let port = loopbackPort, (1024...65535).contains(port) {
                return "http://127.0.0.1:\(port)\(path)"
            }
            return "http://127.0.0.1:<随机端口>\(path)"
        }
    }

    var validatedPort: UInt16? {
        guard let loopbackPort else { return nil }
        guard (1024...65535).contains(loopbackPort) else { return nil }
        return UInt16(loopbackPort)
    }
}

struct ProviderOAuthSession: Codable, Equatable, Sendable {
    var config: ProviderOAuthConfig
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date?
    var accountLabel: String?
    var signedInAt: Date
    var needsReauth: Bool
    var lastError: String?
    var providerKind: String?
    var idToken: String?
    var subject: String?
    var grantedScope: String?

    init(
        config: ProviderOAuthConfig,
        accessToken: String,
        refreshToken: String?,
        expiresAt: Date?,
        accountLabel: String?,
        signedInAt: Date,
        needsReauth: Bool,
        lastError: String?,
        providerKind: String? = nil,
        idToken: String? = nil,
        subject: String? = nil,
        grantedScope: String? = nil
    ) {
        self.config = config
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.accountLabel = accountLabel
        self.signedInAt = signedInAt
        self.needsReauth = needsReauth
        self.lastError = lastError
        self.providerKind = providerKind
        self.idToken = idToken
        self.subject = subject
        self.grantedScope = grantedScope
    }

    enum CodingKeys: String, CodingKey {
        case config
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresAt = "expires_at"
        case accountLabel = "account_label"
        case signedInAt = "signed_in_at"
        case needsReauth = "needs_reauth"
        case lastError = "last_error"
        case providerKind = "provider_kind"
        case idToken = "id_token"
        case subject
        case grantedScope = "granted_scope"
    }

    func isExpiring(now: Date = Date(), skew: TimeInterval = 90) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSince(now) <= skew
    }
}

/// Non-secret display metadata stored in UserDefaults so list and detail views render without Keychain reads.
struct ProviderOAuthMeta: Codable, Equatable, Sendable {
    var accountLabel: String?
    var expiresAt: Date?
    var needsReauth: Bool
    var callbackMode: ProviderOAuthCallbackMode
    var signedInAt: Date
    var lastError: String?
    var providerKind: String?
    var grantedScope: String?

    init(from session: ProviderOAuthSession) {
        accountLabel = session.accountLabel
        expiresAt = session.expiresAt
        needsReauth = session.needsReauth
        callbackMode = session.config.callbackMode
        signedInAt = session.signedInAt
        lastError = session.lastError
        providerKind = session.providerKind
        grantedScope = session.grantedScope
    }
}

enum ProviderOAuthStore {
    static let didChangeNotification = Notification.Name("clio.provider.oauth.didChange")

    private static func vaultKey(_ endpointID: String) -> String { "clio.provider.oauth.\(endpointID)" }
    private static func metaKey(_ endpointID: String) -> String { "clio.provider.oauth.meta.\(endpointID)" }

    nonisolated static func meta(for endpointID: String, defaults: UserDefaults = .standard) -> ProviderOAuthMeta? {
        guard let data = defaults.data(forKey: metaKey(endpointID)) else { return nil }
        return try? JSONDecoder().decode(ProviderOAuthMeta.self, from: data)
    }

    nonisolated static func isOAuthEndpoint(_ endpointID: String, defaults: UserDefaults = .standard) -> Bool {
        meta(for: endpointID, defaults: defaults) != nil
    }

    nonisolated static func loadSession(for endpointID: String) -> ProviderOAuthSession? {
        Vault.load(ProviderOAuthSession.self, key: vaultKey(endpointID))
    }

    @discardableResult
    nonisolated static func save(_ session: ProviderOAuthSession, for endpointID: String, defaults: UserDefaults = .standard) -> Bool {
        guard ProviderPKCEOAuth.commitSession(for: endpointID, persist: {
            try saveUnlocked(session, for: endpointID, defaults: defaults)
        }) else { return false }
        postDidChange(endpointID)
        return true
    }

    nonisolated static func saveInsideEpoch(_ session: ProviderOAuthSession, for endpointID: String, defaults: UserDefaults = .standard) throws {
        try saveUnlocked(session, for: endpointID, defaults: defaults)
        postDidChange(endpointID)
    }

    private nonisolated static func saveUnlocked(_ session: ProviderOAuthSession, for endpointID: String, defaults: UserDefaults) throws {
        let data = try JSONEncoder().encode(ProviderOAuthMeta(from: session))
        try Vault.saveResult(session, as: vaultKey(endpointID)).get()
        defaults.set(data, forKey: metaKey(endpointID))
    }

    nonisolated static func markNeedsReauth(_ message: String?, for endpointID: String, defaults: UserDefaults = .standard) {
        ProviderPKCEOAuth.invalidateSession(for: endpointID) {
            markNeedsReauthUnlocked(message, for: endpointID, defaults: defaults)
        }
        postDidChange(endpointID)
    }

    nonisolated static func markNeedsReauthInsideEpoch(_ message: String?, for endpointID: String, defaults: UserDefaults = .standard) {
        markNeedsReauthUnlocked(message, for: endpointID, defaults: defaults)
        postDidChange(endpointID)
    }

    private nonisolated static func markNeedsReauthUnlocked(_ message: String?, for endpointID: String, defaults: UserDefaults) {
        if var session = loadSession(for: endpointID) {
            session.needsReauth = true
            session.lastError = message
            if (try? saveUnlocked(session, for: endpointID, defaults: defaults)) != nil { return }
        }
        if var current = meta(for: endpointID, defaults: defaults) {
            current.needsReauth = true
            current.lastError = message
            if let data = try? JSONEncoder().encode(current) {
                defaults.set(data, forKey: metaKey(endpointID))
            }
        }
    }

    nonisolated static func clear(for endpointID: String, defaults: UserDefaults = .standard) {
        ProviderPKCEOAuth.invalidateSession(for: endpointID) {
            Vault.remove(vaultKey(endpointID))
            defaults.removeObject(forKey: metaKey(endpointID))
        }
        postDidChange(endpointID)
    }

    private nonisolated static func postDidChange(_ endpointID: String) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: didChangeNotification, object: endpointID)
        }
    }
}

/// Standard RFC 6749 + RFC 7636 OAuth 2.0 PKCE browser callback engine for user-registered providers.
enum ProviderPKCEOAuth {
    static let customScheme = "clio"
    static let customRedirectURI = "clio://oauth/provider"

    enum Failure: LocalizedError, Equatable, Sendable {
        case invalidConfig(String)
        case cancelled
        case invalidCallback(String)
        case providerDenied(String)
        case tokenExchangeFailed(String)
        case unreachable(String)
        case timedOut

        var errorDescription: String? {
            switch self {
            case .invalidConfig(let msg): return msg
            case .cancelled: return L.t("services.oauthCancelled")
            case .invalidCallback(let msg): return msg
            case .providerDenied(let msg): return msg
            case .tokenExchangeFailed(let msg): return msg
            case .unreachable(let msg): return msg
            case .timedOut: return L.t("services.oauthTimedOut")
            }
        }
    }

    struct Attempt: Sendable, Equatable {
        let verifier: String
        let state: String

        var challenge: String {
            ProviderPKCEOAuth.s256Challenge(for: verifier)
        }

        static func generate() throws -> Attempt {
            Attempt(verifier: try randomBase64URL(byteCount: 32), state: try randomBase64URL(byteCount: 24))
        }

        private static func randomBase64URL(byteCount: Int) throws -> String {
            var bytes = [UInt8](repeating: 0, count: byteCount)
            let status = bytes.withUnsafeMutableBytes {
                SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
            }
            guard status == errSecSuccess else {
                throw Failure.unreachable(L.t("services.oauthFailed"))
            }
            return ProviderPKCEOAuth.base64URL(Data(bytes))
        }
    }

    struct TokenPayload: Equatable, Sendable {
        let accessToken: String
        let refreshToken: String?
        let expiresAt: Date?
        let accountLabel: String?
        let idToken: String?
        let scope: String?
    }

    nonisolated static func scopeMatches(required: String?, granted: String?) -> Bool {
        guard let required, !required.isEmpty else { return true }
        guard let granted, !granted.isEmpty else { return false }
        let grantedSet = Set(granted.split(whereSeparator: \.isWhitespace).map(String.init))
        return required.split(whereSeparator: \.isWhitespace).allSatisfy { grantedSet.contains(String($0)) }
    }

    private nonisolated static let refreshGate = SessionTokenGate()
    private static var session: URLSession { NetworkRuntime.shared.session(for: .default, ephemeral: true) }

    nonisolated static func invalidateGate(for endpointID: String) {
        let scoped = refreshGate.scoped(account: endpointID, issuer: "provider-pkce", resource: endpointID)
        scoped.invalidateSessionSynchronously()
    }

    nonisolated static func commitSession(for endpointID: String, persist: () throws -> Void) -> Bool {
        let scoped = refreshGate.scoped(account: endpointID, issuer: "provider-pkce", resource: endpointID)
        return (try? scoped.commitSignIn(scoped.beginSignIn(), persist: persist)) != nil
    }

    nonisolated static func invalidateSession(for endpointID: String, update: () -> Void) {
        let scoped = refreshGate.scoped(account: endpointID, issuer: "provider-pkce", resource: endpointID)
        scoped.invalidateSession(remove: update)
    }

    nonisolated static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    nonisolated static func s256Challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    nonisolated static func isAllowedOAuthURL(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              let scheme = parts.scheme?.lowercased(),
              let host = parts.host?.lowercased(), !host.isEmpty else {
            return false
        }
        if scheme == "https" { return true }
        if scheme == "http" && LocalAddress.isLocal(url) { return true }
        return false
    }

    nonisolated static func validate(_ config: ProviderOAuthConfig) throws -> (authURL: URL, tokenURL: URL) {
        guard !config.clientID.isEmpty else {
            throw Failure.invalidConfig(L.t("services.oauthMissingClientID"))
        }
        guard let authURL = URL(string: config.authorizationURL), isAllowedOAuthURL(authURL) else {
            throw Failure.invalidConfig(L.t("services.oauthInvalidAuthURL"))
        }
        guard let tokenURL = URL(string: config.tokenURL), isAllowedOAuthURL(tokenURL) else {
            throw Failure.invalidConfig(L.t("services.oauthInvalidTokenURL"))
        }
        if config.callbackMode == .loopback, let port = config.loopbackPort, !(1024...65535).contains(port) {
            throw Failure.invalidConfig(L.t("services.oauthInvalidPort"))
        }
        return (authURL, tokenURL)
    }

    nonisolated static func loopbackCallbackURL(port: UInt16, path: String) -> URL? {
        guard port > 0 else { return nil }
        let normalized = ProviderOAuthConfig.normalizedPath(path)
        var parts = URLComponents()
        parts.scheme = "http"
        parts.host = "127.0.0.1"
        parts.port = Int(port)
        parts.path = normalized
        return parts.url
    }

    nonisolated static func authorizationURL(
        config: ProviderOAuthConfig,
        callbackURL: URL,
        attempt: Attempt
    ) -> URL? {
        guard let base = URL(string: config.authorizationURL),
              isAllowedOAuthURL(base),
              !config.clientID.isEmpty,
              var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var items = parts.queryItems ?? []
        let reserved = Set(["response_type", "client_id", "redirect_uri", "state", "code_challenge", "code_challenge_method", "scope"])
        items.removeAll { reserved.contains($0.name) }
        items.append(contentsOf: [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: callbackURL.absoluteString),
            URLQueryItem(name: "state", value: attempt.state),
            URLQueryItem(name: "code_challenge", value: attempt.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ])
        if !config.scope.isEmpty {
            items.append(URLQueryItem(name: "scope", value: config.scope))
        }
        parts.queryItems = items
        return parts.url
    }

    nonisolated static func parseCallback(
        _ url: URL,
        expectedCallback: URL,
        expectedState: String
    ) -> Result<String, Failure> {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let expected = URLComponents(url: expectedCallback, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == expected.scheme?.lowercased(),
              parts.host?.lowercased() == expected.host?.lowercased(),
              parts.port == expected.port,
              parts.percentEncodedPath == expected.percentEncodedPath,
              parts.user == nil, parts.password == nil, parts.fragment == nil else {
            return .failure(.invalidCallback(L.t("services.oauthInvalidCallback")))
        }
        let items = parts.queryItems ?? []
        let states = items.filter { $0.name == "state" }.compactMap(\.value)
        guard states == [expectedState] else {
            return .failure(.invalidCallback(L.t("services.oauthInvalidCallback")))
        }
        if let err = items.first(where: { $0.name == "error" })?.value, !err.isEmpty {
            let desc = items.first(where: { $0.name == "error_description" })?.value
            let message = desc.flatMap { $0.isEmpty ? nil : "\($0) (\(err))" } ?? err
            return .failure(.providerDenied(message))
        }
        let codes = items.filter { $0.name == "code" }.compactMap(\.value).filter { !$0.isEmpty }
        guard codes.count == 1 else {
            return .failure(.invalidCallback(L.t("services.oauthInvalidCallback")))
        }
        return .success(codes[0])
    }

    nonisolated static func parseTokenResponse(_ data: Data, status: Int, now: Date = Date()) throws -> TokenPayload {
        struct WireToken: Decodable {
            let accessToken: String?
            let tokenType: String?
            let expiresIn: Int?
            let refreshToken: String?
            let idToken: String?
            let scope: String?
            let error: String?
            let errorDescription: String?

            enum CodingKeys: String, CodingKey {
                case accessToken = "access_token"
                case tokenType = "token_type"
                case expiresIn = "expires_in"
                case refreshToken = "refresh_token"
                case idToken = "id_token"
                case scope
                case error
                case errorDescription = "error_description"
            }
        }
        let decoded = try? JSONDecoder().decode(WireToken.self, from: data)
        guard (200..<300).contains(status) else {
            let detail = decoded?.errorDescription ?? decoded?.error ?? "HTTP \(status)"
            throw Failure.tokenExchangeFailed(detail)
        }
        guard let decoded,
              let access = decoded.accessToken,
              !access.isEmpty,
              !access.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains) else {
            throw Failure.tokenExchangeFailed(L.t("services.oauthInvalidTokenResponse"))
        }
        if let tokenType = decoded.tokenType, !tokenType.isEmpty, tokenType.lowercased() != "bearer" {
            throw Failure.tokenExchangeFailed(L.t("services.oauthInvalidTokenResponse"))
        }
        let expiresAt: Date?
        if let seconds = decoded.expiresIn, seconds > 0 {
            expiresAt = now.addingTimeInterval(TimeInterval(seconds))
        } else {
            expiresAt = nil
        }
        let cleanRefresh: String?
        if let refresh = decoded.refreshToken, !refresh.isEmpty,
           !refresh.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains) {
            cleanRefresh = refresh
        } else {
            cleanRefresh = nil
        }
        let label = decoded.idToken.flatMap(extractAccountLabel(fromJWT:))
            ?? extractAccountLabel(fromJWT: access)
        let cleanIDToken = decoded.idToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanScope = decoded.scope?.trimmingCharacters(in: .whitespacesAndNewlines)
        return TokenPayload(
            accessToken: access,
            refreshToken: cleanRefresh,
            expiresAt: expiresAt,
            accountLabel: label,
            idToken: (cleanIDToken?.isEmpty == false) ? cleanIDToken : nil,
            scope: (cleanScope?.isEmpty == false) ? cleanScope : nil
        )
    }

    nonisolated static func extractAccountLabel(fromJWT token: String) -> String? {
        let segments = token.split(separator: ".")
        guard segments.count == 3 else { return nil }
        var base64 = String(segments[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = base64.count % 4
        if rem > 0 { base64 += String(repeating: "=", count: 4 - rem) }
        guard let data = Data(base64Encoded: base64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        for field in ["email", "preferred_username", "name", "sub"] {
            if let value = json[field] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, trimmed.count <= 64 {
                    return trimmed
                }
            }
        }
        return nil
    }

    nonisolated static func formEncodedBody(_ pairs: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = pairs.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(body.utf8)
    }

    @MainActor
    static func authorize(config: ProviderOAuthConfig) async throws -> ProviderOAuthSession {
        let (_, tokenURL) = try validate(config)
        let ticket = try OAuthPresentation.acquire()
        defer { OAuthPresentation.release(ticket) }

        let attempt = try Attempt.generate()
        let code: String
        let usedCallbackURL: URL

        switch config.callbackMode {
        case .customScheme:
            guard let callbackURL = URL(string: customRedirectURI),
                  let authURL = authorizationURL(config: config, callbackURL: callbackURL, attempt: attempt) else {
                throw Failure.invalidConfig(L.t("services.oauthInvalidAuthURL"))
            }
            usedCallbackURL = callbackURL
            let returnedURL: URL
            do {
                returnedURL = try await OAuthWebSession().open(authURL, scheme: customScheme)
            } catch is CancellationError {
                throw Failure.cancelled
            } catch {
                throw Failure.unreachable(error.localizedDescription)
            }
            switch parseCallback(returnedURL, expectedCallback: callbackURL, expectedState: attempt.state) {
            case .success(let authCode): code = authCode
            case .failure(let error): throw error
            }

        case .loopback:
            let loopback = try ProviderLoopbackBrowser(config: config, attempt: attempt)
            let result = try await loopback.open()
            code = result.code
            usedCallbackURL = result.callbackURL
        }

        try Task.checkCancellation()
        let payload = try await exchangeCode(
            code: code,
            callbackURL: usedCallbackURL,
            verifier: attempt.verifier,
            config: config,
            tokenURL: tokenURL
        )
        return ProviderOAuthSession(
            config: config,
            accessToken: payload.accessToken,
            refreshToken: payload.refreshToken,
            expiresAt: payload.expiresAt,
            accountLabel: payload.accountLabel,
            signedInAt: Date(),
            needsReauth: false,
            lastError: nil
        )
    }

    private static func verifyEndpointAccess(_ url: URL) async throws {
        if url.scheme?.lowercased() == "http", LocalAddress.isLocal(url) { return }
        let eval = await URLAccessPurpose.oauthEndpoint.evaluate(url)
        guard eval.allowed else {
            if let reason = eval.reason,
               eval.diagnostic == .fakeIPPlaceholder || eval.diagnostic == .mixedDNSAnomaly {
                throw Failure.unreachable(reason)
            }
            throw Failure.unreachable(eval.reason ?? L.t("services.oauthFailed"))
        }
    }

    private static func exchangeCode(
        code: String,
        callbackURL: URL,
        verifier: String,
        config: ProviderOAuthConfig,
        tokenURL: URL
    ) async throws -> TokenPayload {
        try await verifyEndpointAccess(tokenURL)
        var request = URLRequest(url: tokenURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = formEncodedBody([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", callbackURL.absoluteString),
            ("client_id", config.clientID),
            ("code_verifier", verifier),
        ])
        let (data, response) = try await session.data(for: request, delegate: OAuthRedirectGuard())
        guard let http = response as? HTTPURLResponse else {
            throw Failure.tokenExchangeFailed(L.t("services.oauthInvalidTokenResponse"))
        }
        return try parseTokenResponse(data, status: http.statusCode)
    }

    /// Returns a live access token for an OAuth-backed endpoint, refreshing automatically through `SessionTokenGate`
    /// when within 90 seconds of expiration.
    static func freshAccessToken(for endpoint: Endpoint) async -> String? {
        guard let current = ProviderOAuthStore.loadSession(for: endpoint.id) else {
            return nil
        }
        if current.needsReauth || ProviderOAuthStore.meta(for: endpoint.id)?.needsReauth == true { return nil }
        if !scopeMatches(required: current.config.requiredScope, granted: current.grantedScope) {
            ProviderOAuthStore.markNeedsReauth(L.t("services.chatgptPlanScopeRequired"), for: endpoint.id)
            return nil
        }
        if !current.isExpiring() { return current.accessToken }
        guard let refresh = current.refreshToken, !refresh.isEmpty else {
            ProviderOAuthStore.markNeedsReauth(L.t("services.oauthTokenExpired"), for: endpoint.id)
            return nil
        }

        let endpointID = endpoint.id
        let gate = refreshGate.scoped(account: endpointID, issuer: "provider-pkce", resource: endpointID)
        do {
            let lease = try await gate.access(
                forceRefresh: true,
                refresh: { epoch in
                    guard let latest = ProviderOAuthStore.loadSession(for: endpointID) else {
                        throw Failure.tokenExchangeFailed(L.t("services.oauthTokenExpired"))
                    }
                    guard !latest.needsReauth, ProviderOAuthStore.meta(for: endpointID)?.needsReauth != true else {
                        throw Failure.tokenExchangeFailed(L.t("services.oauthReauthNeeded"))
                    }
                    if !latest.isExpiring() {
                        let exp = latest.expiresAt?.addingTimeInterval(-90) ?? Date().addingTimeInterval(300)
                        return SessionTokenGate.RefreshOutput(token: latest.accessToken, expiresAt: exp)
                    }
                    guard let latestRefresh = latest.refreshToken, !latestRefresh.isEmpty else {
                        try? gate.withCurrentEpoch(epoch) { _ in
                            ProviderOAuthStore.markNeedsReauthInsideEpoch(L.t("services.oauthTokenExpired"), for: endpointID)
                        }
                        throw Failure.tokenExchangeFailed(L.t("services.oauthTokenExpired"))
                    }
                    let (_, tokenURL) = try validate(latest.config)
                    try await verifyEndpointAccess(tokenURL)
                    var request = URLRequest(url: tokenURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                    request.httpMethod = "POST"
                    request.httpShouldHandleCookies = false
                    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                    request.setValue("application/json", forHTTPHeaderField: "Accept")
                    var formPairs: [(String, String)] = [
                        ("grant_type", "refresh_token"),
                        ("refresh_token", latestRefresh),
                        ("client_id", latest.config.clientID),
                    ]
                    if let resource = latest.config.resource, !resource.isEmpty {
                        formPairs.append(("resource", resource))
                    }
                    request.httpBody = formEncodedBody(formPairs)
                    let (data, response) = try await session.data(for: request, delegate: OAuthRedirectGuard())
                    guard let http = response as? HTTPURLResponse else {
                        throw Failure.tokenExchangeFailed(L.t("services.oauthInvalidTokenResponse"))
                    }
                    if !(200..<300).contains(http.statusCode) {
                        let kind = OAuthRefreshErrorClassifier.classify(
                            statusCode: http.statusCode,
                            body: data,
                            error: nil,
                            wwwAuthenticate: http.value(forHTTPHeaderField: "WWW-Authenticate")
                        )
                        if case .reauthRequired = kind {
                            try? gate.withCurrentEpoch(epoch) { _ in
                                ProviderOAuthStore.markNeedsReauthInsideEpoch(L.t("services.oauthReauthNeeded"), for: endpointID)
                            }
                        }
                        throw Failure.tokenExchangeFailed("HTTP \(http.statusCode)")
                    }
                    let payload = try parseTokenResponse(data, status: http.statusCode)
                    var updated = latest
                    updated.accessToken = payload.accessToken
                    if let rotated = payload.refreshToken { updated.refreshToken = rotated }
                    if let newIDToken = payload.idToken { updated.idToken = newIDToken }
                    if let newScope = payload.scope { updated.grantedScope = newScope }
                    updated.expiresAt = payload.expiresAt
                    if let label = payload.accountLabel { updated.accountLabel = label }
                    if !scopeMatches(required: updated.config.requiredScope, granted: updated.grantedScope) {
                        try? gate.withCurrentEpoch(epoch) { _ in
                            ProviderOAuthStore.markNeedsReauthInsideEpoch(L.t("services.chatgptPlanScopeRequired"), for: endpointID)
                        }
                        throw Failure.tokenExchangeFailed(L.t("services.chatgptPlanScopeRequired"))
                    }
                    updated.needsReauth = false
                    updated.lastError = nil
                    try gate.withCurrentEpoch(epoch) { _ in
                        do {
                            try ProviderOAuthStore.saveInsideEpoch(updated, for: endpointID)
                        } catch {
                            if let rotated = payload.refreshToken, rotated != latestRefresh {
                                ProviderOAuthStore.markNeedsReauthInsideEpoch(L.t("services.oauthSaveFailed"), for: endpointID)
                            }
                            throw error
                        }
                    }
                    let leaseExpiry = updated.expiresAt?.addingTimeInterval(-90) ?? Date().addingTimeInterval(300)
                    return SessionTokenGate.RefreshOutput(token: updated.accessToken, expiresAt: leaseExpiry)
                }
            )
            return lease.token
        } catch {
            return nil
        }
    }
}

@MainActor
private final class ProviderLoopbackBrowser: NSObject, SFSafariViewControllerDelegate {
    struct ResultPayload {
        let code: String
        let callbackURL: URL
    }

    private let listener: NWListener
    private let config: ProviderOAuthConfig
    private let attempt: ProviderPKCEOAuth.Attempt
    private var continuation: CheckedContinuation<ResultPayload, Error>?
    private var boundPort: UInt16?
    private var safari: SFSafariViewController?
    private var timer: Task<Void, Never>?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init(config: ProviderOAuthConfig, attempt: ProviderPKCEOAuth.Attempt) throws {
        let parameters = NWParameters.tcp
        let requestedPort: NWEndpoint.Port
        if let fixed = config.validatedPort, let nwPort = NWEndpoint.Port(rawValue: fixed) {
            requestedPort = nwPort
        } else {
            requestedPort = .any
        }
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: requestedPort)
        listener = try NWListener(using: parameters)
        self.config = config
        self.attempt = attempt
    }

    func open() async throws -> ResultPayload {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                listener.stateUpdateHandler = { [weak self] state in
                    MainActor.assumeIsolated { self?.listenerChanged(state) }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    MainActor.assumeIsolated {
                        if let self { self.accept(connection) } else { connection.cancel() }
                    }
                }
                timer = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(180)) } catch { return }
                    self?.finish(.failure(ProviderPKCEOAuth.Failure.timedOut))
                }
                listener.start(queue: .main)
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(ProviderPKCEOAuth.Failure.cancelled)) }
        }
    }

    private func listenerChanged(_ state: NWListener.State) {
        guard continuation != nil else { return }
        switch state {
        case .ready:
            guard safari == nil,
                  let port = listener.port?.rawValue,
                  let callbackURL = ProviderPKCEOAuth.loopbackCallbackURL(port: port, path: config.callbackPath),
                  let authURL = ProviderPKCEOAuth.authorizationURL(config: config, callbackURL: callbackURL, attempt: attempt),
                  let presenter = OAuthPresentation.presenter else {
                finish(.failure(ProviderPKCEOAuth.Failure.unreachable(L.t("services.oauthFailed"))))
                return
            }
            boundPort = port
            let browser = SFSafariViewController(url: authURL)
            browser.delegate = self
            safari = browser
            presenter.present(browser, animated: true)
        case .failed, .waiting, .cancelled:
            finish(.failure(ProviderPKCEOAuth.Failure.unreachable(L.t("services.oauthLoopbackBusy"))))
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        guard continuation != nil, boundPort != nil, connections.count < 8 else {
            connection.cancel()
            return
        }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled: self?.connections[id] = nil
                default: break
                }
            }
        }
        connection.start(queue: .main)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        let limit = 8192
        connection.receive(minimumIncompleteLength: 1, maximumLength: limit - buffer.count) { [weak self] data, _, ended, error in
            MainActor.assumeIsolated {
                guard let self, self.continuation != nil, error == nil else {
                    connection.cancel()
                    return
                }
                var bytes = buffer
                if let data { bytes.append(data) }
                if let range = bytes.range(of: Data("\r\n\r\n".utf8)) {
                    self.respond(connection, headers: bytes[..<range.lowerBound])
                } else if ended || bytes.count >= limit {
                    connection.cancel()
                } else {
                    self.receive(connection, buffer: bytes)
                }
            }
        }
    }

    private func respond(_ connection: NWConnection, headers: Data) {
        guard let boundPort,
              let expectedCallback = ProviderPKCEOAuth.loopbackCallbackURL(port: boundPort, path: config.callbackPath) else {
            connection.cancel()
            return
        }
        let authority = "127.0.0.1:\(boundPort)"
        let lines = String(decoding: headers, as: UTF8.self).components(separatedBy: "\r\n")
        let request = lines.first?.split(separator: " ") ?? []
        let hosts = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }
        let normalizedPath = ProviderOAuthConfig.normalizedPath(config.callbackPath)

        var parsedResult: Result<String, ProviderPKCEOAuth.Failure>?
        if request.count == 3, request[0] == "GET",
           request[1].hasPrefix(normalizedPath + "?"),
           hosts.count == 1,
           hosts[0].dropFirst(5).trimmingCharacters(in: .whitespaces) == authority,
           let url = URL(string: "http://\(authority)\(request[1])") {
            parsedResult = ProviderPKCEOAuth.parseCallback(
                url,
                expectedCallback: expectedCallback,
                expectedState: attempt.state
            )
        }

        let isOK: Bool
        if case .success = parsedResult { isOK = true } else { isOK = false }
        let status = isOK ? "200 OK" : "400 Bad Request"
        let body = L.t(isOK ? "services.oauthReturnToApp" : "services.oauthInvalidCallback")
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"

        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
            MainActor.assumeIsolated {
                connection.cancel()
                guard let self, let parsedResult else { return }
                switch parsedResult {
                case .success(let code):
                    self.finish(.success(ResultPayload(code: code, callbackURL: expectedCallback)))
                case .failure(let err):
                    self.finish(.failure(err))
                }
            }
        })
    }

    nonisolated func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
        MainActor.assumeIsolated {
            finish(.failure(ProviderPKCEOAuth.Failure.cancelled))
        }
    }

    private func finish(_ result: Result<ResultPayload, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timer?.cancel()
        listener.cancel()
        connections.values.forEach { $0.cancel() }
        connections.removeAll()
        safari?.dismiss(animated: true)
        safari = nil
        continuation.resume(with: result)
    }
}

/// Interactive setup / re-auth sheet for standard OAuth 2.0 PKCE browser callback providers.
struct ProviderPKCEOAuthSheet: View {
    @ObservedObject var team: TeamModel
    let existingEndpoint: Endpoint?
    let onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var baseURL = ""
    @State private var protocolKind: Endpoint.Kind = .openai
    @State private var authorizationURL = ""
    @State private var tokenURL = ""
    @State private var clientID = ""
    @State private var scope = ""
    @State private var callbackMode: ProviderOAuthCallbackMode = .customScheme
    @State private var loopbackPortText = ""
    @State private var callbackPath = "/callback"
    @State private var busy = false
    @State private var errorNote: String?

    private var config: ProviderOAuthConfig {
        let port = Int(loopbackPortText.trimmingCharacters(in: .whitespacesAndNewlines))
        return ProviderOAuthConfig(
            authorizationURL: authorizationURL,
            tokenURL: tokenURL,
            clientID: clientID,
            scope: scope,
            callbackMode: callbackMode,
            loopbackPort: callbackMode == .loopback ? port : nil,
            callbackPath: callbackPath
        )
    }

    private var canAuthorize: Bool {
        guard !busy else { return false }
        if existingEndpoint == nil && !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("http") {
            return false
        }
        return !authorizationURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !tokenURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Ink.Space.l) {
                    introNote
                    if existingEndpoint == nil {
                        endpointSection
                    }
                    oauthEndpointsSection
                    callbackSection
                    if let errorNote {
                        errorBanner(errorNote)
                    }
                    submitButton
                }
                .padding(.horizontal, Ink.Space.page)
                .padding(.vertical, Ink.Space.l)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .background(Ink.paper.ignoresSafeArea())
            .navigationTitle(L.t("services.oauthPKCETitle"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L.t("actions.cancel")) {
                        Haptics.light()
                        dismiss()
                    }
                    .disabled(busy)
                }
            }
            .onAppear { loadInitial() }
        }
    }

    private var introNote: some View {
        Text(L.t("services.oauthPKCEDescription"))
            .font(Ink.footnote)
            .foregroundStyle(Ink.inkSoft)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Ink.Space.xs)
    }

    private var endpointSection: some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            SectionTitle(L.t("services.oauthServiceSection"))
            VStack(alignment: .leading, spacing: Ink.Space.m) {
                stackedField(L.t("servicePage.nameLabel")) {
                    TextField(L.t("services.oauthNamePlaceholder"), text: $name)
                        .font(.system(size: Ink.Size.sub))
                }
                Kit.rule(inset: 0)
                stackedField(L.t("servicePage.addressLabel")) {
                    TextField("https://api.example.com/v1", text: $baseURL)
                        .font(Ink.mono(Ink.Size.sub))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Kit.rule(inset: 0)
                SlidingCapsuleControl(
                    selection: $protocolKind,
                    options: [.openai, .openaiResponses, .anthropic],
                    compact: true
                ) { kind in
                    kind.shortProtocolTitle
                }
            }
            .padding(Ink.Space.l)
            .paperCard()
        }
    }

    private var oauthEndpointsSection: some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            SectionTitle(L.t("services.oauthParamsSection"))
            VStack(alignment: .leading, spacing: Ink.Space.m) {
                stackedField(L.t("services.oauthAuthURLLabel")) {
                    TextField("https://auth.example.com/oauth/authorize", text: $authorizationURL)
                        .font(Ink.mono(Ink.Size.sub))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Kit.rule(inset: 0)
                stackedField(L.t("services.oauthTokenURLLabel")) {
                    TextField("https://auth.example.com/oauth/token", text: $tokenURL)
                        .font(Ink.mono(Ink.Size.sub))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Kit.rule(inset: 0)
                stackedField("Client ID") {
                    TextField(L.t("services.oauthClientIDPlaceholder"), text: $clientID)
                        .font(Ink.mono(Ink.Size.sub))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Kit.rule(inset: 0)
                stackedField("Scope") {
                    TextField(L.t("services.oauthScopePlaceholder"), text: $scope)
                        .font(Ink.mono(Ink.Size.sub))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .padding(Ink.Space.l)
            .paperCard()
        }
    }

    private var callbackSection: some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            SectionTitle(L.t("services.oauthCallbackSection"))
            VStack(alignment: .leading, spacing: Ink.Space.m) {
                SlidingCapsuleControl(
                    selection: $callbackMode,
                    options: ProviderOAuthCallbackMode.allCases,
                    compact: true
                ) { mode in
                    mode.title
                }
                if callbackMode == .loopback {
                    HStack(spacing: Ink.Space.m) {
                        stackedField(L.t("services.oauthPortLabel")) {
                            TextField(L.t("services.oauthPortPlaceholder"), text: $loopbackPortText)
                                .font(Ink.mono(Ink.Size.sub))
                                .keyboardType(.numberPad)
                        }
                        stackedField(L.t("services.oauthPathLabel")) {
                            TextField("/callback", text: $callbackPath)
                                .font(Ink.mono(Ink.Size.sub))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    }
                }
                HStack(spacing: Ink.Space.s) {
                    VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                        Text(L.t("services.oauthRedirectURILabel"))
                            .font(.system(size: Ink.Size.micro, weight: .semibold))
                            .foregroundStyle(Ink.inkFaint)
                        Text(config.previewRedirectURI)
                            .font(Ink.mono(Ink.Size.small))
                            .foregroundStyle(Ink.accent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button {
                        ClipboardFeedback.copy(config.previewRedirectURI, toast: L.t("services.oauthRedirectCopied"))
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: Ink.Size.small, weight: .medium))
                            .foregroundStyle(Ink.accent)
                            .frame(width: 32, height: 32)
                            .background(Ink.accentWash, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L.t("actions.copy"))
                }
                .padding(Ink.Space.m)
                .background(Ink.surfaceSubtle, in: RoundedRectangle(cornerRadius: Ink.Radius.small, style: .continuous))
            }
            .padding(Ink.Space.l)
            .paperCard()
        }
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: Ink.Space.s) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: Ink.Size.sub, weight: .semibold))
                .foregroundStyle(Ink.stop)
            Text(text)
                .font(Ink.footnote)
                .foregroundStyle(Ink.stop)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Ink.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Ink.stopWash, in: RoundedRectangle(cornerRadius: Ink.Radius.card, style: .continuous))
    }

    private var submitButton: some View {
        Button {
            Haptics.light()
            runAuthorize()
        } label: {
            HStack(spacing: Ink.Space.s) {
                if busy { ProgressView().tint(Ink.onAccent) }
                Text(busy ? L.t("services.oauthAuthorizing") : L.t("services.oauthAuthorizeButton"))
                    .font(.system(size: Ink.Size.body, weight: .semibold))
            }
            .foregroundStyle(Ink.onAccent)
            .frame(maxWidth: .infinity)
            .frame(height: 50 * UIScale.factor)
            .background(canAuthorize ? Ink.accent : Ink.inkFaint, in: Capsule())
        }
        .buttonStyle(PressStyle(haptic: false))
        .disabled(!canAuthorize)
    }

    private func stackedField<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Ink.Space.xs) {
            Text(title)
                .font(.system(size: Ink.Size.micro, weight: .semibold))
                .foregroundStyle(Ink.inkFaint)
            content()
        }
    }

    private func loadInitial() {
        guard let existingEndpoint else { return }
        name = existingEndpoint.name
        baseURL = existingEndpoint.baseURL
        protocolKind = existingEndpoint.kind.isSupportedProtocol ? existingEndpoint.kind : .openai
        if let saved = ProviderOAuthStore.loadSession(for: existingEndpoint.id) {
            authorizationURL = saved.config.authorizationURL
            tokenURL = saved.config.tokenURL
            clientID = saved.config.clientID
            scope = saved.config.scope
            callbackMode = saved.config.callbackMode
            loopbackPortText = saved.config.loopbackPort.map(String.init) ?? ""
            callbackPath = saved.config.callbackPath
        }
    }

    private func runAuthorize() {
        guard !busy else { return }
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedNewBase: String?
        if existingEndpoint == nil {
            guard let normalized = EndpointAddressPolicy.normalize(trimmedBase) else {
                errorNote = L.t("servicePage.invalidAddress")
                Haptics.lock()
                return
            }
            normalizedNewBase = normalized
        } else {
            normalizedNewBase = nil
        }

        busy = true
        errorNote = nil
        let targetConfig = config
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosenKind = protocolKind

        Task {
            defer { busy = false }
            do {
                let session = try await ProviderPKCEOAuth.authorize(config: targetConfig)
                if let existingEndpoint {
                    guard await team.attachOAuthSession(session, to: existingEndpoint.id) else {
                        errorNote = L.t("services.oauthSaveFailed")
                        return
                    }
                } else if let normalizedBase = normalizedNewBase {
                    let id = "oauth-\(UUID().uuidString.lowercased())"
                    let title = trimmedName.isEmpty
                        ? (URL(string: normalizedBase)?.host ?? L.t("services.oauthPKCETitle"))
                        : trimmedName
                    let draft = Endpoint(id: id, name: title, kind: chosenKind, baseURL: normalizedBase, models: [], service: nil)
                    var finalEndpoint = draft
                    if let discovered = try? await ServiceOnboardingEngine.discover(draft, secret: session.accessToken, typed: "", service: nil) {
                        finalEndpoint = discovered
                    }
                    guard await team.addOAuthEndpointAsync(finalEndpoint, session: session) else {
                        errorNote = L.t("services.oauthSaveFailed")
                        return
                    }
                }
                Haptics.thud()
                ToastCenter.shared.show(L.t("services.oauthSignedInNotice"), symbol: "checkmark.circle.fill", tint: Ink.ok)
                dismiss()
                onDone()
            } catch {
                Haptics.lock()
                errorNote = error.localizedDescription
            }
        }
    }
}
