import Foundation

// MARK: - Inline Visual Classification & Structured Primitives

/// Semantic accent tone shared across native visual primitives and editorial tables.
public enum VisualTone: String, Codable, Hashable, Sendable {
    case accent
    case positive
    case negative
    case warn
    case neutral

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self))?.lowercased() ?? "accent"
        switch raw {
        case "positive", "up", "good", "bull", "ok", "green", "rise": self = .positive
        case "negative", "down", "bad", "bear", "stop", "red", "fall": self = .negative
        case "warn", "warning", "amber", "yellow", "mixed", "caution": self = .warn
        case "neutral", "muted", "gray", "grey": self = .neutral
        default: self = .accent
        }
    }
}

public struct VisualCardSpec: Codable, Equatable, Hashable, Sendable {
    public struct KPIItem: Codable, Equatable, Hashable, Sendable {
        public let label: String
        public let value: String
        public let delta: String?
        public let tone: VisualTone?
        public let note: String?
    }

    public struct ChartPoint: Codable, Equatable, Hashable, Sendable {
        public let x: String
        public let y: Double
        public let label: String?

        private enum CodingKeys: String, CodingKey { case x, y, label }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            if let string = try? values.decode(String.self, forKey: .x) {
                x = string
            } else if let intValue = try? values.decode(Int.self, forKey: .x) {
                x = String(intValue)
            } else {
                let doubleValue = try values.decode(Double.self, forKey: .x)
                if doubleValue.isFinite, doubleValue.rounded() == doubleValue,
                   abs(doubleValue) < Double(Int64.max / 2) {
                    x = String(Int64(doubleValue))
                } else {
                    x = String(doubleValue)
                }
            }
            y = try values.decode(Double.self, forKey: .y)
            label = try values.decodeIfPresent(String.self, forKey: .label)
        }
    }

    public enum ChartAxis: String, Codable, Sendable {
        case category, number, time

        public func number(_ value: String) -> Double? {
            guard self == .number, let parsed = Double(value), parsed.isFinite else { return nil }
            return parsed
        }

        public func date(_ value: String) -> Date? {
            guard self == .time else { return nil }
            return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
                ?? (try? Date.ISO8601FormatStyle().parse(value))
                ?? (try? Date.ISO8601FormatStyle(timeZone: TimeZone(secondsFromGMT: 0)!)
                    .year().month().day().dateSeparator(.dash).parse(value))
        }
    }

    public struct ChartSeries: Codable, Equatable, Hashable, Sendable {
        public let name: String
        public let tone: VisualTone?
        public let points: [ChartPoint]
    }

    public struct MatrixRow: Codable, Equatable, Hashable, Sendable {
        public let label: String
        public let scores: [Double]
        public let display: [String]?
    }

    public struct RankingItem: Codable, Equatable, Hashable, Sendable {
        public let label: String
        public let score: Double
        public let maxScore: Double?
        public let detail: String?
        public let tone: VisualTone?

        private enum CodingKeys: String, CodingKey {
            case label, name, title, score, rating, value, maxScore, max, detail, note, tone
        }

        public init(label: String, score: Double, maxScore: Double? = nil, detail: String? = nil, tone: VisualTone? = nil) {
            self.label = label
            self.score = score
            self.maxScore = maxScore
            self.detail = detail
            self.tone = tone
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            label = try c.decodeIfPresent(String.self, forKey: .label)
                ?? c.decodeIfPresent(String.self, forKey: .name)
                ?? c.decode(String.self, forKey: .title)
            score = try c.decodeIfPresent(Double.self, forKey: .score)
                ?? c.decodeIfPresent(Double.self, forKey: .rating)
                ?? c.decode(Double.self, forKey: .value)
            maxScore = try c.decodeIfPresent(Double.self, forKey: .maxScore)
                ?? c.decodeIfPresent(Double.self, forKey: .max)
            detail = try c.decodeIfPresent(String.self, forKey: .detail)
                ?? c.decodeIfPresent(String.self, forKey: .note)
            tone = try c.decodeIfPresent(VisualTone.self, forKey: .tone)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(label, forKey: .label)
            try c.encode(score, forKey: .score)
            try c.encodeIfPresent(maxScore, forKey: .maxScore)
            try c.encodeIfPresent(detail, forKey: .detail)
            try c.encodeIfPresent(tone, forKey: .tone)
        }
    }

    public struct TreeNode: Codable, Equatable, Hashable, Sendable {
        public let title: String
        public let subtitle: String?
        public let bullets: [String]?
        public let tag: String?
        public let tone: VisualTone?
        public let children: [TreeNode]?

        private enum CodingKeys: String, CodingKey {
            case title, label, name, subtitle, bullets, lines, points, items, tag, badge, tone, children
        }

        public init(title: String, subtitle: String? = nil, bullets: [String]? = nil, tag: String? = nil, tone: VisualTone? = nil, children: [TreeNode]? = nil) {
            self.title = title
            self.subtitle = subtitle
            self.bullets = bullets
            self.tag = tag
            self.tone = tone
            self.children = children
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = try c.decodeIfPresent(String.self, forKey: .title)
                ?? c.decodeIfPresent(String.self, forKey: .label)
                ?? c.decode(String.self, forKey: .name)
            subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
            bullets = try c.decodeIfPresent([String].self, forKey: .bullets)
                ?? c.decodeIfPresent([String].self, forKey: .lines)
                ?? c.decodeIfPresent([String].self, forKey: .points)
                ?? c.decodeIfPresent([String].self, forKey: .items)
            tag = try c.decodeIfPresent(String.self, forKey: .tag)
                ?? c.decodeIfPresent(String.self, forKey: .badge)
            tone = try c.decodeIfPresent(VisualTone.self, forKey: .tone)
            children = try c.decodeIfPresent([TreeNode].self, forKey: .children)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(title, forKey: .title)
            try c.encodeIfPresent(subtitle, forKey: .subtitle)
            try c.encodeIfPresent(bullets, forKey: .bullets)
            try c.encodeIfPresent(tag, forKey: .tag)
            try c.encodeIfPresent(tone, forKey: .tone)
            try c.encodeIfPresent(children, forKey: .children)
        }
    }

    public struct TimelineEvent: Codable, Equatable, Hashable, Sendable {
        public let date: String
        public let title: String
        public let detail: String?
        public let tone: VisualTone?
    }

    public struct CompareColumn: Codable, Equatable, Hashable, Sendable {
        public let title: String
        public let subtitle: String?
        public let tone: VisualTone?
        public let points: [String]
    }

    public struct ProgressItem: Codable, Equatable, Hashable, Sendable {
        public let label: String
        public let value: Double
        public let maxValue: Double?
        public let displayValue: String?
        public let tone: VisualTone?
    }

    public let type: String
    public let title: String?
    public let subtitle: String?
    public let footnote: String?
    public let source: String?

    // KPI
    public let items: [KPIItem]?
    // Chart
    public let chartKind: String?
    public let xAxis: ChartAxis?
    public let unit: String?
    public let series: [ChartSeries]?
    // Matrix
    public let rowHeader: String?
    public let columns: [String]?
    public let rows: [MatrixRow]?
    public let maxScore: Double?
    // Ranking
    public let ranking: [RankingItem]?
    // Tree
    public let root: TreeNode?
    // Timeline
    public let events: [TimelineEvent]?
    // Compare
    public let groups: [CompareColumn]?
    // Progress
    public let bars: [ProgressItem]?

    private enum CodingKeys: String, CodingKey {
        case type, title, subtitle, footnote, source
        case items
        case chartKind, chartType, kind, xAxis, unit, series
        case rowHeader, columns, rows, maxScore, max
        case ranking
        case root
        case events
        case groups
        case bars
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        footnote = try c.decodeIfPresent(String.self, forKey: .footnote)
        source = try c.decodeIfPresent(String.self, forKey: .source)

        chartKind = try c.decodeIfPresent(String.self, forKey: .chartKind)
            ?? c.decodeIfPresent(String.self, forKey: .chartType)
            ?? c.decodeIfPresent(String.self, forKey: .kind)
        xAxis = try c.decodeIfPresent(ChartAxis.self, forKey: .xAxis)
        unit = try c.decodeIfPresent(String.self, forKey: .unit)
        series = try c.decodeIfPresent([ChartSeries].self, forKey: .series)

        rowHeader = try c.decodeIfPresent(String.self, forKey: .rowHeader)
        columns = try? c.decodeIfPresent([String].self, forKey: .columns)
        rows = try c.decodeIfPresent([MatrixRow].self, forKey: .rows)
        maxScore = try c.decodeIfPresent(Double.self, forKey: .maxScore)
            ?? c.decodeIfPresent(Double.self, forKey: .max)

        let norm = type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if norm == "ranking" || norm == "rating" || norm == "dots" {
            items = nil
            ranking = (try? c.decodeIfPresent([RankingItem].self, forKey: .ranking))
                ?? (try? c.decodeIfPresent([RankingItem].self, forKey: .items))
            events = try? c.decodeIfPresent([TimelineEvent].self, forKey: .events)
            groups = try? c.decodeIfPresent([CompareColumn].self, forKey: .groups)
            bars = try? c.decodeIfPresent([ProgressItem].self, forKey: .bars)
        } else if norm == "timeline" || norm == "roadmap" {
            items = nil
            ranking = try? c.decodeIfPresent([RankingItem].self, forKey: .ranking)
            events = (try? c.decodeIfPresent([TimelineEvent].self, forKey: .events))
                ?? (try? c.decodeIfPresent([TimelineEvent].self, forKey: .items))
            groups = try? c.decodeIfPresent([CompareColumn].self, forKey: .groups)
            bars = try? c.decodeIfPresent([ProgressItem].self, forKey: .bars)
        } else if norm == "compare" || norm == "pros_cons" || norm == "versus" {
            items = nil
            ranking = try? c.decodeIfPresent([RankingItem].self, forKey: .ranking)
            events = try? c.decodeIfPresent([TimelineEvent].self, forKey: .events)
            groups = (try? c.decodeIfPresent([CompareColumn].self, forKey: .groups))
                ?? (try? c.decodeIfPresent([CompareColumn].self, forKey: .columns))
                ?? (try? c.decodeIfPresent([CompareColumn].self, forKey: .items))
            bars = try? c.decodeIfPresent([ProgressItem].self, forKey: .bars)
        } else if norm == "progress" || norm == "bars" || norm == "breakdown_bars" {
            items = nil
            ranking = try? c.decodeIfPresent([RankingItem].self, forKey: .ranking)
            events = try? c.decodeIfPresent([TimelineEvent].self, forKey: .events)
            groups = try? c.decodeIfPresent([CompareColumn].self, forKey: .groups)
            bars = (try? c.decodeIfPresent([ProgressItem].self, forKey: .bars))
                ?? (try? c.decodeIfPresent([ProgressItem].self, forKey: .items))
        } else {
            items = try? c.decodeIfPresent([KPIItem].self, forKey: .items)
            ranking = try? c.decodeIfPresent([RankingItem].self, forKey: .ranking)
            events = try? c.decodeIfPresent([TimelineEvent].self, forKey: .events)
            groups = try? c.decodeIfPresent([CompareColumn].self, forKey: .groups)
            bars = try? c.decodeIfPresent([ProgressItem].self, forKey: .bars)
        }
        root = try c.decodeIfPresent(TreeNode.self, forKey: .root)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(subtitle, forKey: .subtitle)
        try c.encodeIfPresent(footnote, forKey: .footnote)
        try c.encodeIfPresent(source, forKey: .source)
        try c.encodeIfPresent(items, forKey: .items)
        try c.encodeIfPresent(chartKind, forKey: .chartKind)
        try c.encodeIfPresent(xAxis, forKey: .xAxis)
        try c.encodeIfPresent(unit, forKey: .unit)
        try c.encodeIfPresent(series, forKey: .series)
        try c.encodeIfPresent(rowHeader, forKey: .rowHeader)
        try c.encodeIfPresent(columns, forKey: .columns)
        try c.encodeIfPresent(rows, forKey: .rows)
        try c.encodeIfPresent(maxScore, forKey: .maxScore)
        try c.encodeIfPresent(ranking, forKey: .ranking)
        try c.encodeIfPresent(root, forKey: .root)
        try c.encodeIfPresent(events, forKey: .events)
        try c.encodeIfPresent(groups, forKey: .groups)
        try c.encodeIfPresent(bars, forKey: .bars)
    }

    public var normalizedType: String {
        type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public var resolvedChartKind: String {
        let kind = chartKind?.lowercased() ?? normalizedType
        return kind == "chart" ? "line" : kind
    }

    public var isChart: Bool {
        Self.chartKinds.contains(normalizedType) || normalizedType == "chart"
    }

    private static let chartKinds: Set<String> = ["line", "area", "bar", "horizontalbar", "stackedbar", "donut", "pie", "scatter"]

    private var hasValidChartData: Bool {
        guard Self.chartKinds.contains(resolvedChartKind), let series, !series.isEmpty,
              series.count <= 16, Set(series.map(\.name)).count == series.count,
              series.reduce(0, { $0 + $1.points.count }) <= 4_000,
              series.contains(where: { !$0.points.isEmpty }) else { return false }
        let kind = resolvedChartKind
        if kind == "pie" || kind == "donut" {
            guard series.count == 1, let parts = series.first?.points, !parts.isEmpty,
                  parts.allSatisfy({ $0.y >= 0 }), parts.contains(where: { $0.y > 0 }),
                  parts.reduce(0, { $0 + $1.y }).isFinite,
                  Set(parts.map(\.x)).count == parts.count else { return false }
        }
        return series.allSatisfy { group in
            !group.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && group.points.allSatisfy { point in
                    guard !point.x.isEmpty, point.y.isFinite, abs(point.y) <= 1e100 else { return false }
                    switch xAxis ?? .category {
                    case .category: return true
                    case .number: return xAxis?.number(point.x).map { abs($0) <= 1e100 } ?? false
                    case .time: return xAxis?.date(point.x) != nil
                    }
                }
        }
    }

    public var chartCSV: String {
        func escaped(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let header = "series,x,y,label,unit"
        let rows = (series ?? []).flatMap { group in
            group.points.map { [escaped(group.name), escaped($0.x), String($0.y), escaped($0.label ?? ""), escaped(unit ?? "")].joined(separator: ",") }
        }
        return ([header] + rows).joined(separator: "\r\n")
    }

    public var hasRenderableData: Bool {
        switch normalizedType {
        case "kpi": return !(items ?? []).isEmpty
        case "chart", "line", "area", "bar", "horizontalbar", "stackedbar", "donut", "pie", "scatter":
            return hasValidChartData
        case "matrix", "heatmap":
            return !(rows ?? []).isEmpty && !(columns ?? []).isEmpty
        case "ranking", "rating", "dots":
            return !(ranking ?? []).isEmpty
        case "tree", "hierarchy", "breakdown":
            return root != nil
        case "timeline", "roadmap":
            return !(events ?? []).isEmpty
        case "compare", "pros_cons", "versus":
            return !(groups ?? []).isEmpty
        case "progress", "bars", "breakdown_bars":
            return !(bars ?? []).isEmpty
        default:
            return !(items ?? []).isEmpty
                || hasValidChartData
                || !(rows ?? []).isEmpty
                || !(ranking ?? []).isEmpty
                || root != nil
                || !(events ?? []).isEmpty
                || !(groups ?? []).isEmpty
                || !(bars ?? []).isEmpty
        }
    }
}

public enum InlineCanvasKind: String, Equatable, Hashable, Sendable {
    case svg
    case html
    case mermaid

    public var displayBadge: String {
        switch self {
        case .svg: "SVG 图示"
        case .html: "交互画布"
        case .mermaid: "流程图"
        }
    }
}

public enum InlineVisualPayload: Equatable, Hashable, Sendable {
    case streaming(label: String, badge: String)
    case native(VisualCardSpec, rawSource: String)
    case canvas(InlineCanvasKind, source: String)
}

/// Shared pure classifier turning eligible Markdown code fences into Layer 1 native visuals
/// or Layer 2 offline-sandboxed canvases, with safe fallback to plain code on invalid syntax.
public enum InlineVisualDetector {
    public static let chartDirective = "clio-chart:"

    public static let widgetDirective = "clio-widget:"

    static func isCanvasFence(_ language: String) -> Bool {
        ["clio-card", "clio-html", "svg", "mermaid"].contains(language.lowercased())
    }

    struct Widget: Decodable {
        let html: String
    }

    static func widgetHTML(_ json: String) -> String? {
        guard json.utf8.count <= 1_024_000,
              let widget = try? JSONDecoder().decode(Widget.self, from: Data(json.utf8)),
              !widget.html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              widget.html.utf8.count <= 512_000 else { return nil }
        return widget.html
    }

    static func isNativeFence(_ language: String) -> Bool {
        ["clio-visual", "visual", "chart", "clio-chart"].contains(language.lowercased())
    }

    public static func classify(language: String, text: String, closed: Bool) -> InlineVisualPayload? {
        let lang = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        switch lang {
        case "clio-visual", "visual", "chart", "clio-chart":
            if !closed {
                return .streaming(label: "正在绘制图表卡片…", badge: "可视化")
            }
            guard let spec = parseVisualSpec(trimmed), spec.hasRenderableData else {
                return nil
            }
            return .native(spec, rawSource: trimmed)

        case "mermaid":
            if !closed {
                return .streaming(label: "正在绘制流程图…", badge: "Mermaid")
            }
            guard !trimmed.isEmpty, trimmed.utf8.count <= 256_000 else { return nil }
            return .canvas(.mermaid, source: trimmed)

        case "svg":
            if !closed {
                return .streaming(label: "正在绘制矢量图示…", badge: "SVG")
            }
            guard trimmed.lowercased().contains("<svg"), trimmed.utf8.count <= 512_000 else { return nil }
            return .canvas(.svg, source: trimmed)

        case "clio-card", "clio-html":
            if !closed {
                return .streaming(label: "正在绘制交互画布…", badge: "交互图")
            }
            guard !trimmed.isEmpty, trimmed.utf8.count <= 512_000 else { return nil }
            return .canvas(.html, source: trimmed)

        case "html":
            guard isOptedIn(trimmed) else { return nil }
            if !closed {
                return .streaming(label: "正在绘制交互画布…", badge: "交互图")
            }
            guard trimmed.utf8.count <= 512_000 else { return nil }
            return .canvas(.html, source: trimmed)

        default:
            return nil
        }
    }

    private static let tokens = try! NSRegularExpression(
        pattern: #"<!--[\s\S]*?(?:--!?>|$)|<![^>]*>|<\?[^>]*>|</?([a-z][^\t\n\f\r />]*)(?:\"[^\"]*\"|'[^']*'|[^'\">])*>"#,
        options: .caseInsensitive
    )
    private static let attributes = try! NSRegularExpression(
        pattern: #"[^\t\n\f\r />=]+(?:[\t\n\f\r ]*=[\t\n\f\r ]*(?:\"([^\"]*)\"|'([^']*)'|([^\t\n\f\r >]+)))?"#
    )
    private static let rawText: Set<String> = [
        "script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes", "noscript"
    ]

    public static func isOptedIn(_ html: String) -> Bool {
        let source = html as NSString
        let length = source.length
        var cursor = 0
        var inert: [String] = []
        while cursor < length, let token = tokens.firstMatch(in: html, range: NSRange(location: cursor, length: length - cursor)) {
            cursor = NSMaxRange(token.range)
            let nameRange = token.range(at: 1)
            guard nameRange.location != NSNotFound else { continue }
            let name = source.substring(with: nameRange).lowercased()
            let closing = source.character(at: token.range.location + 1) == 47
            if ["template", "svg", "math"].contains(name) {
                if closing {
                    if inert.last == name { inert.removeLast() }
                } else if name == "template" || source.character(at: cursor - 2) != 47 {
                    inert.append(name)
                }
            }
            if !closing && name == "plaintext" { return false }
            if !closing && rawText.contains(name) {
                let end = try! NSRegularExpression(pattern: "</\(name)(?=[\\t\\n\\f\\r />])[^>]*>", options: .caseInsensitive)
                guard let match = end.firstMatch(in: html, range: NSRange(location: cursor, length: length - cursor)) else { return false }
                cursor = NSMaxRange(match.range)
                continue
            }
            guard !closing, name == "meta", inert.isEmpty else { continue }
            let start = NSMaxRange(nameRange)
            var fields: [String: String] = [:]
            for field in attributes.matches(in: html, range: NSRange(location: start, length: cursor - start - 1)) {
                let key = source.substring(with: field.range).prefix { !" \t\r\n\u{000C}=".contains($0) }.lowercased()
                guard fields[key] == nil else { continue }
                let value = (1...3).map { field.range(at: $0) }.first { $0.location != NSNotFound }
                fields[key] = value.map { source.substring(with: $0) } ?? ""
            }
            if fields["name"]?.lowercased() == "clio-card", fields["content"] == "1" { return true }
        }
        return false
    }

    public static func parseVisualSpec(_ raw: String) -> VisualCardSpec? {
        guard !raw.isEmpty, raw.utf8.count <= 256_000 else { return nil }
        let decoder = JSONDecoder()
        if let spec = try? decoder.decode(VisualCardSpec.self, from: Data(raw.utf8)) { return spec }
        let bytes = Array(raw.utf8)
        var cleaned: [UInt8] = []
        cleaned.reserveCapacity(bytes.count)
        var quoted = false
        var escaped = false
        for (index, byte) in bytes.enumerated() {
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
            } else if byte == 34 {
                quoted = true
            } else if byte == 44,
                      let next = bytes[(index + 1)...].first(where: { ![9, 10, 13, 32].contains($0) }),
                      next == 125 || next == 93 {
                continue
            }
            cleaned.append(byte)
        }
        return try? decoder.decode(VisualCardSpec.self, from: Data(cleaned))
    }
}


/// Shared semantic cell classifier for both UIKit (`ChatTableBlockView`) and SwiftUI (`ProseView.TableBlock`).
public enum TableSemanticHighlighter {
    public static func tone(for cellText: String) -> VisualTone? {
        let trimmed = cellText
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 14 else { return nil }

        let positiveExact: Set<String> = [
            "强利好", "利好", "偏利好", "远期利好", "看多", "强烈推荐", "买入", "增持",
            "增长", "盈利", "通过", "已完成", "正常", "优秀", "领先", "高景气", "超预期",
        ]
        if positiveExact.contains(trimmed) { return .positive }

        let negativeExact: Set<String> = [
            "强利空", "利空", "偏利空", "看空", "卖出", "减持", "高风险",
            "下跌", "亏损", "失败", "异常", "超支", "承压", "下滑", "不及预期",
        ]
        if negativeExact.contains(trimmed) { return .negative }

        let warnExact: Set<String> = [
            "分化", "先好后分化", "中性", "观望", "持平", "待定", "谨慎", "震荡", "待观察", "中等",
        ]
        if warnExact.contains(trimmed) { return .warn }

        // Percentage deltas like "+58.61%" or "-9.81%"
        if trimmed.hasPrefix("+"), trimmed.hasSuffix("%"), trimmed.count <= 10 {
            return .positive
        }
        if trimmed.hasPrefix("-"), trimmed.hasSuffix("%"), trimmed.count <= 10 {
            return .negative
        }
        return nil
    }
}
