import AgentKit
@testable import Clio
import XCTest

final class ChatInterruptedSendTests: XCTestCase {
    func testCancelledTurnCanSynchronouslyPublishExistingHistory() async {
        let history = [
            Entry(id: "question", at: 1_000, message: .user("之前的问题")),
            Entry(id: "reply", at: 2_000, message: .assistant("之前的回答")),
            Entry(id: "stopped", at: 3_000, message: .assistant("被叫停了"), note: true),
        ]
        let rows = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return ChatModel.buildRows(history[...], working: false, running: nil)
        }.value
        XCTAssertEqual(rows.map(\.id), ["question", "reply", "stopped"])
    }

    func testExplicitLatestJumpWaitsForDragButCanMoveDuringKeyboardSettle() {
        let metrics = ChatScrollArbiterCore.FrameMetrics(
            currentOffsetY: 200, contentHeight: 2_100, boundsHeight: 700,
            topInset: 48, bottomInset: 120, revealedBottomOffsetY: 1_480, anchorTargetOffsetY: nil
        )
        var arbiter = ChatScrollArbiterCore(isPinnedToBottom: false)
        arbiter.beginUserTouchScroll()
        XCTAssertFalse(arbiter.resolveWrite(source: .explicitLatest, metrics: metrics).wroteOffset)
        arbiter.endUserTouchScroll(shouldPinToBottom: false)
        arbiter.updateInteractiveKeyboardDismissing(true)
        XCTAssertFalse(arbiter.resolveWrite(
            source: .insetOrKeyboardSynthesis(epoch: arbiter.interactionEpoch), metrics: metrics
        ).wroteOffset)

        let jump = arbiter.resolveWrite(source: .explicitLatest, metrics: metrics)
        XCTAssertTrue(jump.wroteOffset)
        XCTAssertEqual(jump.targetOffsetY, 1_480)
    }

    func testHistoryPaginationPreservesAnchorDuringActiveTopPullScroll() {
        let metrics = ChatScrollArbiterCore.FrameMetrics(
            currentOffsetY: -60,
            contentHeight: 5_200,
            boundsHeight: 844,
            topInset: 96,
            bottomInset: 106,
            revealedBottomOffsetY: nil,
            anchorTargetOffsetY: 2_340
        )
        var arbiter = ChatScrollArbiterCore(isPinnedToBottom: false)
        arbiter.beginUserTouchScroll()
        _ = arbiter.beginHistoryPagination()

        let decision = arbiter.resolveWrite(source: .historyPagination, metrics: metrics)
        XCTAssertTrue(decision.wroteOffset, "Prepending earlier rows during top pull must preserve the visual anchor")
        XCTAssertEqual(decision.targetOffsetY ?? -1, 2_340, accuracy: 0.5)
    }

    func testAutoLoadEarlierTriggersWhenPullingPastTopEvenIfPinned() {
        XCTAssertTrue(ChatListViewController.shouldAutoLoadEarlier(
            isProgrammaticScroll: false,
            isInHostUpdate: false,
            touching: true,
            isDragging: true,
            isPinnedToBottom: true,
            isLoadingEarlierRequest: false,
            hasActiveSelection: false,
            canLoadEarlier: true,
            movingUp: false,
            distanceFromTop: -12,
            elapsedSinceLastAutoPrepend: 0.5
        ))
        XCTAssertFalse(ChatListViewController.shouldAutoLoadEarlier(
            isProgrammaticScroll: false,
            isInHostUpdate: false,
            touching: true,
            isDragging: false,
            isPinnedToBottom: true,
            isLoadingEarlierRequest: false,
            hasActiveSelection: false,
            canLoadEarlier: true,
            movingUp: true,
            distanceFromTop: 120,
            elapsedSinceLastAutoPrepend: 0.5
        ))
    }

    func testBottomDockHitPolicyAcceptsFloatingJumpInHeadroomAndPassesThroughEmptyBand() {
        let headroom: CGFloat = 64
        let hostBounds = CGRect(x: 0, y: 0, width: 393, height: 124)
        let composerRect = CGRect(x: 0, y: 64, width: 393, height: 60)
        let jumpRect = CGRect(x: 329, y: 12, width: 44, height: 44)
        let immersiveRect = CGRect(x: 329, y: 72, width: 44, height: 44)
        let rects: [Int: CGRect] = [0: composerRect, 1: jumpRect, 2: immersiveRect]

        // Floating ↓ button sits inside top headroom (even when pet is hidden -> petHeight == 0).
        XCTAssertTrue(ChatBottomDockHitPolicy.shouldAcceptHit(
            at: CGPoint(x: 351, y: 34),
            hostBounds: hostBounds,
            hitHeadroom: headroom,
            isImmersiveControls: false,
            interactiveRects: rects
        ))
        // Transparent area beside the floating ↓ button passes straight through to collectionView.
        XCTAssertFalse(ChatBottomDockHitPolicy.shouldAcceptHit(
            at: CGPoint(x: 120, y: 34),
            hostBounds: hostBounds,
            hitHeadroom: headroom,
            isImmersiveControls: false,
            interactiveRects: rects
        ))
        // Composer accepts touches in normal mode, passes through in immersive mode.
        XCTAssertTrue(ChatBottomDockHitPolicy.shouldAcceptHit(
            at: CGPoint(x: 120, y: 92),
            hostBounds: hostBounds,
            hitHeadroom: headroom,
            isImmersiveControls: false,
            interactiveRects: rects
        ))
        XCTAssertFalse(ChatBottomDockHitPolicy.shouldAcceptHit(
            at: CGPoint(x: 120, y: 92),
            hostBounds: hostBounds,
            hitHeadroom: headroom,
            isImmersiveControls: true,
            interactiveRects: rects
        ))
        // Immersive bottom bar accepts touches in immersive mode.
        XCTAssertTrue(ChatBottomDockHitPolicy.shouldAcceptHit(
            at: CGPoint(x: 351, y: 94),
            hostBounds: hostBounds,
            hitHeadroom: headroom,
            isImmersiveControls: true,
            interactiveRects: rects
        ))
        // Height accounting strips transparent headroom so bottom insets do not bloat.
        XCTAssertEqual(
            ChatBottomDockHitPolicy.measuredDockHeight(containerHeight: 124, hitHeadroom: headroom),
            60,
            accuracy: 0.5
        )
        let visual = ChatBottomDockHitPolicy.visualDockFrame(
            containerFrame: CGRect(x: 0, y: 694, width: 393, height: 124),
            hitHeadroom: headroom
        )
        XCTAssertEqual(visual, CGRect(x: 0, y: 758, width: 393, height: 60))
    }

    func testActiveFingerDraggingIgnoresStickyDecelerationStateAfterDragEnds() {
        // After `scrollViewDidEndDragging(_:willDecelerate: true)`, `trackedDragging` is false and
        // pan state is `.possible`, even if UIKit keeps `UIScrollView.isDragging == true` on iOS 26/27.
        XCTAssertFalse(ChatListViewController.resolveActiveFingerDragging(
            trackedDragging: false,
            panState: .possible
        ))
        XCTAssertFalse(ChatListViewController.resolveActiveFingerDragging(
            trackedDragging: false,
            panState: .ended
        ))
        XCTAssertTrue(ChatListViewController.resolveActiveFingerDragging(
            trackedDragging: true,
            panState: .possible
        ))
        XCTAssertTrue(ChatListViewController.resolveActiveFingerDragging(
            trackedDragging: false,
            panState: .began
        ))
        XCTAssertTrue(ChatListViewController.resolveActiveFingerDragging(
            trackedDragging: false,
            panState: .changed
        ))
    }

    func testSmoothJumpInterruptsOnlyOnRealUserTouchOrActivePan() {
        XCTAssertFalse(ClioSmoothScrollJumpDriver.shouldInterruptForUserTouch(
            isTracking: false,
            panState: .possible
        ))
        XCTAssertFalse(ClioSmoothScrollJumpDriver.shouldInterruptForUserTouch(
            isTracking: false,
            panState: .ended
        ))
        XCTAssertTrue(ClioSmoothScrollJumpDriver.shouldInterruptForUserTouch(
            isTracking: true,
            panState: .possible
        ))
        XCTAssertTrue(ClioSmoothScrollJumpDriver.shouldInterruptForUserTouch(
            isTracking: false,
            panState: .began
        ))
        XCTAssertTrue(ClioSmoothScrollJumpDriver.shouldInterruptForUserTouch(
            isTracking: false,
            panState: .changed
        ))
    }
}
