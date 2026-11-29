import Charts
import Prose
import SwiftUI
import UIKit

/// Shared inline visual card view used by BOTH `ChatListUIKit` (via `ChatVisualBlockView`) and `ProseView`.
/// - Layer 1 (`.native`): 120Hz native SwiftUI + Swift Charts primitives (KPI, line/area/bar/horizontalBar/stackedBar/donut/scatter,
///   heatmap matrix, dot-rating ranking, hierarchy tree, timeline, compare cards, progress bars).
/// - Layer 2 (`.canvas`): Open-ended offline-sandboxed `SVG`/`HTML`/`Mermaid` rendered via Clio's single serial offscreen snapshotter,
///   tapping opens `InteractiveInlinePreviewPage` for live full-screen interaction and automatic landscape rotation.
struct InlineVisualCardView: View {
    let payload: InlineVisualPayload
    var containerWidth: CGFloat = 350
    var onMeasuredHeight: ((CGFloat) -> Void)? = nil
    var onExpandNative: ((VisualCardSpec) -> Void)? = nil
    var onExpandCanvas: ((InlineVisualSource) -> Void)? = nil

    @State private var expandedNativeSpec: VisualCardSpec?
    @State private var expandedCanvas: InlineVisualSource?
    @State private var showingSource = false
    @State private var canvasImage: UIImage?
    @State private var canvasLoading = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            switch payload {
            case .streaming(let label, let badge):
                streamingSkeleton(label: label, badge: badge)
            case .native(let spec, let rawSource):
                nativeCardContainer(spec: spec, rawSource: rawSource)
            case .canvas(let kind, let source):
                canvasCardContainer(kind: kind, source: source)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height.rounded(.up)
        } action: { newHeight in
            if newHeight > 20 {
                onMeasuredHeight?(newHeight)
            }
        }
        .fullScreenCover(item: $expandedNativeSpec) { spec in
            NativeVisualFullScreenSheet(spec: spec)
        }
        .fullScreenCover(item: $expandedCanvas) { src in
            InteractiveInlinePreviewPage(source: src, title: src.kind.displayBadge)
        }
    }

    private func openNativeFullScreen(_ spec: VisualCardSpec) {
        if let onExpandNative {
            onExpandNative(spec)
        } else {
            expandedNativeSpec = spec
        }
    }

    private func openCanvasFullScreen(_ src: InlineVisualSource) {
        if let onExpandCanvas {
            onExpandCanvas(src)
        } else {
            expandedCanvas = src
        }
    }

    // MARK: - Streaming Skeleton (Zero Scroll Jump)

    private func streamingSkeleton(label: String, badge: String) -> some View {
        VStack(alignment: .leading, spacing: Ink.Space.m) {
            HStack(spacing: Ink.Space.s) {
                ProgressView()
                    .controlSize(.small)
                Text(label)
                    .font(.system(size: Ink.Size.small, weight: .medium))
                    .foregroundStyle(Ink.inkSoft)
                Spacer(minLength: 0)
                Text(badge)
                    .font(.system(size: Ink.Size.micro, weight: .medium))
                    .foregroundStyle(Ink.accent)
                    .padding(.horizontal, Ink.Space.s)
                    .padding(.vertical, 3)
                    .background(Ink.accentWash, in: Capsule(style: .continuous))
            }
            RoundedRectangle(cornerRadius: Ink.Radius.small, style: .continuous)
                .fill(Ink.mine.opacity(0.65))
                .frame(height: 112 * UIScale.factor)
                .overlay {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: Ink.Size.title))
                        .foregroundStyle(Ink.inkFaint.opacity(0.6))
                }
        }
        .padding(Ink.Space.l)
        .inkBlock()
    }

    // MARK: - Layer 1 Native Visual Card

    private func nativeCardContainer(spec: VisualCardSpec, rawSource: String) -> some View {
        VStack(alignment: .leading, spacing: Ink.Space.m) {
            if spec.title != nil || spec.subtitle != nil {
                HStack(alignment: .top, spacing: Ink.Space.s) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let title = spec.title, !title.isEmpty {
                            Text(title)
                                .font(.system(size: Ink.Size.sub, weight: .semibold))
                                .foregroundStyle(Ink.ink)
                        }
                        if let subtitle = spec.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.system(size: Ink.Size.small))
                                .foregroundStyle(Ink.inkSoft)
                        }
                    }
                    Spacer(minLength: 0)
                    Button {
                        Haptics.light()
                        openNativeFullScreen(spec)
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: Ink.Size.micro, weight: .semibold))
                            .foregroundStyle(Ink.inkFaint)
                            .frame(width: 28, height: 28)
                            .background(Ink.mine.opacity(0.65), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("全屏查看图表")
                }
            }

            if showingSource {
                ScrollView(.horizontal) {
                    Text(rawSource)
                        .font(Ink.code)
                        .foregroundStyle(Ink.inkSoft)
                        .textSelection(.enabled)
                        .padding(Ink.Space.s)
                }
                .background(Ink.mine.opacity(0.5), in: .rect(cornerRadius: Ink.Radius.small, style: .continuous))
            } else {
                NativeVisualBodyView(spec: spec)
            }

            if spec.footnote != nil || spec.source != nil {
                HStack(alignment: .firstTextBaseline, spacing: Ink.Space.s) {
                    if let footnote = spec.footnote, !footnote.isEmpty {
                        Text(footnote)
                            .font(.system(size: Ink.Size.micro))
                            .foregroundStyle(Ink.inkFaint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if let source = spec.source, !source.isEmpty {
                        Text(source)
                            .font(.system(size: Ink.Size.micro, weight: .medium))
                            .foregroundStyle(Ink.inkSoft)
                            .padding(.horizontal, Ink.Space.s)
                            .padding(.vertical, 2)
                            .background(Ink.mine, in: Capsule(style: .continuous))
                    }
                }
            }
        }
        .padding(Ink.Space.l)
        .inkBlock()
        .contextMenu {
            Button("全屏查看", systemImage: "arrow.up.left.and.arrow.down.right") {
                openNativeFullScreen(spec)
            }
            Button(showingSource ? "切回图表" : "查看源码", systemImage: "chevron.left.forwardslash.chevron.right") {
                showingSource.toggle()
            }
            Button("复制数据", systemImage: "doc.on.doc") {
                ClipboardFeedback.copy(rawSource)
            }
        }
    }

    // MARK: - Layer 2 Open-Ended Sandboxed Canvas Card (SVG / HTML / Mermaid)

    private func canvasCardContainer(kind: InlineCanvasKind, source: String) -> some View {
        let inlineSrc = InlineVisualSource(kind: kind, source: source)
        let theme = CardStyleKit.Theme.current(dark: colorScheme == .dark)
        let renderWidth = max(240, containerWidth - Ink.Space.l * 2)

        return VStack(alignment: .leading, spacing: Ink.Space.s) {
            if showingSource {
                ScrollView(.horizontal) {
                    Text(source)
                        .font(Ink.code)
                        .foregroundStyle(Ink.inkSoft)
                        .textSelection(.enabled)
                        .padding(Ink.Space.m)
                }
                .frame(maxHeight: 240)
                .background(Ink.mine.opacity(0.5), in: .rect(cornerRadius: Ink.Radius.small, style: .continuous))
            } else {
                Button {
                    Haptics.light()
                    openCanvasFullScreen(inlineSrc)
                } label: {
                    Group {
                        if let canvasImage {
                            Image(uiImage: canvasImage)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity)
                        } else {
                            VStack(spacing: Ink.Space.s) {
                                if canvasLoading {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "rectangle.3.group")
                                        .font(.system(size: Ink.Size.title))
                                        .foregroundStyle(Ink.inkFaint)
                                }
                                Text(canvasLoading ? "正在渲染\(kind.displayBadge)…" : "点按打开\(kind.displayBadge)")
                                    .font(.system(size: Ink.Size.small))
                                    .foregroundStyle(Ink.inkSoft)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 168 * UIScale.factor)
                            .background(Ink.mine.opacity(0.4), in: .rect(cornerRadius: Ink.Radius.small, style: .continuous))
                        }
                    }
                    .clipShape(.rect(cornerRadius: Ink.Radius.small, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: Ink.Space.s) {
                Label(kind.displayBadge, systemImage: kind == .mermaid ? "point.3.connected.trianglepath.dotted" : "sparkles.rectangle.stack")
                    .font(.system(size: Ink.Size.micro, weight: .medium))
                    .foregroundStyle(Ink.inkSoft)
                Spacer(minLength: 0)
                Button(showingSource ? "看图" : "源码") {
                    Haptics.light()
                    showingSource.toggle()
                }
                .font(.system(size: Ink.Size.micro, weight: .medium))
                .foregroundStyle(Ink.inkSoft)
                .buttonStyle(.plain)

                Button {
                    Haptics.light()
                    openCanvasFullScreen(inlineSrc)
                } label: {
                    Label("全屏交互", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: Ink.Size.micro, weight: .semibold))
                        .foregroundStyle(Ink.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(Ink.Space.m)
        .inkBlock()
        .task(id: "\(inlineSrc.contentHash)|\(theme.signature)|\(Int(renderWidth))") {
            canvasLoading = true
            let result = await InteractiveThumbnails.shared.inlineSnapshot(
                for: inlineSrc,
                width: renderWidth,
                theme: theme
            )
            guard !Task.isCancelled else { return }
            canvasLoading = false
            if let result {
                canvasImage = result.image
            }
        }
    }
}

extension VisualCardSpec: Identifiable {
    public var id: Int { hashValue }
}

extension InlineVisualSource: Identifiable {
    var id: UInt64 { contentHash }
}

// MARK: - Layer 1 Native Visual Primitives

struct NativeVisualBodyView: View {
    let spec: VisualCardSpec

    var body: some View {
        switch spec.normalizedType {
        case "kpi":
            NativeKPIGridView(items: spec.items ?? [])
        case "chart", "line", "area", "bar", "horizontalbar", "stackedbar", "donut", "pie", "scatter":
            NativeSwiftChartView(spec: spec)
        case "matrix", "heatmap":
            NativeScoreMatrixView(
                rowHeader: spec.rowHeader ?? "项目",
                columns: spec.columns ?? [],
                rows: spec.rows ?? [],
                maxScore: spec.maxScore ?? 5
            )
        case "ranking", "rating", "dots":
            NativeDotRankingView(items: spec.ranking ?? [])
        case "tree", "hierarchy", "breakdown":
            if let root = spec.root {
                NativeTreeCardView(root: root)
            }
        case "timeline", "roadmap":
            NativeTimelineView(events: spec.events ?? [])
        case "compare", "pros_cons", "versus":
            NativeCompareColumnsView(columns: spec.groups ?? [])
        case "progress", "bars", "breakdown_bars":
            NativeProgressBarsView(bars: spec.bars ?? [])
        default:
            fallbackCompositeView
        }
    }

    @ViewBuilder
    private var fallbackCompositeView: some View {
        VStack(alignment: .leading, spacing: Ink.Space.m) {
            if let items = spec.items, !items.isEmpty { NativeKPIGridView(items: items) }
            if let series = spec.series, !series.isEmpty { NativeSwiftChartView(spec: spec) }
            if let rows = spec.rows, let cols = spec.columns, !rows.isEmpty, !cols.isEmpty {
                NativeScoreMatrixView(rowHeader: spec.rowHeader ?? "项目", columns: cols, rows: rows, maxScore: spec.maxScore ?? 5)
            }
            if let ranking = spec.ranking, !ranking.isEmpty { NativeDotRankingView(items: ranking) }
            if let root = spec.root { NativeTreeCardView(root: root) }
            if let events = spec.events, !events.isEmpty { NativeTimelineView(events: events) }
            if let groups = spec.groups, !groups.isEmpty { NativeCompareColumnsView(columns: groups) }
            if let bars = spec.bars, !bars.isEmpty { NativeProgressBarsView(bars: bars) }
        }
    }
}

enum VisualTonePalette {
    @MainActor
    static func color(for tone: VisualTone?) -> Color {
        switch tone ?? .accent {
        case .positive: return Ink.stop // Warm crimson/vermilion for Chinese positive/up & clear emphasis
        case .negative: return Ink.ok   // Mineral jade-green for down/cooling contrast
        case .warn: return Ink.warn
        case .neutral: return Ink.inkSoft
        case .accent: return Ink.accent
        }
    }

    @MainActor
    static func semanticTableColor(for tone: VisualTone) -> Color {
        switch tone {
        case .positive: return Ink.stop
        case .negative: return Ink.ok
        case .warn: return Ink.warn
        case .neutral: return Ink.inkSoft
        case .accent: return Ink.accent
        }
    }

    @MainActor
    static func uiSemanticTableColor(for tone: VisualTone) -> UIColor {
        UIColor(semanticTableColor(for: tone))
    }

    @MainActor
    static func seriesColors() -> [Color] {
        [Ink.accent, Ink.stop, Ink.warn, Ink.ok, Ink.inkSoft]
    }
}

private struct NativeKPIGridView: View {
    let items: [VisualCardSpec.KPIItem]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let cols = (items.count == 1 || typeSize.isAccessibilitySize)
            ? [GridItem(.flexible(), spacing: Ink.Space.m)]
            : [GridItem(.flexible(), spacing: Ink.Space.m), GridItem(.flexible(), spacing: Ink.Space.m)]
        LazyVGrid(columns: cols, spacing: Ink.Space.m) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: Ink.Space.xs) {
                    Text(item.label)
                        .font(.system(size: Ink.Size.small))
                        .foregroundStyle(Ink.inkSoft)
                        .lineLimit(2)
                    Text(item.value)
                        .font(.system(size: Ink.Size.title, weight: .bold).monospacedDigit())
                        .foregroundStyle(Ink.ink)
                        .minimumScaleFactor(0.75)
                        .lineLimit(1)
                    if let delta = item.delta, !delta.isEmpty {
                        Text(delta)
                            .font(.system(size: Ink.Size.small, weight: .medium).monospacedDigit())
                            .foregroundStyle(VisualTonePalette.color(for: item.tone ?? inferredTone(delta)))
                            .lineLimit(1)
                    }
                    if let note = item.note, !note.isEmpty {
                        Text(note)
                            .font(.system(size: Ink.Size.micro))
                            .foregroundStyle(Ink.inkFaint)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Ink.Space.m)
                .background(Ink.paper, in: .rect(cornerRadius: Ink.Radius.small, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Ink.Radius.small, style: .continuous)
                        .strokeBorder(Ink.rule.opacity(0.8), lineWidth: 0.75)
                )
            }
        }
    }

    private func inferredTone(_ delta: String) -> VisualTone {
        if delta.contains("+") { return .positive }
        if delta.contains("-") { return .negative }
        return .neutral
    }
}

private struct NativeSwiftChartView: View {
    let spec: VisualCardSpec
    @State private var selectedX: String?

    private var kind: String {
        let explicit = (spec.chartKind ?? spec.normalizedType).lowercased()
        if explicit == "chart" { return "line" }
        return explicit
    }

    private var seriesList: [VisualCardSpec.ChartSeries] {
        spec.series ?? []
    }

    private var flattenedPoints: [(series: String, x: String, y: Double, tone: VisualTone?)] {
        seriesList.flatMap { s in
            s.points.map { (s.name, $0.x, $0.y, s.tone) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            selectedReadout
            chartBody
                .frame(height: kind == "horizontalbar" ? max(160, CGFloat(flattenedPoints.count) * 30) : 200 * UIScale.factor)
            if seriesList.count > 1 && kind != "donut" && kind != "pie" {
                legendRow
            }
        }
    }

    @ViewBuilder
    private var selectedReadout: some View {
        let activeX = selectedX ?? seriesList.first?.points.last?.x
        if let activeX, kind != "donut", kind != "pie" {
            let matching = seriesList.compactMap { s -> (String, Double)? in
                guard let pt = s.points.first(where: { $0.x == activeX }) else { return nil }
                return (s.name, pt.y)
            }
            if !matching.isEmpty {
                HStack(spacing: Ink.Space.m) {
                    ForEach(Array(matching.prefix(3).enumerated()), id: \.offset) { idx, entry in
                        HStack(spacing: Ink.Space.xs) {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(VisualTonePalette.seriesColors()[idx % 5])
                                .frame(width: 3, height: 24)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(entry.0)
                                    .font(.system(size: Ink.Size.micro))
                                    .foregroundStyle(Ink.inkSoft)
                                Text(formatNumber(entry.1) + (spec.unit.map { " \($0)" } ?? ""))
                                    .font(.system(size: Ink.Size.sub, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(Ink.ink)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    Text(activeX)
                        .font(.system(size: Ink.Size.micro, weight: .medium))
                        .foregroundStyle(Ink.inkFaint)
                }
            }
        }
    }

    @ViewBuilder
    private var chartBody: some View {
        if kind == "donut" || kind == "pie" {
            donutChart
        } else if kind == "horizontalbar" {
            Chart(Array(flattenedPoints.enumerated()), id: \.offset) { _, pt in
                BarMark(
                    x: .value("数值", pt.y),
                    y: .value("类别", pt.x)
                )
                .foregroundStyle(VisualTonePalette.color(for: pt.tone))
                .cornerRadius(4)
            }
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
        } else {
            Chart {
                ForEach(Array(seriesList.enumerated()), id: \.offset) { sIdx, s in
                    let color = s.tone.map { VisualTonePalette.color(for: $0) }
                        ?? VisualTonePalette.seriesColors()[sIdx % 5]
                    ForEach(Array(s.points.enumerated()), id: \.offset) { _, pt in
                        switch kind {
                        case "bar", "stackedbar":
                            BarMark(
                                x: .value("X", pt.x),
                                y: .value("Y", pt.y)
                            )
                            .foregroundStyle(color)
                            .cornerRadius(4)
                        case "area":
                            AreaMark(
                                x: .value("X", pt.x),
                                y: .value("Y", pt.y)
                            )
                            .foregroundStyle(color.opacity(0.18))
                            LineMark(
                                x: .value("X", pt.x),
                                y: .value("Y", pt.y)
                            )
                            .foregroundStyle(color)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                        case "scatter":
                            PointMark(
                                x: .value("X", pt.x),
                                y: .value("Y", pt.y)
                            )
                            .foregroundStyle(color)
                        default:
                            LineMark(
                                x: .value("X", pt.x),
                                y: .value("Y", pt.y)
                            )
                            .foregroundStyle(color)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                            PointMark(
                                x: .value("X", pt.x),
                                y: .value("Y", pt.y)
                            )
                            .foregroundStyle(color)
                            .symbolSize(selectedX == pt.x ? 48 : 22)
                        }
                    }
                }
            }
            .chartXSelection(value: $selectedX)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                        .foregroundStyle(Ink.rule)
                    AxisValueLabel()
                        .font(.system(size: Ink.Size.micro))
                        .foregroundStyle(Ink.inkFaint)
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisValueLabel()
                        .font(.system(size: Ink.Size.micro))
                        .foregroundStyle(Ink.inkFaint)
                }
            }
        }
    }

    private var donutChart: some View {
        let pts = seriesList.first?.points ?? []
        let palette = VisualTonePalette.seriesColors()
        return HStack(spacing: Ink.Space.l) {
            Chart(Array(pts.enumerated()), id: \.offset) { idx, pt in
                SectorMark(
                    angle: .value("占比", max(0, pt.y)),
                    innerRadius: .ratio(kind == "donut" ? 0.56 : 0.0),
                    angularInset: 1.5
                )
                .foregroundStyle(palette[idx % palette.count])
                .cornerRadius(4)
            }
            .frame(width: 150, height: 150)

            VStack(alignment: .leading, spacing: Ink.Space.xs) {
                ForEach(Array(pts.prefix(6).enumerated()), id: \.offset) { idx, pt in
                    HStack(spacing: Ink.Space.xs) {
                        Circle()
                            .fill(palette[idx % palette.count])
                            .frame(width: 8, height: 8)
                        Text(pt.x)
                            .font(.system(size: Ink.Size.micro))
                            .foregroundStyle(Ink.ink)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(formatNumber(pt.y))
                            .font(.system(size: Ink.Size.micro, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Ink.inkSoft)
                    }
                }
            }
        }
    }

    private var legendRow: some View {
        HStack(spacing: Ink.Space.m) {
            ForEach(Array(seriesList.enumerated()), id: \.offset) { idx, s in
                HStack(spacing: 4) {
                    Circle()
                        .fill(s.tone.map { VisualTonePalette.color(for: $0) } ?? VisualTonePalette.seriesColors()[idx % 5])
                        .frame(width: 7, height: 7)
                    Text(s.name)
                        .font(.system(size: Ink.Size.micro))
                        .foregroundStyle(Ink.inkSoft)
                }
            }
        }
    }

    private func formatNumber(_ value: Double) -> String {
        if abs(value.rounded() - value) < 0.001 {
            return String(Int(value.rounded()))
        }
        return String(format: "%.2f", value)
    }
}

private struct NativeScoreMatrixView: View {
    let rowHeader: String
    let columns: [String]
    let rows: [VisualCardSpec.MatrixRow]
    let maxScore: Double

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Ink.Space.xs) {
                Text(rowHeader)
                    .font(.system(size: Ink.Size.small, weight: .semibold))
                    .foregroundStyle(Ink.ink)
                    .frame(minWidth: 74, alignment: .leading)
                ForEach(Array(columns.enumerated()), id: \.offset) { _, col in
                    Text(col)
                        .font(.system(size: Ink.Size.micro, weight: .medium))
                        .foregroundStyle(Ink.inkSoft)
                        .frame(maxWidth: .infinity)
                        .lineLimit(1)
                }
            }
            .padding(.bottom, Ink.Space.s)

            ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                if rIdx > 0 {
                    Rectangle().fill(Ink.rule.opacity(0.6)).frame(height: 0.5)
                }
                HStack(spacing: Ink.Space.xs) {
                    Text(row.label)
                        .font(.system(size: Ink.Size.small, weight: .semibold))
                        .foregroundStyle(Ink.ink)
                        .frame(minWidth: 74, alignment: .leading)
                        .lineLimit(2)
                    ForEach(Array(columns.indices), id: \.self) { cIdx in
                        let score = cIdx < row.scores.count ? row.scores[cIdx] : 0
                        let ratio = maxScore > 0 ? min(1, max(0, score / maxScore)) : 0
                        let label = (row.display != nil && cIdx < (row.display?.count ?? 0))
                            ? row.display![cIdx]
                            : (abs(score.rounded() - score) < 0.01 ? "\(Int(score.rounded()))" : String(format: "%.1f", score))
                        Text(label)
                            .font(.system(size: Ink.Size.small, weight: .semibold).monospacedDigit())
                            .foregroundStyle(ratio >= 0.58 ? Ink.paper : Ink.ink)
                            .frame(maxWidth: .infinity)
                            .frame(height: 34 * UIScale.factor)
                            .background(
                                Ink.accent.opacity(0.14 + 0.82 * ratio),
                                in: .rect(cornerRadius: 8, style: .continuous)
                            )
                    }
                }
                .padding(.vertical, Ink.Space.xs)
            }
        }
    }
}

private struct NativeDotRankingView: View {
    let items: [VisualCardSpec.RankingItem]

    var body: some View {
        VStack(spacing: Ink.Space.s) {
            ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                let maxDots = max(3, min(7, Int((item.maxScore ?? 5).rounded())))
                let filled = min(maxDots, max(0, Int(item.score.rounded())))
                let dotTint = VisualTonePalette.color(for: item.tone ?? .positive)
                HStack(spacing: Ink.Space.m) {
                    Text("\(idx + 1)")
                        .font(.system(size: Ink.Size.small, weight: .medium).monospacedDigit())
                        .foregroundStyle(Ink.inkFaint)
                        .frame(width: 18, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.label)
                            .font(.system(size: Ink.Size.sub, weight: .medium))
                            .foregroundStyle(Ink.ink)
                            .lineLimit(2)
                        if let detail = item.detail, !detail.isEmpty {
                            Text(detail)
                                .font(.system(size: Ink.Size.micro))
                                .foregroundStyle(Ink.inkSoft)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: Ink.Space.s)
                    HStack(spacing: 4) {
                        ForEach(0..<maxDots, id: \.self) { dotIdx in
                            Circle()
                                .fill(dotIdx < filled ? dotTint : Ink.rule.opacity(0.65))
                                .frame(width: 10 * UIScale.factor, height: 10 * UIScale.factor)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

private struct NativeTreeCardView: View {
    let root: VisualCardSpec.TreeNode

    var body: some View {
        VStack(spacing: Ink.Space.m) {
            VStack(spacing: 2) {
                Text(root.title)
                    .font(.system(size: Ink.Size.sub, weight: .semibold))
                    .foregroundStyle(Ink.ink)
                if let sub = root.subtitle, !sub.isEmpty {
                    Text(sub)
                        .font(.system(size: Ink.Size.micro))
                        .foregroundStyle(Ink.inkSoft)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, Ink.Space.xs)

            if let children = root.children, !children.isEmpty {
                // Connector hairline stem + horizontal bracket
                VStack(spacing: 0) {
                    Rectangle().fill(Ink.rule).frame(width: 1, height: 10)
                    HStack(spacing: 0) {
                        Color.clear.frame(maxWidth: .infinity)
                        Rectangle().fill(Ink.rule).frame(height: 1).frame(maxWidth: .infinity)
                        Rectangle().fill(Ink.rule).frame(height: 1).frame(maxWidth: .infinity)
                        Color.clear.frame(maxWidth: .infinity)
                    }
                    .frame(height: 1)
                }

                let cols = children.count == 1
                    ? [GridItem(.flexible())]
                    : [GridItem(.flexible(), spacing: Ink.Space.s), GridItem(.flexible(), spacing: Ink.Space.s)]
                LazyVGrid(columns: cols, spacing: Ink.Space.s) {
                    ForEach(Array(children.enumerated()), id: \.offset) { _, child in
                        VStack(alignment: .center, spacing: Ink.Space.xs) {
                            Text(child.title)
                                .font(.system(size: Ink.Size.sub, weight: .semibold))
                                .foregroundStyle(Ink.ink)
                                .multilineTextAlignment(.center)
                            if let sub = child.subtitle, !sub.isEmpty {
                                Text(sub)
                                    .font(.system(size: Ink.Size.micro))
                                    .foregroundStyle(Ink.inkSoft)
                                    .multilineTextAlignment(.center)
                            }
                            if let bullets = child.bullets, !bullets.isEmpty {
                                VStack(spacing: 2) {
                                    ForEach(bullets, id: \.self) { b in
                                        Text(b)
                                            .font(.system(size: Ink.Size.micro))
                                            .foregroundStyle(Ink.inkSoft)
                                            .multilineTextAlignment(.center)
                                    }
                                }
                            }
                            if let tag = child.tag, !tag.isEmpty {
                                Rectangle().fill(Ink.rule.opacity(0.6)).frame(height: 0.5).padding(.vertical, 2)
                                Text(tag)
                                    .font(.system(size: Ink.Size.micro, weight: .semibold))
                                    .foregroundStyle(VisualTonePalette.color(for: child.tone ?? .positive))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(Ink.Space.m)
                        .background(Ink.paper, in: .rect(cornerRadius: Ink.Radius.small, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: Ink.Radius.small, style: .continuous)
                                .strokeBorder(Ink.rule.opacity(0.85), lineWidth: 0.75)
                        )
                    }
                }
            }
        }
    }
}

private struct NativeTimelineView: View {
    let events: [VisualCardSpec.TimelineEvent]

    var body: some View {
        VStack(alignment: .leading, spacing: Ink.Space.m) {
            ForEach(Array(events.enumerated()), id: \.offset) { idx, event in
                HStack(alignment: .top, spacing: Ink.Space.m) {
                    VStack(spacing: 0) {
                        Circle()
                            .fill(VisualTonePalette.color(for: event.tone ?? .accent))
                            .frame(width: 9, height: 9)
                            .padding(.top, 5)
                        if idx < events.count - 1 {
                            Rectangle()
                                .fill(Ink.rule)
                                .frame(width: 1)
                                .frame(minHeight: 24)
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.date)
                            .font(.system(size: Ink.Size.micro, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Ink.inkFaint)
                        Text(event.title)
                            .font(.system(size: Ink.Size.sub, weight: .semibold))
                            .foregroundStyle(Ink.ink)
                        if let detail = event.detail, !detail.isEmpty {
                            Text(detail)
                                .font(.system(size: Ink.Size.small))
                                .foregroundStyle(Ink.inkSoft)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }
}

private struct NativeCompareColumnsView: View {
    let columns: [VisualCardSpec.CompareColumn]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let gridCols = (columns.count == 1 || typeSize.isAccessibilitySize)
            ? [GridItem(.flexible())]
            : [GridItem(.flexible(), spacing: Ink.Space.s), GridItem(.flexible(), spacing: Ink.Space.s)]
        LazyVGrid(columns: gridCols, spacing: Ink.Space.s) {
            ForEach(Array(columns.enumerated()), id: \.offset) { _, col in
                VStack(alignment: .leading, spacing: Ink.Space.xs) {
                    Text(col.title)
                        .font(.system(size: Ink.Size.sub, weight: .semibold))
                        .foregroundStyle(VisualTonePalette.color(for: col.tone ?? .accent))
                    if let sub = col.subtitle, !sub.isEmpty {
                        Text(sub)
                            .font(.system(size: Ink.Size.micro))
                            .foregroundStyle(Ink.inkFaint)
                    }
                    ForEach(col.points, id: \.self) { point in
                        HStack(alignment: .top, spacing: Ink.Space.xs) {
                            Text("·")
                                .font(.system(size: Ink.Size.small, weight: .bold))
                                .foregroundStyle(Ink.inkSoft)
                            Text(point)
                                .font(.system(size: Ink.Size.small))
                                .foregroundStyle(Ink.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(Ink.Space.m)
                .background(Ink.paper, in: .rect(cornerRadius: Ink.Radius.small, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Ink.Radius.small, style: .continuous)
                        .strokeBorder(Ink.rule.opacity(0.8), lineWidth: 0.75)
                )
            }
        }
    }
}

private struct NativeProgressBarsView: View {
    let bars: [VisualCardSpec.ProgressItem]

    var body: some View {
        VStack(alignment: .leading, spacing: Ink.Space.m) {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, bar in
                let maxV = max(0.0001, bar.maxValue ?? 100)
                let ratio = min(1, max(0, bar.value / maxV))
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(bar.label)
                            .font(.system(size: Ink.Size.small, weight: .medium))
                            .foregroundStyle(Ink.ink)
                        Spacer(minLength: Ink.Space.s)
                        Text(bar.displayValue ?? "\(Int((ratio * 100).rounded()))%")
                            .font(.system(size: Ink.Size.small, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Ink.inkSoft)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule(style: .continuous)
                                .fill(Ink.mine)
                            Capsule(style: .continuous)
                                .fill(VisualTonePalette.color(for: bar.tone ?? .accent))
                                .frame(width: max(6, geo.size.width * ratio))
                        }
                    }
                    .frame(height: 8 * UIScale.factor)
                }
            }
        }
    }
}

struct NativeVisualFullScreenSheet: View {
    let spec: VisualCardSpec
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Ink.Space.l) {
                    if let sub = spec.subtitle, !sub.isEmpty {
                        Text(sub)
                            .font(Ink.secondary)
                            .foregroundStyle(Ink.inkSoft)
                    }
                    NativeVisualBodyView(spec: spec)
                    if let foot = spec.footnote, !foot.isEmpty {
                        Text(foot)
                            .font(.system(size: Ink.Size.small))
                            .foregroundStyle(Ink.inkFaint)
                    }
                }
                .padding(Ink.Space.page)
            }
            .background(Ink.paper.ignoresSafeArea())
            .background { InteractivePreviewRotation() }
            .navigationTitle(spec.title ?? "可视化详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L.t("actions.done")) { dismiss() }
                }
            }
        }
    }
}
