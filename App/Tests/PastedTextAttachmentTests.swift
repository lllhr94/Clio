import XCTest
@testable import Clio

final class PastedTextAttachmentTests: XCTestCase {
    func testDisplaySeparatesPastedTextWithoutRemovingOtherAttachments() {
        let path = "收件/粘贴片段-2026-12-02-abcdef12.txt"
        let header = "［我放进书案的文件（书案路径；请读取）："
        let other = "- 书案/收件/表格.csv"
        let parts = PastedTextAttachment.display("帮我看一下\n\n\(header)\n- 书案/\(path)\n\(other)］")

        XCTAssertEqual(parts.paths, [path])
        XCTAssertEqual(parts.body, "帮我看一下\n\n\(header)\n\(other)］")
        XCTAssertFalse(PastedTextAttachment.path("../" + path))
        XCTAssertTrue(PastedTextAttachment.display("一段正文\n- 书案/\(path)］").paths.isEmpty)
    }

    func testFrameReportHandlesBothRefreshRateFormatsAndStopsAtProse() throws {
        let report = try XCTUnwrap(PastedTextAttachment.FrameReport("""
        Clio 诊断
        掉帧记录：共 2 次，最长 259 ms；絮语 2 次
        11月24日 14:45:53  52 ms @ 120 Hz  絮语  · 滚动对话
        11月24日 14:45:52  259 ms  调弦
        附注
        11月24日 13:45:52  88 ms  案头
        """))

        XCTAssertEqual(report.rows, [
            ["11月24日 14:45:53", "52", "絮语", "滚动对话"],
            ["11月24日 14:45:52", "259", "调弦", ""],
        ])
        XCTAssertNil(PastedTextAttachment.FrameReport("一篇没有掉帧记录的文章"))
    }
}
