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
        XCTAssertNil(ChatReplyContent.singleSSHPublicKey(in: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAAA=="))
        XCTAssertFalse(ChatReplyContent.isElidedPublicKey("printf '…'\n"))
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
