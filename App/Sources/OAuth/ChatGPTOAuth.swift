import AgentKit
import Craft
import CryptoKit
import Foundation
import Network
import SafariServices
import Security
import SwiftUI

// MARK: - Pure OpenAI Sign in with ChatGPT (SIWC) Contract

/// Pure, testable OpenAI "Sign in with ChatGPT" (Token Sharing for Open Source) protocol rules:
/// dynamic open-source client registration, strict loopback callback validation, PKCE S256,
/// two-step identity -> direct plan-usage consent, RS256 JWKS ID-token verification, and revocation host validation.
enum ChatGPTOAuthContract {
    nonisolated static let providerKind = "chatgpt_siwc"
    nonisolated static let issuer = "https://auth.openai.com"
    nonisolated static let authorizeURL = "https://auth.openai.com/api/accounts/authorize"
    nonisolated static let tokenURL = "https://auth.openai.com/api/accounts/oauth/token"
    nonisolated static let jwksURL = "https://auth.openai.com/.well-known/jwks.json"
    nonisolated static let discoveryURL = "https://auth.openai.com/.well-known/openid-configuration"
    nonisolated static let resource = "https://api.openai.com/v1"
    nonisolated static let initialClientID = "dynamic_agent_client"
    nonisolated static let callbackPath = "/auth/callback"
    nonisolated static let identityScope = "openid profile email"
    nonisolated static let directPlanScope = "chatgpt.tokens.use.direct"
    nonisolated static let planConsentScope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"

    enum Failure: LocalizedError, Equatable, Sendable {
        case cancelled
        case timedOut
        case invalidCallback(String)
        case providerDenied(String)
        case invalidToken(String)
        case accountMismatch
        case planNotGranted
        case invalidClient(String)
        case unreachable(String)
        case httpError(status: Int, detail: String)

        var errorDescription: String? {
            switch self {
            case .cancelled:
                return L.t("services.oauthCancelled")
            case .timedOut:
                return L.t("services.oauthTimedOut")
            case .invalidCallback(let msg):
                return msg
            case .providerDenied(let msg):
                return msg
            case .invalidToken(let msg):
                return msg
            case .accountMismatch:
                return L.t("services.chatgptAccountMismatch")
            case .planNotGranted:
                return L.t("services.chatgptPlanScopeRequired")
            case .invalidClient(let msg):
                return msg
            case .unreachable(let msg):
                return msg
            case .httpError(let status, let detail):
                return detail.isEmpty ? "HTTP \(status)" : "HTTP \(status) · \(detail)"
            }
        }
    }

    struct Attempt: Sendable, Equatable {
        let state: String
        let nonce: String
        let verifier: String
        let expiresAt: Date

        var challenge: String {
            ProviderPKCEOAuth.s256Challenge(for: verifier)
        }

        static func generate(now: Date = Date(), lifetime: TimeInterval = 600) throws -> Attempt {
            func randomToken() throws -> String {
                var bytes = [UInt8](repeating: 0, count: 32)
                let status = bytes.withUnsafeMutableBytes {
                    SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
                }
                guard status == errSecSuccess else {
                    throw Failure.unreachable(L.t("services.oauthFailed"))
                }
                return ProviderPKCEOAuth.base64URL(Data(bytes))
            }
            return Attempt(
                state: try randomToken(),
                nonce: try randomToken(),
                verifier: try randomToken(),
                expiresAt: now.addingTimeInterval(lifetime)
            )
        }
    }

    struct CallbackPayload: Equatable, Sendable {
        let code: String
        let clientID: String
    }

    struct VerifiedIdentity: Equatable, Sendable {
        let subject: String
        let displayLabel: String?
    }

    nonisolated static func formEncode(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        func encode(_ value: String) -> String {
            value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
        }
        return fields
            .sorted { $0.key < $1.key }
            .map { "\(encode($0.key))=\(encode($0.value))" }
            .joined(separator: "&")
    }

    nonisolated static func base64URLDecode(_ raw: String) -> Data? {
        var base64 = raw
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = base64.count % 4
        if rem > 0 {
            base64 += String(repeating: "=", count: 4 - rem)
        }
        return Data(base64Encoded: base64)
    }

    nonisolated static func loopbackCallbackURL(port: UInt16) -> URL? {
        guard port > 0 else { return nil }
        return URL(string: "http://127.0.0.1:\(port)\(callbackPath)")
    }

    nonisolated static func authorizationURL(
        redirectURI: String,
        registeredClientID: String?,
        hostID: String,
        attempt: Attempt,
        requestPlan: Bool,
        idTokenHint: String? = nil
    ) -> URL? {
        let clientID = (registeredClientID?.isEmpty == false) ? registeredClientID! : initialClientID
        var fields: [String: String] = [
            "client_id": clientID,
            "ext_agent_host_id": hostID,
            "resource": resource,
            "response_type": "code",
            "redirect_uri": redirectURI,
            "state": attempt.state,
            "nonce": attempt.nonce,
            "code_challenge": attempt.challenge,
            "code_challenge_method": "S256",
            "scope": requestPlan ? planConsentScope : identityScope,
        ]
        if registeredClientID == nil || registeredClientID?.isEmpty == true {
            fields["agent_name_hint"] = "Clio"
        }
        if requestPlan {
            fields["prompt"] = "consent"
        }
        if let hint = idTokenHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            fields["id_token_hint"] = hint
        }
        return URL(string: "\(authorizeURL)?\(formEncode(fields))")
    }

    nonisolated static func parseCallback(
        target: String,
        expectedState: String,
        registeredClientID: String?
    ) -> Result<CallbackPayload, Failure> {
        guard target.hasPrefix(callbackPath + "?"),
              !target.contains("#"),
              let components = URLComponents(string: target),
              let items = components.queryItems else {
            return .failure(.invalidCallback(L.t("services.oauthInvalidCallback")))
        }
        var values: [String: String] = [:]
        for item in items {
            guard values[item.name] == nil, let value = item.value else {
                return .failure(.invalidCallback(L.t("services.oauthInvalidCallback")))
            }
            values[item.name] = value
        }
        guard values["state"] == expectedState else {
            return .failure(.invalidCallback(L.t("services.oauthInvalidCallback")))
        }
        if let err = values["error"], !err.isEmpty {
            if err == "access_denied" {
                return .failure(.cancelled)
            }
            if err == "invalid_client" || err == "unauthorized_client" {
                return .failure(.invalidClient(err))
            }
            let desc = values["error_description"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let message = desc.isEmpty ? err : "\(desc) (\(err))"
            return .failure(.providerDenied(message))
        }
        guard let code = values["code"], !code.isEmpty else {
            return .failure(.invalidCallback(L.t("services.oauthInvalidCallback")))
        }
        let client = values["client_id"] ?? registeredClientID ?? ""
        guard !client.isEmpty, client != initialClientID else {
            return .failure(.invalidCallback(L.t("services.oauthInvalidCallback")))
        }
        if let registered = registeredClientID, !registered.isEmpty, registered != client {
            return .failure(.invalidCallback(L.t("services.oauthInvalidCallback")))
        }
        return .success(CallbackPayload(code: code, clientID: client))
    }

    nonisolated static func scopePermitsDirectPlan(_ scope: String?) -> Bool {
        ProviderPKCEOAuth.scopeMatches(required: directPlanScope, granted: scope)
    }

    nonisolated static func validateRevocationEndpoint(_ raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "auth.openai.com",
              url.user == nil, url.password == nil, url.port == nil else {
            return nil
        }
        return url
    }

    /// Verifies an OpenAI OIDC RS256 ID token against official JWKS, returning the verified `sub` and display label.
    nonisolated static func verifyIDToken(
        _ jwt: String,
        jwksData: Data,
        expectedClientID: String,
        expectedNonce: String,
        now: Date = Date()
    ) throws -> VerifiedIdentity {
        let invalid = Failure.invalidToken(L.t("services.chatgptIdentityVerifyFailed"))
        let parts = jwt.components(separatedBy: ".")
        guard parts.count == 3,
              jwt.utf8.count <= 65_536,
              let headerData = base64URLDecode(parts[0]),
              let payloadData = base64URLDecode(parts[1]),
              let signatureData = base64URLDecode(parts[2]),
              let header = (try? JSONSerialization.jsonObject(with: headerData)) as? [String: Any],
              header["alg"] as? String == "RS256",
              let kid = header["kid"] as? String, !kid.isEmpty,
              let jwksDoc = (try? JSONSerialization.jsonObject(with: jwksData)) as? [String: Any],
              let keys = jwksDoc["keys"] as? [[String: Any]] else {
            throw invalid
        }

        let matching = keys.filter { $0["kid"] as? String == kid }
        guard matching.count == 1 else { throw invalid }
        let jwk = matching[0]
        guard jwk["kty"] as? String == "RSA",
              jwk["alg"] == nil || jwk["alg"] as? String == "RS256",
              jwk["use"] == nil || jwk["use"] as? String == "sig",
              jwk["key_ops"] == nil || (jwk["key_ops"] as? [String])?.contains("verify") == true,
              let modulus = base64URLDecode(jwk["n"] as? String ?? ""), modulus.count >= 256,
              let exponent = base64URLDecode(jwk["e"] as? String ?? ""), !exponent.isEmpty else {
            throw invalid
        }

        let derKey = derSequence(derPositiveInteger(modulus) + derPositiveInteger(exponent))
        let attributes: [CFString: Any] = [
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
        ]
        guard let secKey = SecKeyCreateWithData(derKey as CFData, attributes as CFDictionary, nil) else {
            throw invalid
        }
        let signingInput = Data("\(parts[0]).\(parts[1])".utf8)
        guard SecKeyVerifySignature(
            secKey,
            .rsaSignatureMessagePKCS1v15SHA256,
            signingInput as CFData,
            signatureData as CFData,
            nil
        ) else {
            throw invalid
        }

        guard let claims = (try? JSONSerialization.jsonObject(with: payloadData)) as? [String: Any],
              claims["iss"] as? String == issuer,
              claims["nonce"] as? String == expectedNonce,
              let exp = claims["exp"] as? Double,
              exp > now.timeIntervalSince1970,
              let sub = claims["sub"] as? String, !sub.isEmpty else {
            throw invalid
        }

        let audiences: [String]
        if let list = claims["aud"] as? [String] {
            audiences = list
        } else if let single = claims["aud"] as? String {
            audiences = [single]
        } else {
            audiences = []
        }
        let azp = claims["azp"] as? String
        guard audiences.contains(expectedClientID),
              (audiences.count == 1 && azp == nil) || azp == expectedClientID else {
            throw invalid
        }

        var label: String?
        for field in ["email", "name", "preferred_username"] {
            if let value = claims[field] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, trimmed.count <= 64 {
                    label = trimmed
                    break
                }
            }
        }
        if label == nil {
            label = "ChatGPT · \(String(sub.suffix(8)))"
        }
        return VerifiedIdentity(subject: sub, displayLabel: label)
    }

    private nonisolated static func derLength(_ count: Int) -> Data {
        if count < 128 { return Data([UInt8(count)]) }
        var remaining = count
        var bytes: [UInt8] = []
        while remaining > 0 {
            bytes.insert(UInt8(remaining & 0xFF), at: 0)
            remaining >>= 8
        }
        bytes.insert(0x80 | UInt8(bytes.count), at: 0)
        return Data(bytes)
    }

    private nonisolated static func derTLV(_ tag: UInt8, _ content: Data) -> Data {
        Data([tag]) + derLength(content.count) + content
    }

    /// Encodes an unsigned big-endian integer as a canonical ASN.1 DER positive INTEGER.
    private nonisolated static func derPositiveInteger(_ bytes: Data) -> Data {
        var trimmed = bytes
        while trimmed.count > 1, trimmed.first == 0 {
            trimmed.removeFirst()
        }
        if let first = trimmed.first, first >= 0x80 {
            trimmed.insert(0, at: 0)
        }
        return derTLV(0x02, trimmed)
    }

    private nonisolated static func derSequence(_ content: Data) -> Data {
        derTLV(0x30, content)
    }
}

// MARK: - Device-Local Registration Store (Vault, Never Backed Up)

enum ChatGPTOAuthRegistrationStore {
    private static let hostIDKey = "clio.chatgpt.siwc.host_id"
    private static let clientIDKey = "clio.chatgpt.siwc.client_id"

    nonisolated static func loadOrCreateHostID() -> String {
        if let saved = Vault.load(String.self, key: hostIDKey),
           saved.hasPrefix("urn:uuid:"), saved.count > 16 {
            return saved
        }
        let generated = "urn:uuid:" + UUID().uuidString.lowercased()
        Vault.save(generated, as: hostIDKey)
        return generated
    }

    nonisolated static func loadClientID() -> String? {
        guard let saved = Vault.load(String.self, key: clientIDKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !saved.isEmpty,
              saved != ChatGPTOAuthContract.initialClientID else {
            return nil
        }
        return saved
    }

    nonisolated static func saveClientID(_ clientID: String) {
        let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ChatGPTOAuthContract.initialClientID else { return }
        Vault.save(trimmed, as: clientIDKey)
    }

    nonisolated static func clearClientID() {
        Vault.remove(clientIDKey)
    }
}

// MARK: - ChatGPT SIWC Network & Auth Flow

enum ChatGPTOAuth {
    struct IdentitySession: Sendable, Equatable {
        let clientID: String
        let subject: String
        let displayLabel: String
        let idToken: String
    }

    struct CatalogResult: Sendable {
        let ids: [String]
        let windows: [String: Int]
        let displayNames: [String: String]
    }

    private struct TokenGrant: Decodable {
        let access_token: String
        let token_type: String
        let scope: String?
        let refresh_token: String?
        let id_token: String?
        let expires_in: Int
    }

    private static var session: URLSession {
        NetworkRuntime.shared.session(for: .default, ephemeral: true)
    }

    private static func verifyAccess(_ url: URL) async throws {
        let eval = await URLAccessPurpose.oauthEndpoint.evaluate(url)
        guard eval.allowed else {
            if let reason = eval.reason, !reason.isEmpty {
                throw ChatGPTOAuthContract.Failure.unreachable(reason)
            }
            throw ChatGPTOAuthContract.Failure.unreachable(L.t("services.oauthFailed"))
        }
    }

    private static func fetch(_ request: URLRequest) async throws -> Data {
        guard let url = request.url else {
            throw ChatGPTOAuthContract.Failure.unreachable(L.t("services.oauthFailed"))
        }
        try await verifyAccess(url)
        let (data, response) = try await session.data(for: request, delegate: OAuthRedirectGuard())
        guard let http = response as? HTTPURLResponse else {
            throw ChatGPTOAuthContract.Failure.unreachable(L.t("services.oauthInvalidTokenResponse"))
        }
        guard (200..<300).contains(http.statusCode) else {
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let nested = object?["error"] as? [String: Any]
            let code = nested?["code"] as? String
                ?? object?["error"] as? String
                ?? object?["detail"] as? String
                ?? ""
            let reqID = http.value(forHTTPHeaderField: "x-request-id") ?? ""
            let detail = [code, reqID].filter { !$0.isEmpty }.joined(separator: " ")
            if code == "invalid_client" || code == "unauthorized_client" {
                ChatGPTOAuthRegistrationStore.clearClientID()
                throw ChatGPTOAuthContract.Failure.invalidClient(detail)
            }
            throw ChatGPTOAuthContract.Failure.httpError(status: http.statusCode, detail: detail)
        }
        return data
    }

    private static func exchangeToken(_ fields: [String: String]) async throws -> TokenGrant {
        guard let url = URL(string: ChatGPTOAuthContract.tokenURL) else {
            throw ChatGPTOAuthContract.Failure.unreachable(L.t("services.oauthFailed"))
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(ChatGPTOAuthContract.formEncode(fields).utf8)
        let data = try await fetch(request)
        guard let grant = try? JSONDecoder().decode(TokenGrant.self, from: data),
              grant.token_type.lowercased() == "bearer",
              !grant.access_token.isEmpty,
              grant.expires_in > 0 else {
            throw ChatGPTOAuthContract.Failure.invalidToken(L.t("services.oauthInvalidTokenResponse"))
        }
        return grant
    }

    private static func fetchJWKS() async throws -> Data {
        guard let url = URL(string: ChatGPTOAuthContract.jwksURL) else {
            throw ChatGPTOAuthContract.Failure.unreachable(L.t("services.oauthFailed"))
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        return try await fetch(request)
    }

    @MainActor
    static func testLoopbackProbe() async throws {
        let ticket = try OAuthPresentation.acquire()
        defer { OAuthPresentation.release(ticket) }
        let attempt = try ChatGPTOAuthContract.Attempt.generate()
        let browser = try ChatGPTLoopbackBrowser(
            attempt: attempt,
            registeredClientID: nil,
            makeLaunchURL: { callbackURL in
                URL(string: "\(callbackURL.absoluteString)?state=\(attempt.state)&code=probe&client_id=probe")
            }
        )
        _ = try await browser.open()
    }

    /// Step 1: Official ChatGPT identity sign-in (`openid profile email`), verifying RS256 ID token against JWKS.
    @MainActor
    static func authorizeIdentity() async throws -> IdentitySession {
        let ticket = try OAuthPresentation.acquire()
        defer { OAuthPresentation.release(ticket) }

        let attempt = try ChatGPTOAuthContract.Attempt.generate()
        let hostID = ChatGPTOAuthRegistrationStore.loadOrCreateHostID()
        let savedClientID = ChatGPTOAuthRegistrationStore.loadClientID()

        let browser = try ChatGPTLoopbackBrowser(
            attempt: attempt,
            registeredClientID: savedClientID,
            makeLaunchURL: { callbackURL in
                ChatGPTOAuthContract.authorizationURL(
                    redirectURI: callbackURL.absoluteString,
                    registeredClientID: savedClientID,
                    hostID: hostID,
                    attempt: attempt,
                    requestPlan: false,
                    idTokenHint: nil
                )
            }
        )
        let callback = try await browser.open()
        try Task.checkCancellation()
        guard Date() < attempt.expiresAt else {
            throw ChatGPTOAuthContract.Failure.timedOut
        }

        let grant = try await exchangeToken([
            "grant_type": "authorization_code",
            "code": callback.payload.code,
            "client_id": callback.payload.clientID,
            "resource": ChatGPTOAuthContract.resource,
            "redirect_uri": callback.callbackURL.absoluteString,
            "code_verifier": attempt.verifier,
        ])
        guard let idToken = grant.id_token, !idToken.isEmpty else {
            throw ChatGPTOAuthContract.Failure.invalidToken(L.t("services.chatgptIdentityVerifyFailed"))
        }
        let jwks = try await fetchJWKS()
        let verified = try ChatGPTOAuthContract.verifyIDToken(
            idToken,
            jwksData: jwks,
            expectedClientID: callback.payload.clientID,
            expectedNonce: attempt.nonce
        )
        ChatGPTOAuthRegistrationStore.saveClientID(callback.payload.clientID)
        return IdentitySession(
            clientID: callback.payload.clientID,
            subject: verified.subject,
            displayLabel: verified.displayLabel ?? "ChatGPT",
            idToken: idToken
        )
    }

    /// Step 2: Explicit ChatGPT plan-usage authorization (`chatgpt.tokens.use.direct`), enforcing subject match.
    @MainActor
    static func authorizePlan(after identity: IdentitySession) async throws -> ProviderOAuthSession {
        let ticket = try OAuthPresentation.acquire()
        defer { OAuthPresentation.release(ticket) }

        let attempt = try ChatGPTOAuthContract.Attempt.generate()
        let hostID = ChatGPTOAuthRegistrationStore.loadOrCreateHostID()

        let browser = try ChatGPTLoopbackBrowser(
            attempt: attempt,
            registeredClientID: identity.clientID,
            makeLaunchURL: { callbackURL in
                ChatGPTOAuthContract.authorizationURL(
                    redirectURI: callbackURL.absoluteString,
                    registeredClientID: identity.clientID,
                    hostID: hostID,
                    attempt: attempt,
                    requestPlan: true,
                    idTokenHint: identity.idToken
                )
            }
        )
        let callback = try await browser.open()
        try Task.checkCancellation()
        guard Date() < attempt.expiresAt else {
            throw ChatGPTOAuthContract.Failure.timedOut
        }

        let grant = try await exchangeToken([
            "grant_type": "authorization_code",
            "code": callback.payload.code,
            "client_id": callback.payload.clientID,
            "resource": ChatGPTOAuthContract.resource,
            "redirect_uri": callback.callbackURL.absoluteString,
            "code_verifier": attempt.verifier,
        ])
        guard let idToken = grant.id_token, !idToken.isEmpty else {
            throw ChatGPTOAuthContract.Failure.invalidToken(L.t("services.chatgptIdentityVerifyFailed"))
        }
        let jwks = try await fetchJWKS()
        let verified = try ChatGPTOAuthContract.verifyIDToken(
            idToken,
            jwksData: jwks,
            expectedClientID: callback.payload.clientID,
            expectedNonce: attempt.nonce
        )
        guard verified.subject == identity.subject else {
            throw ChatGPTOAuthContract.Failure.accountMismatch
        }
        guard ChatGPTOAuthContract.scopePermitsDirectPlan(grant.scope) else {
            throw ChatGPTOAuthContract.Failure.planNotGranted
        }

        ChatGPTOAuthRegistrationStore.saveClientID(callback.payload.clientID)
        let config = ProviderOAuthConfig(
            authorizationURL: ChatGPTOAuthContract.authorizeURL,
            tokenURL: ChatGPTOAuthContract.tokenURL,
            clientID: callback.payload.clientID,
            scope: ChatGPTOAuthContract.planConsentScope,
            callbackMode: .loopback,
            loopbackPort: nil,
            callbackPath: ChatGPTOAuthContract.callbackPath,
            resource: ChatGPTOAuthContract.resource,
            requiredScope: ChatGPTOAuthContract.directPlanScope
        )
        return ProviderOAuthSession(
            config: config,
            accessToken: grant.access_token,
            refreshToken: grant.refresh_token,
            expiresAt: Date().addingTimeInterval(Double(grant.expires_in)),
            accountLabel: verified.displayLabel ?? identity.displayLabel,
            signedInAt: Date(),
            needsReauth: false,
            lastError: nil,
            providerKind: ChatGPTOAuthContract.providerKind,
            idToken: idToken,
            subject: verified.subject,
            grantedScope: grant.scope
        )
    }

    static func fetchCatalog(accessToken: String) async throws -> CatalogResult {
        guard let url = URL(string: "\(ChatGPTOAuthContract.resource)/models") else {
            throw ChatGPTOAuthContract.Failure.unreachable(L.t("services.catalogUnavailable"))
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data = try await fetch(request)
        let json = try JSONDecoder().decode(JSONValue.self, from: data)
        let parsed = OpenAIResponsesProvider.parseCatalog(json)
        return CatalogResult(ids: parsed.ids, windows: parsed.windows, displayNames: parsed.displayNames)
    }

    /// Best-effort remote refresh-token revocation via OpenAI OIDC discovery (`revocation_endpoint`).
    @discardableResult
    static func revokeBestEffort(session oauthSession: ProviderOAuthSession) async -> Bool {
        guard let refresh = oauthSession.refreshToken, !refresh.isEmpty,
              let discoveryURL = URL(string: ChatGPTOAuthContract.discoveryURL) else {
            return true
        }
        do {
            var discoveryReq = URLRequest(url: discoveryURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            discoveryReq.httpShouldHandleCookies = false
            let discoveryData = try await fetch(discoveryReq)
            let meta = (try? JSONSerialization.jsonObject(with: discoveryData)) as? [String: Any]
            guard let endpoint = ChatGPTOAuthContract.validateRevocationEndpoint(meta?["revocation_endpoint"] as? String) else {
                return false
            }
            var revokeReq = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            revokeReq.httpMethod = "POST"
            revokeReq.httpShouldHandleCookies = false
            revokeReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            revokeReq.httpBody = Data(ChatGPTOAuthContract.formEncode([
                "token": refresh,
                "token_type_hint": "refresh_token",
                "client_id": oauthSession.config.clientID,
            ]).utf8)
            _ = try await fetch(revokeReq)
            return true
        } catch {
            return false
        }
    }
}

// MARK: - Loopback Safari Callback Handler

@MainActor
private final class ChatGPTLoopbackBrowser: NSObject, SFSafariViewControllerDelegate {
    struct Outcome {
        let payload: ChatGPTOAuthContract.CallbackPayload
        let callbackURL: URL
    }

    private let listener: NWListener
    private let attempt: ChatGPTOAuthContract.Attempt
    private let registeredClientID: String?
    private let makeLaunchURL: (URL) -> URL?
    private var continuation: CheckedContinuation<Outcome, Error>?
    private var boundPort: UInt16?
    private var safari: SFSafariViewController?
    private var timer: Task<Void, Never>?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init(
        attempt: ChatGPTOAuthContract.Attempt,
        registeredClientID: String?,
        makeLaunchURL: @escaping (URL) -> URL?
    ) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        self.listener = try NWListener(using: parameters)
        self.attempt = attempt
        self.registeredClientID = registeredClientID
        self.makeLaunchURL = makeLaunchURL
    }

    func open() async throws -> Outcome {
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
                    do { try await Task.sleep(for: .seconds(300)) } catch { return }
                    self?.finish(.failure(ChatGPTOAuthContract.Failure.timedOut))
                }
                listener.start(queue: .main)
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(ChatGPTOAuthContract.Failure.cancelled)) }
        }
    }

    private func listenerChanged(_ state: NWListener.State) {
        guard continuation != nil else { return }
        switch state {
        case .ready:
            guard safari == nil,
                  let port = listener.port?.rawValue,
                  let callbackURL = ChatGPTOAuthContract.loopbackCallbackURL(port: port),
                  let launchURL = makeLaunchURL(callbackURL),
                  let presenter = OAuthPresentation.presenter else {
                finish(.failure(ChatGPTOAuthContract.Failure.unreachable(L.t("services.oauthFailed"))))
                return
            }
            boundPort = port
            let browser = SFSafariViewController(url: launchURL)
            browser.delegate = self
            safari = browser
            presenter.present(browser, animated: true)
        case .failed, .waiting, .cancelled:
            finish(.failure(ChatGPTOAuthContract.Failure.unreachable(L.t("services.oauthLoopbackBusy"))))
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
        Task { @MainActor [weak self, weak connection] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, let connection, self.connections[id] != nil else { return }
            self.connections[id] = nil
            connection.cancel()
        }
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        let limit = 16_384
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
              let callbackURL = ChatGPTOAuthContract.loopbackCallbackURL(port: boundPort) else {
            connection.cancel()
            return
        }
        let authority = "127.0.0.1:\(boundPort)"
        let lines = String(decoding: headers, as: UTF8.self).components(separatedBy: "\r\n")
        let request = lines.first?.split(separator: " ") ?? []
        let hosts = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }

        var parsed: Result<ChatGPTOAuthContract.CallbackPayload, ChatGPTOAuthContract.Failure>?
        if request.count == 3,
           request[0] == "GET",
           request[1].hasPrefix(ChatGPTOAuthContract.callbackPath + "?"),
           hosts.count == 1,
           hosts[0].dropFirst(5).trimmingCharacters(in: .whitespaces) == authority {
            parsed = ChatGPTOAuthContract.parseCallback(
                target: String(request[1]),
                expectedState: attempt.state,
                registeredClientID: registeredClientID
            )
        }

        let ok: Bool
        if case .success = parsed { ok = true } else { ok = false }
        let status = ok ? "200 OK" : "400 Bad Request"
        let body = L.t(ok ? "services.oauthReturnToApp" : "services.oauthInvalidCallback")
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"

        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
            MainActor.assumeIsolated {
                connection.cancel()
                guard let self, let parsed else { return }
                switch parsed {
                case .success(let payload):
                    self.finish(.success(Outcome(payload: payload, callbackURL: callbackURL)))
                case .failure(let err):
                    self.finish(.failure(err))
                }
            }
        })
    }

    nonisolated func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
        MainActor.assumeIsolated {
            finish(.failure(ChatGPTOAuthContract.Failure.cancelled))
        }
    }

    private func finish(_ result: Result<Outcome, Error>) {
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

// MARK: - Native Clio Paper-and-Ink ChatGPT Sign-In Sheet

struct ChatGPTOAuthSheet: View {
    @ObservedObject var team: TeamModel
    let existingEndpoint: Endpoint?
    let onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var identity: ChatGPTOAuth.IdentitySession?
    @State private var busy = false
    @State private var statusNote: String?
    @State private var errorNote: String?
    @State private var showDiagnostics = false
    @State private var probeSuccess = false

    private var chatgptService: Service? { Service.byID["chatgpt"] }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Ink.Space.l) {
                    heroCard
                    stepsCard
                    if let statusNote, errorNote == nil {
                        statusBanner(statusNote, ok: probeSuccess || identity != nil)
                    }
                    if let errorNote {
                        errorBanner(errorNote)
                    }
                    primaryActionSection
                    diagnosticsCard
                    privacyFootnote
                }
                .padding(.horizontal, Ink.Space.page)
                .padding(.vertical, Ink.Space.l)
            }
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .background(Ink.paper.ignoresSafeArea())
            .navigationTitle(L.t("services.chatgptTitle"))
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
        }
    }

    private var heroCard: some View {
        HStack(spacing: Ink.Space.m) {
            if let chatgptService {
                ServiceIcon(service: chatgptService, size: 42 * UIScale.factor)
            } else {
                IconBadge(symbol: "sparkles", tint: Ink.Tile.accent)
            }
            VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                Text(L.t("services.chatgptTitle"))
                    .font(Ink.serif(Ink.Size.body, bold: true))
                    .foregroundStyle(Ink.ink)
                Text(L.t("services.chatgptHeroSubtitle"))
                    .font(Ink.footnote)
                    .foregroundStyle(Ink.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(Ink.Space.l)
        .paperCard()
    }

    private var stepsCard: some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            SectionTitle(L.t("services.chatgptStepsTitle"))
            VStack(alignment: .leading, spacing: Ink.Space.m) {
                stepRow(
                    number: "1",
                    title: L.t("services.chatgptStep1Title"),
                    detail: identity.map { L.format("services.chatgptSignedInAs", $0.displayLabel) } ?? L.t("services.chatgptStep1Note"),
                    completed: identity != nil,
                    active: identity == nil
                )
                Kit.rule(inset: 0)
                stepRow(
                    number: "2",
                    title: L.t("services.chatgptStep2Title"),
                    detail: L.t("services.chatgptStep2Note"),
                    completed: false,
                    active: identity != nil
                )
            }
            .padding(Ink.Space.l)
            .paperCard()
        }
    }

    private func stepRow(number: String, title: String, detail: String, completed: Bool, active: Bool) -> some View {
        HStack(alignment: .top, spacing: Ink.Space.m) {
            ZStack {
                Circle()
                    .fill(completed ? Ink.ok.opacity(0.16) : (active ? Ink.accentWash : Ink.surfaceSubtle))
                    .frame(width: 26 * UIScale.factor, height: 26 * UIScale.factor)
                if completed {
                    Image(systemName: "checkmark")
                        .font(.system(size: Ink.Size.micro, weight: .bold))
                        .foregroundStyle(Ink.ok)
                } else {
                    Text(number)
                        .font(.system(size: Ink.Size.micro, weight: .semibold).monospacedDigit())
                        .foregroundStyle(active ? Ink.accent : Ink.inkFaint)
                }
            }
            VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                Text(title)
                    .font(.system(size: Ink.Size.sub, weight: .semibold))
                    .foregroundStyle(Ink.ink)
                Text(detail)
                    .font(Ink.footnote)
                    .foregroundStyle(completed ? Ink.ok : Ink.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private var primaryActionSection: some View {
        VStack(spacing: Ink.Space.s) {
            if identity == nil {
                Button {
                    Haptics.light()
                    runIdentityStep()
                } label: {
                    HStack(spacing: Ink.Space.s) {
                        if busy { ProgressView().tint(Ink.onAccent) }
                        Text(busy ? L.t("services.oauthAuthorizing") : L.t("services.chatgptSignInButton"))
                            .font(.system(size: Ink.Size.body, weight: .semibold))
                    }
                    .foregroundStyle(Ink.onAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50 * UIScale.factor)
                    .background(busy ? Ink.inkFaint : Ink.accent, in: Capsule())
                }
                .buttonStyle(PressStyle(haptic: false))
                .disabled(busy)
            } else {
                Button {
                    Haptics.light()
                    runPlanConsentStep()
                } label: {
                    HStack(spacing: Ink.Space.s) {
                        if busy { ProgressView().tint(Ink.onAccent) }
                        Text(busy ? L.t("services.chatgptConnecting") : L.t("services.chatgptAuthorizePlanButton"))
                            .font(.system(size: Ink.Size.body, weight: .semibold))
                    }
                    .foregroundStyle(Ink.onAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50 * UIScale.factor)
                    .background(busy ? Ink.inkFaint : Ink.accent, in: Capsule())
                }
                .buttonStyle(PressStyle(haptic: false))
                .disabled(busy)

                Button {
                    Haptics.light()
                    identity = nil
                    statusNote = nil
                    errorNote = nil
                } label: {
                    Text(L.t("services.chatgptSwitchAccount"))
                        .font(.system(size: Ink.Size.small, weight: .medium))
                        .foregroundStyle(Ink.inkSoft)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .disabled(busy)
            }
        }
    }

    private var diagnosticsCard: some View {
        DisclosureGroup(isExpanded: $showDiagnostics) {
            VStack(alignment: .leading, spacing: Ink.Space.m) {
                Text(L.t("services.chatgptDiagnosticsNote"))
                    .font(Ink.footnote)
                    .foregroundStyle(Ink.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Ink.Space.s) {
                    Button {
                        Haptics.light()
                        runLoopbackProbe()
                    } label: {
                        Label(L.t("services.chatgptTestLoopback"), systemImage: "safari")
                            .font(.system(size: Ink.Size.small, weight: .medium))
                            .foregroundStyle(Ink.accent)
                            .padding(.horizontal, Ink.Space.m)
                            .frame(height: 36 * UIScale.factor)
                            .background(Ink.accentWash, in: Capsule())
                    }
                    .buttonStyle(PressStyle(haptic: false, grow: 4))
                    .disabled(busy)

                    Button {
                        Haptics.light()
                        ChatGPTOAuthRegistrationStore.clearClientID()
                        identity = nil
                        errorNote = nil
                        probeSuccess = true
                        statusNote = L.t("services.chatgptRegistrationReset")
                    } label: {
                        Text(L.t("services.chatgptResetRegistration"))
                            .font(.system(size: Ink.Size.small, weight: .medium))
                            .foregroundStyle(Ink.inkSoft)
                            .padding(.horizontal, Ink.Space.m)
                            .frame(height: 36 * UIScale.factor)
                            .background(Ink.surfaceSubtle, in: Capsule())
                    }
                    .buttonStyle(PressStyle(haptic: false, grow: 4))
                    .disabled(busy)
                }
            }
            .padding(.top, Ink.Space.m)
        } label: {
            Text(L.t("services.chatgptDiagnosticsTitle"))
                .font(.system(size: Ink.Size.small, weight: .medium))
                .foregroundStyle(Ink.inkSoft)
        }
        .tint(Ink.accent)
        .padding(Ink.Space.l)
        .paperCard()
    }

    private var privacyFootnote: some View {
        Text(L.t("services.chatgptPrivacyNote"))
            .font(Ink.footnote)
            .foregroundStyle(Ink.inkFaint)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Ink.Space.xs)
    }

    private func statusBanner(_ text: String, ok: Bool) -> some View {
        HStack(alignment: .top, spacing: Ink.Space.s) {
            Image(systemName: ok ? "checkmark.circle.fill" : "info.circle")
                .font(.system(size: Ink.Size.sub, weight: .semibold))
                .foregroundStyle(ok ? Ink.ok : Ink.accent)
            Text(text)
                .font(Ink.footnote)
                .foregroundStyle(Ink.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Ink.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((ok ? Ink.ok : Ink.accent).opacity(0.10), in: RoundedRectangle(cornerRadius: Ink.Radius.card, style: .continuous))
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

    // MARK: Actions

    private func runLoopbackProbe() {
        guard !busy else { return }
        busy = true
        errorNote = nil
        probeSuccess = false
        statusNote = nil
        Task {
            defer { busy = false }
            do {
                try await ChatGPTOAuth.testLoopbackProbe()
                probeSuccess = true
                statusNote = L.t("services.chatgptLoopbackOK")
                Haptics.tick(0.5)
            } catch {
                Haptics.lock()
                errorNote = error.localizedDescription
            }
        }
    }

    private func runIdentityStep() {
        guard !busy else { return }
        busy = true
        errorNote = nil
        probeSuccess = false
        statusNote = nil
        Task {
            defer { busy = false }
            do {
                let signedIn = try await ChatGPTOAuth.authorizeIdentity()
                identity = signedIn
                statusNote = L.format("services.chatgptIdentityReady", signedIn.displayLabel)
                Haptics.tick(0.6)
            } catch {
                Haptics.lock()
                errorNote = error.localizedDescription
            }
        }
    }

    private func runPlanConsentStep() {
        guard !busy, let currentIdentity = identity else { return }
        busy = true
        errorNote = nil
        probeSuccess = false
        Task {
            defer { busy = false }
            do {
                let session = try await ChatGPTOAuth.authorizePlan(after: currentIdentity)
                let catalog = try? await ChatGPTOAuth.fetchCatalog(accessToken: session.accessToken)
                let service = Service.byID["chatgpt"]

                if let existingEndpoint {
                    guard await team.attachOAuthSession(session, to: existingEndpoint.id) else {
                        errorNote = L.t("services.oauthSaveFailed")
                        return
                    }
                    if let catalog, !catalog.ids.isEmpty {
                        applyCatalog(catalog, toEndpointID: existingEndpoint.id, service: service)
                    } else {
                        _ = try? await team.refreshModels(existingEndpoint.id)
                    }
                } else {
                    let baseID = team.settings.endpoints.contains(where: { $0.id == "chatgpt" })
                        ? "chatgpt-\(UUID().uuidString.lowercased())"
                        : "chatgpt"
                    var title = service?.name ?? "ChatGPT"
                    if team.settings.endpoints.contains(where: { $0.name == title }) {
                        title += " 2"
                    }
                    let rawIDs = catalog?.ids ?? []
                    let listed = rawIDs.isEmpty ? [] : TeamModel.keep(rawIDs, for: Endpoint(
                        id: baseID,
                        name: title,
                        kind: .openaiResponses,
                        baseURL: ChatGPTOAuthContract.resource,
                        models: [],
                        service: "chatgpt"
                    ))
                    let activeModels = listed.isEmpty ? [] : TeamModel.firstPicks(listed, service: service)
                    let displayNames = catalog?.displayNames.filter { $0.value != $0.key } ?? [:]
                    let windows = catalog?.windows ?? [:]
                    var endpoint = Endpoint(
                        id: baseID,
                        name: title,
                        kind: .openaiResponses,
                        baseURL: ChatGPTOAuthContract.resource,
                        models: activeModels,
                        service: "chatgpt"
                    )
                    if !listed.isEmpty { endpoint.listed = listed }
                    if !windows.isEmpty { endpoint.windows = windows }
                    if !displayNames.isEmpty { endpoint.modelNames = displayNames }
                    guard await team.addOAuthEndpointAsync(endpoint, session: session) else {
                        errorNote = L.t("services.oauthSaveFailed")
                        return
                    }
                }
                Haptics.thud()
                ToastCenter.shared.show(L.t("services.chatgptConnectedToast"), symbol: "checkmark.circle.fill", tint: Ink.ok)
                dismiss()
                onDone()
            } catch {
                Haptics.lock()
                errorNote = error.localizedDescription
            }
        }
    }

    private func applyCatalog(_ catalog: ChatGPTOAuth.CatalogResult, toEndpointID id: String, service: Service?) {
        guard let index = team.settings.endpoints.firstIndex(where: { $0.id == id }) else { return }
        let endpoint = team.settings.endpoints[index]
        let listed = TeamModel.keep(catalog.ids, for: endpoint)
        guard !listed.isEmpty else { return }
        team.settings.endpoints[index].listed = listed
        if !catalog.windows.isEmpty {
            team.settings.endpoints[index].windows = catalog.windows
        }
        var mergedNames = team.settings.endpoints[index].modelNames ?? [:]
        for (slug, displayName) in catalog.displayNames where displayName != slug && mergedNames[slug] == nil {
            mergedNames[slug] = displayName
        }
        if !mergedNames.isEmpty {
            team.settings.endpoints[index].modelNames = mergedNames
        }
        if team.settings.endpoints[index].models.isEmpty {
            team.settings.endpoints[index].models = TeamModel.firstPicks(listed, service: service)
        }
        team.saveSettings()
    }
}
