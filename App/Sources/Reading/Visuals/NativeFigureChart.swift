import Charts
import Observation
import Prose
import SwiftUI

@MainActor @Observable
final class NativeFigureSelection {
    var x: Double?
    var category: String?
    var hiddenSeries: Set<String> = []
}

struct NativeSwiftChartView: View {
    let spec: VisualCardSpec
    let selection: NativeFigureSelection
    var expanded = false

    private struct Point: Identifiable {
        let id: Int
        let series: String
        let x: Double
        let label: String
        let value: Double
    }

    private var series: [VisualCardSpec.ChartSeries] { spec.series ?? [] }
    private var kind: String { spec.resolvedChartKind }
    private var isRadial: Bool { kind == "pie" || kind == "donut" }
    private var axis: VisualCardSpec.ChartAxis { spec.xAxis ?? .category }

    private let plot: (points: [Point], labels: [Double: String])

    init(spec: VisualCardSpec, selection: NativeFigureSelection, expanded: Bool = false) {
        self.spec = spec
        self.selection = selection
        self.expanded = expanded
        plot = Self.makePlot(spec)
    }

    private static func makePlot(_ spec: VisualCardSpec) -> (points: [Point], labels: [Double: String]) {
        let series = spec.series ?? []
        let axis = spec.xAxis ?? .category
        var points: [Point] = []
        var categories: [String: Double] = [:]
        var labels: [Double: String] = [:]
        for group in series {
            for item in group.points {
                let position: Double
                switch axis {
                case .category:
                    position = categories[item.x] ?? Double(categories.count)
                    categories[item.x] = position
                case .time:
                    guard let date = axis.date(item.x) else { continue }
                    position = date.timeIntervalSince1970
                case .number:
                    guard let number = axis.number(item.x) else { continue }
                    position = number
                }
                labels[position] = item.x
                points.append(Point(id: points.count, series: group.name, x: position, label: item.x, value: item.y))
            }
        }
        if axis != .category {
            points.sort { ($0.x, $0.id) < ($1.x, $1.id) }
        }
        return (points, labels)
    }

    var body: some View {
        let data = plot
        let visible = data.points.filter { !selection.hiddenSeries.contains($0.series) }
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            readout(points: visible)
            Group {
                if isRadial {
                    radial(data.points)
                } else if kind == "horizontalbar" {
                    horizontal(visible)
                } else {
                    cartesian(visible, labels: data.labels)
                }
            }
            .frame(height: chartHeight(visibleCount: visible.count))
            if series.count > 1 && !isRadial { seriesLegend }
            if isRadial { categoryLegend(visible) }
        }
    }

    private func chartHeight(visibleCount: Int) -> CGFloat {
        let base: CGFloat = expanded ? 255 : 174
        guard kind == "horizontalbar" else { return base * UIScale.factor }
        let cap: CGFloat = expanded ? 420 : 300
        let natural = CGFloat(max(1, visibleCount)) * 32
        return min(cap, max(base, natural)) * UIScale.factor
    }

    private static func formatTimeTick(_ timestamp: Double, labels: [Double: String], keys: [Double]) -> String {
        let date = Date(timeIntervalSince1970: timestamp)
        let dateOnly = !labels.isEmpty && labels.values.allSatisfy { !$0.contains("T") && !$0.contains(":") }
        if dateOnly {
            var style = Date.FormatStyle.dateTime.month().day()
            style.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
            return date.formatted(style)
        }
        if let first = keys.first, let last = keys.last, abs(last - first) < 86_400 {
            return date.formatted(.dateTime.hour().minute())
        }
        return date.formatted(.dateTime.month().day().hour().minute())
    }

    private func color(_ name: String) -> Color {
        let colors = VisualTonePalette.seriesColors()
        guard let index = series.firstIndex(where: { $0.name == name }) else { return Ink.accent }
        return series[index].tone.map { VisualTonePalette.color(for: $0) } ?? colors[index % colors.count]
    }

    private func readout(points: [Point]) -> some View {
        let chosen: [Point]
        if isRadial || kind == "horizontalbar" {
            chosen = points.filter { $0.label == selection.category }
        } else if let sample = selection.x {
            chosen = points.filter { $0.x == sample }
        } else {
            chosen = []
        }
        let title = chosen.first?.label ?? spec.unit
        let values = chosen.map { point in
            let value = point.value.formatted(.number.precision(.fractionLength(0...3))) + (spec.unit.map { " \($0)" } ?? "")
            return series.count > 1 && !isRadial ? "\(point.series) \(value)" : value
        }
        return HStack(spacing: Ink.Space.s) {
            if let title { Text(title).foregroundStyle(Ink.inkSoft).lineLimit(1) }
            if !values.isEmpty {
                Text(values.joined(separator: " · "))
                    .foregroundStyle(Ink.ink)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .font(Ink.footnote)
        .frame(minHeight: Ink.Size.body + Ink.Space.xs, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func cartesian(_ points: [Point], labels: [Double: String]) -> some View {
        let keys = labels.keys.sorted()
        let tickLabels = axis == .category ? sampledTicks(keys) : []
        let chart = Chart {
            ForEach(points) { point in
                cartesianMark(point, pointCount: points.count, isMultiSeries: series.count > 1)
            }
            if let selected = selection.x, points.contains(where: { $0.x == selected }) {
                RuleMark(x: .value("X", selected))
                    .foregroundStyle(Ink.inkSoft)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartXSelection(value: Binding<Double?>(
            get: { selection.x },
            set: { sample in
                guard let sample else { return }
                selection.x = points.min(by: { abs($0.x - sample) < abs($1.x - sample) })?.x
            }
        ))
        .chartForegroundStyleScale(domain: series.map(\.name), range: series.map { color($0.name) })
        .chartLegend(.hidden)
        .chartXAxis {
            if axis == .category {
                AxisMarks(values: tickLabels) { value in
                    if let key = value.as(Double.self), let label = labels[key] {
                        let anchor: UnitPoint = {
                            guard tickLabels.count > 1 else { return .top }
                            if key == tickLabels.first { return .topLeading }
                            if key == tickLabels.last { return .topTrailing }
                            return .top
                        }()
                        AxisValueLabel(anchor: anchor) { Text(label).lineLimit(1) }
                    }
                }
            } else {
                AxisMarks(values: .automatic(desiredCount: 4)) { value in
                    AxisValueLabel {
                        if let key = value.as(Double.self) {
                            Text(axis == .time
                                 ? Self.formatTimeTick(key, labels: labels, keys: keys)
                                 : key.formatted(.number.notation(.compactName)))
                        }
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [3, 3])).foregroundStyle(Ink.rule)
                AxisValueLabel {
                    if let y = value.as(Double.self) { Text(y.formatted(.number.notation(.compactName))) }
                }
            }
        }
        if expanded {
            chart
        } else {
            chart.chartGesture { proxy in
                SpatialTapGesture().onEnded { proxy.selectXValue(at: $0.location.x) }
            }
        }
    }

    @ChartContentBuilder
    private func cartesianMark(_ point: Point, pointCount: Int, isMultiSeries: Bool) -> some ChartContent {
        let x = PlottableValue.value("X", point.x)
        let y = PlottableValue.value("Y", point.value)
        let group = PlottableValue.value("系列", point.series)
        let tint = color(point.series)
        switch kind {
        case "stackedbar":
            BarMark(x: x, y: y, stacking: .standard).foregroundStyle(by: group)
        case "bar":
            if isMultiSeries {
                BarMark(x: x, y: y, stacking: .unstacked)
                    .position(by: group)
                    .foregroundStyle(tint)
            } else {
                BarMark(x: x, y: y, stacking: .unstacked).foregroundStyle(tint)
            }
        case "scatter":
            PointMark(x: x, y: y).foregroundStyle(tint).symbolSize(selection.x == point.x ? 40 : 18)
        case "area":
            AreaMark(x: x, y: y, series: group, stacking: .unstacked).foregroundStyle(tint.opacity(0.16))
            LineMark(x: x, y: y, series: group).foregroundStyle(tint)
        default:
            LineMark(x: x, y: y, series: group).foregroundStyle(tint)
            if pointCount == 1 || selection.x == point.x {
                PointMark(x: x, y: y).foregroundStyle(tint).symbolSize(40)
            }
        }
    }

    private func horizontal(_ points: [Point]) -> some View {
        Chart(points) { point in
            BarMark(x: .value("数值", point.value), y: .value("类别", point.label), stacking: .unstacked)
                .position(by: .value("系列", point.series))
                .foregroundStyle(color(point.series).opacity(selection.category == nil || selection.category == point.label ? 1 : 0.35))
        }
        .chartYSelection(value: Binding<String?>(get: { selection.category }, set: { value in if let value { selection.category = value } }))
        .chartGesture { proxy in
            SpatialTapGesture().onEnded { proxy.selectYValue(at: $0.location.y) }
        }
    }

    private func radial(_ points: [Point]) -> some View {
        let colors = VisualTonePalette.seriesColors()
        return Chart(Array(points.enumerated()), id: \.offset) { index, point in
            SectorMark(angle: .value("占比", point.value),
                       innerRadius: .ratio(kind == "donut" ? 0.60 : 0), angularInset: 1)
                .foregroundStyle(colors[index % colors.count])
                .opacity(selection.category == nil || selection.category == point.label ? 1 : 0.35)
        }
        .chartAngleSelection(value: Binding<Double?>(get: { nil }, set: { angle in
            guard let angle else { return }
            var upper = 0.0
            var lastPositive: String?
            for point in points where point.value > 0 {
                upper += point.value
                lastPositive = point.label
                if angle <= upper {
                    selection.category = point.label
                    return
                }
            }
            if let lastPositive {
                selection.category = lastPositive
            }
        }))
        .chartGesture { proxy in
            SpatialTapGesture().onEnded { proxy.selectAngleValue(at: proxy.angle(at: $0.location)) }
        }
    }

    private var seriesLegend: some View {
        legend {
            ForEach(series, id: \.name) { item in
                let on = !selection.hiddenSeries.contains(item.name)
                Button {
                    if on {
                        guard selection.hiddenSeries.count < series.count - 1 else { return }
                        selection.hiddenSeries.insert(item.name)
                    } else {
                        selection.hiddenSeries.remove(item.name)
                    }
                } label: {
                    legendLabel(item.name, color: color(item.name), active: on)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    private func categoryLegend(_ points: [Point]) -> some View {
        let colors = VisualTonePalette.seriesColors()
        return legend {
            ForEach(Array(points.enumerated()), id: \.offset) { index, item in
                Button {
                    selection.category = selection.category == item.label ? nil : item.label
                } label: {
                    legendLabel(item.label, color: colors[index % colors.count],
                                active: selection.category == nil || selection.category == item.label)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection.category == item.label ? .isSelected : [])
            }
        }
    }

    private func legend<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: Ink.Space.m, content: content)
        }
        .scrollIndicators(.hidden)
    }

    private func legendLabel(_ title: String, color: Color, active: Bool) -> some View {
        HStack(spacing: Ink.Space.xs) {
            Circle().fill(color).frame(width: Ink.Space.s, height: Ink.Space.s)
            Text(title).font(Ink.footnote).lineLimit(1)
        }
        .foregroundStyle(Ink.ink)
        .opacity(active ? 1 : 0.45)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func sampledTicks(_ keys: [Double]) -> [Double] {
        guard keys.count > 4 else { return keys }
        return (0..<4).map { keys[$0 * (keys.count - 1) / 3] }
    }
}

struct NativeFigureDataView: View {
    let spec: VisualCardSpec

    var body: some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            Button {
                ClipboardFeedback.copy(spec.chartCSV, stripInvisible: false)
            } label: {
                Label(L.t("visualFigure.copyCSV"), systemImage: "doc.on.doc")
                    .font(Ink.secondary)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            LazyVStack(alignment: .leading, spacing: Ink.Space.s) {
                ForEach(Array((spec.series ?? []).enumerated()), id: \.offset) { _, series in
                    SectionTitle(series.name)
                    ForEach(Array(series.points.enumerated()), id: \.offset) { _, point in
                        HStack(alignment: .top, spacing: Ink.Space.s) {
                            VStack(alignment: .leading, spacing: Ink.Space.xs) {
                                Text(point.x)
                                if let label = point.label { Text(label).foregroundStyle(Ink.inkSoft) }
                            }
                            Spacer(minLength: Ink.Space.s)
                            Text(point.y.formatted(.number.precision(.fractionLength(0...6))) + (spec.unit.map { " \($0)" } ?? ""))
                                .monospacedDigit()
                        }
                        .font(Ink.footnote)
                        .textSelection(.enabled)
                        Kit.divider
                    }
                }
            }
        }
    }
}
