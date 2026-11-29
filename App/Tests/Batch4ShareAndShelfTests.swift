import XCTest
@testable import Clio

final class Batch4ShareAndShelfTests: XCTestCase {
    func testSharedDraftPayloadFormatsURLTitleAndTextCleanly() throws {
        let urlOnly = SharedDraftPayload(text: "", url: "https://example.com/article", title: "Example Article")
        XCTAssertEqual(urlOnly.formattedDraft, "请帮我看看这个链接（Example Article）：\nhttps://example.com/article")

        let textAndURL = SharedDraftPayload(text: "帮我总结这篇", url: "https://example.com/a", title: "Ignored")
        XCTAssertEqual(textAndURL.formattedDraft, "帮我总结这篇\n\nhttps://example.com/a")

        let data = try JSONEncoder().encode(textAndURL)
        let decoded = try JSONDecoder().decode(SharedDraftPayload.self, from: data)
        XCTAssertEqual(decoded, textAndURL)
    }

    func testShortcutTextParsesShareURLFallbackQuery() {
        let url = URL(string: "clio://share?text=%E6%B5%8B%E8%AF%95%E6%96%87%E6%9C%AC&url=https%3A%2F%2Fexample.com")!
        let parsed = ShortcutText.fromURL(url)
        XCTAssertTrue(parsed.contains("测试文本"))
        XCTAssertTrue(parsed.contains("https://example.com"))
    }
}
