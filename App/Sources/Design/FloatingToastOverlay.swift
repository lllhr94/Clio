import Observation
import SwiftUI
import UIKit

/// Pure spatial-consistency and rubber-band rules for bottom-entering toasts:
/// downward drags track 1:1 and dismiss; upward drags resist progressively and never dismiss.
enum ToastSwipePolicy {
    nonisolated static func visualOffset(forTranslationY dy: CGFloat) -> CGFloat {
        if dy >= 0 { return dy }
        let overshoot = -dy
        let dimension: CGFloat = 48
        let constant: CGFloat = 0.55
        return -((overshoot * dimension * constant) / (dimension + constant * overshoot))
    }

    nonisolated static func shouldDismiss(
        translationY dy: CGFloat,
        predictedEndTranslationY predicted: CGFloat
    ) -> Bool {
        dy > 18 || (dy > 4 && predicted > 40)
    }
}

/// Pure timer pause/resume policy so active interaction or brief app switches never eat an undo window,
/// while long background/lock intervals automatically clear stale toasts.
enum ToastTimerPolicy {
    nonisolated static let maxBackgroundStaleness: TimeInterval = 15.0
    nonisolated static let resumeGraceDuration: TimeInterval = 1.2
    nonisolated static let progressSafetyTimeout: TimeInterval = 60.0

    nonisolated static func remainingAfterBackground(
        remainingBeforePause: TimeInterval,
        backgroundElapsed: TimeInterval,
        isLoading: Bool
    ) -> TimeInterval {
        let elapsed = max(0, backgroundElapsed)
        if isLoading {
            return max(0, remainingBeforePause - elapsed)
        }
        if elapsed >= maxBackgroundStaleness {
            return 0
        }
        return max(resumeGraceDuration, remainingBeforePause)
    }
}

/// A single transient toast pill item displayed by `ToastCenter`.
struct ToastItem: Identifiable, Equatable {
    let id: UUID
    let dedupeKey: String?
    let message: String
    let symbol: String?
    let tintColor: Color
    let isLoading: Bool
    let actionTitle: String?
    let action: (() -> Void)?

    init(
        id: UUID = UUID(),
        dedupeKey: String? = nil,
        message: String,
        symbol: String? = nil,
        tintColor: Color = Ink.ink,
        isLoading: Bool = false,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.id = id
        self.dedupeKey = dedupeKey
        self.message = message
        self.symbol = symbol
        self.tintColor = tintColor
        self.isLoading = isLoading
        self.actionTitle = actionTitle
        self.action = action
    }

    static func == (lhs: ToastItem, rhs: ToastItem) -> Bool {
        lhs.id == rhs.id
            && lhs.dedupeKey == rhs.dedupeKey
            && lhs.message == rhs.message
            && lhs.symbol == rhs.symbol
            && lhs.isLoading == rhs.isLoading
            && lhs.actionTitle == rhs.actionTitle
    }
}

/// App-wide manager for floating bottom toast pills that never steal keyboard focus or block background taps.
@MainActor @Observable
final class ToastCenter {
    static let shared = ToastCenter()

    private struct TimerState {
        var remaining: TimeInterval
        var startedAt: Date?
        var isLoading: Bool
        var pausedByInteraction: Bool = false
        var backgroundedAt: Date?
    }

    private(set) var items: [ToastItem] = []
    /// Bottom clearance set by active floating docks (non-scene legacy fallback).
    var bottomClearance: CGFloat = 0
    /// Scene-scoped chat host clearances keyed by scene identifier so chat hosts never compete
    /// with global keyboard notifications or get zeroed by another disappearing chat page.
    private(set) var sceneChatClearance: [String: CGFloat] = [:]

    @ObservationIgnored private var chatGeometryOwners: [UUID: (sceneID: String, clearance: CGFloat)] = [:]
    @ObservationIgnored private var dismissTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var timerStates: [UUID: TimerState] = [:]
    @ObservationIgnored private var isAppInactive = false
    @ObservationIgnored private var lifecycleTokens: [NSObjectProtocol] = []
    @ObservationIgnored fileprivate var hitFrames: [UUID: CGRect] = [:]

    private init() {
        let nc = NotificationCenter.default
        let resign = nc.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppWillResignActive()
            }
        }
        let active = nc.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppDidBecomeActive()
            }
        }
        lifecycleTokens = [resign, active]
    }

    /// Registers or updates the effective bottom clearance owned by a live chat page in `sceneID`.
    func updateChatGeometry(ownerID: UUID, sceneID: String, clearance: CGFloat) {
        let clamped = max(0, clearance)
        let prev = chatGeometryOwners[ownerID]
        if let prev, prev.sceneID == sceneID, abs(prev.clearance - clamped) <= 0.5 {
            return
        }
        let oldScene = prev?.sceneID
        chatGeometryOwners[ownerID] = (sceneID: sceneID, clearance: clamped)
        recomputeSceneClearance(for: sceneID)
        if let oldScene, oldScene != sceneID {
            recomputeSceneClearance(for: oldScene)
        }
    }

    /// Removes only `ownerID`'s geometry lease without disturbing any other active chat page.
    func unregisterChatGeometry(ownerID: UUID) {
        guard let removed = chatGeometryOwners.removeValue(forKey: ownerID) else { return }
        recomputeSceneClearance(for: removed.sceneID)
    }

    func hasChatGeometryOwner(forSceneID sceneID: String?) -> Bool {
        guard let sceneID, !sceneID.isEmpty else { return false }
        return sceneChatClearance[sceneID] != nil
    }

    func resolvedBottomClearance(forSceneID sceneID: String?, fallbackKeyboardClearance: CGFloat) -> CGFloat {
        if let sceneID, !sceneID.isEmpty, let owned = sceneChatClearance[sceneID] {
            return max(Ink.Space.l, owned)
        }
        return max(Ink.Space.l, max(bottomClearance, fallbackKeyboardClearance))
    }

    private func recomputeSceneClearance(for sceneID: String) {
        let ownersInScene = chatGeometryOwners.values.filter { $0.sceneID == sceneID }
        if ownersInScene.isEmpty {
            if sceneChatClearance.removeValue(forKey: sceneID) != nil {
                // Keep legacy mirror consistent when no chat owner remains.
                if chatGeometryOwners.isEmpty {
                    bottomClearance = 0
                }
            }
        } else {
            let maxClearance = ownersInScene.map(\.clearance).max() ?? 0
            if abs((sceneChatClearance[sceneID] ?? -1) - maxClearance) > 0.5 {
                sceneChatClearance[sceneID] = maxClearance
            }
        }
    }

    func show(
        _ message: String,
        symbol: String? = nil,
        tint: Color = Ink.ink,
        actionTitle: String? = nil,
        dedupeKey: String? = nil,
        duration: TimeInterval = 2.6,
        action: (() -> Void)? = nil
    ) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, AppLock.isCurrentlyUnlocked else { return }

        if let dedupeKey,
           let idx = items.lastIndex(where: { $0.dedupeKey == dedupeKey }) {
            let existing = items[idx]
            withAnimation(toastAnimation) {
                items[idx] = ToastItem(
                    id: existing.id,
                    dedupeKey: dedupeKey,
                    message: trimmed,
                    symbol: symbol,
                    tintColor: tint,
                    isLoading: false,
                    actionTitle: actionTitle,
                    action: action
                )
            }
            UIAccessibility.post(notification: .announcement, argument: trimmed)
            scheduleDismiss(for: existing.id, duration: duration, isLoading: false)
            return
        }

        // Only coalesce identical non-action informational toasts; never clobber an active undo action.
        if dedupeKey == nil,
           action == nil,
           let last = items.last,
           last.dedupeKey == nil,
           last.action == nil,
           !last.isLoading,
           last.message == trimmed {
            items[items.count - 1] = ToastItem(
                id: last.id,
                dedupeKey: nil,
                message: trimmed,
                symbol: symbol,
                tintColor: tint,
                isLoading: false,
                actionTitle: actionTitle,
                action: nil
            )
            scheduleDismiss(for: last.id, duration: duration, isLoading: false)
            return
        }

        let item = ToastItem(
            id: UUID(),
            dedupeKey: dedupeKey,
            message: trimmed,
            symbol: symbol,
            tintColor: tint,
            isLoading: false,
            actionTitle: actionTitle,
            action: action
        )

        withAnimation(toastAnimation) {
            if items.count >= 3 {
                let oldest = items.removeFirst()
                dismissTasks[oldest.id]?.cancel()
                dismissTasks.removeValue(forKey: oldest.id)
                timerStates.removeValue(forKey: oldest.id)
                hitFrames.removeValue(forKey: oldest.id)
            }
            items.append(item)
        }

        UIAccessibility.post(notification: .announcement, argument: trimmed)
        scheduleDismiss(for: item.id, duration: duration, isLoading: false)
    }

    /// Displays (or updates) an in-place progress pill that later morphs into completion via `resolveProgress`.
    /// Always carries a bounded safety timeout so canceled/failed callers never leave a stuck pill.
    func showProgress(
        _ message: String,
        dedupeKey: String,
        tint: Color = Ink.accent,
        maxDuration: TimeInterval = ToastTimerPolicy.progressSafetyTimeout
    ) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !dedupeKey.isEmpty, AppLock.isCurrentlyUnlocked else { return }

        if let idx = items.lastIndex(where: { $0.dedupeKey == dedupeKey }) {
            let existing = items[idx]
            withAnimation(toastAnimation) {
                items[idx] = ToastItem(
                    id: existing.id,
                    dedupeKey: dedupeKey,
                    message: trimmed,
                    symbol: nil,
                    tintColor: tint,
                    isLoading: true
                )
            }
            scheduleDismiss(for: existing.id, duration: maxDuration, isLoading: true)
            return
        }

        let item = ToastItem(
            id: UUID(),
            dedupeKey: dedupeKey,
            message: trimmed,
            symbol: nil,
            tintColor: tint,
            isLoading: true
        )
        withAnimation(toastAnimation) {
            if items.count >= 3 {
                let oldest = items.removeFirst()
                dismissTasks[oldest.id]?.cancel()
                dismissTasks.removeValue(forKey: oldest.id)
                timerStates.removeValue(forKey: oldest.id)
                hitFrames.removeValue(forKey: oldest.id)
            }
            items.append(item)
        }
        UIAccessibility.post(notification: .announcement, argument: trimmed)
        scheduleDismiss(for: item.id, duration: maxDuration, isLoading: true)
    }

    /// Morphs an active progress pill in place (preserving its `id`) into a final success/error toast.
    func resolveProgress(
        dedupeKey: String,
        message: String,
        symbol: String? = "checkmark.circle.fill",
        tint: Color = Ink.ok,
        actionTitle: String? = nil,
        duration: TimeInterval = 2.6,
        action: (() -> Void)? = nil
    ) {
        show(
            message,
            symbol: symbol,
            tint: tint,
            actionTitle: actionTitle,
            dedupeKey: dedupeKey,
            duration: duration,
            action: action
        )
    }

    func dismiss(_ id: UUID) {
        dismissTasks[id]?.cancel()
        dismissTasks.removeValue(forKey: id)
        timerStates.removeValue(forKey: id)
        hitFrames.removeValue(forKey: id)
        guard items.contains(where: { $0.id == id }) else { return }
        withAnimation(dismissAnimation) {
            items.removeAll { $0.id == id }
        }
    }

    func dismiss(dedupeKey: String) {
        let matchingIDs = items.filter { $0.dedupeKey == dedupeKey }.map(\.id)
        for id in matchingIDs {
            dismiss(id)
        }
    }

    /// Invokes a toast pill's action and dismisses it unless the action morphed the same pill in place.
    func triggerAction(for id: UUID) {
        guard let before = items.first(where: { $0.id == id }) else { return }
        before.action?()
        if let after = items.first(where: { $0.id == id }), after == before {
            dismiss(id)
        }
    }

    func setInteractionPaused(_ paused: Bool, for id: UUID, now: Date = Date()) {
        guard var state = timerStates[id] else { return }
        guard state.pausedByInteraction != paused else { return }
        if paused {
            if let startedAt = state.startedAt {
                state.remaining = max(0, state.remaining - now.timeIntervalSince(startedAt))
                state.startedAt = nil
            }
            state.pausedByInteraction = true
            timerStates[id] = state
            dismissTasks[id]?.cancel()
            dismissTasks.removeValue(forKey: id)
        } else {
            state.pausedByInteraction = false
            if !state.isLoading {
                state.remaining = max(ToastTimerPolicy.resumeGraceDuration, state.remaining)
            }
            timerStates[id] = state
            if !isAppInactive {
                armTimer(for: id, now: now)
            }
        }
    }

    func handleAppWillResignActive(now: Date = Date()) {
        guard !isAppInactive else { return }
        isAppInactive = true
        for id in Array(timerStates.keys) {
            guard var state = timerStates[id] else { continue }
            if let startedAt = state.startedAt {
                state.remaining = max(0, state.remaining - now.timeIntervalSince(startedAt))
                state.startedAt = nil
            }
            state.backgroundedAt = now
            timerStates[id] = state
            dismissTasks[id]?.cancel()
            dismissTasks.removeValue(forKey: id)
        }
    }

    func handleAppDidBecomeActive(now: Date = Date()) {
        guard isAppInactive else { return }
        isAppInactive = false
        var expired: [UUID] = []
        for id in Array(timerStates.keys) {
            guard var state = timerStates[id] else { continue }
            let elapsed = state.backgroundedAt.map { now.timeIntervalSince($0) } ?? 0
            state.backgroundedAt = nil
            let nextRemaining = ToastTimerPolicy.remainingAfterBackground(
                remainingBeforePause: state.remaining,
                backgroundElapsed: elapsed,
                isLoading: state.isLoading
            )
            if nextRemaining <= 0 {
                expired.append(id)
            } else {
                state.remaining = nextRemaining
                timerStates[id] = state
                if !state.pausedByInteraction {
                    armTimer(for: id, now: now)
                }
            }
        }
        for id in expired {
            dismiss(id)
        }
    }

    fileprivate func containsHitPoint(_ point: CGPoint) -> Bool {
        for item in items {
            if let rect = hitFrames[item.id], !rect.isNull, rect.contains(point) {
                return true
            }
        }
        return false
    }

    private func scheduleDismiss(for id: UUID, duration: TimeInterval, isLoading: Bool, now: Date = Date()) {
        let clamped = max(0.4, duration)
        let wasPaused = timerStates[id]?.pausedByInteraction ?? false
        timerStates[id] = TimerState(
            remaining: clamped,
            startedAt: nil,
            isLoading: isLoading,
            pausedByInteraction: wasPaused,
            backgroundedAt: isAppInactive ? now : nil
        )
        dismissTasks[id]?.cancel()
        dismissTasks.removeValue(forKey: id)
        if !wasPaused && !isAppInactive {
            armTimer(for: id, now: now)
        }
    }

    private func armTimer(for id: UUID, now: Date = Date()) {
        guard var state = timerStates[id], !state.pausedByInteraction, !isAppInactive else { return }
        let delay = max(0.1, state.remaining)
        state.startedAt = now
        timerStates[id] = state
        dismissTasks[id]?.cancel()
        dismissTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.dismiss(id)
        }
    }

    private var toastAnimation: Animation {
        if Ink.Motion.prefersReduced(UIAccessibility.isReduceMotionEnabled) {
            return .easeOut(duration: 0.16)
        }
        return Ink.Motion.settle
    }

    private var dismissAnimation: Animation {
        if Ink.Motion.prefersReduced(UIAccessibility.isReduceMotionEnabled) {
            return .easeOut(duration: 0.12)
        }
        return Ink.Motion.dismiss
    }
}

/// Hosts floating toasts in a dedicated pass-through `UIWindow` above sheets and the pet perch.
struct FloatingToastHost: ViewModifier {
    func body(content: Content) -> some View {
        content.background {
            FloatingToastAnchorObserver()
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    func floatingToastHost() -> some View {
        modifier(FloatingToastHost())
    }
}

private struct FloatingToastAnchorObserver: View {
    var body: some View {
        FloatingToastAnchor(
            hasItems: !ToastCenter.shared.items.isEmpty,
            scheme: Theme.shared.scheme
        )
    }
}

@MainActor @Observable
private final class ToastWindowState {
    var keyboardClearance: CGFloat = 0
    var activeSceneID: String?
}

private struct FloatingToastAnchor: UIViewRepresentable {
    let hasItems: Bool
    let scheme: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.backgroundColor = .clear
        marker.isUserInteractionEnabled = false
        marker.changed = { [weak coordinator = context.coordinator, weak marker] in
            guard let marker else { return }
            coordinator?.sync(marker: marker)
        }
        return marker
    }

    func updateUIView(_ marker: Marker, context: Context) {
        context.coordinator.sync(marker: marker)
    }

    static func dismantleUIView(_ marker: Marker, coordinator: Coordinator) {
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
            didSet {
                if frame != oldValue { changed?() }
            }
        }
    }

    @MainActor
    final class Coordinator {
        private let token = UUID()
        private var attached = false

        func sync(marker: Marker) {
            guard let source = marker.window, source.windowScene != nil else {
                detach()
                return
            }
            attached = true
            FloatingToastWindowController.shared.attach(source: source, token: token)
        }

        func detach() {
            guard attached else { return }
            attached = false
            FloatingToastWindowController.shared.detach(token: token)
        }
    }
}

/// Classifies transient UIKit overlay windows that should NOT hide Clio's floating toast.
enum FloatingToastWindowFilter {
    nonisolated static func isExemptOverlayWindowClassName(_ name: String) -> Bool {
        if name.contains("Alert") { return false }
        let exemptSubstrings = [
            "Keyboard",
            "TextEffects",
            "ContextMenu",
            "EditMenu",
            "Popover",
            "TextSelection",
            "TextLoupe",
            "CalloutBar",
        ]
        return exemptSubstrings.contains { name.contains($0) }
    }
}

@MainActor
private final class FloatingToastWindowController: NSObject {
    static let shared = FloatingToastWindowController()

    private var window: FloatingToastWindow?
    private weak var sourceWindow: UIWindow?
    private var tokens: Set<UUID> = []
    private let state = ToastWindowState()
    private var hideTask: Task<Void, Never>?
    private var systemAlertWindowByClass: [ObjectIdentifier: Bool] = [:]

    private override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(keyboardWillChange(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
        for event in [
            UIWindow.didBecomeVisibleNotification,
            UIWindow.didBecomeHiddenNotification,
            UIWindow.didBecomeKeyNotification,
        ] {
            center.addObserver(self, selector: #selector(windowDidChange), name: event, object: nil)
        }
    }

    func attach(source: UIWindow, token: UUID) {
        tokens.insert(token)
        sourceWindow = source
        guard let scene = source.windowScene else { return }
        state.activeSceneID = scene.session.persistentIdentifier
        if window?.windowScene !== scene {
            tearDownWindow()
            let toastWindow = FloatingToastWindow(windowScene: scene)
            toastWindow.toastCenter = ToastCenter.shared
            toastWindow.frame = source.frame
            toastWindow.windowLevel = .normal + 12
            toastWindow.backgroundColor = .clear
            let host = UIHostingController(rootView: FloatingToastStage(center: ToastCenter.shared, state: state))
            host.view.backgroundColor = .clear
            toastWindow.rootViewController = host
            toastWindow.isHidden = true
            window = toastWindow
        }
        sync()
    }

    func detach(token: UUID) {
        tokens.remove(token)
        if tokens.isEmpty {
            tearDownWindow()
            sourceWindow = nil
        }
    }

    private var alertPollTask: Task<Void, Never>?

    private func tearDownWindow() {
        hideTask?.cancel()
        hideTask = nil
        alertPollTask?.cancel()
        alertPollTask = nil
        window?.isHidden = true
        window = nil
    }

    @objc private func windowDidChange() {
        sync()
    }

    @objc private func keyboardWillChange(_ note: Notification) {
        guard let source = sourceWindow,
              let scene = source.windowScene,
              let endFrame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let sceneID = scene.session.persistentIdentifier
        // Only serve non-chat paths when no chat host owns geometry for this scene.
        if ToastCenter.shared.hasChatGeometryOwner(forSceneID: sceneID) {
            if state.keyboardClearance != 0 {
                state.keyboardClearance = 0
            }
            return
        }
        let converted = ChatKeyboardGeometrySolver.convertKeyboardScreenRect(endFrame, in: source)
        guard converted.belongsToScreen, let localEnd = converted.frameInHost else { return }
        let overlap = max(0, source.bounds.maxY - source.safeAreaInsets.bottom - localEnd.minY)
        let resolved: CGFloat = overlap > 10 ? overlap + Ink.Space.m : 0
        guard abs(state.keyboardClearance - resolved) > 0.5 else { return }
        ClioTransition.syncWithKeyboardNotification(note, swiftUIUpdates: {
            state.keyboardClearance = resolved
        })
    }

    private func isSystemAlertWindow(_ other: UIWindow) -> Bool {
        let typeID = ObjectIdentifier(type(of: other))
        if let cached = systemAlertWindowByClass[typeID] { return cached }
        let name = NSStringFromClass(type(of: other))
        let isSystem = FloatingToastWindowFilter.isExemptOverlayWindowClassName(name)
        systemAlertWindowByClass[typeID] = isSystem
        return isSystem
    }

    private func hasBlockingAlertController(in root: UIViewController?) -> Bool {
        var current = root
        while let vc = current {
            if vc is UIAlertController, !vc.isBeingDismissed {
                return true
            }
            if let nav = vc as? UINavigationController,
               let visible = nav.visibleViewController,
               visible is UIAlertController,
               !visible.isBeingDismissed {
                return true
            }
            current = vc.presentedViewController
        }
        return false
    }

    private func ensureAlertPollRunning(_ active: Bool) {
        if active {
            guard alertPollTask == nil else { return }
            alertPollTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled, let self else { return }
                    if ToastCenter.shared.items.isEmpty && (self.window?.isHidden ?? true) {
                        self.alertPollTask = nil
                        return
                    }
                    self.sync()
                }
            }
        } else {
            alertPollTask?.cancel()
            alertPollTask = nil
        }
    }

    private func sync() {
        guard let window, let source = sourceWindow, let scene = source.windowScene else { return }
        if window.frame != source.frame {
            window.frame = source.frame
        }
        if window.overrideUserInterfaceStyle != source.overrideUserInterfaceStyle {
            window.overrideUserInterfaceStyle = source.overrideUserInterfaceStyle
        }

        let alertCovering = !AppLock.isCurrentlyUnlocked
            || hasBlockingAlertController(in: source.rootViewController)
            || scene.windows.contains { other in
                guard other !== window, !other.isHidden, other.alpha > 0.01, other.windowLevel >= .alert else {
                    return false
                }
                return !isSystemAlertWindow(other)
            }

        let hasItems = !ToastCenter.shared.items.isEmpty
        if alertCovering {
            hideTask?.cancel()
            hideTask = nil
            if !window.isHidden { window.isHidden = true }
            ensureAlertPollRunning(hasItems)
        } else if hasItems {
            hideTask?.cancel()
            hideTask = nil
            if window.isHidden { window.isHidden = false }
            ensureAlertPollRunning(true)
        } else if !window.isHidden, hideTask == nil {
            ensureAlertPollRunning(false)
            hideTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(0.38))
                guard !Task.isCancelled, let self else { return }
                self.hideTask = nil
                if ToastCenter.shared.items.isEmpty {
                    self.window?.isHidden = true
                }
            }
        } else if window.isHidden {
            ensureAlertPollRunning(false)
        }
    }
}

private final class FloatingToastWindow: UIWindow {
    weak var toastCenter: ToastCenter?

    override var canBecomeKey: Bool { false }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let toastCenter, !isHidden, toastCenter.containsHitPoint(point) else { return nil }
        return super.hitTest(point, with: event)
    }
}

private struct FloatingToastStage: View {
    let center: ToastCenter
    let state: ToastWindowState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let calm = Ink.Motion.prefersReduced(reduceMotion)
        let clearance = center.resolvedBottomClearance(
            forSceneID: state.activeSceneID,
            fallbackKeyboardClearance: state.keyboardClearance
        )
        let total = center.items.count
        GeometryReader { proxy in
            let maxPadding = max(Ink.Space.l, proxy.size.height - Ink.Space.huge * 2)
            VStack(spacing: Ink.Space.s) {
                Spacer(minLength: 0)
                ForEach(Array(center.items.enumerated()), id: \.element.id) { index, item in
                    let depth = max(0, total - 1 - index)
                    let depthScale = calm ? 1.0 : max(0.92, 1.0 - CGFloat(depth) * 0.04)
                    let contentOpacity = max(0.68, 1.0 - Double(depth) * 0.16)
                    FloatingToastPill(item: item, center: center, contentOpacity: contentOpacity)
                        .scaleEffect(depthScale)
                        .transition(pillTransition(calm: calm))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.horizontal, Ink.Space.page)
            .padding(.bottom, min(maxPadding, clearance))
        }
    }

    private func pillTransition(calm: Bool) -> AnyTransition {
        if calm { return .opacity }
        return .move(edge: .bottom).combined(with: .opacity)
    }
}

private struct FloatingToastPill: View {
    let item: ToastItem
    let center: ToastCenter
    let contentOpacity: Double

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset: CGFloat = 0
    @State private var isDragging = false

    private var strokeOpacity: Double {
        contrast == .increased ? 1 : 0.7
    }

    private var strokeWidth: CGFloat {
        contrast == .increased ? 1 : 0.5
    }

    private var hasAction: Bool {
        if let actionTitle = item.actionTitle {
            return !actionTitle.isEmpty
        }
        return false
    }

    private var trailingPadding: CGFloat {
        hasAction ? Ink.Space.m : Ink.Space.l
    }

    var body: some View {
        let calm = Ink.Motion.prefersReduced(reduceMotion)
        HStack(spacing: Ink.Space.s) {
            if item.isLoading {
                ProgressView()
                    .controlSize(.mini)
                    .tint(item.tintColor)
                    .transition(.opacity)
                    .accessibilityHidden(true)
            } else if let symbol = item.symbol, !symbol.isEmpty {
                Image(systemName: symbol)
                    .font(.system(size: Ink.Size.small, weight: .semibold))
                    .foregroundStyle(item.tintColor)
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
            Text(item.message)
                .font(.system(size: Ink.Size.small, weight: .medium))
                .foregroundStyle(Ink.ink)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .contentTransition(.opacity)
            if let actionTitle = item.actionTitle, !actionTitle.isEmpty {
                actionButton(title: actionTitle)
            }
        }
        .opacity(contentOpacity)
        .animation(calm ? .easeOut(duration: 0.14) : Ink.Motion.quick, value: item)
        .padding(.leading, Ink.Space.l)
        .padding(.trailing, trailingPadding)
        .padding(.vertical, Ink.Space.s)
        .background {
            ZStack {
                Capsule(style: .continuous)
                    .fill(Ink.paperRaised)
                    .shadow(color: Ink.bubbleShadow.opacity(0.95), radius: 10, y: 3)
                Capsule(style: .continuous)
                    .strokeBorder(Ink.rule.opacity(strokeOpacity), lineWidth: strokeWidth)
            }
        }
        .contentShape(Capsule(style: .continuous))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
            center.hitFrames[item.id] = rect
        }
        .onDisappear {
            if isDragging {
                isDragging = false
                center.setInteractionPaused(false, for: item.id)
            }
            center.hitFrames.removeValue(forKey: item.id)
        }
        .offset(y: dragOffset)
        .onTapGesture {
            guard !item.isLoading else { return }
            Haptics.light()
            center.dismiss(item.id)
        }
        .gesture(dismissDragGesture)
        .accessibilityElement(children: hasAction ? .contain : .combine)
    }

    private func actionButton(title: String) -> some View {
        Button {
            Haptics.light()
            center.triggerAction(for: item.id)
        } label: {
            Text(title)
                .font(.system(size: Ink.Size.small, weight: .semibold))
                .foregroundStyle(Ink.accent)
                .padding(.horizontal, Ink.Space.s)
                .padding(.vertical, Ink.Space.xs)
                .background(Ink.accentWash, in: Capsule(style: .continuous))
        }
        .buttonStyle(PressStyle())
    }

    private var dismissDragGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                if !isDragging {
                    isDragging = true
                    center.setInteractionPaused(true, for: item.id)
                }
                dragOffset = ToastSwipePolicy.visualOffset(forTranslationY: value.translation.height)
            }
            .onEnded { value in
                isDragging = false
                let dy = value.translation.height
                let predicted = value.predictedEndTranslation.height
                if ToastSwipePolicy.shouldDismiss(translationY: dy, predictedEndTranslationY: predicted) {
                    Haptics.light()
                    center.dismiss(item.id)
                } else {
                    center.setInteractionPaused(false, for: item.id)
                    let calm = Ink.Motion.prefersReduced(reduceMotion)
                    withAnimation(calm ? .easeOut(duration: 0.14) : Ink.Motion.quick) {
                        dragOffset = 0
                    }
                }
            }
    }
}
