import Observation
import SwiftUI
import UIKit

/// The only copy of the pet lives above the chat and its bottom sheets. The clear part of
/// this window passes touches through, and the window never takes keyboard focus.
@MainActor @Observable
final class PetPerch {
    static let hostMenuWillOpenNotification = Notification.Name("ClioPetPerchHostMenuWillOpen")
    static let hostMenuDidCloseNotification = Notification.Name("ClioPetPerchHostMenuDidClose")

    var mood: PetMood = .idle
    var workingCount: Int {
        if case .working(let count) = mood { return count }
        return 0
    }

    static func allowsPettingParticles(reduceMotion: Bool, reduceVisualEffects: Bool,
                                      lowPower: Bool, thermal: ProcessInfo.ThermalState) -> Bool {
        !reduceMotion && !reduceVisualEffects && !lowPower && thermal.rawValue < ProcessInfo.ThermalState.serious.rawValue
    }
    var face: String?
    var foot: CGFloat = 0 { didSet { updateReplyClearance() } }
    var chatOffset: CGFloat = 0
    var landing = 0
    var rising = false
    var suppressed = false
    /// Room on the right the pet keeps clear of: the jump buttons over the composer while they show.
    var keepOutRight: CGFloat = 0
    /// The newest reply’s buttons, measured in the same window coordinates as the dock.
    @ObservationIgnored var replyActions = CGRect.null { didSet { updateReplyClearance() } }
    @ObservationIgnored var replyStand: CGFloat = 0 { didSet { updateReplyClearance() } }
    /// Only while the page rests at its foot: scrolling up from there carried the reply's buttons through the pet's
    /// height for a moment, and the pet jumped aside and back on every scroll.
    @ObservationIgnored var avoidsReplies = true { didSet { updateReplyClearance() } }
    /// The composer's edge is on its way somewhere (a panel opening, the keyboard): the pet rides along and does not
    /// step aside meanwhile — doing both at once made it flick right on the way up.
    @ObservationIgnored var travelling = false { didSet { if travelling != oldValue { updateReplyClearance() } } }
    /// When the composer lives in the same UIKit host anchored to `UIKeyboardLayoutGuide`, follow the marker's
    /// presentation layer directly with zero secondary catch-up lag.
    @ObservationIgnored var directHostTracking = false
    private(set) var replyActionsRight: CGFloat?

    private func updateReplyClearance() {
        let visible = avoidsReplies && !travelling && replyStand > 0 && !replyActions.isNull && replyActions.minY < foot && replyActions.maxY > foot - replyStand
        let edge = visible ? replyActions.maxX : nil
        if replyActionsRight != edge { replyActionsRight = edge }
    }
    @ObservationIgnored var replyActionsOwner: String?
    @ObservationIgnored var layoutChanged: () -> Void = {}
    @ObservationIgnored var openSettings: () -> Void = {}
    @ObservationIgnored var bodyHit = CGRect.null
    @ObservationIgnored var bubbleHit = CGRect.null
}

struct PetPerchAnchor: UIViewRepresentable {
    let perch: PetPerch
    let mood: PetMood
    let face: String?
    let showingSheet: Bool
    let covered: Bool
    let quiet: Bool
    let enabled: Bool
    var openSettings: () -> Void

    func makeCoordinator() -> Tracker { Tracker(perch) }

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.changed = { [weak tracker = context.coordinator, weak marker] in
            guard let marker else { return }
            tracker?.attach(marker, layoutChanged: true)
        }
        return marker
    }

    func updateUIView(_ marker: Marker, context: Context) {
        let changed = context.coordinator.update(self)
        context.coordinator.attach(marker, layoutChanged: changed)
    }

    static func dismantleUIView(_ marker: Marker, coordinator: Tracker) {
        marker.changed = nil
        coordinator.detach()
    }

    final class Marker: UIView {
        var changed: (() -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            changed?()
        }
        override var frame: CGRect {
            didSet { if frame != oldValue { changed?() } }
        }
    }

    @MainActor
    final class Tracker: NSObject, UIGestureRecognizerDelegate {
        private let perch: PetPerch
        private weak var marker: Marker?
        private var window: Surface?
        private var link: SharedFrameLink?
        private lazy var sheetPan: UIPanGestureRecognizer = {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(sheetMoved(_:)))
            pan.delegate = self
            pan.cancelsTouchesInView = false
            pan.delaysTouchesBegan = false
            pan.delaysTouchesEnded = false
            return pan
        }()
        private var awakeUntil: CFTimeInterval = 0
        private var showingSheet = false
        private var covered = false
        private var quiet = false
        private var enabled = false
        private var hostMenuOpen = false
        private var previousTop: CGFloat?
        private var travelStart: CGFloat?
        private var lastMove: CFTimeInterval = 0
        private var catchUp: (from: CGFloat, to: CGFloat, start: CFTimeInterval)?
        private var keyboardDuration: CFTimeInterval = 0.24
        private var keyboardUntil: CFTimeInterval = 0
        private var wasMenuActive = false
        private weak var activeSheetHost: UIView?
        private var lastSheetHostY: CGFloat?
        private var sheetDragActive = false
        private var systemAlertWindowByClass: [ObjectIdentifier: Bool] = [:]

        init(_ perch: PetPerch) {
            self.perch = perch
            super.init()
            NotificationCenter.default.addObserver(self, selector: #selector(keyboard),
                                                   name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
            for event in [UIWindow.didBecomeKeyNotification, UIWindow.didResignKeyNotification, UIWindow.didBecomeHiddenNotification, UIWindow.didBecomeVisibleNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(windowChanged), name: event, object: nil)
            }
            NotificationCenter.default.addObserver(self, selector: #selector(hostMenuOpened),
                                                   name: PetPerch.hostMenuWillOpenNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(hostMenuClosed),
                                                   name: PetPerch.hostMenuDidCloseNotification, object: nil)
        }

        func update(_ anchor: PetPerchAnchor) -> Bool {
            let changed = anchor.showingSheet != showingSheet || anchor.covered != covered || anchor.quiet != quiet
                || anchor.enabled != enabled || anchor.mood != pending.0 || anchor.face != pending.1
            showingSheet = anchor.showingSheet
            covered = anchor.covered
            quiet = anchor.quiet
            enabled = anchor.enabled
            perch.openSettings = anchor.openSettings
            perch.layoutChanged = { [weak self] in self?.wake() }
            // UIViewRepresentable can update in the middle of a SwiftUI body pass.
            // Publish to the other hosting controller on the display clock instead.
            pending = (anchor.mood, anchor.face)
            return changed
        }

        private var pending: (PetMood, String?) = (.idle, nil)

        func attach(_ marker: Marker, layoutChanged: Bool) {
            self.marker = marker
            guard enabled, let source = marker.window, let scene = source.windowScene else {
                detach()
                return
            }
            if window?.windowScene !== scene {
                detach()
                let surface = Surface(windowScene: scene)
                surface.perch = perch
                surface.frame = source.frame
                surface.windowLevel = .normal + 1
                surface.backgroundColor = .clear
                let host = UIHostingController(rootView: PetStage(perch: perch).ignoresSafeArea())
                host.view.backgroundColor = .clear
                surface.rootViewController = host
                window = surface
            }
            if link == nil {
                link = SharedFrameDriver.shared.add(rate: .max, isActive: { [weak self] in
                    self?.marker?.window != nil && self?.window != nil
                }) { [weak self] tick in
                    self?.tick(tick)
                }
                wake()
            } else if layoutChanged {
                wake()
            }
        }

        func detach() {
            sheetPan.view?.removeGestureRecognizer(sheetPan)
            link?.invalidate()
            link = nil
            window?.isHidden = true
            window = nil
            hostMenuOpen = false
            previousTop = nil
            travelStart = nil
            catchUp = nil
            wasMenuActive = false
            activeSheetHost = nil
            lastSheetHostY = nil
            sheetDragActive = false
            awakeUntil = 0
        }

        private func wake() {
            awakeUntil = CACurrentMediaTime() + 0.8
            link?.isPaused = false
        }

        @objc private func keyboard(_ note: Notification) {
            keyboardDuration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.24)
            keyboardUntil = CACurrentMediaTime() + keyboardDuration + 0.15
            wake()
        }

        @objc private func windowChanged() { wake() }

        @objc private func hostMenuOpened(_ note: Notification) {
            if let menuWin = note.object as? UIWindow, let sourceWin = marker?.window, menuWin !== sourceWin {
                return
            }
            hostMenuOpen = true
            wake()
        }

        @objc private func hostMenuClosed(_ note: Notification) {
            if let menuWin = note.object as? UIWindow, let sourceWin = marker?.window, menuWin !== sourceWin {
                return
            }
            hostMenuOpen = false
            wake()
        }

        @objc private func sheetMoved(_ pan: UIPanGestureRecognizer) {
            guard let source = marker?.window,
                  let host = activeSheetHost,
                  host.window === source else { return }
            let currentY = origin(of: host, in: source).y
            let moved = lastSheetHostY.map { abs(currentY - $0) > 0.25 } ?? false
            switch pan.state {
            case .began:
                sheetDragActive = moved
                if moved { wake() }
            case .changed:
                if moved {
                    sheetDragActive = true
                    wake()
                }
            case .ended, .cancelled, .failed:
                if sheetDragActive || moved {
                    sheetDragActive = false
                    wake()
                }
            default:
                break
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            activeSheetHost != nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            activeSheetHost != nil
        }

        private func isSystemAlertWindow(_ other: UIWindow) -> Bool {
            let typeID = ObjectIdentifier(type(of: other))
            if let cached = systemAlertWindowByClass[typeID] { return cached }
            let name = NSStringFromClass(type(of: other))
            let isSystem = name.contains("Keyboard") || name.contains("TextEffects")
            systemAlertWindowByClass[typeID] = isSystem
            return isSystem
        }

        private func watchSheetDrag(in source: UIWindow, active: Bool) {
            guard active else {
                sheetPan.view?.removeGestureRecognizer(sheetPan)
                return
            }
            if sheetPan.view !== source { source.addGestureRecognizer(sheetPan) }
        }

        private func tick(_ tick: SharedFrameTick) {
            guard let marker, let source = marker.window, let window else {
                detach()
                return
            }
            let now = tick.timestamp
            if window.frame != source.frame { window.frame = source.frame }
            if perch.mood != pending.0 { perch.mood = pending.0 }
            if perch.face != pending.1 { perch.face = pending.1 }
            if window.overrideUserInterfaceStyle != source.traitCollection.userInterfaceStyle {
                window.overrideUserInterfaceStyle = source.traitCollection.userInterfaceStyle
            }

            let presented = presentation(above: source.rootViewController)
            let sheet = presented?.sheetPresentationController
            let host = (sheet?.presentedView).flatMap { $0.window === source ? $0 : nil }
            let isBottomSheet: Bool
            if let presented {
                isBottomSheet = presented.modalPresentationStyle != .fullScreen
                    && presented.modalPresentationStyle != .overFullScreen
                    && sheet?.detents.contains(where: { $0.identifier == .medium }) == true
            } else {
                isBottomSheet = showingSheet
            }
            let blocked = covered || hostMenuOpen || (presented != nil && !isBottomSheet)
            let watchSheet = host != nil && isBottomSheet && !blocked
            watchSheetDrag(in: source, active: watchSheet)
            if watchSheet, let host {
                activeSheetHost = host
                lastSheetHostY = origin(of: host, in: source).y
            } else {
                activeSheetHost = nil
                lastSheetHostY = nil
                sheetDragActive = false
            }
            if perch.suppressed != (quiet || blocked) { perch.suppressed = quiet || blocked }

            if blocked {
                window.isHidden = true
                previousTop = nil
                travelStart = nil
                catchUp = nil
                wasMenuActive = false
                if perch.rising { perch.rising = false }
                if perch.travelling { perch.travelling = false }
                awakeUntil = 0
                link?.isPaused = true
                return
            }

            let sceneWindows = source.windowScene?.windows ?? []
            // Only Clio's own covers (lock curtain, always-on) count; the system keyboard windows also sit above .alert.
            let alertCovering = sceneWindows.contains { other in
                guard other !== window, !other.isHidden, other.alpha > 0.01, other.windowLevel >= .alert else { return false }
                return !isSystemAlertWindow(other)
            }
            let menuOpen = window.hasContextMenu
            let menuActive = menuOpen || window.isKeyWindow
            if wasMenuActive, !menuActive, !source.isKeyWindow, !alertCovering {
                source.makeKey()
            }
            wasMenuActive = menuActive
            let keyBelowAlert = sceneWindows.first(where: \.isKeyWindow).map { $0.windowLevel < .alert } ?? false
            let sourceActive = (source.isKeyWindow || menuActive || keyBelowAlert) && !alertCovering

            let markerOrigin = origin(of: marker, in: source)
            let composer = markerOrigin.y
            let top = min(composer, isBottomSheet ? host.map { self.origin(of: $0, in: source).y } ?? composer : composer)
            if perch.chatOffset != markerOrigin.x { perch.chatOffset = markerOrigin.x }
            if sourceActive, composer > 0 {
                move(to: max(0, top), at: now, calm: UIAccessibility.isReduceMotionEnabled)
                if window.isHidden { window.isHidden = false }
            } else {
                window.isHidden = true
                previousTop = nil
                travelStart = nil
                catchUp = nil
                if perch.rising { perch.rising = false }
                if perch.travelling { perch.travelling = false }
                if alertCovering || (!sourceActive && presented != nil) {
                    awakeUntil = 0
                    link?.isPaused = true
                    return
                }
            }
            // A new drag, keyboard notification or layout change wakes the sampler from rest.
            if now > awakeUntil, catchUp == nil, travelStart == nil, !menuOpen {
                link?.isPaused = true
            }
        }

        private func presentation(above controller: UIViewController?) -> UIViewController? {
            guard let controller else { return nil }
            if let presented = controller.presentedViewController {
                return presentation(above: presented) ?? presented
            }
            for child in controller.children.reversed() {
                if let presented = presentation(above: child) { return presented }
            }
            return nil
        }

        private func origin(of view: UIView, in source: UIWindow) -> CGPoint {
            if let shown = view.layer.presentation(), let screen = source.layer.presentation() {
                return shown.convert(.zero, to: screen)
            }
            return view.convert(.zero, to: source)
        }

        private func move(to top: CGFloat, at now: CFTimeInterval, calm: Bool) {
            guard let prior = previousTop else {
                previousTop = top
                perch.foot = top
                return
            }
            let delta = abs(top - prior)
            if delta > 0.25 {
                if travelStart == nil {
                    travelStart = perch.foot
                    perch.travelling = true
                }
                if perch.directHostTracking {
                    // Same-host UIKit marker already carries native presentation-layer animation.
                    catchUp = nil
                } else if delta > 36, catchUp != nil || now - lastMove > 0.08 {
                    // Some SwiftUI changes supply a final layout in one step. Keep the pet
                    // continuous even there. Native, interactive movement is sampled directly.
                    catchUp = (perch.foot, top, now)
                } else if let catchUp {
                    self.catchUp = (catchUp.from, top, catchUp.start)
                }
                lastMove = now
            }
            previousTop = top
            let next: CGFloat
            if let catchUp {
                let duration = now < keyboardUntil ? max(0.12, keyboardDuration) : 0.24
                let t = min(1, max(0, (now - catchUp.start) / duration))
                next = catchUp.from + (catchUp.to - catchUp.from) * CGFloat(t * t * (3 - 2 * t))
                if t == 1 { self.catchUp = nil }
            } else {
                next = top
            }
            let rising = !calm && travelStart != nil && next < perch.foot - 0.25
            if perch.rising != rising, rising || travelStart == nil || next > perch.foot + 0.25 {
                perch.rising = rising
            }
            if perch.foot != next { perch.foot = next }
            if let travelStart, catchUp == nil, now - lastMove > 0.065 {
                perch.rising = false
                perch.travelling = false
                if !calm, !quiet, abs(next - travelStart) > 12 { perch.landing += 1 }
                self.travelStart = nil
            }
        }
    }

    private final class Surface: UIWindow {
        weak var perch: PetPerch?

        var hasContextMenu: Bool { menuView != nil }

        private var menuView: UIView? {
            guard let view = rootViewController?.presentedViewController?.viewIfLoaded,
                  view.window === self else { return nil }
            return view
        }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard let perch else { return nil }
            if !perch.suppressed, abs(perch.chatOffset) < 1, !perch.replyActions.contains(point),
               perch.bodyHit.contains(point) || perch.bubbleHit.contains(point) {
                return super.hitTest(point, with: event)
            }
            // UIKit can install ordinary wrapper views in this full-screen window. Only the
            // contents of a presented menu may take touches outside the pet and its bubble.
            guard let menuView, let hit = super.hitTest(point, with: event),
                  hit === menuView || hit.isDescendant(of: menuView) else { return nil }
            return hit
        }
    }
}

/// Keeps chat text out from behind the docked pet.
struct PetPerchSpace: View {
    let face: String?
    let viewport: CGSize
    @Environment(\.displayScale) private var displayScale
    @AppStorage("pet.pinnedY") private var pinnedY = -1.0
    @State private var now = Date()

    var body: some View {
        let library = PetLibrary.shared
        let hidden = library.hiddenUntil.map { $0 > now } ?? false
        Group {
            if library.visible, !hidden, pinnedY < 0, let pack = library.pack(for: face) {
                let unit = PetSize.unit(for: pack, factor: library.factor, displayScale: displayScale,
                                        maxWidth: viewport.width > 0 ? max(1, viewport.width - Ink.Space.page * 2) : .infinity,
                                        maxHeight: viewport.height > 0 ? viewport.height / 3 : .infinity)
                Color.clear.frame(height: CGFloat(pack.baseline) * unit)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .task(id: library.hiddenUntil) {
            now = Date()
            if let until = library.hiddenUntil, until > now {
                try? await Task.sleep(for: .seconds(until.timeIntervalSince(now)))
                if !Task.isCancelled { now = Date() }
            }
        }
    }
}

/// A short form sits on the composer. Keep its fields in one scroll view so focusing
/// the keyboard or changing the available height cannot replace the form mid-edit.
struct PetDockSlip<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var measured: CGFloat = Ink.Bar.height * 2
    let availableHeight: CGFloat
    var explicitMaxHeight: CGFloat? = nil
    @ViewBuilder let content: Content

    var body: some View {
        let cap: CGFloat = {
            if let explicitMaxHeight, explicitMaxHeight > 0 {
                return min(measured, explicitMaxHeight)
            }
            return min(measured, availableHeight > 0 ? availableHeight * 0.32 : measured)
        }()
        ScrollView {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    withAnimation(calm ? .easeInOut(duration: 0.22) : Ink.Motion.unfold) { measured = height }
                }
        }
        .frame(height: cap)
        .scrollBounceBehavior(.basedOnSize)
    }
}
