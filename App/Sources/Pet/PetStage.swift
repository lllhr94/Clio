import Craft
import SwiftUI

/// What the conversation on screen is doing, as far as the pet is concerned.
enum PetMood: Equatable {
    case idle, thinking, writing, waiting, sweeping
    /// Working, with this many conversations running at once.
    case working(Int)

    var state: String {
        switch self {
        case .idle: "idle"
        case .thinking: "thinking"
        case .writing, .working: "working"
        case .waiting: "notification"
        case .sweeping: "sweeping"
        }
    }
}

/// Pure, testable physics for dragging and releasing the desk pet along the composer edge:
/// rubber-band resistance beyond bounds, short velocity projection on release, critically damped
/// horizontal settle, gravity drop back onto the composer edge, and exact touchdown detection.
enum PetDragPhysics {
    struct State: Equatable, Sendable {
        var x: CGFloat
        var vx: CGFloat
        var targetX: CGFloat
        var liftY: CGFloat
        var liftVelocity: CGFloat
        var hasLanded: Bool
    }

    struct StepOutcome: Equatable, Sendable {
        var state: State
        var didTouchdown: Bool
        var isFinished: Bool
    }

    nonisolated static let baseLift: CGFloat = 6
    nonisolated static let maxLift: CGFloat = 28
    nonisolated static let projectionTau: CGFloat = 0.085
    nonisolated static let maxReleaseSpeedX: CGFloat = 1800
    nonisolated static let horizontalOmega: CGFloat = 18.0
    nonisolated static let dropGravity: CGFloat = 1800.0

    /// Apple iOS-style rubber-band resistance beyond `[minValue, maxValue]`.
    nonisolated static func rubberBanded(
        _ value: CGFloat,
        min minValue: CGFloat,
        max maxValue: CGFloat,
        dimension: CGFloat = 44,
        constant: CGFloat = 0.55
    ) -> CGFloat {
        let low = Swift.min(minValue, maxValue)
        let high = Swift.max(minValue, maxValue)
        if value < low {
            let overshoot = low - value
            let damped = (overshoot * dimension * constant) / (dimension + constant * overshoot)
            return low - damped
        }
        if value > high {
            let overshoot = value - high
            let damped = (overshoot * dimension * constant) / (dimension + constant * overshoot)
            return high + damped
        }
        return value
    }

    /// Smoothly resists upward pull while held so the pet never hits a hard wall or exceeds `maxLift`.
    nonisolated static func liftHeight(
        forTranslationY dy: CGFloat,
        baseLift: CGFloat = Self.baseLift,
        maxLift: CGFloat = Self.maxLift
    ) -> CGFloat {
        let floorLift = Swift.min(Swift.max(0, baseLift), maxLift)
        let upward = Swift.max(0, -dy)
        let headroom = Swift.max(0, maxLift - floorLift)
        guard upward > 0, headroom > 0 else { return floorLift }
        let damped = (upward * headroom * 0.55) / (headroom + 0.55 * upward)
        return floorLift + damped
    }

    /// Projects a short, playful landing X from release velocity and clamps it inside resting bounds.
    nonisolated static func projectTargetX(
        currentX: CGFloat,
        velocityX: CGFloat,
        minX: CGFloat,
        maxX: CGFloat
    ) -> CGFloat {
        let low = Swift.min(minX, maxX)
        let high = Swift.max(minX, maxX)
        let clampedVx = Swift.min(Swift.max(velocityX, -maxReleaseSpeedX), maxReleaseSpeedX)
        let projected = currentX + clampedVx * projectionTau
        return Swift.min(Swift.max(projected, low), high)
    }

    /// Builds the initial settle state at finger release, damping outward velocity if released past an edge.
    nonisolated static func makeReleaseState(
        currentX: CGFloat,
        velocityX: CGFloat,
        currentLift: CGFloat,
        velocityY: CGFloat,
        minX: CGFloat,
        maxX: CGFloat
    ) -> State {
        let low = Swift.min(minX, maxX)
        let high = Swift.max(minX, maxX)
        var vx = Swift.min(Swift.max(velocityX, -maxReleaseSpeedX), maxReleaseSpeedX)
        if (currentX < low && vx < 0) || (currentX > high && vx > 0) {
            vx *= 0.25
        }
        let targetX = projectTargetX(currentX: currentX, velocityX: vx, minX: low, maxX: high)
        let liftY = Swift.min(Swift.max(0, currentLift), maxLift)
        // SwiftUI DragGesture velocityY is positive downward; liftVelocity is positive upward.
        let upwardVelocity = Swift.min(Swift.max(-velocityY * 0.22, -400), 120)
        return State(
            x: currentX,
            vx: vx,
            targetX: targetX,
            liftY: liftY,
            liftVelocity: liftY > 0 ? upwardVelocity : 0,
            hasLanded: liftY <= 0
        )
    }

    /// Advances the release glide and drop with fixed sub-stepping so 30Hz–120Hz frame rates stay unconditionally stable.
    nonisolated static func step(_ initial: State, dt rawDt: CFTimeInterval) -> StepOutcome {
        let clampedDt = Swift.min(Swift.max(rawDt, 0), 0.05)
        guard clampedDt > 0 else {
            let done = initial.hasLanded && abs(initial.x - initial.targetX) < 0.35 && abs(initial.vx) < 4
            return StepOutcome(state: initial, didTouchdown: false, isFinished: done)
        }

        let maxSubstep: CFTimeInterval = 1.0 / 240.0
        let substeps = Swift.max(1, Int(ceil(clampedDt / maxSubstep)))
        let h = CGFloat(clampedDt / Double(substeps))
        let k = horizontalOmega * horizontalOmega
        let c = 2.0 * horizontalOmega // critically damped: never overshoots into keep-out zones

        var state = initial
        var didTouchdown = false

        for _ in 0..<substeps {
            let displacement = state.x - state.targetX
            let ax = -k * displacement - c * state.vx
            state.vx += ax * h
            state.x += state.vx * h

            if !state.hasLanded {
                state.liftVelocity -= dropGravity * h
                state.liftY += state.liftVelocity * h
                if state.liftY > maxLift {
                    state.liftY = maxLift
                    if state.liftVelocity > 0 { state.liftVelocity = 0 }
                }
                if state.liftY <= 0 {
                    state.liftY = 0
                    state.liftVelocity = 0
                    state.hasLanded = true
                    didTouchdown = true
                }
            }
        }

        let horizontalDone = abs(state.x - state.targetX) < 0.35 && abs(state.vx) < 4
        if horizontalDone {
            state.x = state.targetX
            state.vx = 0
        }
        let isFinished = state.hasLanded && horizontalDone
        return StepOutcome(state: state, didTouchdown: didTouchdown, isFinished: isFinished)
    }
}

/// Idle-zero frame driver for `PetStage` release settling, riding Clio's shared ProMotion clock.
@MainActor
@Observable
private final class PetPhysicsRunner {
    private(set) var isSettling = false
    @ObservationIgnored private var state: PetDragPhysics.State?
    @ObservationIgnored private var link: SharedFrameLink?
    @ObservationIgnored private var onFrame: ((PetDragPhysics.State) -> Void)?
    @ObservationIgnored private var onTouchdown: (() -> Void)?
    @ObservationIgnored private var onComplete: ((CGFloat) -> Void)?

    func start(
        initial: PetDragPhysics.State,
        onFrame: @escaping (PetDragPhysics.State) -> Void,
        onTouchdown: @escaping () -> Void,
        onComplete: @escaping (CGFloat) -> Void
    ) {
        self.state = initial
        self.onFrame = onFrame
        self.onTouchdown = onTouchdown
        self.onComplete = onComplete
        self.isSettling = true

        if let link {
            link.isPaused = false
        } else {
            link = SharedFrameDriver.shared.add(rate: .max, isActive: { [weak self] in
                self?.isSettling == true
            }) { [weak self] tick in
                self?.advance(dt: tick.dt)
            }
        }
    }

    func stop() {
        isSettling = false
        state = nil
        onFrame = nil
        onTouchdown = nil
        onComplete = nil
        link?.isPaused = true
    }

    func invalidate() {
        stop()
        link?.invalidate()
        link = nil
    }

    private func advance(dt: CFTimeInterval) {
        guard isSettling, let current = state else {
            stop()
            return
        }
        let outcome = PetDragPhysics.step(current, dt: dt)
        state = outcome.state
        let frameCallback = onFrame
        let touchdownCallback = onTouchdown
        let completeCallback = onComplete
        frameCallback?(outcome.state)
        if outcome.didTouchdown {
            touchdownCallback?()
        }
        if outcome.isFinished {
            let finalX = outcome.state.targetX
            stop()
            completeCallback?(finalX)
        }
    }
}

/// The pet, standing on the top edge of the composer (or the bar above it): it acts out what is happening,
/// naps when nothing does, wanders a little, answers a poke, and speaks up in a bubble when another conversation
/// finishes or waits for you. Only its body takes touches; everything around it passes through.
struct PetStage: View {
    let perch: PetPerch

    @State private var library = PetLibrary.shared
    @State private var news = PetNews.shared
    @ObservedObject private var subtasks = TeamModel.shared.subtasks
    @AppStorage("pet.x") private var restX = 0.22
    @AppStorage("pet.lift") private var legacyLift = 0.0
    /// Left over from when the pet could be pinned anywhere up the screen. It now always stands on the composer
    /// (主人定的，像 DSH Go): an old pin is cleared on first show.
    @AppStorage("pet.pinnedY") private var pinnedY = -1.0
    /// How far it may be held up while dragged, before it drops back on the composer.
    private static let liftLimit: CGFloat = PetDragPhysics.maxLift
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase

    @State private var physics = PetPhysicsRunner()
    @State private var liveX: CGFloat?
    @State private var liveLift: CGFloat = 0
    @State private var dragOrigin: CGFloat?
    @State private var dragStartLift: CGFloat = PetDragPhysics.baseLift
    @GestureState private var dragGestureActive = false
    private var dragging: Bool { dragOrigin != nil }
    private var interacting: Bool { dragging || physics.isSettling }
    @State private var wander: CGFloat = 0
    @State private var facingRight = false
    /// A one-off: a reaction, a moment of joy, a stumble. Plays over the state until `until`.
    @State private var oneOff: (anim: String, until: Date)?
    @State private var landingAnim: String?
    @State private var landingCount = 0
    @State private var handledLanding = 0
    @State private var since = Date()
    @State private var lastTouch = Date()
    @State private var sleeping = false
    @State private var nextIdle = Date().addingTimeInterval(.random(in: 45...150))
    @State private var taps: [Date] = []
    @State private var pettingBurst: UUID?
    @State private var burstExpanded = false
    @State private var resourceRevision = false

    private var mood: PetMood {
        let sideCount = SubConversationActivity.shared.running.count
            + subtasks.threads.filter { $0.status.isActive }.count
        guard sideCount > 0 else { return perch.mood }
        switch perch.mood {
        case .waiting, .sweeping: return perch.mood
        case .idle: return .working(sideCount)
        case .working(let count): return .working(count + sideCount)
        case .thinking, .writing: return .working(1 + sideCount)
        }
    }
    private var allowsParticles: Bool {
        _ = resourceRevision
        let power = ProcessInfo.processInfo
        return PetPerch.allowsPettingParticles(reduceMotion: calm, reduceVisualEffects: Theme.shared.reduceVisualEffects,
                                              lowPower: power.isLowPowerModeEnabled, thermal: power.thermalState)
    }

    private var asleep: Bool { sleeping && mood == .idle && oneOff == nil && !interacting }

    private var pack: PetPack? { library.pack(for: perch.face) }

    private var clockTaskID: String {
        "\(perch.suppressed)|\(scenePhase == .active)|\(library.shown)"
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            if library.shown, !perch.suppressed, let pack, width > 0, height > 0 {
                let unit = PetSize.unit(for: pack, factor: library.factor, displayScale: displayScale,
                                        maxWidth: max(1, width - Ink.Space.page * 2), maxHeight: height / 3)
                let figureWidth = CGFloat(pack.canvasW) * unit
                let stand = CGFloat(pack.baseline) * unit
                let margin = min(width / 2, figureWidth / 2 + Ink.Space.page)
                // It never stands under the jump buttons while they show (they would be hidden and untappable).
                let right = max(margin, width - margin - perch.keepOutRight)
                let foot = foot(in: height, stand: stand)
                let left = perch.replyActionsRight.map {
                    min(right, max(margin, $0 - perch.chatOffset + figureWidth / 2 + Ink.Space.xs))
                } ?? margin
                let resting = min(max(margin + (width - margin * 2) * restX + wander, left), right)
                let x = liveX ?? resting
                ZStack(alignment: .topLeading) {
                    pet(pack, unit: unit, width: figureWidth, stand: stand)
                        .simultaneousGesture(dragGesture(width: width, margin: margin, left: left, right: right, x: x))
                        .position(x: aligned(x + perch.chatOffset, offset: figureWidth / 2), y: aligned(foot, offset: stand) - stand / 2)
                        // Stepping aside for a reply's buttons (and back) walks, never jumps.
                        .animation(interacting ? nil : Ink.Motion.settle, value: perch.replyActionsRight)
                        .transition(.opacity)
                    if let bubble = news.bubble {
                        PetBubble(bubble: bubble)
                            .frame(maxWidth: max(1, width - Ink.Space.page * 2))
                            .fixedSize()
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { perch.bubbleHit = $0 }
                            .onDisappear { perch.bubbleHit = .null }
                            .position(x: min(max(x, min(120, width / 2)), max(width - 120, width / 2)) + perch.chatOffset,
                                      y: foot - stand - 26)
                            .transition(.opacity)
                    }
                }
                .frame(width: width, height: height)
                .onChange(of: stand, initial: true) { _, height in perch.replyStand = height }
                .onDisappear {
                    perch.replyStand = 0
                    stopPhysics(invalidateLink: true)
                }
                .onAppear {
                    if pinnedY >= 0 { pinnedY = -1 }
                    if legacyLift > 0 { legacyLift = 0 }
                }
            }
        }
        .task(id: clockTaskID) {
            guard !perch.suppressed, scenePhase == .active, library.shown else {
                stopPhysics(invalidateLink: false)
                if oneOff != nil { oneOff = nil }
                if wander != 0 || wanderTarget != 0 {
                    wander = 0
                    wanderTarget = 0
                }
                return
            }
            tick()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                tick()
            }
        }
        .onChange(of: news.react?.at) { _, _ in
            guard let kind = news.react?.kind else { return }
            touch()
            switch kind {
            case .done: play(state: "attention", seconds: 3)
            case .failed: play(state: "error", seconds: 3)
            case .approval, .answer: break
            }
        }
        .onChange(of: mood) { _, _ in touch() }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            resourceRevision.toggle()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            resourceRevision.toggle()
        }
        .onChange(of: allowsParticles) { _, allowed in
            if !allowed { pettingBurst = nil }
        }
        .onChange(of: calm) { _, isCalm in
            if isCalm { stopPhysics(invalidateLink: false) }
        }
        .onChange(of: dragGestureActive) { _, active in
            // If iOS cancels the drag gesture without firing `.onEnded`, settle the pet back cleanly.
            if !active, dragOrigin != nil {
                stopPhysics(invalidateLink: false)
            }
        }
    }

    /// Always the composer's top edge; while dragged or dropping, held cleanly above it within `liftLimit`.
    private func foot(in height: CGFloat, stand: CGFloat) -> CGFloat {
        if dragging || liveLift > 0 {
            let lifted = dragging ? max(liveLift, PetDragPhysics.baseLift) : liveLift
            return min(max(perch.foot - min(lifted, Self.liftLimit), stand), height)
        }
        return perch.foot
    }

    private func aligned(_ point: CGFloat, offset: CGFloat) -> CGFloat {
        ((point - offset) * displayScale).rounded() / displayScale + offset
    }

    // MARK: What is drawn

    private func pet(_ pack: PetPack, unit: CGFloat, width: CGFloat, stand: CGFloat) -> some View {
        let anim = currentAnim(pack)
        return SpritePet(pack: pack, anim: anim, since: since, unit: unit, mirrored: mirrored(pack))
            .keyframeAnimator(initialValue: CGFloat(1), trigger: landingCount) { pet, height in
                pet.scaleEffect(x: 2 - height, y: height, anchor: .bottom)
            } keyframes: { _ in
                KeyframeTrack(\.self) {
                    LinearKeyframe(0.92, duration: 0.045)
                    CubicKeyframe(1.035, duration: 0.09)
                    CubicKeyframe(1, duration: 0.1)
                }
            }
            .frame(width: width, height: stand, alignment: .bottom)
            .overlay(alignment: .topTrailing) {
                if case .working(let count) = mood, count > 1 {
                    Text(count.formatted())
                        .font(Ink.mono(Ink.Size.micro))
                        .foregroundStyle(Ink.ink)
                        .padding(.horizontal, Ink.Space.xs)
                        .padding(.vertical, Ink.Space.xs)
                        .background(Ink.paperRaised, in: .capsule)
                        .overlay(Capsule().strokeBorder(Ink.rule, lineWidth: 0.5))
                        .allowsHitTesting(false)
                        .accessibilityLabel(L.format("petActivity.workingCount", count.formatted()))
                }
            }
            .overlay(alignment: .top) { particles }
            .contentShape(Rectangle())
            .gesture(tapGesture(width: width))
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.32, maximumDistance: 8).onEnded { _ in petting() })
            .contextMenu { menu }
            .accessibilityLabel(L.t("nav.pet"))
            .accessibilityAction(named: L.t("petActivity.petting")) { petting() }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { perch.bodyHit = $0 }
            .onDisappear { perch.bodyHit = .null }
            .onChange(of: anim) { since = Date() }
            .task(id: perch.landing) {
                guard perch.landing != handledLanding else { return }
                handledLanding = perch.landing
                guard !calm, pinnedY < 0, !interacting else { return }
                landingCount += 1
                landingAnim = pack.motionAnimation(["land", "landing", "jump-land", "jump_land", "jump"])
                    ?? pack.anim(for: "idle")
                since = Date()
                try? await Task.sleep(for: .milliseconds(pack.animations[landingAnim ?? ""]?.total ?? 230))
                if !Task.isCancelled { landingAnim = nil }
            }
    }

    private var particles: some View {
        ZStack {
            if let pettingBurst, allowsParticles {
                ForEach(0..<4) { index in
                    Circle()
                        .fill(index.isMultiple(of: 2) ? Ink.seal : Ink.paperRaised)
                        .frame(width: Ink.Space.xs, height: Ink.Space.xs)
                        .offset(x: burstExpanded ? CGFloat(index * 10 - 15) : 0,
                                y: burstExpanded ? CGFloat(-12 - (index % 2) * 8) : 0)
                        .opacity(burstExpanded ? 0 : 0.85)
                }
                .task(id: pettingBurst) {
                    await Task.yield()
                    guard !Task.isCancelled, allowsParticles else { return }
                    withAnimation(.easeOut(duration: 0.4)) { burstExpanded = true } // lint:ui-ok
                    try? await Task.sleep(for: .milliseconds(420))
                    if !Task.isCancelled { self.pettingBurst = nil }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func petting() {
        guard !interacting else { return }
        touch()
        Haptics.petWake()
        react("tickle", fallback: "tapRight")
        if allowsParticles {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                burstExpanded = false
                pettingBurst = UUID()
            }
        }
    }

    private func currentAnim(_ pack: PetPack) -> String {
        if dragging, let drag = pack.reaction("drag") { return drag }
        if !calm, pinnedY < 0 {
            if perch.rising, let jump = pack.motionAnimation(["jump", "jump-up", "jump_up"]) { return jump }
            if let landingAnim, pack.animations[landingAnim] != nil { return landingAnim }
        }
        if let one = oneOff, pack.animations[one.anim] != nil { return one.anim }
        if asleep { return pack.anim(for: "sleeping") ?? "" }
        if wander != 0, mood == .idle, let roam = pack.roamAnim, abs(wanderTarget - wander) > 1 { return roam }
        var busy = 1
        if case .working(let count) = mood { busy = count }
        return pack.anim(for: mood.state, busy: busy) ?? ""
    }

    private func mirrored(_ pack: PetPack) -> Bool {
        switch pack.faces {
        case "front": false
        case "right": !facingRight
        default: facingRight
        }
    }

    @State private var wanderTarget: CGFloat = 0

    // MARK: Touch

    private func tapGesture(width: CGFloat) -> some Gesture {
        SpatialTapGesture().onEnded { value in
            let wasAsleep = asleep
            touch()
            if wasAsleep {
                play(state: "waking", seconds: Double(pack?.wakeMs ?? 1200) / 1000)
                return
            }
            // A bubble about another conversation: the pet takes you there.
            if let bubble = news.bubble {
                PetBubble.open(bubble)
                return
            }
            let now = Date()
            taps = taps.filter { now.timeIntervalSince($0) < 1.1 } + [now]
            Haptics.tick(0.5)
            if taps.count >= 6 {
                taps = []
                react("annoyed", fallback: "tickle")
            } else if taps.count >= 3 {
                react("tickle", fallback: nil)
            } else {
                let left = value.location.x < width / 2
                react(left ? "tapLeft" : "tapRight", fallback: nil)
            }
        }
    }

    /// A drag moves it left or right along the composer with rubber-band edge resistance.
    /// Pulling up gently lifts it while held; releasing glides with momentum, snaps back from edges,
    /// and drops back onto the composer with touchdown squash and haptics.
    private func dragGesture(width: CGFloat, margin: CGFloat, left: CGFloat, right: CGFloat, x: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .updating($dragGestureActive) { _, active, _ in
                active = true
            }
            .onChanged { value in
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) {
                    if dragOrigin == nil {
                        physics.stop()
                        dragStartLift = max(PetDragPhysics.baseLift, liveLift)
                        dragOrigin = x
                        touch()
                        Haptics.tick(0.4)
                    }
                    let rawX = (dragOrigin ?? x) + value.translation.width
                    liveX = PetDragPhysics.rubberBanded(rawX, min: margin, max: right)
                    liveLift = PetDragPhysics.liftHeight(
                        forTranslationY: value.translation.height,
                        baseLift: dragStartLift,
                        maxLift: Self.liftLimit
                    )
                }
            }
            .onEnded { value in
                let span = max(width - margin * 2, 1)
                let rawX = (dragOrigin ?? x) + value.translation.width
                let currentX = PetDragPhysics.rubberBanded(rawX, min: margin, max: right)
                let currentLift = PetDragPhysics.liftHeight(
                    forTranslationY: value.translation.height,
                    baseLift: dragStartLift,
                    maxLift: Self.liftLimit
                )
                if calm {
                    let landed = min(max(currentX, left), right)
                    var still = Transaction()
                    still.disablesAnimations = true
                    withTransaction(still) {
                        restX = min(max((landed - margin) / span, 0), 1)
                        wander = 0
                        wanderTarget = 0
                        dragOrigin = nil
                        liveX = nil
                        liveLift = 0
                    }
                    Haptics.tick(0.6)
                    return
                }

                let releaseState = PetDragPhysics.makeReleaseState(
                    currentX: currentX,
                    velocityX: value.velocity.width,
                    currentLift: currentLift,
                    velocityY: value.velocity.height,
                    minX: left,
                    maxX: right
                )
                if abs(releaseState.vx) > 80 {
                    facingRight = releaseState.vx > 0
                }
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) {
                    restX = min(max((releaseState.targetX - margin) / span, 0), 1)
                    wander = 0
                    wanderTarget = 0
                    dragOrigin = nil
                    liveX = releaseState.x
                    liveLift = releaseState.liftY
                }
                startSettle(initial: releaseState)
            }
    }

    private func startSettle(initial: PetDragPhysics.State) {
        physics.start(
            initial: initial,
            onFrame: { state in
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) {
                    liveX = state.x
                    liveLift = state.liftY
                }
            },
            onTouchdown: {
                landingCount += 1
                Haptics.tick(0.6)
            },
            onComplete: { _ in
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) {
                    liveX = nil
                    liveLift = 0
                }
            }
        )
    }

    private func stopPhysics(invalidateLink: Bool) {
        if invalidateLink {
            physics.invalidate()
        } else {
            physics.stop()
        }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            dragOrigin = nil
            liveX = nil
            liveLift = 0
        }
    }

    @ViewBuilder
    private var menu: some View {
        if library.packs.count > 1 {
            Button(L.t("pet.change"), systemImage: "arrow.triangle.2.circlepath") { library.next() }
        }
        Button(L.t("pet.hideHour"), systemImage: "eye.slash") {
            withAnimation(Ink.Motion.settle) { library.hideForAnHour() }
        }
        Button(L.t("pet.settings"), systemImage: "gearshape") { perch.openSettings() }
    }

    // MARK: Moving

    private func touch() {
        lastTouch = Date()
        if sleeping { sleeping = false }
    }

    private func react(_ name: String, fallback: String?) {
        guard let pack = pack,
              let anim = pack.reaction(name) ?? fallback.flatMap({ pack.reaction($0) }) else { return }
        let ms = pack.animations[anim]?.total ?? 1200
        oneOff = (anim, Date().addingTimeInterval(Double(ms) / 1000))
        since = Date()
    }

    private func play(state: String, seconds: Double) {
        guard let pack = pack, let anim = pack.anim(for: state) else { return }
        let hold = Double(pack.minDisplay[state] ?? Int(seconds * 1000)) / 1000
        oneOff = (anim, Date().addingTimeInterval(hold))
        since = Date()
    }

    /// Once a second: one-offs run out, naps begin, and now and then a little wander or an idle flourish.
    private func tick() {
        let now = Date()
        let after = Double(pack?.sleepAfter ?? 60_000) / 1000
        let shouldSleep = now.timeIntervalSince(lastTouch) > after
        if sleeping != shouldSleep { sleeping = shouldSleep }
        if let one = oneOff, one.until < now { oneOff = nil }
        guard !calm, library.shown, pinnedY < 0, mood == .idle, !interacting, oneOff == nil, !asleep, news.bubble == nil, now > nextIdle else { return }
        let pack = self.pack
        let every: (mean: Int, min: Int, max: Int) = pack?.idleEvery ?? (mean: 120_000, min: 45_000, max: 300_000)
        nextIdle = now.addingTimeInterval(Double(Int.random(in: every.min...Swift.max(every.min, every.max))) / 1000 * 0.6)
        if Bool.random() || pack?.idlePool.isEmpty != false {
            // Wander a little way along the edge, turning to face where it goes.
            let step = CGFloat.random(in: 24...56) * (Bool.random() ? 1 : -1)
            facingRight = step > 0
            wanderTarget = step
            withAnimation(.easeInOut(duration: 1.6)) { wander = step } // lint:ui-ok
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.7) { wanderTarget = wander }
        } else if let pack, let pick = pack.idlePool.randomElement() {
            oneOff = (pick.anim, now.addingTimeInterval(Double(pick.ms) / 1000))
            since = now
        }
    }
}

/// One line about another conversation. Tap it to go there; swipe it up to put it away.
struct PetBubble: View {
    let bubble: PetNews.Bubble

    static func open(_ bubble: PetNews.Bubble) {
        PetNews.shared.dismiss()
        NotificationCenter.default.post(name: .clioOpenChat, object: bubble.chat)
    }

    var body: some View {
        Text(bubble.text)
            .font(.system(size: Ink.Size.small, weight: .medium))
            .foregroundStyle(bubble.kind == .failed ? Ink.stop : Ink.ink)
            .lineLimit(1)
            .padding(.horizontal, Ink.Space.m)
            .padding(.vertical, Ink.Space.s)
            .background {
                Capsule()
                    .fill(Ink.paperRaised)
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
            }
            .overlay(Capsule().strokeBorder(Ink.rule, lineWidth: 0.5))
            .contentShape(.capsule)
            .onTapGesture {
                Self.open(bubble)
            }
            .gesture(DragGesture(minimumDistance: 10).onEnded { value in
                if value.translation.height < -10 { PetNews.shared.dismiss() }
            })
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("打开那段\(L.t("chat.conversation"))")
    }
}
