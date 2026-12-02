import Charts
import SwiftUI

struct FrameReportChart: View {
    let report: PastedTextAttachment.FrameReport
    @State private var page: String?
    @State private var severeOnly = false
    @State private var typicalRange = false
    @State private var selectedID: Int?

    private struct Sample: Identifiable {
        let entry: PastedTextAttachment.FrameReport.Entry
        let x: Double
        var id: Int { entry.id }
    }

    var body: some View {
        let pages = Array(Set(report.entries.map(\.page))).sorted()
        let pageEntries = report.entries.filter { page == nil || page == $0.page }
        let matches = pageEntries.filter { (!severeOnly || $0.milliseconds >= 100) && (!typicalRange || $0.milliseconds <= 1_000) }
        let samples = matches.map { Sample(entry: $0, x: report.positions?[$0.id] ?? Double(report.entries.count - $0.id)) }
        let painted = displaySamples(samples)
        let selected = samples.first { $0.id == selectedID }
        ScrollView {
            VStack(alignment: .leading, spacing: Ink.Space.m) {
                controls(pages: pages, hasOutliers: pageEntries.contains { $0.milliseconds > 1_000 })
                if matches.isEmpty {
                    Text(L.t("visualFigure.noSamples")).font(Ink.footnote).foregroundStyle(Ink.inkSoft)
                } else {
                    plot(painted, all: samples, selected: selected)
                    Text(L.format("visualFigure.recordCount", matches.count))
                        .font(Ink.footnote).foregroundStyle(Ink.inkSoft)
                }
                if let selected {
                    Text(selected.entry.original)
                        .font(Ink.reading)
                        .textSelection(.enabled)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
            .padding(.horizontal, Ink.Space.page)
        }
    }

    private func controls(pages: [String], hasOutliers: Bool) -> some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            Menu {
                Button(L.t("visualFigure.allPages")) { page = nil; selectedID = nil; typicalRange = false }
                ForEach(pages, id: \.self) { name in
                    Button(name) { page = name; selectedID = nil; typicalRange = false }
                }
            } label: {
                Label(page ?? L.t("visualFigure.allPages"), systemImage: "line.3.horizontal.decrease")
                    .font(Ink.secondary)
                    .frame(minHeight: 44)
            }
            Toggle(L.t("visualFigure.over100"), isOn: $severeOnly).font(Ink.footnote)
            if hasOutliers {
                Toggle(L.t("visualFigure.typicalRange"), isOn: $typicalRange).font(Ink.footnote)
            }
        }
    }

    private func plot(_ painted: [Sample], all: [Sample], selected: Sample?) -> some View {
        Chart {
            ForEach(painted) { sample in
                PointMark(x: .value("X", sample.x), y: .value("ms", sample.entry.milliseconds))
                    .foregroundStyle(sample.entry.milliseconds >= 100 ? Ink.warn : Ink.accent)
                    .symbolSize(18)
            }
            if let selected {
                RuleMark(x: .value("X", selected.x)).foregroundStyle(Ink.inkSoft)
                PointMark(x: .value("X", selected.x), y: .value("ms", selected.entry.milliseconds))
                    .foregroundStyle(Ink.ink)
                    .symbolSize(50)
            }
        }
        .chartXSelection(value: Binding<Double?>(
            get: { selected?.x },
            set: { x in
                guard let x else { return }
                selectedID = all.min { lhs, rhs in
                    let l = abs(lhs.x - x), r = abs(rhs.x - x)
                    return l == r ? lhs.entry.milliseconds > rhs.entry.milliseconds : l < r
                }?.id
            }
        ))
        .chartGesture { proxy in
            SpatialTapGesture().onEnded { proxy.selectXValue(at: $0.location.x) }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(Ink.rule)
                AxisValueLabel()
            }
        }
        .chartYAxisLabel(L.t("visualFigure.milliseconds"))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisValueLabel {
                    if let raw = value.as(Double.self) {
                        Text(report.positions == nil
                             ? raw.formatted(.number.precision(.fractionLength(0)))
                             : clockLabel(raw))
                    }
                }
            }
        }
        .chartXAxisLabel(L.t(report.positions == nil ? "visualFigure.recordOrder" : "visualFigure.elapsedTime"))
        .frame(height: 210 * UIScale.factor)
        .accessibilityLabel(L.t("visualFigure.performance"))
    }

    private func clockLabel(_ seconds: Double) -> String {
        if seconds >= 3_600 { return (seconds / 3_600).formatted(.number.precision(.fractionLength(0...1))) + "h" }
        if seconds >= 60 { return (seconds / 60).formatted(.number.precision(.fractionLength(0...1))) + "m" }
        return seconds.formatted(.number.precision(.fractionLength(0))) + "s"
    }

    /// Preserve each time bucket's local low and high. The selection still uses the original records.
    private func displaySamples(_ samples: [Sample]) -> [Sample] {
        guard samples.count > 512 else { return samples }
        let sorted = samples.sorted { ($0.x, $0.id) < ($1.x, $1.id) }
        guard let start = sorted.first?.x, let end = sorted.last?.x, end > start else {
            return sorted.max { $0.entry.milliseconds < $1.entry.milliseconds }.map { [$0] } ?? []
        }
        let buckets = Dictionary(grouping: sorted) { min(255, Int(($0.x - start) * 256 / (end - start))) }
        return buckets.keys.sorted().flatMap { index -> [Sample] in
            let bucket = buckets[index] ?? []
            guard let low = bucket.min(by: { $0.entry.milliseconds < $1.entry.milliseconds }),
                  let high = bucket.max(by: { $0.entry.milliseconds < $1.entry.milliseconds }) else { return [] }
            return low.id == high.id ? [high] : [low, high]
        }
    }
}
