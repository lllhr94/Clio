#if DEBUG || CLIO_OAUTH_STANDALONE
import Foundation
import Security
import CryptoKit

extension Data {
    var url64: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    init?(url64: String) {
        let raw = url64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: raw + String(repeating: "=", count: (4 - raw.count % 4) % 4))
    }
}

struct OAuthAttempt {
    let state: String
    let nonce: String
    let verifier: String
    let expires = Date().addingTimeInterval(600)
    init() throws {
        func random() throws -> String {
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw OAuthFailure("随机数生成失败") }
            return Data(bytes).url64
        }
        state = try random()
        nonce = try random()
        verifier = try random()
    }
    var challenge: String { Data(SHA256.hash(data: Data(verifier.utf8))).url64 }
}

struct OAuthCredentials: Codable {
    let client, subject, idToken, access, scope: String
    let refresh: String?
    let expires: Date
    var permitsPlan: Bool { scope.split(separator: " ").contains(Substring(OAuthContract.direct)) }
}

enum OAuthKeyStore {
    static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Clio.OAuth.OAuthSpike", kSecAttrAccount as String: name]
    }
    static func read(_ name: String) throws -> Data? {
        var q = query(name)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let value = result as? Data else { throw OAuthFailure("钥匙串读取失败") }
        return value
    }
    static func save(_ name: String, _ data: Data) throws {
        let q = query(name)
        let fields: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(q as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(q.merging(fields) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw OAuthFailure("钥匙串保存失败") }
    }
    static func host() throws -> String {
        if let data = try read("host"), let id = String(data: data, encoding: .utf8) { return id }
        let id = "urn:uuid:" + UUID().uuidString.lowercased()
        try save("host", Data(id.utf8))
        return id
    }
}

// SecKey accepts a PKCS#1 public key, encoded as a DER sequence of two positive integers.
private func der(_ tag: UInt8, _ content: Data) -> Data {
    var count = content.count
    var length = [UInt8]()
    if count < 128 { length = [UInt8(count)] }
    else {
        while count > 0 { length.insert(UInt8(count & 255), at: 0); count >>= 8 }
        length.insert(128 + UInt8(length.count), at: 0)
    }
    return Data([tag] + length) + content
}

func verifiedSubject(_ jwt: String, keys: Data, client: String, nonce: String) throws -> String {
    let invalid = OAuthFailure("OpenAI 身份令牌验证失败")
    let parts = jwt.components(separatedBy: ".")
    guard parts.count == 3, jwt.utf8.count <= 65536,
          let header = Data(url64: parts[0]), let payload = Data(url64: parts[1]), let signature = Data(url64: parts[2]),
          let h = try JSONSerialization.jsonObject(with: header) as? [String: Any],
          h["alg"] as? String == "RS256", let kid = h["kid"] as? String, !kid.isEmpty,
          let document = try JSONSerialization.jsonObject(with: keys) as? [String: Any],
          let jwks = document["keys"] as? [[String: Any]] else { throw invalid }
    let matching = jwks.filter { $0["kid"] as? String == kid }
    guard matching.count == 1 else { throw invalid }
    let jwk = matching[0]
    guard jwk["kty"] as? String == "RSA",
          jwk["alg"] == nil || jwk["alg"] as? String == "RS256",
          jwk["use"] == nil || jwk["use"] as? String == "sig",
          jwk["key_ops"] == nil || (jwk["key_ops"] as? [String])?.contains("verify") == true,
          let n = Data(url64: jwk["n"] as? String ?? ""), n.count >= 256,
          let e = Data(url64: jwk["e"] as? String ?? ""), !e.isEmpty else { throw invalid }
    func integer(_ bytes: Data) -> Data { der(2, bytes.first! >= 128 ? Data([0]) + bytes : bytes) }
    let rsa = der(48, integer(n) + integer(e))
    let attrs = [kSecAttrKeyClass: kSecAttrKeyClassPublic, kSecAttrKeyType: kSecAttrKeyTypeRSA] as CFDictionary
    guard let key = SecKeyCreateWithData(rsa as CFData, attrs, nil),
          SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data((parts[0] + "." + parts[1]).utf8) as CFData, signature as CFData, nil),
          let claims = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
          claims["iss"] as? String == OAuthContract.issuer, claims["nonce"] as? String == nonce,
          let exp = claims["exp"] as? Double, exp > Date().timeIntervalSince1970,
          let sub = claims["sub"] as? String, !sub.isEmpty else { throw invalid }
    let audiences = claims["aud"] as? [String] ?? [claims["aud"] as? String ?? ""]
    guard audiences.contains(client), (audiences.count == 1 && claims["azp"] == nil) || claims["azp"] as? String == client else { throw invalid }
    return sub
}
#endif
