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
}
