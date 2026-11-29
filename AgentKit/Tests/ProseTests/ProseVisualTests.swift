import Prose
import XCTest

final class ProseVisualTests: XCTestCase {
    func testInlineVisualDetectorParsesLayer1PrimitivesAndToleratesTrailingCommas() {
        let kpiJSON = """
        {
          "type": "kpi",
          "title": "三季报核心指标",
          "items": [
            { "label": "前三季度净利润", "value": "1.52亿", "delta": "同比 +58.61%", "tone": "positive" },
            { "label": "三季度末在手订单", "value": "38.22亿", "delta": "同比 +72.64%", },
          ],
        }
        """
        let payload = InlineVisualDetector.classify(language: "clio-visual", text: kpiJSON, closed: true)
        guard case .native(let spec, _) = payload else {
            return XCTFail("Expected native KPI visual payload")
        }
        XCTAssertEqual(spec.normalizedType, "kpi")
        XCTAssertEqual(spec.items?.count, 2)
        XCTAssertEqual(spec.items?.first?.value, "1.52亿")

        // Streaming state holds skeleton before closing fence arrives.
        let streaming = InlineVisualDetector.classify(language: "clio-visual", text: "{ \"type\": \"chart\"", closed: false)
        if case .streaming = streaming {
            // ok
        } else {
            XCTFail("Expected streaming skeleton for unclosed visual fence")
        }

        // Malformed JSON safely degrades to nil (plain code fallback).
        XCTAssertNil(InlineVisualDetector.classify(language: "clio-visual", text: "{ not valid json", closed: true))
    }

    func testInlineVisualDetectorHandlesLayer2SVGHTMLMermaidAndPreservesCodeSnippets() {
        let svg = "<svg viewBox=\"0 0 100 100\"><circle cx=\"50\" cy=\"50\" r=\"40\"/></svg>"
        if case .canvas(.svg, _) = InlineVisualDetector.classify(language: "svg", text: svg, closed: true) {
            // ok
        } else {
            XCTFail("Expected SVG canvas")
        }

        let mmd = "flowchart LR\n  A[输入] --> B[分析]"
        if case .canvas(.mermaid, _) = InlineVisualDetector.classify(language: "mermaid", text: mmd, closed: true) {
            // ok
        } else {
            XCTFail("Expected Mermaid canvas")
        }

        // Short HTML teaching snippet MUST remain a regular code block.
        XCTAssertNil(InlineVisualDetector.classify(language: "html", text: "<a href=\"https://example.com\">Link</a>", closed: true))

        // Opt-in clio-card HTML becomes an interactive visual canvas.
        let cardHTML = "<meta name=\"clio-card\" content=\"1\"><div class=\"clio-calculator\" data-clio-calculate=\"sum\"></div>"
        if case .canvas(.html, _) = InlineVisualDetector.classify(language: "html", text: cardHTML, closed: true) {
            // ok
        } else {
            XCTFail("Expected interactive HTML canvas")
        }
    }

    func testTableSemanticHighlighterClassifiesEditorialBadges() {
        XCTAssertEqual(TableSemanticHighlighter.tone(for: "强利好"), .positive)
        XCTAssertEqual(TableSemanticHighlighter.tone(for: "+58.61%"), .positive)
        XCTAssertEqual(TableSemanticHighlighter.tone(for: "偏利空"), .negative)
        XCTAssertEqual(TableSemanticHighlighter.tone(for: "-9.81%"), .negative)
        XCTAssertEqual(TableSemanticHighlighter.tone(for: "先好后分化"), .warn)
        XCTAssertNil(TableSemanticHighlighter.tone(for: "半导体设备"))
    }
}
