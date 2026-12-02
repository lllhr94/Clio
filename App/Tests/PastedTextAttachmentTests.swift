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

    func testDisplayMatchesRealProductionFileNoteWithAndWithoutBody() {
        let path = "收件/粘贴片段-2026-12-02-abcdef12.txt"
        let realHeader = "［我放进书案的文件（书案路径；斗室里是 /root/desk 下同名路径），可以用 read_file 读、read_pdf 读 PDF、view_image 看图，或用 shell 处理："

        // Real sent message with user prose + production fileNote header ending in 「处理：」
        let withProse = PastedTextAttachment.display("看看这段日志\n\n\(realHeader)\n- 书案/\(path)］")
        XCTAssertEqual(withProse.paths, [path])
        XCTAssertEqual(withProse.body, "看看这段日志")

        // Real standalone long paste where ChatModel.send trimmed leading newlines
        let standalone = PastedTextAttachment.display("\(realHeader)\n- 书案/\(path)］")
        XCTAssertEqual(standalone.paths, [path])
        XCTAssertEqual(standalone.body, "")

        // Standalone long paste mixed with another regular file attachment
        let mixedStandalone = PastedTextAttachment.display("\(realHeader)\n- 书案/\(path)\n- 书案/收件/表格.csv］")
        XCTAssertEqual(mixedStandalone.paths, [path])
        XCTAssertEqual(mixedStandalone.body, "\(realHeader)\n- 书案/收件/表格.csv］")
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
        XCTAssertEqual(report.positions, [1, 0])
        XCTAssertEqual(report.entries.first?.refreshHz, 120)
        XCTAssertEqual(report.entries.first?.original, "11月24日 14:45:53  52 ms @ 120 Hz  絮语  · 滚动对话")
        XCTAssertNil(PastedTextAttachment.FrameReport("一篇没有掉帧记录的文章"))
    }
}
