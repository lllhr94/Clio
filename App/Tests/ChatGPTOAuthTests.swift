@testable import Clio
import Foundation
import Security
import XCTest

final class ChatGPTOAuthTests: XCTestCase {
    // MARK: - Callback & Authorization URL Contract

    func testCallbackAcceptsInitialRegistrationAndReturningSignIn() throws {
        let initial = ChatGPTOAuthContract.parseCallback(
            target: "/auth/callback?state=s123&code=auth_code&client_id=oaiapp_abc",
            expectedState: "s123",
            registeredClientID: nil
        )
        XCTAssertEqual(try initial.get(), .init(code: "auth_code", clientID: "oaiapp_abc"))

        let returning = ChatGPTOAuthContract.parseCallback(
            target: "/auth/callback?state=s123&code=auth_code2",
            expectedState: "s123",
            registeredClientID: "oaiapp_abc"
        )
        XCTAssertEqual(try returning.get(), .init(code: "auth_code2", clientID: "oaiapp_abc"))
    }

    func testCallbackRejectsInvalidStatesDuplicateParamsAndDynamicClient() {
        let badCases: [(String, String?)] = [
            ("/auth/callback?state=s123&error=access_denied", nil),
            ("/auth/callback?state=wrong&code=a&client_id=oaiapp_1", nil),
            ("/auth/callback?state=s123&state=s123&code=a&client_id=oaiapp_1", nil),
            ("/auth/callback?state=s123&code=a&client_id=oaiapp_other", "oaiapp_saved"),
            ("/auth/callback?state=s123&code=a", nil),
            ("/auth/callback?state=s123&code=a&client_id=dynamic_agent_client", nil),
            ("/callback?state=s123&code=a&client_id=oaiapp_1", nil),
            ("/auth/callback?state=s123&code=a&client_id=oaiapp_1#frag", nil),
        ]
        for (target, registered) in badCases {
            let result = ChatGPTOAuthContract.parseCallback(
                target: target,
                expectedState: "s123",
                registeredClientID: registered
            )
            if case .success = result {
                XCTFail("Expected callback rejection for target: \(target)")
            }
        }
    }

    func testFirstRegistrationRequestsPlanConsentInTheSameAuthorization() throws {
        let attempt = ChatGPTOAuthContract.Attempt(
            state: "st",
            nonce: "nn",
            verifier: "ver",
            expiresAt: Date().addingTimeInterval(600)
        )
        let step1 = try XCTUnwrap(ChatGPTOAuthContract.authorizationURL(
            redirectURI: "http://127.0.0.1:43210/auth/callback",
            registeredClientID: nil,
            hostID: "urn:uuid:host-1",
            attempt: attempt,
            idTokenHint: "must.not.leak"
        ))
        let step1Items = Dictionary(
            uniqueKeysWithValues: (URLComponents(url: step1, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") }
        )
        XCTAssertEqual(step1Items["client_id"], "dynamic_agent_client")
        XCTAssertEqual(step1Items["agent_name_hint"], "Clio")
        XCTAssertEqual(step1Items["ext_agent_host_id"], "urn:uuid:host-1")
        XCTAssertEqual(Set((step1Items["scope"] ?? "").split(separator: " ").map(String.init)), [
            "openid", "profile", "email", "offline_access", "resource.invoke", "chatgpt.tokens.use.direct",
        ])
        XCTAssertEqual(step1Items["resource"], "https://api.openai.com/v1")
        XCTAssertEqual(step1Items["redirect_uri"], "http://127.0.0.1:43210/auth/callback")
        XCTAssertEqual(step1Items["code_challenge_method"], "S256")
        XCTAssertEqual(step1Items["state"], attempt.state)
        XCTAssertEqual(step1Items["nonce"], attempt.nonce)
        XCTAssertNil(step1Items["prompt"])
        XCTAssertNil(step1Items["id_token_hint"])

        let step2 = try XCTUnwrap(ChatGPTOAuthContract.authorizationURL(
            redirectURI: "http://127.0.0.1:43210/auth/callback",
            registeredClientID: "oaiapp_issued",
            hostID: "urn:uuid:host-1",
            attempt: attempt,
            idTokenHint: "id.jwt.hint"
        ))
        let step2Items = Dictionary(
            uniqueKeysWithValues: (URLComponents(url: step2, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") }
        )
        XCTAssertEqual(step2Items["client_id"], "oaiapp_issued")
        XCTAssertNil(step2Items["agent_name_hint"])
        XCTAssertEqual(step2Items["prompt"], "consent")
        XCTAssertEqual(step2Items["id_token_hint"], "id.jwt.hint")
        XCTAssertTrue(ChatGPTOAuthContract.scopePermitsDirectPlan(step2Items["scope"]))
    }

    func testScopePermitsDirectPlanAndRevocationValidation() {
        XCTAssertFalse(ChatGPTOAuthContract.scopePermitsDirectPlan(nil))
        XCTAssertFalse(ChatGPTOAuthContract.scopePermitsDirectPlan("openid profile email"))
        XCTAssertTrue(ChatGPTOAuthContract.scopePermitsDirectPlan("openid chatgpt.tokens.use.direct offline_access"))

        XCTAssertNotNil(ChatGPTOAuthContract.validateRevocationEndpoint("https://auth.openai.com/oauth/revoke"))
        XCTAssertNil(ChatGPTOAuthContract.validateRevocationEndpoint("http://auth.openai.com/oauth/revoke"))
        XCTAssertNil(ChatGPTOAuthContract.validateRevocationEndpoint("https://evil.example.com/oauth/revoke"))
        XCTAssertNil(ChatGPTOAuthContract.validateRevocationEndpoint("https://auth.openai.com:8443/oauth/revoke"))
        XCTAssertNil(ChatGPTOAuthContract.validateRevocationEndpoint("https://user@auth.openai.com/oauth/revoke"))
    }

    // MARK: - RS256 JWKS ID Token Verification

    func testDERPositiveIntegerHandlesLeadingZerosAndSlicedData() {
        let sliced = Data([0xFF, 0x00, 0x00, 0x80]).dropFirst()
        XCTAssertEqual(ChatGPTOAuthContract.derPositiveInteger(sliced), Data([0x02, 0x02, 0x00, 0x80]))
        XCTAssertEqual(ChatGPTOAuthContract.derPositiveInteger(Data([0x80])), Data([0x02, 0x02, 0x00, 0x80]))
        XCTAssertEqual(ChatGPTOAuthContract.derPositiveInteger(Data([0x00, 0x7F])), Data([0x02, 0x01, 0x7F]))
        XCTAssertEqual(ChatGPTOAuthContract.derPositiveInteger(Data([0x00, 0x00])), Data([0x02, 0x01, 0x00]))
    }


    func testVerifyIDTokenAcceptsValidRS256AndRejectsTamperingOrMismatchedClaims() throws {
        // Generate an ephemeral 2048-bit RSA keypair to test real RS256 DER + SecKeyVerifySignature.
        let params: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits: 2048,
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(params as CFDictionary, &error),
              let publicKey = SecKeyCopyPublicKey(privateKey),
              let rawPublic = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            XCTFail("Failed to generate RSA test key: \(String(describing: error?.takeRetainedValue()))")
            return
        }

        let (modulus, exponent) = try parsePKCS1RSAPublicKey(rawPublic)
        let jwksObject: [String: Any] = [
            "keys": [[
                "kty": "RSA",
                "kid": "k1",
                "use": "sig",
                "alg": "RS256",
                "n": ProviderPKCEOAuth.base64URL(Data([0]) + modulus), // leading 0 tests canonical DER stripping
                "e": ProviderPKCEOAuth.base64URL(exponent),
            ]]
        ]
        let jwksData = try JSONSerialization.data(withJSONObject: jwksObject)
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        func makeJWT(claims: [String: Any], kid: String = "k1") throws -> String {
            let headerData = try JSONSerialization.data(withJSONObject: ["alg": "RS256", "kid": kid, "typ": "JWT"])
            let payloadData = try JSONSerialization.data(withJSONObject: claims)
            let signingInput = "\(ProviderPKCEOAuth.base64URL(headerData)).\(ProviderPKCEOAuth.base64URL(payloadData))"
            var signError: Unmanaged<CFError>?
            guard let sig = SecKeyCreateSignature(
                privateKey,
                .rsaSignatureMessagePKCS1v15SHA256,
                Data(signingInput.utf8) as CFData,
                &signError
            ) as Data? else {
                throw signError!.takeRetainedValue()
            }
            return "\(signingInput).\(ProviderPKCEOAuth.base64URL(sig))"
        }

        let validClaims: [String: Any] = [
            "iss": ChatGPTOAuthContract.issuer,
            "sub": "user_abc123456789",
            "aud": "oaiapp_client",
            "nonce": "nonce_xyz",
            "exp": now.timeIntervalSince1970 + 3600,
            "email": "tester@example.com",
        ]
        let validJWT = try makeJWT(claims: validClaims)
        let verified = try ChatGPTOAuthContract.verifyIDToken(
            validJWT,
            jwksData: jwksData,
            expectedClientID: "oaiapp_client",
            expectedNonce: "nonce_xyz",
            now: now
        )
        XCTAssertEqual(verified.subject, "user_abc123456789")
        XCTAssertEqual(verified.displayLabel, "tester@example.com")

        // Wrong nonce rejected.
        XCTAssertThrowsError(try ChatGPTOAuthContract.verifyIDToken(
            validJWT,
            jwksData: jwksData,
            expectedClientID: "oaiapp_client",
            expectedNonce: "wrong_nonce",
            now: now
        ))

        // Expired token rejected.
        XCTAssertThrowsError(try ChatGPTOAuthContract.verifyIDToken(
            validJWT,
            jwksData: jwksData,
            expectedClientID: "oaiapp_client",
            expectedNonce: "nonce_xyz",
            now: now.addingTimeInterval(7200)
        ))

        // Tampered payload rejected.
        var tamperedParts = validJWT.components(separatedBy: ".")
        let evilPayload = try JSONSerialization.data(withJSONObject: validClaims.merging(["sub": "evil"]) { _, new in new })
        tamperedParts[1] = ProviderPKCEOAuth.base64URL(evilPayload)
        XCTAssertThrowsError(try ChatGPTOAuthContract.verifyIDToken(
            tamperedParts.joined(separator: "."),
            jwksData: jwksData,
            expectedClientID: "oaiapp_client",
            expectedNonce: "nonce_xyz",
            now: now
        ))
    }

    // MARK: - ProviderOAuth Backward Compatibility

    func testLegacyProviderOAuthSessionAndConfigDecodeCleanly() throws {
        let legacyJSON = """
        {
          "config": {
            "authorizationURL": "https://auth.example.com/authorize",
            "tokenURL": "https://auth.example.com/token",
            "clientID": "cid",
            "scope": "openid",
            "callbackMode": "customScheme",
            "callbackPath": "/callback"
          },
          "access_token": "tok_123",
          "signed_in_at": 0,
          "needs_reauth": false
        }
        """
        let decoded = try JSONDecoder().decode(ProviderOAuthSession.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.accessToken, "tok_123")
        XCTAssertNil(decoded.providerKind)
        XCTAssertNil(decoded.config.resource)
        XCTAssertNil(decoded.config.requiredScope)
        XCTAssertTrue(ProviderPKCEOAuth.scopeMatches(required: decoded.config.requiredScope, granted: decoded.grantedScope))
    }

    // MARK: - Minimal ASN.1 PKCS#1 RSAPublicKey Parser for Test Fixture

    private func parsePKCS1RSAPublicKey(_ der: Data) throws -> (Data, Data) {
        var idx = 0
        func readLength() throws -> Int {
            let first = Int(der[idx]); idx += 1
            if first < 0x80 { return first }
            let count = first & 0x7F
            var len = 0
            for _ in 0..<count {
                len = (len << 8) | Int(der[idx]); idx += 1
            }
            return len
        }
        guard der[idx] == 0x30 else { throw NSError(domain: "TestDER", code: 1) }
        idx += 1
        _ = try readLength()
        func readInteger() throws -> Data {
            guard der[idx] == 0x02 else { throw NSError(domain: "TestDER", code: 2) }
            idx += 1
            let len = try readLength()
            var bytes = Data(der[idx..<(idx + len)])
            idx += len
            while bytes.count > 1 && bytes.first == 0 { bytes.removeFirst() }
            return bytes
        }
        return (try readInteger(), try readInteger())
    }
}
