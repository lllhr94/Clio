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

    func testWidgetWaitsForItsRealBoundaryAndPreservesFollowingProse() {
        let line = #"clio-widget: {"html":"<input type='range'>"}"#
        for prefix in [String(line.prefix(21)), line] {
            let repaired = ProseStreamRepairCore.repair(prefix).repaired
            XCTAssertEqual(Prose.parse(repaired, streaming: true), [
                .code(language: "clio-card", text: "", closed: false),
            ])
        }
        XCTAssertEqual(Prose.parse(line + "\n\n## 后文", streaming: true), [
            .code(language: "clio-card", text: "<input type='range'>", closed: true),
            .heading(level: 2, text: "后文"),
        ])
        XCTAssertEqual(Prose.parse("clio-widget: {oops\n\n## 后文").last, .heading(level: 2, text: "后文"))
    }

    func testLegacyVisualDoesNotUseSyntheticClosers() {
        let source = "```clio-card\n<div>Hi</div>"
        let repaired = ProseStreamRepairCore.repair(source)
        XCTAssertTrue(repaired.appliedClosers.isEmpty)
        XCTAssertEqual(Prose.parse(repaired.repaired, streaming: true), [
            .code(language: "clio-card", text: "<div>Hi</div>", closed: false),
        ])
        XCTAssertEqual(Prose.parse(source + "\n\n## More").last, .heading(level: 2, text: "More"))
        let example = "<style>div{color:red}</style>\n<div>\none\ntwo\nthree\n</div>"
        XCTAssertNil(InlineVisualDetector.classify(language: "html", text: example, closed: true))
        XCTAssertFalse(InlineVisualDetector.isOptedIn("<!-- <meta name='clio-card' content='1'> -->"))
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

    func testVisualSpecAcceptsCommonLLMKeyAliases() {
        let aliasChart = #"{"type":"chart","chartType":"bar","series":[{"name":"营收","points":[{"x":"Q1","y":10}]}]}"#
        if case .native(let spec, _) = InlineVisualDetector.classify(language: "clio-visual", text: aliasChart, closed: true) {
            XCTAssertEqual(spec.chartKind, "bar")
        } else {
            XCTFail("Expected bar chart from chartType alias")
        }

        let aliasRanking = #"{"type":"ranking","max":5,"items":[{"name":"核心设备","rating":5,"tone":"positive"}]}"#
        if case .native(let spec, _) = InlineVisualDetector.classify(language: "clio-visual", text: aliasRanking, closed: true) {
            XCTAssertEqual(spec.maxScore, 5)
            XCTAssertEqual(spec.ranking?.first?.label, "核心设备")
            XCTAssertEqual(spec.ranking?.first?.score, 5)
        } else {
            XCTFail("Expected ranking from items/max/name/rating aliases")
        }

        let aliasTree = #"{"type":"tree","root":{"title":"母公司","children":[{"title":"子公司","lines":["业务一","业务二"]}]}}"#
        if case .native(let spec, _) = InlineVisualDetector.classify(language: "clio-visual", text: aliasTree, closed: true) {
            XCTAssertEqual(spec.root?.children?.first?.bullets, ["业务一", "业务二"])
        } else {
            XCTFail("Expected tree from lines alias")
        }
    }
    func testStandaloneChartPreservesFollowingMarkdownAndFiles() {
        let chart = #"{"type":"chart","xAxis":"number","series":[{"name":"息","points":[{"x":1,"y":12}]}]}"#
        let blocks = Prose.parse("前文\nclio-chart: \(chart)\n## 附注\n\n[文件](记录.txt)")
        XCTAssertEqual(blocks.count, 4)
        guard case .code(let language, let source, let closed) = blocks[1] else {
            return XCTFail("Expected a standalone chart")
        }
        XCTAssertEqual(language, "clio-chart")
        XCTAssertEqual(source, chart)
        XCTAssertTrue(closed)
        guard case .heading = blocks[2], case .paragraph("[文件](记录.txt)") = blocks[3] else {
            return XCTFail("Chart must preserve the heading and file")
        }
    }

    func testBrokenChartDoesNotConsumeLaterSections() {
        for source in [
            "clio-chart: {\"type\":\"chart\"",
            "```clio-visual\n{\"type\":\"chart\"",
            "```clio-chart\n{\"type\":\"chart\"\n```",
        ] {
            let blocks = Prose.parse(source + "\n## 附注\n\n```swift\nlet count = 1\n```\n\n- 保留")
            XCTAssertTrue(blocks.contains { if case .heading = $0 { return true }; return false })
            XCTAssertTrue(blocks.contains { if case .code("swift", "let count = 1", true) = $0 { return true }; return false })
            XCTAssertTrue(blocks.contains { if case .list = $0 { return true }; return false })
        }
    }

    func testPlainCodeAfterBrokenLegacyChartStillCloses() {
        for chart in ["```clio-chart\n{", "```clio-chart\n{\n```"] {
            let blocks = Prose.parse(chart + "\n\n```\nmy command\n```\n\n## 后文")
            XCTAssertTrue(blocks.contains(.code(language: "", text: "my command", closed: true)))
            XCTAssertEqual(blocks.last, .heading(level: 2, text: "后文"))
        }
    }

    func testStreamingChartHoldsPartialLineAndKeepsLaterProse() {
        let partial = "前文\nclio-chart: {"
        XCTAssertEqual(ProseStreamRepairCore.repair(partial).repaired, "前文")
        XCTAssertEqual(Prose.mend(partial), "前文")
        let legacy = "```clio-chart\n{\n\n## 后文"
        let repaired = ProseStreamRepairCore.repair(legacy)
        XCTAssertTrue(repaired.appliedClosers.isEmpty)
        XCTAssertEqual(Prose.parse(repaired.repaired).last, .heading(level: 2, text: "后文"))
    }

    func testChartAxisAndLegacyTrailingCommaValidation() throws {
        let valid = #"{"type":"chart","title":"区间,}","xAxis":"time","series":[{"name":"人次","points":[{"x":"2026-12-02","y":15,},]},],}"#
        let spec = try XCTUnwrap(InlineVisualDetector.parseVisualSpec(valid))
        XCTAssertEqual(spec.title, "区间,}")
        XCTAssertTrue(spec.hasRenderableData)
        let invalid = valid.replacingOccurrences(of: "2026-12-02", with: "周三")
        XCTAssertEqual(InlineVisualDetector.parseVisualSpec(invalid)?.hasRenderableData, false)
        let pie = #"{"type":"chart","chartKind":"donut","series":[{"name":"人次","points":[{"x":"A","y":-1}]}]}"#
        XCTAssertEqual(InlineVisualDetector.parseVisualSpec(pie)?.hasRenderableData, false)
    }

    func testNumericXPreservesIntegerFormattingAndStreamingVisualFenceHoldsPlaceholder() throws {
        let spec = try XCTUnwrap(InlineVisualDetector.parseVisualSpec(
            #"{"type":"chart","xAxis":"number","series":[{"name":"值","points":[{"x":1,"y":12},{"x":2.5,"y":18}]}]}"#
        ))
        XCTAssertEqual(spec.series?.first?.points.map(\.x), ["1", "2.5"])

        let streaming = "先看结论。\n```clio-visual\n{\"type\":\"kpi\",\"items\":[{\"label\":\"营收\""
        let blocks = Prose.parse(streaming)
        guard case .code(let lang, _, let closed) = blocks.last else {
            return XCTFail("Expected in-flight visual JSON tail to stay in a streaming code block")
        }
        XCTAssertEqual(lang, "clio-visual")
        XCTAssertFalse(closed)
        XCTAssertEqual(
            InlineVisualDetector.classify(language: lang, text: "", closed: closed),
            .streaming(label: "正在绘制图表卡片…", badge: "可视化")
        )
    }

}
