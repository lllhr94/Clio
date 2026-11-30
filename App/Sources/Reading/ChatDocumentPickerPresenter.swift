import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Value describing a single user-initiated file pick from either Formal Chat or Casual Track.
struct ChatFileImportRequest: Identifiable, Equatable, Sendable {
    enum Origin: String, Equatable, Sendable {
        case formal
        case casual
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

/// Lifecycle-stable UIKit coordinator presenting native `UIDocumentPickerViewController` (`asCopy: false`)
/// directly from `ChatPage`'s top-level window scene so nested bottom-dock `UIHostingController` / `AnyView`
/// updates can never drop picker callbacks or security-scoped URL leases.
@MainActor
final class ChatDocumentPickerCoordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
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

    private(set) var activeRequest: ChatFileImportRequest?
    private(set) var handledRequestID: UUID?
    private(set) weak var presentedPicker: UIDocumentPickerViewController?
    private weak var pendingAnchor: UIViewController?
    private var didDeliverOutcome = false

    func presentIfNeeded(_ request: ChatFileImportRequest, from anchor: UIViewController) {
        if presentedPicker?.presentingViewController != nil, activeRequest?.id == request.id {
            return
        }
        guard handledRequestID != request.id else { return }
        handledRequestID = request.id
        activeRequest = request
        pendingAnchor = anchor
        didDeliverOutcome = false
        attemptPresent(request, from: anchor, retryCount: 0)
    }

    func retryPendingIfAttached() {
        guard let request = activeRequest, !didDeliverOutcome, presentedPicker == nil,
              let anchor = pendingAnchor, anchor.view.window != nil else { return }
        attemptPresent(request, from: anchor, retryCount: 0)
    }

    func resetIfRequestCleared() {
        if presentedPicker == nil {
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
        didDeliverOutcome = true
    }

    private func attemptPresent(_ request: ChatFileImportRequest, from anchor: UIViewController, retryCount: Int) {
        guard activeRequest?.id == request.id, !didDeliverOutcome, presentedPicker == nil else { return }
        let diagSource: FileImportDiag.Source = request.origin == .casual ? .casual : .formal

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

        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: false)
        picker.allowsMultipleSelection = true
        picker.shouldShowFileExtensions = true
        picker.delegate = self
        picker.presentationController?.delegate = self
        presentedPicker = picker

        FileImportDiag.logPresenter(opID: request.opID, source: diagSource, state: "presenting")
        host.present(picker, animated: allowsAnimatedPresentation) { [weak self, weak picker] in
            guard let self, let picker, self.presentedPicker === picker, self.activeRequest?.id == request.id else {
                return
            }
            FileImportDiag.logPresenter(opID: request.opID, source: diagSource, state: "presented")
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
        onClearRequest?(request.id)
        onFailed?(request, error)
    }

    // MARK: - UIDocumentPickerDelegate

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard controller === presentedPicker, let request = activeRequest, !didDeliverOutcome else { return }
        didDeliverOutcome = true
        // Acquire security-scoped resource leases synchronously inside the UIKit delegate callback
        // before dispatching background coordination & copying.
        let leases = urls.map(InboxImport.ScopedLease.init)
        activeRequest = nil
        presentedPicker = nil
        handledRequestID = nil
        pendingAnchor = nil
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
        onClearRequest?(request.id)
        onCancelled?(request)
    }

    // MARK: - UIAdaptivePresentationControllerDelegate

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard presentationController.presentedViewController === presentedPicker,
              let request = activeRequest, !didDeliverOutcome else { return }
        didDeliverOutcome = true
        activeRequest = nil
        presentedPicker = nil
        handledRequestID = nil
        pendingAnchor = nil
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
