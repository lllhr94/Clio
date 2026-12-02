import XCTest
@testable import Clio

final class ChatReplyContentTests: XCTestCase {
    func testLocalDocumentLinksStayDistinctFromWebLinks() throws {
        func path(_ raw: String) throws -> String? {
            ChatReplyContent.localPath(for: try XCTUnwrap(URL(string: raw)))
        }

        XCTAssertEqual(try path("书案/报告 甲.md"), "书案/报告 甲.md")
        let mixed = try XCTUnwrap(URL(string: "书案/报告%20甲.md"))
        XCTAssertTrue(ChatReplyContent.localPaths(for: mixed).contains("书案/报告 甲.md"))
        XCTAssertEqual(try path("/root/desk/notes.txt"), "/root/desk/notes.txt")
        XCTAssertEqual(try path("keys/phone.pub"), "keys/phone.pub")
        XCTAssertEqual(try path("sandbox:/root/desk/notes.txt"), "/root/desk/notes.txt")
        XCTAssertEqual(try path("file:///root/desk/notes.txt"), "file:///root/desk/notes.txt")
        XCTAssertNil(try path("https://example.org/notes.txt"))
        XCTAssertNil(try path("//example.org/notes.md"))
        XCTAssertNil(try path("file://example.org/notes.md"))
    }

    func testCopiesOneCompleteKeyWithoutMarkdownOrProse() {
        let key = syntheticKey(fill: 1)
        let reply = "这里是公钥：\n```text\n\(key) phone\n```"
        XCTAssertEqual(ChatReplyContent.singleSSHPublicKey(in: reply), key)
        XCTAssertEqual(ChatReplyContent.singleSSHPublicKey(in: "`\(key)`"), key)
        XCTAssertNil(ChatReplyContent.singleSSHPublicKey(in: reply + "\n" + syntheticKey(fill: 2)))
    }

    func testRejectsClippedRedactedAndMalformedKeys() {
        for raw in ["ssh-ed25519 AAAA…XYZ", "ssh-ed25519 AAAA...XYZ", "ssh-ed25519 [已隐去机密]"] {
            XCTAssertTrue(ChatReplyContent.isElidedPublicKey(raw))
            XCTAssertNil(ChatReplyContent.singleSSHPublicKey(in: raw))
        }

        XCTAssertFalse(ChatReplyContent.isElidedPublicKey(syntheticKey(fill: 1)))
        XCTAssertTrue(ChatReplyContent.isElidedPublicKey("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAAA=="))
        XCTAssertNil(ChatReplyContent.singleSSHPublicKey(in: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAAA=="))
        XCTAssertFalse(ChatReplyContent.isElidedPublicKey("printf '…'\n"))

        // Hard-wrapped multi-line SSH public key must be rejected so pasting into authorized_keys won't fail.
        let full = syntheticKey(fill: 2)
        let splitIdx = full.index(full.startIndex, offsetBy: 40)
        let wrapped = String(full[..<splitIdx]) + "\n" + String(full[splitIdx...])
        XCTAssertTrue(ChatReplyContent.isElidedPublicKey(wrapped))

        // Bulleted single valid public key is still recognized cleanly.
        XCTAssertEqual(ChatReplyContent.singleSSHPublicKey(in: "- `\(full)`"), full)

        // Private key header detection prevents copying private keys via clipboard_write(path:).
        XCTAssertTrue(ChatReplyContent.containsPrivateKeyHeader("-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n-----END OPENSSH PRIVATE KEY-----"))
        XCTAssertFalse(ChatReplyContent.containsPrivateKeyHeader(full))

        // Sandbox FileCard decoding handles percent-encoded Chinese filenames.
        let cards = FileCard.links(in: "[报告](sandbox:/root/desk/%E6%8A%A5%E5%91%8A.md)")
        XCTAssertEqual(cards?.first?.path, "/root/desk/报告.md")
    }

    private func syntheticKey(fill: UInt8) -> String {
        let type = "ssh-ed25519"
        var blob = Data([0, 0, 0, 11])
        blob.append(contentsOf: type.utf8)
        blob.append(contentsOf: [0, 0, 0, 32])
        blob.append(contentsOf: [UInt8](repeating: fill, count: 32))
        return "\(type) \(blob.base64EncodedString())"
    }
}
