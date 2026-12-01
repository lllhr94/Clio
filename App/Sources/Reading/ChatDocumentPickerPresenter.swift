import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Value describing a single user-initiated file pick from Formal Chat, Casual Track, or Study.
struct ChatFileImportRequest: Identifiable, Equatable, Sendable {
    enum Origin: String, Equatable, Sendable {
        case formal
        case casual
        case study
    }

    let id: UUID
    let opID: String
    let origin: Origin
    let targetChatKey: String
}

/// Anchor controller that notifies its coordinator as soon as it attaches to a window,
/// avoiding dropped requests when `request` flips before initial window attachment completes.
@MainActor
final class ChatDocumentPickerAnchorController: UIViewController {
    var onAttachedToWindow: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if view.window != nil {
            onAttachedToWindow?()
        }
    }
}

/// Lifecycle-stable UIKit coordinator presenting native `UIDocumentPickerViewController` (`asCopy: true`)
/// directly from a stable top-level window presenter so nested bottom-dock `UIHostingController` / `AnyView`
/// updates can never drop picker callbacks, and iOS copies local/iCloud/third-party provider files cleanly
/// without stalling on in-place file-provider authorization.
@MainActor
final class ChatDocumentPickerCoordinator: NSObject, UIDocumentPickerDelegate {
    /// Covers regular files (`public.data`), document content (`public.content`), and bundle documents (`com.apple.package`)
    /// while excluding raw folders (`public.folder`) so folders navigate cleanly on tap in `asCopy: true` mode.
    nonisolated static let importContentTypes: [UTType] = [.data, .content, .package]

    enum PickerError: LocalizedError {
        case noWindowPresenter
        case presenterBusy

        var errorDescription: String? {
            switch self {
            case .noWindowPresenter:
                return "当前页面尚未就绪，请稍后再试。"
            case .presenterBusy:
                return "当前有其他弹窗正在显示，请关闭后再试。"
            }
        }
    }

    var onClearRequest: ((UUID) -> Void)?
    var onPicked: ((ChatFileImportRequest, [InboxImport.ScopedLease]) -> Void)?
    var onCancelled: ((ChatFileImportRequest) -> Void)?
    var onFailed: ((ChatFileImportRequest, Error) -> Void)?
    var allowsAnimatedPresentation: Bool = true

    private enum Phase {
        case idle
        case waitingTransition
        case presented
    }

    private(set) var activeRequest: ChatFileImportRequest?
    private(set) var handledRequestID: UUID?
    private(set) weak var presentedPicker: UIDocumentPickerViewController?
    private weak var pendingAnchor: UIViewController?
    private var phase: Phase = .idle
    private var silentlyDismissedRequestID: UUID?
    private var didDeliverOutcome = false

    func presentIfNeeded(_ request: ChatFileImportRequest, from anchor: UIViewController) {
        clearStalePresentationIfNeeded()
        if silentlyDismissedRequestID == request.id {
            onClearRequest?(request.id)
            return
        }
        if phase == .presented, presentedPicker?.presentingViewController != nil, activeRequest?.id == request.id {
            return
        }
        guard handledRequestID != request.id else { return }
        silentlyDismissedRequestID = nil
        handledRequestID = request.id
        activeRequest = request
        pendingAnchor = anchor
        phase = .waitingTransition
        didDeliverOutcome = false
        attemptPresent(request, from: anchor, retryCount: 0)
    }

    func retryPendingIfAttached() {
        clearStalePresentationIfNeeded()
        guard phase == .waitingTransition,
              let request = activeRequest, !didDeliverOutcome, presentedPicker == nil,
              let anchor = pendingAnchor, anchor.view.window != nil else { return }
        attemptPresent(request, from: anchor, retryCount: 0)
    }

    func resetIfRequestCleared() {
        clearStalePresentationIfNeeded()
        silentlyDismissedRequestID = nil
        if phase == .idle, presentedPicker == nil {
            activeRequest = nil
            handledRequestID = nil
            pendingAnchor = nil
            didDeliverOutcome = false
        }
    }

    func cancelActiveForHostDismantle() {
        if let picker = presentedPicker, picker.presentingViewController != nil {
            picker.dismiss(animated: false)
        }
        presentedPicker = nil
        activeRequest = nil
        handledRequestID = nil
        pendingAnchor = nil
        silentlyDismissedRequestID = nil
        phase = .idle
        didDeliverOutcome = true
    }

    /// Detects when an already-presented picker vanished or was deallocated without delivering a delegate callback,
    /// clearing both coordinator state and the caller's SwiftUI request binding atomically without re-presenting it.
    private func clearStalePresentationIfNeeded() {
        guard phase == .presented else { return }
        let isStillLive: Bool = {
            guard let picker = presentedPicker else { return false }
            return picker.presentingViewController != nil || picker.isBeingPresented
        }()
        guard !isStillLive else { return }
        let staleID = activeRequest?.id
        presentedPicker = nil
        activeRequest = nil
        handledRequestID = nil
        pendingAnchor = nil
        phase = .idle
        didDeliverOutcome = false
        if let staleID {
            silentlyDismissedRequestID = staleID
            onClearRequest?(staleID)
        }
    }

    private func diagSource(for origin: ChatFileImportRequest.Origin) -> FileImportDiag.Source {
        switch origin {
        case .formal: .formal
        case .casual: .casual
        case .study: .study
        }
    }

    private func attemptPresent(_ request: ChatFileImportRequest, from anchor: UIViewController, retryCount: Int) {
        clearStalePresentationIfNeeded()
        guard activeRequest?.id == request.id, !didDeliverOutcome, presentedPicker == nil else { return }
        let diagSource = diagSource(for: request.origin)

        guard let host = resolvePresenter(from: anchor) else {
            FileImportDiag.logPresenter(opID: request.opID, source: diagSource, state: "noPresenter")
            finishWithError(request, error: PickerError.noWindowPresenter)
            return
        }

        if let existing = host.presentedViewController {
            if existing === presentedPicker {
                return
            }
            if existing.isBeingDismissed {
                var transitionCompleted = false
                if let transition = existing.transitionCoordinator {
                    FileImportDiag.logPresenter(opID: request.opID, source: diagSource, state: "waitingTransition")
                    let registered = transition.animate(alongsideTransition: nil) { [weak self, weak anchor] _ in
                        transitionCompleted = true
                        Task { @MainActor [weak self, weak anchor] in
                            guard let self, let anchor,
                                  self.activeRequest?.id == request.id,
                                  !self.didDeliverOutcome,
                                  self.presentedPicker == nil else {
                                return
                            }
                            self.attemptPresent(request, from: anchor, retryCount: retryCount + 1)
                        }
                    }
                    if registered {
                        return
                    }
                }
                if retryCount < 6 {
                    FileImportDiag.logPresenter(opID: request.opID, source: diagSource, state: "yieldingDismiss")
                    DispatchQueue.main.async { [weak self, weak anchor] in
                        guard !transitionCompleted, let self, let anchor,
                              self.activeRequest?.id == request.id,
                              !self.didDeliverOutcome,
                              self.presentedPicker == nil else {
                            return
                        }
                        self.attemptPresent(request, from: anchor, retryCount: retryCount + 1)
                    }
                    return
                }
            }
            FileImportDiag.logPresenter(
                opID: request.opID,
                source: diagSource,
                state: "blocked",
                detail: "presenterBusy"
            )
            finishWithError(request, error: PickerError.presenterBusy)
            return
        }

        // Use `asCopy: true` so the system DocumentManager downloads iCloud / File Provider items and copies
        // them directly into our temporary inbox, and leave `presentationController.delegate` untouched so
        // UIKit's internal remote picker sheet lifecycle is never clobbered.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: Self.importContentTypes, asCopy: true)
        picker.allowsMultipleSelection = true
        picker.shouldShowFileExtensions = true
        picker.delegate = self
        presentedPicker = picker
        phase = .presented

        FileImportDiag.logPresenter(opID: request.opID, source: diagSource, state: "presenting", detail: "asCopy=1")
        host.present(picker, animated: allowsAnimatedPresentation) { [weak self, weak picker] in
            guard let self, let picker, self.presentedPicker === picker, self.activeRequest?.id == request.id else {
                return
            }
            if picker.presentingViewController == nil {
                self.clearStalePresentationIfNeeded()
                return
            }
            FileImportDiag.logPresenter(opID: request.opID, source: diagSource, state: "presented", detail: "asCopy=1")
        }
    }

    /// Resolves the topmost non-dismissing presenter strictly inside `anchor`'s own `UIWindow`.
    /// Returns `nil` when `anchor` is detached from any window so `noWindowPresenter` fires cleanly.
    private func resolvePresenter(from anchor: UIViewController) -> UIViewController? {
        guard let window = anchor.viewIfLoaded?.window,
              var current = window.rootViewController else {
            return nil
        }
        var hops = 0
        while hops < 12, let next = current.presentedViewController {
            if next.isBeingDismissed {
                break
            }
            current = next
            hops += 1
        }
        return current
    }

    private func finishWithError(_ request: ChatFileImportRequest, error: Error) {
        guard !didDeliverOutcome else { return }
        didDeliverOutcome = true
        activeRequest = nil
        presentedPicker = nil
        handledRequestID = nil
        pendingAnchor = nil
        phase = .idle
        onClearRequest?(request.id)
        onFailed?(request, error)
    }

    // MARK: - UIDocumentPickerDelegate

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard controller === presentedPicker, let request = activeRequest, !didDeliverOutcome else { return }
        didDeliverOutcome = true
        // Acquire security-scoped resource leases synchronously inside the UIKit delegate callback
        // and explicitly mark picker-delivered `asCopy: true` URLs for deterministic temporary cleanup.
        let leases = urls.map { InboxImport.ScopedLease($0, ownsTemporaryCopy: true) }
        activeRequest = nil
        presentedPicker = nil
        handledRequestID = nil
        pendingAnchor = nil
        phase = .idle
        onClearRequest?(request.id)
        onPicked?(request, leases)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard controller === presentedPicker, let request = activeRequest, !didDeliverOutcome else { return }
        didDeliverOutcome = true
        activeRequest = nil
        presentedPicker = nil
        handledRequestID = nil
        pendingAnchor = nil
        phase = .idle
        onClearRequest?(request.id)
        onCancelled?(request)
    }
}

/// Zero-size SwiftUI bridge anchoring `ChatDocumentPickerCoordinator` directly onto `ChatPage`.
struct ChatDocumentPickerPresenter: UIViewControllerRepresentable {
    @Binding var request: ChatFileImportRequest?
    let onPicked: (ChatFileImportRequest, [InboxImport.ScopedLease]) -> Void
    let onCancelled: (ChatFileImportRequest) -> Void
    let onFailed: (ChatFileImportRequest, Error) -> Void

    func makeCoordinator() -> ChatDocumentPickerCoordinator {
        ChatDocumentPickerCoordinator()
    }

    func makeUIViewController(context: Context) -> ChatDocumentPickerAnchorController {
        let anchor = ChatDocumentPickerAnchorController()
        let coordinator = context.coordinator
        wire(coordinator)
        anchor.onAttachedToWindow = { [weak coordinator] in
            coordinator?.retryPendingIfAttached()
        }
        return anchor
    }

    func updateUIViewController(_ uiViewController: ChatDocumentPickerAnchorController, context: Context) {
        let coordinator = context.coordinator
        wire(coordinator)
        if let req = request {
            coordinator.presentIfNeeded(req, from: uiViewController)
        } else {
            coordinator.resetIfRequestCleared()
        }
    }

    static func dismantleUIViewController(_ uiViewController: ChatDocumentPickerAnchorController, coordinator: ChatDocumentPickerCoordinator) {
        uiViewController.onAttachedToWindow = nil
        coordinator.cancelActiveForHostDismantle()
    }

    private func wire(_ coordinator: ChatDocumentPickerCoordinator) {
        let requestBinding = $request
        coordinator.onClearRequest = { clearedID in
            if requestBinding.wrappedValue?.id == clearedID {
                requestBinding.wrappedValue = nil
            }
        }
        coordinator.onPicked = onPicked
        coordinator.onCancelled = onCancelled
        coordinator.onFailed = onFailed
    }
}
