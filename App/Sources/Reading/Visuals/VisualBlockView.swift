import Charts
import Prose
import SwiftUI
import UIKit

struct InlineWidgetScope: Sendable {
    let book: InlineWidgetControlBook
    let reply: String
}

private struct InlineWidgetScopeKey: EnvironmentKey {
    static let defaultValue: InlineWidgetScope? = nil
}

extension EnvironmentValues {
    var inlineWidgetScope: InlineWidgetScope? {
        get { self[InlineWidgetScopeKey.self] }
        set { self[InlineWidgetScopeKey.self] = newValue }
    }
}

/// Shared inline visual card view used by BOTH `ChatListUIKit` (via `ChatVisualBlockView`) and `ProseView`.
/// - Layer 1 (`.native`): 120Hz native SwiftUI + Swift Charts primitives (KPI, line/area/bar/horizontalBar/stackedBar/donut/scatter,
///   heatmap matrix, dot-rating ranking, hierarchy tree, timeline, compare cards, progress bars).
/// - Layer 2 (`.canvas`): Sandboxed HTML opens inline when visible; SVG and Mermaid use an offscreen snapshot.
///   All three can open in `InteractiveInlinePreviewPage`.
struct InlineVisualCardView: View {
    let payload: InlineVisualPayload
    var containerWidth: CGFloat = 350
    var onMeasuredHeight: ((CGFloat) -> Void)? = nil
    var onExpandNative: ((VisualCardSpec, NativeFigureSelection, Bool) -> Void)? = nil
    var onExpandCanvas: ((InlineVisualSource, InlineWidgetControlState?) -> Void)? = nil
    var visibility: InlineVisualVisibility? = nil
    var reservedHTMLHeight: CGFloat? = nil
    var controls: InlineWidgetControlState? = nil

    @State private var expandedNativeSpec: VisualCardSpec?
    @State private var nativeSelection = NativeFigureSelection()
    @State private var openDataFirst = false
    @State private var expandedCanvas: InlineVisualSource?
    @State private var showingSource = false
    @State private var canvasImage: UIImage?
    @State private var canvasLoading = false
    @State private var widgetInViewport = false
    @Environment(\.colorScheme) private var colorScheme

    private static let widgetMenuHeight: CGFloat = 44

    var body: some View {
        Group {
            switch payload {
            case .streaming(let label, let badge):
                streamingSkeleton(label: label, badge: badge)
            case .native(let spec, let rawSource):
                nativeCardContainer(spec: spec, rawSource: rawSource)
            case .canvas(let kind, let source):
                if kind == .html {
                    htmlWidget(source)
                } else {
                    canvasCardContainer(kind: kind, source: source)
                }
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
        .onChange(of: payload) { _, _ in nativeSelection = NativeFigureSelection() }
        .fullScreenCover(item: $expandedNativeSpec) { spec in
            NativeVisualFullScreenSheet(spec: spec, selection: nativeSelection, showData: openDataFirst)
        }
        .fullScreenCover(item: $expandedCanvas) { src in
            InteractiveInlinePreviewPage(source: src, title: src.kind.displayBadge, controls: controls)
        }
    }

    private func openNativeFullScreen(_ spec: VisualCardSpec, showData: Bool = false) {
        if let onExpandNative {
            onExpandNative(spec, nativeSelection, showData)
        } else {
            openDataFirst = showData
            expandedNativeSpec = spec
        }
    }

    private func openCanvasFullScreen(_ src: InlineVisualSource) {
        if let onExpandCanvas {
            onExpandCanvas(src, controls)
        } else {
            expandedCanvas = src
        }
    }

    // MARK: - Streaming Skeleton (Zero Scroll Jump)

    private func streamingSkeleton(label: String, badge: String) -> some View {
        Label(L.t("visualFigure.drawing"), systemImage: "chart.xyaxis.line")
            .font(Ink.footnote)
            .foregroundStyle(Ink.inkSoft)
            .frame(minHeight: Ink.Bar.height, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Layer 1 Native Visual Card

    private func nativeCardContainer(spec: VisualCardSpec, rawSource: String) -> some View {
        VStack(alignment: .leading, spacing: Ink.Space.m) {
            if spec.isChart || spec.title != nil || spec.subtitle != nil {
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
                    if spec.isChart {
                        Menu {
                            Button(L.t("visualFigure.expand"), systemImage: "arrow.up.left.and.arrow.down.right") {
                                openNativeFullScreen(spec)
                            }
                            Button(L.t("visualFigure.data"), systemImage: "tablecells") {
                                openNativeFullScreen(spec, showData: true)
                            }
                            Button(L.t("visualFigure.copyCSV"), systemImage: "doc.on.doc") {
                                ClipboardFeedback.copy(spec.chartCSV, stripInvisible: false)
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(Ink.secondary)
                                .foregroundStyle(Ink.inkSoft)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel(L.t("visualFigure.options"))
                    } else {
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
                        .buttonStyle(PressStyle(haptic: false, grow: 8))
                        .accessibilityLabel(L.t("visualFigure.expand"))
                    }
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
            } else if spec.isChart {
                NativeSwiftChartView(spec: spec, selection: nativeSelection)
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
        .padding(spec.isChart ? Ink.Space.xs : Ink.Space.l)
        .background {
            if !spec.isChart { Color.clear.inkBlock() }
        }
        .contextMenu {
            Button(L.t("visualFigure.expand"), systemImage: "arrow.up.left.and.arrow.down.right") {
                openNativeFullScreen(spec)
            }
            Button(L.t(showingSource ? "visualFigure.chart" : "visualFigure.source"), systemImage: "chevron.left.forwardslash.chevron.right") {
                showingSource.toggle()
            }
            Button(spec.isChart ? L.t("visualFigure.copyCSV") : L.t("visualFigure.copySource"), systemImage: "doc.on.doc") {
                ClipboardFeedback.copy(spec.isChart ? spec.chartCSV : rawSource, stripInvisible: false)
            }
        }
    }

    // MARK: - Layer 2 Open-Ended Sandboxed Canvas Card (SVG / HTML / Mermaid)

    private func htmlWidget(_ source: String) -> some View {
        let inline = InlineVisualSource(kind: .html, source: source)
        let scheme = CardStyleKit.Theme.visualScheme(fallback: colorScheme)
        let theme = CardStyleKit.Theme.visualTheme(scheme: scheme)
        return VStack(alignment: .leading, spacing: Ink.Space.xs) {
            if showingSource {
                Text(source)
                    .font(Ink.code)
                    .textSelection(.enabled)
                    .foregroundStyle(Ink.ink)
            } else {
                let widget = InlineInteractiveVisual(
                    source: inline, scheme: scheme, theme: theme, visible: visibility?.visible ?? widgetInViewport,
                    reservedHeight: reservedHTMLHeight.map { max(Ink.Bar.height, $0 - Self.widgetMenuHeight - Ink.Space.xs) },
                    controls: controls
                )
                if visibility != nil {
                    widget.id(inline.contentHash)
                } else {
                    widget.id(inline.contentHash)
                        .onGeometryChange(for: Bool.self) { proxy in
                            guard let bounds = proxy.bounds(of: .scrollView) else { return true }
                            let frame = proxy.frame(in: .scrollView)
                            return !CGRect(origin: .zero, size: bounds.size).intersection(frame).isEmpty
                        } action: { widgetInViewport = $0 }
                }
            }
            Menu {
                Button(L.t("visualFigure.expand")) { openCanvasFullScreen(inline) }
                Button(L.t(showingSource ? "visualFigure.chart" : "visualFigure.source")) { showingSource.toggle() }
                Button(L.t("actions.copy")) { ClipboardFeedback.copy(source, stripInvisible: false) }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: Ink.Size.small))
                    .frame(minWidth: Self.widgetMenuHeight, minHeight: Self.widgetMenuHeight)
            }
            .accessibilityLabel(L.t("visualFigure.options"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: inline.contentHash) { _, _ in showingSource = false }
    }

    private func canvasCardContainer(kind: InlineCanvasKind, source: String) -> some View {
        let inlineSrc = InlineVisualSource(kind: kind, source: source)
        let resolvedScheme = CardStyleKit.Theme.visualScheme(fallback: colorScheme)
        let theme = CardStyleKit.Theme.visualTheme(scheme: resolvedScheme)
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
                Button(L.t(showingSource ? "visualFigure.chart" : "visualFigure.source")) {
                    Haptics.light()
                    showingSource.toggle()
                }
                .font(.system(size: Ink.Size.micro, weight: .medium))
                .foregroundStyle(Ink.inkSoft)
                .padding(.vertical, 6)
                .padding(.horizontal, 4)
                .buttonStyle(PressStyle(haptic: false, grow: 10))

                Button {
                    Haptics.light()
                    openCanvasFullScreen(inlineSrc)
                } label: {
                    Label(L.t("visualFigure.expand"), systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: Ink.Size.micro, weight: .semibold))
                        .foregroundStyle(Ink.accent)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 4)
                }
                .buttonStyle(PressStyle(haptic: false, grow: 10))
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
    @State private var selection = NativeFigureSelection()

    var body: some View {
        switch spec.normalizedType {
        case "kpi":
            NativeKPIGridView(items: spec.items ?? [])
        case "chart", "line", "area", "bar", "horizontalbar", "stackedbar", "donut", "pie", "scatter":
            NativeSwiftChartView(spec: spec, selection: selection)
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
            if let series = spec.series, !series.isEmpty { NativeSwiftChartView(spec: spec, selection: selection) }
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
                            : score.formatted(.number.precision(.fractionLength(0...1)))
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
                let maxDots = max(3, min(7, Int(min(7, max(3, (item.maxScore ?? 5))).rounded())))
                let filled = min(maxDots, max(0, Int(min(Double(maxDots), max(0, item.score)).rounded())))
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
    let selection: NativeFigureSelection
    @State private var showData: Bool
    @Environment(\.dismiss) private var dismiss

    init(spec: VisualCardSpec, selection: NativeFigureSelection, showData: Bool = false) {
        self.spec = spec
        self.selection = selection
        self._showData = State(initialValue: showData)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Ink.Space.l) {
                    if let sub = spec.subtitle, !sub.isEmpty {
                        Text(sub).font(Ink.secondary).foregroundStyle(Ink.inkSoft)
                    }
                    if spec.isChart {
                        Picker(L.t("visualFigure.options"), selection: $showData) {
                            Text(L.t("visualFigure.chart")).tag(false)
                            Text(L.t("visualFigure.data")).tag(true)
                        }
                        .pickerStyle(.segmented)
                        if showData {
                            NativeFigureDataView(spec: spec)
                        } else {
                            NativeSwiftChartView(spec: spec, selection: selection, expanded: true)
                        }
                    } else {
                        NativeVisualBodyView(spec: spec)
                    }
                    if let foot = spec.footnote, !foot.isEmpty {
                        Text(foot).font(Ink.footnote).foregroundStyle(Ink.inkSoft)
                    }
                    if let source = spec.source, !source.isEmpty {
                        Text(source).font(Ink.footnote).foregroundStyle(Ink.inkSoft)
                    }
                }
                .padding(Ink.Space.page)
            }
            .background(Ink.paper.ignoresSafeArea())
            .background { if !spec.isChart { InteractivePreviewRotation() } }
            .navigationTitle(spec.title ?? L.t("visualFigure.chart"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L.t("actions.done")) { dismiss() }
                }
            }
        }
    }
}
