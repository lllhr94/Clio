import AgentKit
import SwiftUI

/// Single source of truth for the tactile thinking-depth detent slider.
/// Excludes `.inheritDefault` from the physical dots on the track (resetting to default is handled by the `↺` button).
struct ThinkingSliderModel: Equatable, Sendable {
    let stops: [ThinkingSelection]
    let savedSelection: ThinkingSelection
    let activeIndex: Int?
    let effectiveSelection: ThinkingSelection?
    let defaultFallback: Bool
    let blockedOff: Bool

    init(
        offeredSelections: [ThinkingSelection],
        savedSelection: ThinkingSelection,
        fulfillment: ThinkingRuleResolver.SelectionFulfillment? = nil
    ) {
        stops = offeredSelections.filter { !$0.isDefault }
        self.savedSelection = savedSelection
        switch fulfillment {
        case .fulfilled(let effective, _, _):
            effectiveSelection = effective
            defaultFallback = false
            blockedOff = false
        case .unfulfilledSelection:
            effectiveSelection = nil
            defaultFallback = true
            blockedOff = false
        case .unfulfilledExplicitOff:
            effectiveSelection = nil
            defaultFallback = false
            blockedOff = true
        case nil:
            effectiveSelection = savedSelection
            defaultFallback = false
            blockedOff = false
        }
        let effective = effectiveSelection
        activeIndex = stops.firstIndex { stop in
            if let effort = effective?.effortName { return stop.effortName == effort }
            if case .explicitOn? = effective, case .explicitOn = stop { return true }
            return stop == effective
        }
    }

    var isDefault: Bool { savedSelection.isDefault }
    var isUnfulfilled: Bool { !savedSelection.isDefault && activeIndex == nil }
    var canResetToDefault: Bool { !savedSelection.isDefault }
    var hasAdjustableStops: Bool { !stops.isEmpty }

    func isCurrent(_ selection: ThinkingSelection) -> Bool {
        if selection.isDefault { return isDefault }
        guard let activeIndex else { return false }
        return stops[activeIndex] == selection
    }

    var headerTitle: String {
        if let activeIndex { return stops[activeIndex].title }
        if blockedOff { return L.t("thinking.unavailableOff") }
        if defaultFallback { return ThinkingSelection.inheritDefault.title }
        return savedSelection.title
    }

    var headerDetail: String {
        if let activeIndex { return stops[activeIndex].line }
        return savedSelection.line
    }

    /// Maps a normalized `[0, 1]` horizontal coordinate to the nearest detent stop index.
    nonisolated static func stopIndex(forNormalizedX x: CGFloat, count: Int) -> Int {
        guard count > 1 else { return 0 }
        let clamped = min(1, max(0, x))
        let scaled = clamped * CGFloat(count - 1)
        return min(count - 1, max(0, Int(scaled.rounded())))
    }

    /// Returns the normalized `[0, 1]` track position for a given stop index.
    nonisolated static func normalizedPosition(forIndex index: Int, count: Int) -> CGFloat {
        guard count > 1 else { return 1 }
        let clamped = min(count - 1, max(0, index))
        return CGFloat(clamped) / CGFloat(count - 1)
    }

    /// Computes soft rubber-band horizontal offset when dragging past track bounds.
    nonisolated static func rubberBandOffset(rawX: CGFloat, minX: CGFloat, maxX: CGFloat, limit: CGFloat = 5) -> CGFloat {
        if rawX < minX {
            let overscroll = minX - rawX
            return -limit * (1 - exp(-overscroll / 36))
        }
        if rawX > maxX {
            let overscroll = rawX - maxX
            return limit * (1 - exp(-overscroll / 36))
        }
        return 0
    }
}

/// Paper-ink tactile thinking-depth slider inspired by capsule detent tracks:
/// - Track dots strictly match the active model's real intensity levels (never shows a fake dot for "Default").
/// - Top-right `↺` resets cleanly to `.inheritDefault`.
/// - Supports continuous dragging and direct tapping on any dot with per-detent haptics.
struct ThinkingEffortSlider: View {
    let model: ThinkingSliderModel
    var modelLabel: String? = nil
    var compact: Bool = false
    var canProbeDisable: Bool = false
    var isProbing: Bool = false
    var probeNote: String? = nil
    var onSelect: (ThinkingSelection) -> Void
    var onTapModel: (() -> Void)? = nil
    var onProbeDisable: (() -> Void)? = nil

    @State private var dragIndex: Int?
    @State private var dragProgress: CGFloat?
    @State private var pendingSelection: ThinkingSelection?
    @State private var rubberBand: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var displayedIndex: Int? {
        if let dragIndex { return dragIndex }
        if let pendingSelection {
            if pendingSelection.isDefault { return nil }
            if let idx = model.stops.firstIndex(of: pendingSelection) { return idx }
        }
        return model.activeIndex
    }

    private var displayedTitle: String {
        if let idx = displayedIndex, idx >= 0, idx < model.stops.count {
            return model.stops[idx].title
        }
        return model.headerTitle
    }

    private var displayedDetail: String {
        if let idx = displayedIndex, idx >= 0, idx < model.stops.count {
            return model.stops[idx].line
        }
        return model.headerDetail
    }

    private var isLit: Bool {
        if let idx = displayedIndex, idx < model.stops.count {
            return model.stops[idx] != .explicitOff
        }
        return false
    }

    private var trackHeight: CGFloat {
        (compact ? 36 : 42) * UIScale.factor
    }

    private var thumbDiameter: CGFloat {
        trackHeight - 8 * UIScale.factor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? Ink.Space.s : Ink.Space.m) {
            headerRow
            if model.hasAdjustableStops {
                sliderTrack
                stopLabelsRow
            }
            if model.isUnfulfilled {
                unfulfilledNotice
            }
            if canProbeDisable || isProbing || probeNote != nil {
                probeFooterRow
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L.t("chatHub.thinking"))
        .accessibilityValue(displayedTitle)
        .accessibilityAdjustableAction { direction in
            stepSelection(direction: direction)
        }
        .onChange(of: model.savedSelection) { _, _ in
            pendingSelection = nil
        }
        .onChange(of: model.stops) { _, _ in
            if let pending = pendingSelection, !pending.isDefault, !model.stops.contains(pending) {
                pendingSelection = nil
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: Ink.Space.s) {
            Image(systemName: isLit ? "sparkles" : "sparkle")
                .font(.system(size: compact ? Ink.Size.small : Ink.Size.sub, weight: .semibold))
                .foregroundStyle(isLit ? Ink.accent : Ink.inkFaint)
                .frame(width: 24 * UIScale.factor, height: 24 * UIScale.factor)

            Spacer(minLength: 0)

            VStack(spacing: 1) {
                Text(displayedTitle)
                    .font(.system(size: compact ? Ink.Size.sub : Ink.Size.body, weight: .semibold))
                    .foregroundStyle(headerTitleColor)
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : Ink.Motion.quick, value: displayedTitle)
                if let modelLabel, !modelLabel.isEmpty {
                    modelSubtitleButton(modelLabel)
                }
            }

            Spacer(minLength: 0)

            Button {
                Haptics.tick(0.45)
                dragIndex = nil
                dragProgress = nil
                pendingSelection = model.savedSelection.isDefault ? nil : .inheritDefault
                onSelect(.inheritDefault)
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: Ink.Size.small, weight: .semibold))
                    .foregroundStyle(model.canResetToDefault ? Ink.accent : Ink.inkFaint.opacity(0.45))
                    .frame(width: 28 * UIScale.factor, height: 28 * UIScale.factor)
                    .background(
                        model.canResetToDefault ? Ink.accentWash : Color.clear,
                        in: Circle()
                    )
            }
            .buttonStyle(PressStyle(haptic: false, grow: 8))
            .disabled(!model.canResetToDefault)
            .accessibilityLabel(L.t("thinking.resetDefault"))
        }
    }

    @ViewBuilder
    private func modelSubtitleButton(_ label: String) -> some View {
        if let onTapModel {
            Button {
                Haptics.light()
                onTapModel()
            } label: {
                HStack(spacing: 2) {
                    Text(label)
                        .font(Ink.mono(Ink.Size.micro, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.right")
                        .font(.system(size: Ink.Size.micro, weight: .semibold))
                }
                .foregroundStyle(Ink.inkSoft)
            }
            .buttonStyle(.plain)
        } else {
            Text(label)
                .font(Ink.mono(Ink.Size.micro, weight: .medium))
                .foregroundStyle(Ink.inkSoft)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var headerTitleColor: Color {
        if model.isUnfulfilled && dragIndex == nil {
            return Ink.warn
        }
        return isLit ? Ink.accent : Ink.ink
    }

    private var sliderTrack: some View {
        GeometryReader { geo in
            let width = max(trackHeight, geo.size.width)
            let pad = 4 * UIScale.factor
            let minCenter = pad + thumbDiameter * 0.5
            let maxCenter = max(minCenter, width - pad - thumbDiameter * 0.5)
            let span = max(0, maxCenter - minCenter)
            let count = model.stops.count
            let activeNorm: CGFloat? = {
                if let dragProgress { return dragProgress }
                if let idx = displayedIndex {
                    return ThinkingSliderModel.normalizedPosition(forIndex: idx, count: count)
                }
                return nil
            }()
            let thumbCenterX: CGFloat? = activeNorm.map { minCenter + span * $0 }
            let fillWidth: CGFloat = {
                guard let center = thumbCenterX else { return 0 }
                return min(width, max(trackHeight, center + thumbDiameter * 0.5 + pad))
            }()

            ZStack(alignment: .leading) {
                // Base paper-mist capsule track
                Capsule(style: .continuous)
                    .fill(colorScheme == .dark ? Ink.paperRaised : Ink.mine)
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(Ink.rule, lineWidth: 1)
                    )

                // Paper-ink tonal gradient fill when an explicit level is active
                if let activeNorm {
                    let isOffStop = displayedIndex.map { $0 < count && model.stops[$0] == .explicitOff } ?? false
                    let fillGradient = trackGradient(normalized: activeNorm, isOff: isOffStop)
                    Capsule(style: .continuous)
                        .fill(fillGradient)
                        .frame(width: fillWidth, height: trackHeight)
                        .shadow(
                            color: (!Theme.shared.reduceVisualEffects && !isOffStop)
                                ? Ink.accent.opacity(0.18 + 0.14 * Double(activeNorm))
                                : .clear,
                            radius: 8,
                            x: 0,
                            y: 2
                        )
                }

                // Detent dots along the track (strictly matching model.stops.count)
                ForEach(Array(model.stops.enumerated()), id: \.offset) { idx, _ in
                    let norm = ThinkingSliderModel.normalizedPosition(forIndex: idx, count: count)
                    let dotX = minCenter + span * norm
                    let isSelectedDot = displayedIndex == idx
                    let isUnderFill = activeNorm.map { norm <= $0 + 0.001 } ?? false
                    Circle()
                        .fill(dotColor(isSelected: isSelectedDot, isUnderFill: isUnderFill))
                        .frame(width: 6 * UIScale.factor, height: 6 * UIScale.factor)
                        .position(x: dotX, y: trackHeight * 0.5)
                        .opacity(isSelectedDot ? 0 : 1)
                }

                // Tactile paper-white thumb knob (shown when an explicit stop is active or dragging)
                if let center = thumbCenterX {
                    Circle()
                        .fill(Color.white)
                        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.30 : 0.16), radius: 4, x: 0, y: 1.5)
                        .frame(width: thumbDiameter, height: thumbDiameter)
                        .overlay(
                            Circle().strokeBorder(
                                colorScheme == .dark ? Color.clear : Ink.rule.opacity(0.45),
                                lineWidth: 0.75
                            )
                        )
                        .position(x: center, y: trackHeight * 0.5)
                }
            }
            .offset(x: rubberBand)
            .contentShape(Capsule(style: .continuous))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard count > 0 else { return }
                        let rawX = value.location.x
                        let norm: CGFloat
                        if span > 0 {
                            norm = min(1, max(0, (rawX - minCenter) / span))
                        } else {
                            norm = 1
                        }
                        let snapped = ThinkingSliderModel.stopIndex(forNormalizedX: norm, count: count)
                        let prev = dragIndex ?? model.activeIndex
                        if prev != snapped {
                            Haptics.tick(0.55)
                        }
                        dragIndex = snapped
                        dragProgress = norm
                        rubberBand = reduceMotion
                            ? 0
                            : ThinkingSliderModel.rubberBandOffset(rawX: rawX, minX: minCenter, maxX: maxCenter)
                    }
                    .onEnded { value in
                        guard count > 0 else { return }
                        let rawX = value.location.x
                        let norm: CGFloat = span > 0 ? min(1, max(0, (rawX - minCenter) / span)) : 1
                        let snapped = ThinkingSliderModel.stopIndex(forNormalizedX: norm, count: count)
                        let chosen = model.stops[snapped]
                        let settleAnimation: Animation? = reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.82)
                        pendingSelection = (chosen == model.savedSelection) ? nil : chosen
                        withAnimation(settleAnimation) {
                            dragIndex = nil
                            dragProgress = nil
                            rubberBand = 0
                        }
                        onSelect(chosen)
                    }
            )
        }
        .frame(height: trackHeight)
    }

    private var stopLabelsRow: some View {
        HStack(spacing: 0) {
            ForEach(Array(model.stops.enumerated()), id: \.offset) { idx, stop in
                let isCurrent = displayedIndex == idx
                let alignment: Alignment = {
                    if model.stops.count == 1 { return .center }
                    if idx == 0 { return .leading }
                    if idx == model.stops.count - 1 { return .trailing }
                    return .center
                }()
                Button {
                    guard !model.isCurrent(stop) else { return }
                    Haptics.thinkingDetent()
                    pendingSelection = (stop == model.savedSelection) ? nil : stop
                    onSelect(stop)
                } label: {
                    Text(stop.title)
                        .font(.system(size: Ink.Size.micro, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Ink.accent : Ink.inkFaint)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: alignment)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 6 * UIScale.factor)
    }

    private var unfulfilledNotice: some View {
        HStack(alignment: .center, spacing: Ink.Space.s) {
            Text(L.format(model.blockedOff ? "thinking.blockedOffDetail" : "thinking.savedUnavailable", model.savedSelection.title))
                .font(.system(size: Ink.Size.micro))
                .foregroundStyle(Ink.warn)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                Haptics.light()
                onSelect(.inheritDefault)
            } label: {
                Text(L.t("thinking.resetDefault"))
                    .font(.system(size: Ink.Size.micro, weight: .semibold))
                    .foregroundStyle(Ink.accent)
                    .padding(.horizontal, Ink.Space.s)
                    .padding(.vertical, Ink.Space.xs)
                    .background(Ink.accentWash, in: Capsule(style: .continuous))
            }
            .buttonStyle(PressStyle(haptic: false))
        }
    }

    @ViewBuilder
    private var probeFooterRow: some View {
        VStack(alignment: .leading, spacing: Ink.Space.xs) {
            if canProbeDisable, let onProbeDisable {
                Button {
                    Haptics.tick(0.45)
                    onProbeDisable()
                } label: {
                    HStack(spacing: Ink.Space.xs) {
                        if isProbing {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(Ink.accent)
                        } else {
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: Ink.Size.micro, weight: .semibold))
                        }
                        Text(isProbing ? L.t("thinking.probingDisable") : L.t("thinking.probeDisable"))
                            .font(.system(size: Ink.Size.micro, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(Ink.accent)
                    .padding(.horizontal, Ink.Space.m)
                    .padding(.vertical, Ink.Space.xs)
                    .background(Ink.accentWash, in: Capsule(style: .continuous))
                }
                .buttonStyle(PressStyle(haptic: false))
                .disabled(isProbing)
            }
            if let probeNote, !probeNote.isEmpty {
                Text(probeNote)
                    .font(.system(size: Ink.Size.micro))
                    .foregroundStyle(Ink.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func trackGradient(normalized: CGFloat, isOff: Bool) -> LinearGradient {
        if isOff {
            return LinearGradient(
                colors: [Ink.inkFaint.opacity(0.28), Ink.inkFaint.opacity(0.40)],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        let startOpacity = 0.34 + 0.14 * Double(normalized)
        let endOpacity = 0.78 + 0.22 * Double(normalized)
        return LinearGradient(
            colors: [
                Ink.accent.opacity(startOpacity),
                Ink.accent.opacity(endOpacity),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private func dotColor(isSelected: Bool, isUnderFill: Bool) -> Color {
        if isSelected { return .clear }
        if isUnderFill {
            return Color.white.opacity(0.48)
        }
        return colorScheme == .dark ? Color.white.opacity(0.36) : Ink.inkSoft.opacity(0.58)
    }

    private func stepSelection(direction: AccessibilityAdjustmentDirection) {
        guard !model.stops.isEmpty else { return }
        switch direction {
        case .increment:
            if let current = model.activeIndex {
                let next = min(model.stops.count - 1, current + 1)
                if next != current {
                    Haptics.tick(0.55)
                    onSelect(model.stops[next])
                }
            } else {
                Haptics.tick(0.55)
                onSelect(model.stops[0])
            }
        case .decrement:
            if let current = model.activeIndex {
                if current > 0 {
                    Haptics.tick(0.55)
                    onSelect(model.stops[current - 1])
                } else {
                    Haptics.tick(0.45)
                    onSelect(.inheritDefault)
                }
            }
        @unknown default:
            break
        }
    }
}

/// Pure indicator rules mapping a model's real offered thinking stops and saved choice into
/// a clean speedometer-dial gauge state and needle angle for the composer button.
enum ThinkingDepthIndicator {
    enum GaugeState: Equatable, Sendable {
        case off
        case inheritDefault
        case active(progress: Double)
        case unfulfilled
    }

    nonisolated static func gaugeState(
        offeredSelections: [ThinkingSelection],
        savedSelection: ThinkingSelection
    ) -> GaugeState {
        let model = ThinkingSliderModel(offeredSelections: offeredSelections, savedSelection: savedSelection)
        if model.isUnfulfilled { return .unfulfilled }
        if savedSelection.isDefault { return .inheritDefault }
        if savedSelection == .explicitOff { return .off }
        let positiveStops = model.stops.filter { $0 != .explicitOff }
        guard !positiveStops.isEmpty else { return .inheritDefault }
        if positiveStops.count == 1 {
            return .active(progress: 0.85)
        }
        let idx = positiveStops.firstIndex(of: savedSelection) ?? (positiveStops.count - 1)
        let progress = Double(idx) / Double(positiveStops.count - 1)
        return .active(progress: progress)
    }

    /// Polar needle angle in SwiftUI degrees (`0°` = 3 o'clock, `90°` = 6 o'clock, `270°` = 12 o'clock)
    /// sweeping clockwise across the open-bottom 260° dial (`140°` ... `400°`).
    nonisolated static func needleAngleDegrees(for state: GaugeState) -> Double {
        switch state {
        case .off:
            return 148
        case .inheritDefault:
            return 270
        case .active(let progress):
            let clamped = min(1, max(0, progress))
            return 195 + clamped * 197
        case .unfulfilled:
            return 270
        }
    }
}

private struct ThinkingGaugeArcShape: Shape {
    var angleDegrees: Double

    var animatableData: Double {
        get { angleDegrees }
        set { angleDegrees = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY + rect.height * 0.08)
        let radius = min(rect.width, rect.height) * 0.43
        var path = Path()
        path.addArc(center: center, radius: radius, startAngle: .degrees(138),
                    endAngle: .degrees(angleDegrees), clockwise: false)
        return path
    }
}

private struct ThinkingGaugePivotShape: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY + rect.height * 0.08)
        let pivotR = min(rect.width, rect.height) * 0.115
        let circleRect = CGRect(
            x: center.x - pivotR,
            y: center.y - pivotR,
            width: pivotR * 2,
            height: pivotR * 2
        )
        var path = Path()
        path.addEllipse(in: circleRect)
        return path
    }
}

private struct ThinkingGaugeNeedleShape: Shape {
    var angleDegrees: Double

    var animatableData: Double {
        get { angleDegrees }
        set { angleDegrees = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY + rect.height * 0.08)
        let minSide = min(rect.width, rect.height)
        let startR = minSide * 0.115
        let endR = minSide * 0.43
        let rad = angleDegrees * .pi / 180
        let cosA = cos(rad)
        let sinA = sin(rad)
        var path = Path()
        path.move(to: CGPoint(x: center.x + cosA * startR, y: center.y + sinA * startR))
        path.addLine(to: CGPoint(x: center.x + cosA * endR, y: center.y + sinA * endR))
        return path
    }
}

/// Minimal speedometer-dial gauge icon for the composer bar (open-bottom arc + hollow center pivot + live needle).
struct ThinkingGaugeGlyph: View {
    let state: ThinkingDepthIndicator.GaugeState
    var highlighted: Bool = false
    var size: CGFloat = 20

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var strokeColor: Color {
        if state == .unfulfilled { return Ink.warn }
        if highlighted { return Ink.accent }
        switch state {
        case .active:
            return Ink.accent
        case .inheritDefault:
            return Ink.inkSoft
        case .off:
            return Ink.inkFaint.opacity(0.68)
        case .unfulfilled:
            return Ink.warn
        }
    }

    var body: some View {
        let angle = ThinkingDepthIndicator.needleAngleDegrees(for: state)
        let strokeW = max(1.5, size * 0.095)
        ZStack {
            if case .active = state {
                ThinkingGaugeArcShape(angleDegrees: angle)
                    .stroke(strokeColor, style: StrokeStyle(lineWidth: strokeW, lineCap: .butt))
            }
            ThinkingGaugePivotShape()
                .stroke(strokeColor, style: StrokeStyle(lineWidth: strokeW * 0.88))
            ThinkingGaugeNeedleShape(angleDegrees: angle)
                .stroke(strokeColor, style: StrokeStyle(lineWidth: strokeW * 0.92, lineCap: .round))
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : Ink.Motion.quick, value: angle)
        .animation(reduceMotion ? nil : Ink.Motion.quick, value: strokeColor)
    }
}

/// Floating frosted-backdrop horizontal capsule thinking-depth selector sitting cleanly above the keyboard/composer
/// without dismissing keyboard focus or resizing the chat list.
@MainActor @Observable
final class ThinkingDragPreview {
    var chatKey: String?
    var selection: ThinkingSelection?
}

struct CodexThinkingSliderOverlay: View {
    let model: ThinkingSliderModel
    var modelLabel: String? = nil
    var canProbeDisable: Bool = false
    var isProbing: Bool = false
    var probeNote: String? = nil
    let onSelect: (ThinkingSelection) -> Void
    var onProbeDisable: (() -> Void)? = nil
    var onPreview: (ThinkingSelection?) -> Void = { _ in }
    let onDismiss: () -> Void

    private enum DragAxis {
        case undecided
        case horizontal
        case verticalDismiss
    }

    @State private var dragIndex: Int?
    @State private var dragAxis: DragAxis = .undecided
    @State private var pendingSelection: ThinkingSelection?
    @State private var rubberBand: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var detentAnimation: Animation? {
        (reduceMotion || ClioTransition.shouldSimplifyMotion)
            ? nil
            : .spring(response: 0.23, dampingFraction: 0.85)
    }

    private var displayedIndex: Int? {
        if let dragIndex { return dragIndex }
        if let pendingSelection {
            if pendingSelection.isDefault { return nil }
            if let idx = model.stops.firstIndex(of: pendingSelection) { return idx }
        }
        return model.activeIndex
    }

    private var displayedTitle: String {
        if let idx = displayedIndex, idx >= 0, idx < model.stops.count {
            return model.stops[idx].title
        }
        return model.headerTitle
    }

    private var isOffDisplayed: Bool {
        if let idx = displayedIndex, idx >= 0, idx < model.stops.count {
            return model.stops[idx] == .explicitOff
        }
        return false
    }

    private var outerHeight: CGFloat { 62 * UIScale.factor }
    private var shellInset: CGFloat { 7 * UIScale.factor }
    private var innerHeight: CGFloat { outerHeight - shellInset * 2 }
    private var thumbDiameter: CGFloat { innerHeight - 8 * UIScale.factor }

    var body: some View {
        ZStack(alignment: .bottom) {
            // Full-bleed frosted blur backdrop; tapping anywhere outside dismisses without touching keyboard focus.
            ZStack {
                Rectangle()
                    .fill(.ultraThinMaterial)
                colorScheme == .dark
                    ? Color.black.opacity(0.36)
                    : Ink.paper.opacity(0.36)
            }
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture {
                Haptics.light()
                onDismiss()
            }

            VStack(spacing: Ink.Space.l) {
                titleHeader
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 24, coordinateSpace: .local)
                            .onEnded { value in
                                if value.translation.height > 32 && abs(value.translation.height) > abs(value.translation.width) * 1.35 {
                                    onDismiss()
                                }
                            }
                    )
                if model.hasAdjustableStops {
                    VStack(spacing: Ink.Space.s) {
                        doubleShellSlider
                        stopLabelsRow
                    }
                }
                if model.isUnfulfilled {
                    unfulfilledBanner
                }
                if canProbeDisable || isProbing || probeNote != nil {
                    probeRow
                }
            }
            .padding(.horizontal, Ink.Space.page)
            .padding(.bottom, 18 * UIScale.factor)
            .transition(
                (reduceMotion || ClioTransition.shouldSimplifyMotion)
                    ? .opacity
                    : .opacity.combined(with: .move(edge: .bottom))
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .onChange(of: model.savedSelection) { _, _ in
            pendingSelection = nil
        }
        .onDisappear { onPreview(nil) }
        .onChange(of: model.stops) { _, _ in
            dragIndex = nil
            onPreview(nil)
            if let pending = pendingSelection, !pending.isDefault, !model.stops.contains(pending) {
                pendingSelection = nil
            }
        }
    }

    private var titleHeader: some View {
        ZStack {
            VStack(spacing: 3 * UIScale.factor) {
                Text(displayedTitle)
                    .font(.system(size: Ink.Size.title, weight: .semibold))
                    .foregroundStyle(model.isUnfulfilled && dragIndex == nil ? Ink.warn : Ink.ink)
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : Ink.Motion.quick, value: displayedTitle)
                if let modelLabel, !modelLabel.isEmpty {
                    Text(modelLabel)
                        .font(Ink.mono(Ink.Size.micro, weight: .medium))
                        .foregroundStyle(Ink.inkSoft)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, 44 * UIScale.factor)

            if model.canResetToDefault {
                HStack {
                    Spacer(minLength: 0)
                    Button {
                        Haptics.tick(0.45)
                        dragIndex = nil
                        pendingSelection = model.savedSelection.isDefault ? nil : .inheritDefault
                        onSelect(.inheritDefault)
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: Ink.Size.small, weight: .semibold))
                            .foregroundStyle(Ink.inkSoft)
                            .frame(width: 32 * UIScale.factor, height: 32 * UIScale.factor)
                            .background(
                                colorScheme == .dark ? Color.white.opacity(0.10) : Ink.paperRaised.opacity(0.90),
                                in: Circle()
                            )
                            .overlay(
                                Circle().strokeBorder(
                                    colorScheme == .dark ? Color.white.opacity(0.14) : Ink.rule,
                                    lineWidth: 0.75
                                )
                            )
                    }
                    .buttonStyle(PressStyle(haptic: false, grow: 6))
                    .accessibilityLabel(L.t("thinking.resetDefault"))
                }
            }
        }
    }

    private var doubleShellSlider: some View {
        ZStack {
            Capsule(style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Ink.paperRaised.opacity(0.92))
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.10),
                    radius: 18,
                    x: 0,
                    y: 6
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            colorScheme == .dark ? Color.white.opacity(0.15) : Ink.rule,
                            lineWidth: 1
                        )
                )

            GeometryReader { geo in
                let width = max(innerHeight, geo.size.width)
                let pad = 4 * UIScale.factor
                let minCenter = pad + thumbDiameter * 0.5
                let maxCenter = max(minCenter, width - pad - thumbDiameter * 0.5)
                let span = max(0, maxCenter - minCenter)
                let count = model.stops.count
                let activeNorm: CGFloat? = {
                    if let idx = displayedIndex {
                        return ThinkingSliderModel.normalizedPosition(forIndex: idx, count: count)
                    }
                    return nil
                }()
                let thumbCenterX: CGFloat? = activeNorm.map { minCenter + span * $0 }
                let fillWidth: CGFloat = {
                    guard let center = thumbCenterX else { return 0 }
                    return min(width, max(innerHeight, center + thumbDiameter * 0.5 + pad))
                }()

                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(colorScheme == .dark ? Color.white.opacity(0.06) : Ink.mine.opacity(0.92))

                    if let activeNorm {
                        Capsule(style: .continuous)
                            .fill(overlayFillGradient(normalized: activeNorm, isOff: isOffDisplayed))
                            .frame(width: fillWidth, height: innerHeight)
                    }

                    ForEach(Array(model.stops.enumerated()), id: \.offset) { idx, _ in
                        let norm = ThinkingSliderModel.normalizedPosition(forIndex: idx, count: count)
                        let dotX = minCenter + span * norm
                        let isSelectedDot = displayedIndex == idx
                        let isUnderFill = activeNorm.map { norm <= $0 + 0.001 } ?? false
                        Circle()
                            .fill(overlayDotColor(isSelected: isSelectedDot, isUnderFill: isUnderFill))
                            .frame(width: 6.5 * UIScale.factor, height: 6.5 * UIScale.factor)
                            .position(x: dotX, y: innerHeight * 0.5)
                            .opacity(isSelectedDot ? 0 : 1)
                    }

                    if let center = thumbCenterX {
                        Circle()
                            .fill(Color.white)
                            .shadow(
                                color: Color.black.opacity(colorScheme == .dark ? 0.34 : 0.18),
                                radius: 5,
                                x: 0,
                                y: 1.5
                            )
                            .frame(width: thumbDiameter, height: thumbDiameter)
                            .overlay(
                                Circle().strokeBorder(
                                    colorScheme == .dark ? Color.clear : Ink.rule.opacity(0.35),
                                    lineWidth: 0.75
                                )
                            )
                            .position(x: center, y: innerHeight * 0.5)
                    }
                }
                .animation(detentAnimation, value: displayedIndex)
                .contentShape(Capsule(style: .continuous))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard count > 0 else { return }
                            let dx = abs(value.translation.width)
                            let dy = value.translation.height
                            if dragAxis == .undecided {
                                if dy > 14 && dy > dx * 1.35 {
                                    dragAxis = .verticalDismiss
                                    dragIndex = nil
                                    rubberBand = 0
                                    onPreview(nil)
                                    return
                                }
                                if dx > 6 && dx >= abs(dy) {
                                    dragAxis = .horizontal
                                } else if dy > 8 && dy > dx * 1.2 {
                                    // Hold off mutating slider position while a downward swipe is forming.
                                    return
                                }
                            }
                            guard dragAxis != .verticalDismiss else { return }
                            let rawX = value.location.x
                            let norm: CGFloat = span > 0 ? min(1, max(0, (rawX - minCenter) / span)) : 1
                            let snapped = ThinkingSliderModel.stopIndex(forNormalizedX: norm, count: count)
                            if displayedIndex != snapped {
                                Haptics.thinkingDetent()
                                onPreview(model.stops[snapped])
                            }
                            dragIndex = snapped
                            rubberBand = (reduceMotion || ClioTransition.shouldSimplifyMotion)
                                ? 0
                                : ThinkingSliderModel.rubberBandOffset(rawX: rawX, minX: minCenter, maxX: maxCenter)
                        }
                        .onEnded { value in
                            defer { dragAxis = .undecided; onPreview(nil) }
                            guard count > 0 else { return }
                            let dx = abs(value.translation.width)
                            let dy = value.translation.height
                            if dragAxis == .verticalDismiss || (dy > 32 && dy > dx * 1.35) {
                                dragIndex = nil
                                rubberBand = 0
                                if dy > 32 {
                                    Haptics.light()
                                    onDismiss()
                                }
                                return
                            }
                            let rawX = value.location.x
                            let norm: CGFloat = span > 0 ? min(1, max(0, (rawX - minCenter) / span)) : 1
                            let snapped = ThinkingSliderModel.stopIndex(forNormalizedX: norm, count: count)
                            let chosen = model.stops[snapped]
                            if displayedIndex != snapped {
                                Haptics.thinkingDetent()
                            }
                            pendingSelection = (chosen == model.savedSelection) ? nil : chosen
                            withAnimation(detentAnimation) {
                                dragIndex = nil
                                rubberBand = 0
                            }
                            if !model.isCurrent(chosen) { onSelect(chosen) }
                        }
                )
            }
            .frame(height: innerHeight)
            .padding(.horizontal, shellInset)
        }
        .frame(height: outerHeight)
        .offset(x: rubberBand)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L.t("chatHub.thinking"))
        .accessibilityValue(displayedTitle)
        .accessibilityAdjustableAction { direction in
            stepSelection(direction: direction)
        }
    }

    private var stopLabelsRow: some View {
        HStack(spacing: 0) {
            ForEach(Array(model.stops.enumerated()), id: \.offset) { idx, stop in
                let isCurrent = displayedIndex == idx
                let alignment: Alignment = {
                    if model.stops.count == 1 { return .center }
                    if idx == 0 { return .leading }
                    if idx == model.stops.count - 1 { return .trailing }
                    return .center
                }()
                Button {
                    guard !model.isCurrent(stop) else { return }
                    Haptics.thinkingDetent()
                    pendingSelection = (stop == model.savedSelection) ? nil : stop
                    onSelect(stop)
                } label: {
                    Text(stop.title)
                        .font(.system(size: Ink.Size.micro, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Ink.ink : Ink.inkSoft)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: alignment)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, shellInset + 8 * UIScale.factor)
    }

    private var unfulfilledBanner: some View {
        HStack(spacing: Ink.Space.s) {
            Text(L.format(model.blockedOff ? "thinking.blockedOffDetail" : "thinking.savedUnavailable", model.savedSelection.title))
                .font(.system(size: Ink.Size.micro))
                .foregroundStyle(Ink.warn)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                Haptics.light()
                onSelect(.inheritDefault)
            } label: {
                Text(L.t("thinking.resetDefault"))
                    .font(.system(size: Ink.Size.micro, weight: .semibold))
                    .foregroundStyle(Ink.accent)
                    .padding(.horizontal, Ink.Space.s)
                    .padding(.vertical, Ink.Space.xs)
                    .background(Ink.accentWash, in: Capsule(style: .continuous))
            }
            .buttonStyle(PressStyle(haptic: false))
        }
        .padding(.horizontal, Ink.Space.m)
        .padding(.vertical, Ink.Space.s)
        .background(
            colorScheme == .dark ? Color.white.opacity(0.08) : Ink.paperRaised.opacity(0.90),
            in: RoundedRectangle(cornerRadius: Ink.Radius.small, style: .continuous)
        )
    }

    private var probeRow: some View {
        VStack(spacing: Ink.Space.xs) {
            if canProbeDisable, let onProbeDisable {
                Button {
                    Haptics.tick(0.45)
                    onProbeDisable()
                } label: {
                    HStack(spacing: Ink.Space.xs) {
                        if isProbing {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(Ink.accent)
                        } else {
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: Ink.Size.micro, weight: .semibold))
                        }
                        Text(isProbing ? L.t("thinking.probingDisable") : L.t("thinking.probeDisable"))
                            .font(.system(size: Ink.Size.micro, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(Ink.accent)
                    .padding(.horizontal, Ink.Space.m)
                    .padding(.vertical, Ink.Space.xs + 2)
                    .background(Ink.accentWash, in: Capsule(style: .continuous))
                }
                .buttonStyle(PressStyle(haptic: false))
                .disabled(isProbing)
            }
            if let probeNote, !probeNote.isEmpty {
                Text(probeNote)
                    .font(.system(size: Ink.Size.micro))
                    .foregroundStyle(Ink.inkSoft)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func overlayFillGradient(normalized: CGFloat, isOff: Bool) -> LinearGradient {
        if isOff {
            return LinearGradient(
                colors: [Ink.inkFaint.opacity(0.32), Ink.inkFaint.opacity(0.45)],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        let startOpacity = 0.72 + 0.14 * Double(normalized)
        let endOpacity = 0.92 + 0.08 * Double(normalized)
        return LinearGradient(
            colors: [
                Ink.accent.opacity(startOpacity),
                Ink.accent.opacity(endOpacity),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private func overlayDotColor(isSelected: Bool, isUnderFill: Bool) -> Color {
        if isSelected { return .clear }
        if isUnderFill {
            return Color.white.opacity(0.45)
        }
        return colorScheme == .dark ? Color.white.opacity(0.42) : Ink.inkSoft.opacity(0.62)
    }

    private func stepSelection(direction: AccessibilityAdjustmentDirection) {
        guard !model.stops.isEmpty else { return }
        switch direction {
        case .increment:
            if let current = model.activeIndex {
                let next = min(model.stops.count - 1, current + 1)
                if next != current {
                    Haptics.thinkingDetent()
                    onSelect(model.stops[next])
                }
            } else {
                Haptics.thinkingDetent()
                onSelect(model.stops[0])
            }
        case .decrement:
            if let current = model.activeIndex {
                if current > 0 {
                    Haptics.thinkingDetent()
                    onSelect(model.stops[current - 1])
                } else {
                    Haptics.tick(0.45)
                    onSelect(.inheritDefault)
                }
            }
        @unknown default:
            break
        }
    }
}
