import AgentKit
import SwiftUI

/// Single source of truth for the tactile thinking-depth detent slider.
/// Excludes `.inheritDefault` from the physical dots on the track (resetting to default is handled by the `↺` button).
struct ThinkingSliderModel: Equatable, Sendable {
    let stops: [ThinkingSelection]
    let savedSelection: ThinkingSelection
    let activeIndex: Int?

    init(offeredSelections: [ThinkingSelection], savedSelection: ThinkingSelection) {
        let realStops = offeredSelections.filter { !$0.isDefault }
        self.stops = realStops
        self.savedSelection = savedSelection
        if savedSelection.isDefault {
            self.activeIndex = nil
        } else {
            self.activeIndex = realStops.firstIndex(of: savedSelection)
        }
    }

    var isDefault: Bool { savedSelection.isDefault }
    var isUnfulfilled: Bool { !savedSelection.isDefault && activeIndex == nil }
    var canResetToDefault: Bool { !savedSelection.isDefault }
    var hasAdjustableStops: Bool { !stops.isEmpty }

    var headerTitle: String {
        if let idx = activeIndex, idx < stops.count {
            return stops[idx].title
        }
        return savedSelection.title
    }

    var headerDetail: String {
        if let idx = activeIndex, idx < stops.count {
            return stops[idx].line
        }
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
            .buttonStyle(PressStyle(haptic: false, grow: 6))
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
                        .fill(colorScheme == .dark ? Ink.ink : Color.white)
                        .shadow(color: Color.black.opacity(0.16), radius: 4, x: 0, y: 1.5)
                        .frame(width: thumbDiameter, height: thumbDiameter)
                        .overlay(
                            Circle().strokeBorder(Ink.rule.opacity(0.5), lineWidth: 0.75)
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
                    Haptics.tick(0.55)
                    pendingSelection = (stop == model.savedSelection) ? nil : stop
                    onSelect(stop)
                } label: {
                    Text(stop.title)
                        .font(.system(size: Ink.Size.micro, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Ink.accent : Ink.inkFaint)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: alignment)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 6 * UIScale.factor)
    }

    private var unfulfilledNotice: some View {
        HStack(alignment: .center, spacing: Ink.Space.s) {
            Text("当前模型暂不支持「\(model.savedSelection.title)」，已保留原设定。")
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
            return colorScheme == .dark ? Ink.paper.opacity(0.55) : Color.white.opacity(0.65)
        }
        return Ink.inkFaint.opacity(0.45)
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
