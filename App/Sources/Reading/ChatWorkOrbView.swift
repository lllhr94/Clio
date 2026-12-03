import SwiftUI
import UIKit

extension ChatWorkOrbMotion.Mode {
    var pigment: Color {
        switch self {
        case .approval: Ink.warn
        case .complete: Ink.ok
        case .stopped: Ink.inkSoft
        case .error: Ink.stop
        default: Ink.accent
        }
    }
}

struct ChatWorkOrbView: UIViewRepresentable {
    let mode: ChatWorkOrbMotion.Mode
    let tint: Color
    let visible: Bool
    let framesPerSecond: Int

    func makeUIView(context: Context) -> ChatWorkOrbSurface { ChatWorkOrbSurface() }

    func updateUIView(_ view: ChatWorkOrbSurface, context: Context) {
        let style: UIUserInterfaceStyle = context.environment.colorScheme == .dark ? .dark : .light
        let traits = UITraitCollection(userInterfaceStyle: style)
        let resolvedTint = UIColor(tint).resolvedColor(with: traits)
        view.configure(mode: mode, tint: resolvedTint,
                       dust: ChatWorkOrbSurface.dustColor(for: traits, tint: resolvedTint),
                       visible: visible, framesPerSecond: framesPerSecond)
    }

    static func dismantleUIView(_ view: ChatWorkOrbSurface, coordinator: Void) { view.stop() }
}

/// A native paint surface. The shared frame clock touches only this view, so a pulse cannot re-layout the transcript.
final class ChatWorkOrbSurface: UIView {
    private var motion = ChatWorkOrbMotion(mode: .waiting)
    private var visible = false
    private var framesPerSecond = 0
    private var link: SharedFrameLink?
    private var ink = SIMD3<Double>.zero
    private var targetInk = SIMD3<Double>.zero
    private var dust = SIMD3<Double>.zero
    private var colors: [CGColor] = []
    private var pendingTerminalReveal = false
    nonisolated(unsafe) private var budgetObserverID: UUID?
    private var managedConfig: (mode: ChatWorkOrbMotion.Mode, traits: UITraitCollection, reduced: Bool)?

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let id = budgetObserverID {
            Task { @MainActor in
                RuntimeBudgetGovernor.shared.removeBudgetObserver(id)
            }
        }
    }

    static func dustColor(for traits: UITraitCollection, tint: UIColor) -> UIColor {
        if traits.userInterfaceStyle == .dark {
            // Keep rear depth dust dark and receding on both ink-grey and OLED black,
            // including under the monochrome `mo` palette.
            return UIColor(Ink.orbDust).resolvedColor(with: traits)
        }
        // In light mode, gently soften dust under monochrome `mo` so front/back layers stay distinct.
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        if tint.getRed(&r, green: &g, blue: &b, alpha: nil) {
            let maxC = max(r, max(g, b)), minC = min(r, min(g, b))
            if maxC - minC < 0.08 {
                return UIColor(Ink.orbDustMono).resolvedColor(with: traits)
            }
        }
        return UIColor(Ink.orbDust).resolvedColor(with: traits)
    }

    func configure(mode: ChatWorkOrbMotion.Mode, tint: UIColor, dust: UIColor, visible: Bool, framesPerSecond: Int) {
        let nextInk = Self.rgb(tint), nextDust = Self.rgb(dust)
        let first = colors.isEmpty
        let changedMode = motion.mode != mode
        let changedPalette = targetInk != nextInk || self.dust != nextDust
        let becameVisible = !self.visible && visible
        let changedPlayback = self.visible != visible || self.framesPerSecond != framesPerSecond
        guard first || changedMode || changedPalette || changedPlayback else { return }

        self.visible = visible
        self.framesPerSecond = framesPerSecond
        targetInk = nextInk
        self.dust = nextDust
        if changedMode {
            motion.change(to: mode)
            pendingTerminalReveal = mode.isTerminal && !visible && framesPerSecond > 0
        } else if first && mode.isTerminal && !visible && framesPerSecond > 0 {
            pendingTerminalReveal = true
        }
        if becameVisible && pendingTerminalReveal && framesPerSecond > 0 && mode.isTerminal {
            pendingTerminalReveal = false
            motion.replayReveal()
        } else if first || !visible || framesPerSecond == 0 {
            motion.settle()
        }
        if first || !visible || framesPerSecond == 0 || (!changedMode && changedPalette) {
            ink = targetInk
        }
        if first || changedPalette || changedPlayback { makePalette() }
        setNeedsDisplay()
        updateLink()
    }

    @MainActor
    func configure(
        mode: ChatWorkOrbMotion.Mode,
        traitCollection: UITraitCollection,
        visible: Bool,
        reduced: Bool
    ) {
        managedConfig = (mode, traitCollection, reduced)
        if visible, budgetObserverID == nil {
            budgetObserverID = RuntimeBudgetGovernor.shared.observeBudget { [weak self] _ in
                self?.reapplyManagedBudget()
            }
        } else if !visible, let id = budgetObserverID {
            RuntimeBudgetGovernor.shared.removeBudgetObserver(id)
            budgetObserverID = nil
        }
        let tier = RuntimeBudgetGovernor.shared.snapshot.tier
        let staticOrb = reduced || UIAccessibility.isReduceMotionEnabled || Theme.shared.reduceVisualEffects || tier == .critical
        let fps = staticOrb ? 0 : (tier == .conserve ? 18 : 30)
        let resolvedTint = UIColor(mode.pigment).resolvedColor(with: traitCollection)
        configure(
            mode: mode,
            tint: resolvedTint,
            dust: Self.dustColor(for: traitCollection, tint: resolvedTint),
            visible: visible,
            framesPerSecond: fps
        )
    }

    @MainActor
    private func reapplyManagedBudget() {
        guard let config = managedConfig, visible else { return }
        let tier = RuntimeBudgetGovernor.shared.snapshot.tier
        let staticOrb = config.reduced || UIAccessibility.isReduceMotionEnabled || Theme.shared.reduceVisualEffects || tier == .critical
        let fps = staticOrb ? 0 : (tier == .conserve ? 18 : 30)
        let resolvedTint = UIColor(config.mode.pigment).resolvedColor(with: config.traits)
        configure(
            mode: config.mode,
            tint: resolvedTint,
            dust: Self.dustColor(for: config.traits, tint: resolvedTint),
            visible: visible,
            framesPerSecond: fps
        )
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateLink()
    }

    func stop() {
        link?.invalidate()
        link = nil
        if let id = budgetObserverID {
            RuntimeBudgetGovernor.shared.removeBudgetObserver(id)
            budgetObserverID = nil
        }
    }

    private func updateLink() {
        guard window != nil, visible, framesPerSecond > 0, motion.needsFrame else { stop(); return }
        let rate = SharedFrameRate.fps(framesPerSecond)
        guard link?.requestedRate != rate else { return }
        stop()
        link = SharedFrameDriver.shared.add(rate: rate) { [weak self] tick in
            self?.advance(tick.dt)
        }
    }

    private func advance(_ seconds: Double) {
        motion.advance(by: seconds)
        if ink != targetInk {
            let delta = targetInk - ink
            if !motion.needsFrame || abs(delta.x) + abs(delta.y) + abs(delta.z) < 0.003 {
                ink = targetInk
            } else {
                ink += delta * (1 - exp(-min(0.06, seconds) * 7.4))
            }
            makePalette()
        }
        setNeedsDisplay()
        if !motion.needsFrame { stop() }
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), let foreground = colors.last else { return }
        let size = min(bounds.width, bounds.height)
        guard size > 0 else { return }
        context.translateBy(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2)
        context.scaleBy(x: size, y: size)
        context.setLineCap(.round)
        context.setStrokeColor(foreground)

        let points = motion.particles.map(ChatWorkOrbMotion.Projection.init)
        drawScan(in: context)
        drawLinks(points, in: context, size: Double(size), foreground: foreground)
        for index in points.indices.sorted(by: { points[$0].depth < points[$1].depth }) {
            let point = points[index]
            // At chat size, foreground nodes stay legible and the rear half reads as dust.
            let prominence = Self.smooth((point.light * 0.76 + point.depth * 0.24 - 0.34) / 0.64)
            let dustWeight = index.isMultiple(of: 3) ? 0.91 : 0.61
            let weight = dustWeight + (1.28 - dustWeight) * prominence
            let radius = point.radius * (1 + 0.22 * point.light)
            let opticalRadius = max(radius * (0.91 + 0.12 * prominence), 0.55 * prominence / Double(size))
            let halo = Self.smooth((point.light - 0.58) / 0.39) * point.opacity
            dot(point.point, radius: opticalRadius * 1.53, alpha: halo * 0.045, color: foreground, in: context)
            let hue = Self.smooth((point.light - 0.26) / 0.63)
            let alpha = point.opacity * (0.66 + 0.46 * point.light) * weight
            dot(point.point, radius: opticalRadius, alpha: alpha, color: colors[Int((hue * 16).rounded())], in: context)
        }
    }

    private func drawScan(in context: CGContext) {
        guard motion.scanOpacity >= 0.07 else { return }
        context.setLineWidth(0.011)
        var previous = motion.scanPoint(0)
        for index in 1...26 {
            let point = motion.scanPoint(index)
            let depth = (previous.depth + point.depth) / 2
            context.setAlpha(CGFloat(motion.scanOpacity * (0.05 + 0.29 * depth * depth)))
            context.beginPath()
            context.move(to: previous.point)
            context.addLine(to: point.point)
            context.strokePath()
            previous = point
        }
    }

    private func drawLinks(_ points: [ChatWorkOrbMotion.Projection], in context: CGContext, size: Double, foreground: CGColor) {
        context.setLineWidth(CGFloat(max(0.009, 0.44 / size)))
        for link in motion.links where link.opacity >= 0.02 {
            let a = points[link.from], b = points[link.to]
            let opacity = link.opacity * (0.22 + 0.35 * (a.depth + b.depth) / 2)
            let bend: CGFloat = (link.from + link.to).isMultiple(of: 2) ? -0.14 : 0.14
            let center = CGPoint(x: (a.point.x + b.point.x) / 2 - (b.point.y - a.point.y) * bend,
                                 y: (a.point.y + b.point.y) / 2 + (b.point.x - a.point.x) * bend)
            context.setAlpha(CGFloat(opacity * 0.78))
            context.beginPath()
            context.move(to: a.point)
            context.addQuadCurve(to: b.point, control: center)
            context.strokePath()
            if link.pulses {
                let offset = motion.time * 0.64 + Double(link.from) * 0.19 + Double(link.to) * 0.037
                let u = CGFloat(offset.truncatingRemainder(dividingBy: 1)), v = 1 - u
                let control = 2 * u * v
                let x = v * v * a.point.x + control * center.x + u * u * b.point.x
                let y = v * v * a.point.y + control * center.y + u * u * b.point.y
                let position = CGPoint(x: x, y: y)
                dot(position, radius: max(0.019, 0.58 / size), alpha: opacity * sin(.pi * Double(u)) * 1.7,
                    color: foreground, in: context)
            }
        }
    }

    private func dot(_ point: CGPoint, radius: Double, alpha: Double, color: CGColor, in context: CGContext) {
        guard alpha >= 0.02 else { return }
        let r = CGFloat(radius)
        context.setAlpha(CGFloat(min(1, alpha)))
        context.setFillColor(color)
        context.fillEllipse(in: CGRect(x: point.x - r, y: point.y - r, width: r * 2, height: r * 2))
    }

    private func makePalette() {
        colors = (0...16).map { index in
            let color = dust + (ink - dust) * (Double(index) / 16)
            return CGColor(red: CGFloat(color.x), green: CGFloat(color.y), blue: CGFloat(color.z), alpha: 1)
        }
    }

    private static func rgb(_ color: UIColor) -> SIMD3<Double> {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        _ = color.getRed(&red, green: &green, blue: &blue, alpha: nil)
        return SIMD3(Double(red), Double(green), Double(blue))
    }

    private static func smooth(_ value: Double) -> Double {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }
}
