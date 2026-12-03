@testable import Clio
import UIKit
import XCTest

@MainActor
final class ChatTimelineDataSourceTests: XCTestCase {
    func testPrependingRetainsSameGroupRowsAndUpdatesTurnIndexes() {
        let timeline = ChatTimelineDataSource()
        let question = row("q", .user)
        let reply = row("r", .bot)
        timeline.replace(items: [.line("q"), .line("r"), .bottomSpacer], rows: [question, reply])
        let oldRows = timeline.rowByID
        let oldNeighbors = timeline.neighbors
        let earlier = row("earlier", .user)
        timeline.replace(items: [.line("earlier"), .line("q"), .line("r"), .bottomSpacer], rows: [earlier, question, reply])
        XCTAssertTrue(timeline.hasUnchangedRow("r", previousRows: oldRows, previousNeighbors: oldNeighbors))
        XCTAssertFalse(timeline.hasUnchangedRow("earlier", previousRows: oldRows, previousNeighbors: oldNeighbors))
        XCTAssertEqual(timeline.itemIndexByID[.line("r")], 2)
        XCTAssertEqual(timeline.turnUserIDBySection, ["earlier", "q", "q", "q"])
        XCTAssertEqual(timeline.firstUserRowID, "earlier")
    }

    func testChangedGroupOrRowCannotReuseOldHeight() {
        let timeline = ChatTimelineDataSource()
        let before = row("r", .bot)
        timeline.replace(items: [.line("r")], rows: [before])
        let oldRows = timeline.rowByID
        let oldNeighbors = timeline.neighbors
        timeline.updateRows(["r": row("r", .bot, opens: true)])
        XCTAssertFalse(timeline.hasUnchangedRow("r", previousRows: oldRows, previousNeighbors: oldNeighbors))
        timeline.updateRows(["r": row("r", .user)])
        XCTAssertEqual(timeline.turnUserIDBySection, ["r"])
    }

    func testFrameProjectionIsBoundedAndDoesNotMoveStationaryAnchor() {
        XCTAssertEqual(ChatMotionFrameProjection.nextValue(presented: 12, model: 12, now: 10, target: 11, frameDuration: 1), 12)
        XCTAssertEqual(ChatMotionFrameProjection.nextValue(presented: 0, model: 40, now: 10, target: 11, frameDuration: 1), 10)
        XCTAssertEqual(ChatMotionFrameProjection.nextValue(presented: 0, model: 40, now: 10, target: 9, frameDuration: 1), 0)
    }

    func testCompactThinkingReservesOnlyTheHeader() {
        XCTAssertLessThan(ChatLiveThinkingCell.fixedHeight(compact: true), ChatLiveThinkingCell.fixedHeight(compact: false))
    }

    func testToolTailSummaryKeepsLatestOutputWithoutMutatingHistory() {
        let lines = [ToolTail.Line(text: "first"), ToolTail.Line(text: "last")]
        XCTAssertEqual(ChatLiveToolTailCell.displayedLines(lines, compact: true).map(\.text), ["last"])
        XCTAssertEqual(ChatLiveToolTailCell.displayedLines(lines, compact: false), lines)
    }

    func testWorkStatusFollowsTheCurrentTurnWithoutFollowingQueuedMessages() {
        let feedback = ChatWorkFeedback(owner: "question", phase: .tool)
        let queued = TeamModel.Queued(text: "下一轮", photos: [])
        let question = row("question", .user)
        XCTAssertEqual(ChatTimelineDataSource.buildItemIDs(for: state(rows: [question], feedback: feedback)), [
            .line("question"), .workStatus("question"), .bottomSpacer,
        ])

        let rows = [question, row("step", .steps), row("partial", .bot)]
        XCTAssertEqual(ChatTimelineDataSource.buildItemIDs(for: state(
            rows: rows, feedback: feedback, streaming: true, queued: [queued]
        )), [
            .line("question"), .line("step"), .line("partial"), .liveProse(1), .liveToolTail,
            .workStatus("question"), .queued(queued.id), .bottomSpacer,
        ])
    }

    func testWorkStatusIsHiddenInHistoryAndWithoutItsOwner() {
        let feedback = ChatWorkFeedback(owner: "current", phase: .waiting)
        let history = state(rows: [row("current", .user)], feedback: feedback, historyInView: true)
        let differentTurn = state(rows: [row("other", .user)], feedback: feedback)
        XCTAssertFalse(ChatTimelineDataSource.buildItemIDs(for: history).contains(.workStatus("current")))
        XCTAssertFalse(ChatTimelineDataSource.buildItemIDs(for: differentTurn).contains(.workStatus("current")))
    }

    private func state(
        rows: [ChatListRowItem], feedback: ChatWorkFeedback, historyInView: Bool = false,
        streaming: Bool = false, queued: [TeamModel.Queued] = []
    ) -> ChatListState {
        ChatListState(
            chatKey: "chat", loaded: true, canLoadEarlier: false, isLoadingEarlier: false, historyInView: historyInView,
            isRoom: false, defaultBot: BotInfo(id: "bot", name: "Clio"), teamBots: [], working: true,
            sendingBlocked: false, faces: false, rows: rows, workFeedback: feedback, isCompressing: false,
            streamPulse: "", streamPulseSpeaker: nil, streamReasoning: "", streamText: streaming ? "在写" : "",
            streamGeneration: 1, hasStreaming: streaming, fresh: nil, showToolTail: streaming, failureCardError: nil,
            queuedItems: queued, emptyPetState: "", starters: [], reach: "", headerHeight: 0, reduceMotion: false
        )
    }

    private func row(_ id: String, _ kind: ChatLine.Kind, opens: Bool = false) -> ChatListRowItem {
        ChatListRowItem(line: ChatLine(id: id, kind: kind, text: id), opens: opens, lit: false,
                        isFirst: false, isFreshWriting: false, freshShown: nil, isLatestBot: false,
                        isLatestNote: false, isLastLine: false, endsTurn: false, timeGap: nil,
                        isEditing: false, faces: false, isRoom: false, historyInView: false,
                        speakerBot: nil, defaultBotName: "", lineMeta: nil, lookbackNote: nil,
                        lookbackRest: "", showThinking: true, showStats: false, hitStepLimit: false,
                        working: false, speakingText: nil)
    }
}
