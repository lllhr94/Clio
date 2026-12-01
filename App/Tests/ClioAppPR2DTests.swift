@testable import Clio
import Craft
import Foundation
import XCTest

final class ClioAppPR2DTests: XCTestCase {
    func testServiceExtrasUseSharedPersistenceKeys() throws {
        try withDefaults { defaults in
            XCTAssertFalse(ServiceExtras.isPaused("a", defaults: defaults))
            ServiceExtras.setPaused(true, for: "a", defaults: defaults)
            XCTAssertTrue(defaults.bool(forKey: "clio.endpoint.paused.a"))
            XCTAssertTrue(ServiceExtras.isPaused("a", defaults: defaults))
            XCTAssertFalse(ServiceExtras.isPaused("b", defaults: defaults))
            ServiceExtras.setPaused(false, for: "a", defaults: defaults)
            XCTAssertFalse(ServiceExtras.isPaused("a", defaults: defaults))

            XCTAssertEqual(ServiceCacheTier.allCases.map(\.rawValue), ["off", "5m", "1h"])
            XCTAssertEqual(ServiceExtras.cacheTier("a", defaults: defaults), .off)
            XCTAssertEqual(ServiceExtras.cacheTier("a", fallback: .fiveMinutes, defaults: defaults), .fiveMinutes)
            for tier in ServiceCacheTier.allCases {
                ServiceExtras.setCacheTier(tier, for: "a", defaults: defaults)
                XCTAssertEqual(ServiceExtras.cacheTier("a", defaults: defaults), tier)
                XCTAssertEqual(defaults.string(forKey: "clio.endpoint.cacheTier.a"), tier.rawValue)
            }
        }
    }

    func testNonSecretHeadersAreSanitizedOnReadAndWrite() throws {
        try withDefaults { defaults in
            let allowed = ["HTTP-Referer": "https://example.com", "X-Title": "Clio", "X-Custom-Tag": "test"]
            let denied = [
                "Authorization", "proxy-authorization", "x-api-key", "api-key", "Cookie", "Set-Cookie",
                "x-auth-token", "X-Secret-Token", "X-Plain-Key", "X-Password", "x-credential-label",
                " X-Title", "X-Title\nOther", "Host",
            ]
            var unsafe = allowed
            for name in denied { unsafe[name] = "fixture" }
            unsafe["X-Custom-Line"] = "one\r\ntwo"
            unsafe["X-Custom-Auth"] = "Bearer example"
            ServiceExtras.setCustomHeaders(unsafe, for: "a", defaults: defaults)

            let key = "clio.endpoint.customHeaders.a"
            let stored = try XCTUnwrap(defaults.data(forKey: key))
            XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: stored), allowed)
            defaults.set(try JSONEncoder().encode(unsafe), forKey: key)
            XCTAssertEqual(ServiceExtras.customHeaders("a", defaults: defaults), allowed)
        }
    }

    @MainActor
    func testRecentModelsOnlyReturnsUniqueActiveRefs() throws {
        try withDefaults { defaults in
            for ref in ["a/old", "a/first", "b/company/second", "a/third", "a/first"] {
                RecentModelsStore.record(ref, defaults: defaults)
            }
            let key = "clio.models.recent"
            let data = try XCTUnwrap(defaults.data(forKey: key))
            XCTAssertEqual(try JSONDecoder().decode([String].self, from: data), ["a/first", "a/third", "b/company/second"])

            let a = Endpoint(id: "a", name: "A", kind: .openai, baseURL: "https://example.com", models: ["first"])
            let b = Endpoint(id: "b", name: "B", kind: .openai, baseURL: "https://example.com", models: ["company/second"])
            XCTAssertEqual(RecentModelsStore.recent(in: [a, b], defaults: defaults), ["a/first", "b/company/second"])
            XCTAssertEqual(RecentModelsStore.recent(in: [b], defaults: defaults), ["b/company/second"])
            ServiceExtras.setPaused(true, for: "b", defaults: defaults)
            XCTAssertEqual(RecentModelsStore.recent(in: [a, b], defaults: defaults), ["a/first"])
            XCTAssertEqual(ModelChoices.selectableEndpoints(in: [a, b], defaults: defaults).map(\.id), ["a"])
        }
    }

    func testOpenRouterPKCEAndLoopbackCallback() throws {
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        let attempt = OpenRouterKeyOAuth.Attempt(verifier: verifier, state: "fixture")
        let ports: [UInt16] = [41729, 56813]
        for port in ports {
            let url = try XCTUnwrap(OpenRouterKeyOAuth.authorizationURL(port: port, attempt: attempt))
            let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            let query = Dictionary(uniqueKeysWithValues: try XCTUnwrap(parts.queryItems).map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(parts.scheme, "https")
            XCTAssertEqual(parts.host, "openrouter.ai")
            XCTAssertEqual(parts.path, "/auth")
            XCTAssertEqual(query["callback_url"], "http://127.0.0.1:\(port)/callback")
            XCTAssertEqual(query["state"], "fixture")
            XCTAssertEqual(query["code_challenge_method"], "S256")
            XCTAssertEqual(query["code_challenge"], "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
            XCTAssertFalse(url.absoluteString.contains("localhost:3000"))
        }
        let valid = "http://127.0.0.1:41729/callback?state=fixture&code=auth-code"
        XCTAssertEqual(OpenRouterKeyOAuth.callbackCode(try XCTUnwrap(URL(string: valid)), port: 41729, state: "fixture"), "auth-code")
        for wrong in [
            valid + "&code=duplicate", valid + "&state=fixture", valid + "#fragment",
            valid.replacingOccurrences(of: "127.0.0.1", with: "192.168.1.3"),
            valid.replacingOccurrences(of: "fixture", with: "wrong"),
        ] {
            XCTAssertNil(OpenRouterKeyOAuth.callbackCode(try XCTUnwrap(URL(string: wrong)), port: 41729, state: "fixture"))
        }
        XCTAssertNil(OpenRouterKeyOAuth.authorizationURL(port: 0, attempt: attempt))
        XCTAssertEqual(try OpenRouterKeyOAuth.parseKey(Data(#"{"key":"fixture-key"}"#.utf8)), "fixture-key")
        XCTAssertThrowsError(try OpenRouterKeyOAuth.parseKey(Data(#"{"key":" "}"#.utf8)))
        XCTAssertThrowsError(try OpenRouterKeyOAuth.parseKey(Data(#"{"error":"bad response"}"#.utf8)))
    }

    func testKimiDeviceCodeAndPollingStates() throws {
        let fixture = #"{"device_code":"device","user_code":"ABCD-ZYXW","verification_uri":"https://auth.kimi.com/activate","verification_uri_complete":"https://auth.kimi.com/activate?user_code=ABCD-ZYXW","expires_in":600}"#
        let grant = try KimiDeviceOAuth.parseAuthorization(Data(fixture.utf8))
        XCTAssertEqual(grant.userCode, "ABCD-ZYXW")
        XCTAssertEqual(grant.deviceCode, "device")
        XCTAssertEqual(grant.pollingInterval, 5)
        XCTAssertEqual(grant.expiresIn, 600)
        XCTAssertEqual(grant.browserURL.query, "user_code=ABCD-ZYXW")
        for replacement in ["http://auth.kimi.com", "https://127.0.0.1", "https://auth.kimi.com.evil.example"] {
            let invalid = fixture.replacingOccurrences(of: "https://auth.kimi.com", with: replacement)
            XCTAssertThrowsError(try KimiDeviceOAuth.parseAuthorization(Data(invalid.utf8)))
        }
        let states: [(String, KimiDeviceOAuth.Poll)] = [
            ("authorization_pending", .pending), ("slow_down", .slowDown),
            ("expired_token", .expired), ("access_denied", .denied),
        ]
        for (error, expected) in states {
            let data = Data("{\"error\":\"\(error)\"}".utf8)
            XCTAssertEqual(try KimiDeviceOAuth.parsePoll(data, status: 400), expected)
            XCTAssertThrowsError(try KimiDeviceOAuth.parsePoll(data, status: 302))
        }
        let response = Data(#"{"access_token":"fixture","token_type":"bearer","expires_in":180,"refresh_token":"refresh-fixture"}"#.utf8)
        guard case .success(let token) = try KimiDeviceOAuth.parsePoll(response, status: 200) else {
            return XCTFail("Expected a token")
        }
        XCTAssertEqual(token.accessToken, "fixture")
        XCTAssertEqual(token.expiresIn, 180)
    }

    func testPresetsAndExperimentalRegistration() throws {
        let expected = Set(["zhipu-coding", "minimax-coding", "stepfun", "modelscope", "opencode-go", "aihubmix", "kimi-code"])
        XCTAssertEqual(Set(Service.catalog.filter { $0.category == .codingPlan }.map(\.id)), expected)
        XCTAssertEqual(Set(Service.catalog.map(\.id)).count, Service.catalog.count)
        XCTAssertEqual(Set(Service.catalog.map(\.category)), Set(Service.Category.allCases))
        for id in expected {
            let preset = try XCTUnwrap(Service.byID[id])
            for address in preset.addresses {
                XCTAssertEqual(URL(string: address.url)?.scheme, "https", id)
                XCTAssertNotNil(URL(string: address.url)?.host, id)
            }
            XCTAssertTrue(preset.kind.isSupportedProtocol, id)
        }
        XCTAssertFalse(ExperimentalOAuth.initiallyExpanded)
        XCTAssertEqual(ExperimentalOAuth.providers.count, 4)
        XCTAssertNotNil(ExperimentalOAuth.Registration(clientID: "fixture", callback: try XCTUnwrap(OAuthLoopbackAddress.callback(port: 41729))))
        let lan = try XCTUnwrap(URL(string: "http://192.168.0.2:41729/callback"))
        XCTAssertNil(ExperimentalOAuth.Registration(clientID: "fixture", callback: lan))
    }

    func testMagpiePresetAndEndpointRecognition() throws {
        let magpie = try XCTUnwrap(Service.byID["magpie"])
        XCTAssertEqual(magpie.domain, "usemagpie.ai")
        XCTAssertTrue(magpie.editableAddress)
        XCTAssertTrue(magpie.keyless)
        XCTAssertEqual(magpie.defaultKey, "magpie")
        XCTAssertEqual(magpie.category, .recommended)

        let byService = Endpoint(id: "m1", name: "My Gateway", kind: .openaiResponses, baseURL: "https://gw.example.com/v1", models: [], service: "magpie")
        XCTAssertEqual(Service.of(byService)?.id, "magpie")

        let byPort = Endpoint(id: "m2", name: "Local Relay", kind: .openai, baseURL: "http://192.168.1.8:3425/v1", models: [])
        XCTAssertEqual(Service.of(byPort)?.id, "magpie")

        let byChineseName = Endpoint(id: "m3", name: "喜鹊中转", kind: .anthropic, baseURL: "https://relay.example.com", models: [])
        XCTAssertEqual(Service.of(byChineseName)?.id, "magpie")

        let ollama = Endpoint(id: "o1", name: "Local Ollama", kind: .openai, baseURL: "http://127.0.0.1:11434/v1", models: [])
        XCTAssertNil(Service.of(ollama))
    }

    func testProviderPKCEOAuthURLCallbackAndTokenParsing() throws {
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        let attempt = ProviderPKCEOAuth.Attempt(verifier: verifier, state: "state-123")
        XCTAssertEqual(attempt.challenge, "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")

        let config = ProviderOAuthConfig(
            authorizationURL: "https://auth.example.com/oauth/authorize",
            tokenURL: "https://auth.example.com/oauth/token",
            clientID: "clio-client",
            scope: "openid profile",
            callbackMode: .customScheme
        )
        let callbackURL = try XCTUnwrap(URL(string: ProviderPKCEOAuth.customRedirectURI))
        let authURL = try XCTUnwrap(ProviderPKCEOAuth.authorizationURL(config: config, callbackURL: callbackURL, attempt: attempt))
        let parts = try XCTUnwrap(URLComponents(url: authURL, resolvingAgainstBaseURL: false))
        let query = Dictionary(uniqueKeysWithValues: try XCTUnwrap(parts.queryItems).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["response_type"], "code")
        XCTAssertEqual(query["client_id"], "clio-client")
        XCTAssertEqual(query["redirect_uri"], "clio://oauth/provider")
        XCTAssertEqual(query["state"], "state-123")
        XCTAssertEqual(query["code_challenge"], "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertEqual(query["code_challenge_method"], "S256")
        XCTAssertEqual(query["scope"], "openid profile")

        let okCallback = try XCTUnwrap(URL(string: "clio://oauth/provider?code=abc123&state=state-123"))
        XCTAssertEqual(ProviderPKCEOAuth.parseCallback(okCallback, expectedCallback: callbackURL, expectedState: "state-123"), .success("abc123"))

        let deniedCallback = try XCTUnwrap(URL(string: "clio://oauth/provider?state=state-123&error=access_denied&error_description=User+cancelled"))
        if case .failure(.providerDenied) = ProviderPKCEOAuth.parseCallback(deniedCallback, expectedCallback: callbackURL, expectedState: "state-123") {
        } else {
            XCTFail("Expected providerDenied")
        }

        let badState = try XCTUnwrap(URL(string: "clio://oauth/provider?code=abc123&state=wrong"))
        if case .failure(.invalidCallback) = ProviderPKCEOAuth.parseCallback(badState, expectedCallback: callbackURL, expectedState: "state-123") {
        } else {
            XCTFail("Expected invalidCallback")
        }

        let loopbackExpected = try XCTUnwrap(ProviderPKCEOAuth.loopbackCallbackURL(port: 41729, path: "/callback"))
        let loopbackOK = try XCTUnwrap(URL(string: "http://127.0.0.1:41729/callback?state=state-123&code=loop-ok"))
        XCTAssertEqual(ProviderPKCEOAuth.parseCallback(loopbackOK, expectedCallback: loopbackExpected, expectedState: "state-123"), .success("loop-ok"))

        let jwtHeader = ProviderPKCEOAuth.base64URL(Data(#"{"alg":"RS256"}"#.utf8))
        let jwtPayload = ProviderPKCEOAuth.base64URL(Data(#"{"email":"dev@example.com","sub":"u1"}"#.utf8))
        let idToken = "\(jwtHeader).\(jwtPayload).sig"
        let tokenJSON = #"{"access_token":"tok-1","token_type":"Bearer","expires_in":3600,"refresh_token":"ref-1","id_token":"\#(idToken)"}"#
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let parsed = try ProviderPKCEOAuth.parseTokenResponse(Data(tokenJSON.utf8), status: 200, now: now)
        XCTAssertEqual(parsed.accessToken, "tok-1")
        XCTAssertEqual(parsed.refreshToken, "ref-1")
        XCTAssertEqual(parsed.expiresAt, now.addingTimeInterval(3600))
        XCTAssertEqual(parsed.accountLabel, "dev@example.com")

        XCTAssertThrowsError(try ProviderPKCEOAuth.parseTokenResponse(Data(#"{"access_token":"bad token"}"#.utf8), status: 200))
        XCTAssertThrowsError(try ProviderPKCEOAuth.parseTokenResponse(Data(#"{"access_token":"tok","token_type":"mac"}"#.utf8), status: 200))
        XCTAssertThrowsError(try ProviderPKCEOAuth.parseTokenResponse(Data(#"{"error":"invalid_grant"}"#.utf8), status: 400))
    }

    func testModelFamilyCatalogGrouping() {
        let models = ["gpt-5.3-codex", "claude-sonnet-4-5", "gemini-2.5-pro", "deepseek-v4-pro", "custom-alpha"]
        let groups = ModelFamilyCatalog.group(models)
        XCTAssertEqual(groups.map(\.id), ["openai", "claude", "gemini", "deepseek", "other"])
        XCTAssertEqual(groups.map(\.number), ["01", "02", "03", "04", "05"])
        XCTAssertEqual(groups[0].models, ["gpt-5.3-codex"])
    }

    func testProviderOAuthSessionRedactionAndBackupExclusion() throws {
        let config = ProviderOAuthConfig(
            authorizationURL: "https://auth.example.com/oauth/authorize",
            tokenURL: "https://auth.example.com/oauth/token",
            clientID: "public-client-id",
            scope: "openid",
            callbackMode: .customScheme
        )
        let session = ProviderOAuthSession(
            config: config,
            accessToken: "oauth-access-secret-999",
            refreshToken: "oauth-refresh-secret-888",
            expiresAt: Date().addingTimeInterval(3600),
            accountLabel: "user@example.com",
            signedInAt: Date(),
            needsReauth: false,
            lastError: nil
        )
        let encoded = try JSONEncoder().encode(session)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(json["access_token"] as? String, "oauth-access-secret-999")
        XCTAssertEqual(json["refresh_token"] as? String, "oauth-refresh-secret-888")

        let extracted = Set(Vault.extractSecrets(from: encoded))
        XCTAssertTrue(extracted.contains("oauth-access-secret-999"))
        XCTAssertTrue(extracted.contains("oauth-refresh-secret-888"))
        XCTAssertFalse(extracted.contains("public-client-id"))
        XCTAssertFalse(extracted.contains("user@example.com"))

        let oauthID = "test-oauth-\(UUID().uuidString)"
        let endpoint = Endpoint(id: oauthID, name: "OAuth Test", kind: .openai, baseURL: "https://api.example.com/v1", models: [])
        defer {
            ProviderOAuthStore.clear(for: oauthID)
            Vault.remove(EndpointKeyCoordinator.legacyKeySlot(for: oauthID))
        }
        ProviderOAuthStore.save(session, for: oauthID)
        XCTAssertTrue(ProviderOAuthStore.isOAuthEndpoint(oauthID))
        XCTAssertEqual(ProviderOAuthStore.meta(for: oauthID)?.accountLabel, "user@example.com")

        // Even if a stale legacy key existed, OAuth endpoints are never exported in static key backups.
        Vault.save("stale-static-key", as: EndpointKeyCoordinator.legacyKeySlot(for: oauthID))
        let exported = TeamModel.exportBackupKeys(endpoints: [endpoint], allowedIDs: [oauthID])
        XCTAssertNil(exported[oauthID])

        ProviderOAuthStore.markNeedsReauth("expired", for: oauthID)
        XCTAssertEqual(ProviderOAuthStore.meta(for: oauthID)?.needsReauth, true)
        XCTAssertNil(TeamModel.resolveEndpointKey(for: endpoint))

        ProviderOAuthStore.clear(for: oauthID)
        XCTAssertFalse(ProviderOAuthStore.isOAuthEndpoint(oauthID))
    }

    func testServiceExtrasPostsDidChangeNotification() throws {
        try withDefaults { defaults in
            let id = "svc-notify-\(UUID().uuidString)"
            var observed: [String] = []
            let token = NotificationCenter.default.addObserver(
                forName: ServiceExtras.didChangeNotification,
                object: id,
                queue: nil
            ) { notification in
                if let object = notification.object as? String {
                    observed.append(object)
                }
            }
            defer { NotificationCenter.default.removeObserver(token) }

            ServiceExtras.setPaused(true, for: id, defaults: defaults)
            ServiceExtras.setCacheTier(.oneHour, for: id, defaults: defaults)
            ServiceExtras.setCustomHeaders(["X-Custom": "1"], for: id, defaults: defaults)
            ServiceExtras.setExtraBodyJSON(#"{"top_p":0.9}"#, for: id, defaults: defaults)

            XCTAssertEqual(observed.count, 4)
        }
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "ClioAppPR2DTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }
}
