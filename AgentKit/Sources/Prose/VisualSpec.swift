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
    }

    public struct TreeNode: Codable, Equatable, Hashable, Sendable {
        public let title: String
        public let subtitle: String?
        public let bullets: [String]?
        public let tag: String?
        public let tone: VisualTone?
        public let children: [TreeNode]?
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

    public var normalizedType: String {
        type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public var hasRenderableData: Bool {
        switch normalizedType {
        case "kpi": return !(items ?? []).isEmpty
        case "chart", "line", "area", "bar", "horizontalbar", "stackedbar", "donut", "pie", "scatter":
            return (series ?? []).contains { !$0.points.isEmpty }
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
                || (series ?? []).contains { !$0.points.isEmpty }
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
            guard looksLikeVisualHTML(trimmed) else { return nil }
            if !closed {
                return .streaming(label: "正在绘制交互画布…", badge: "交互图")
            }
            guard trimmed.utf8.count <= 512_000 else { return nil }
            return .canvas(.html, source: trimmed)

        default:
            return nil
        }
    }

    /// Distinguishes self-contained visual HTML cards/widgets from short HTML code examples.
    private static func looksLikeVisualHTML(_ trimmed: String) -> Bool {
        let lower = trimmed.lowercased()
        if lower.contains("clio-card") || lower.contains("data-clio-chart") || lower.contains("data-clio-calculate") {
            return true
        }
        let lineCount = trimmed.split(separator: "\n", omittingEmptySubsequences: false).count
        guard lineCount >= 6 else { return false }
        let hasVisualElement = lower.contains("<svg") || lower.contains("<canvas")
            || (lower.contains("<style") && (lower.contains("<div") || lower.contains("<section") || lower.contains("<table")))
        return hasVisualElement
    }

    public static func parseVisualSpec(_ raw: String) -> VisualCardSpec? {
        guard !raw.isEmpty, raw.utf8.count <= 256_000 else { return nil }
        // Tolerate trailing commas before `}` or `]` that models occasionally emit.
        let cleaned = raw.replacingOccurrences(of: #",\s*([}\]])"#, with: "$1", options: .regularExpression)
        guard let data = cleaned.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        if let spec = try? decoder.decode(VisualCardSpec.self, from: data) {
            return spec
        }
        return nil
    }
}

// MARK: - Editorial Table Semantic Highlighting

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
