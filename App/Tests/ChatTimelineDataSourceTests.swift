import AgentKit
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

    func testLiveReplyUsesTheSameSpeakerBoundaryAsSettledRows() {
        let bot = BotInfo(id: "main", name: "小克")
        let other = BotInfo(id: "other", name: "旅伴")
        let question = ChatLine(id: "q", kind: .user, text: "你好")
        let steps = ChatLine(id: "s", kind: .steps, text: "")
        XCTAssertEqual(ChatPage.liveReplySpeaker(defaultBot: bot, activeSpeaker: nil, faces: true,
                                                 isRoom: false, after: question), bot)
        XCTAssertNil(ChatPage.liveReplySpeaker(defaultBot: bot, activeSpeaker: nil, faces: false,
                                             isRoom: false, after: question))
        XCTAssertNil(ChatPage.liveReplySpeaker(defaultBot: bot, activeSpeaker: nil, faces: true,
                                             isRoom: false, after: steps))
        XCTAssertEqual(ChatPage.liveReplySpeaker(defaultBot: bot, activeSpeaker: other, faces: false,
                                                 isRoom: true, after: steps), other)
        XCTAssertNil(ChatPage.liveReplySpeaker(defaultBot: bot, activeSpeaker: nil, faces: true,
                                             isRoom: true, after: question))
    }

    func testLiveReplyReservesSpeakerSpaceOnTheFirstChunk() {
        let cache = ChatLayoutCache()
        let style = ChatListStyle.current(traits: UITraitCollection.current)
        let text = "刚开始回答"
        let withoutSpeaker = cache.measureLiveStreamingProse(text: text, generation: 1, collectionWidth: 390, style: style)
        let withSpeaker = cache.measureLiveStreamingProse(
            text: text, generation: 1, collectionWidth: 390, style: style, speakerHeight: style.metrics.faceSize
        )
        XCTAssertEqual(withSpeaker.speakerHeight, style.metrics.faceSize)
        XCTAssertGreaterThan(withSpeaker.cellHeight, withoutSpeaker.cellHeight)
    }

    func testToolTailSummaryKeepsLatestOutputWithoutMutatingHistory() {
        let lines = [ToolTail.Line(text: "first"), ToolTail.Line(text: "last")]
        XCTAssertEqual(ChatLiveToolTailCell.displayedLines(lines, compact: true).map(\.text), ["last"])
        XCTAssertEqual(ChatLiveToolTailCell.displayedLines(lines, compact: false), lines)
    }

    func testWorkStatusFollowsTheCurrentTurnWithoutFollowingQueuedMessages() {
        let feedback = ChatWorkFeedback(owner: "question", phase: .waiting)
        let queued = TeamModel.Queued(text: "下一轮", photos: [])
        let question = row("question", .user)
        XCTAssertEqual(ChatTimelineDataSource.buildItemIDs(for: state(rows: [question], feedback: feedback)), [
            .line("question"), .workStatus("question"), .bottomSpacer,
        ])

        let rows = [question, row("step", .steps), row("partial", .bot)]
        XCTAssertEqual(ChatTimelineDataSource.buildItemIDs(for: state(
            rows: rows, feedback: feedback, streaming: false, queued: [queued]
        )), [
            .line("question"), .line("step"), .line("partial"),
            .workStatus("question"), .queued(queued.id), .bottomSpacer,
        ])
    }

    func testSingleLayerOrbAbsorbedIntoLiveThinkingAndLiveSteps() {
        let question = row("question", .user)
        let liveStep = row("step-live", .steps, live: true)
        let settledStep = row("step-done", .steps, live: false)

        // Active reasoning absorbs the orb into `.liveThinking` instead of stacking a second `.workStatus` row.
        let thinkingState = state(
            rows: [question],
            feedback: ChatWorkFeedback(owner: "question", phase: .thinking),
            reasoning: "先分析需求再拆解步骤"
        )
        XCTAssertEqual(thinkingState.orbHost, .liveThinking(ChatWorkFeedback(owner: "question", phase: .thinking)))
        let thinkingIDs = ChatTimelineDataSource.buildItemIDs(for: thinkingState)
        XCTAssertTrue(thinkingIDs.contains(.liveThinking))
        XCTAssertFalse(thinkingIDs.contains(.workStatus("question")))

        // Active live `.steps` row absorbs the orb directly instead of stacking a second `.workStatus` row.
        let toolFeedback = ChatWorkFeedback(owner: "question", phase: .search)
        let stepsState = state(rows: [question, liveStep], feedback: toolFeedback)
        XCTAssertEqual(stepsState.orbHost, .liveSteps(lineID: "step-live", toolFeedback))
        let stepsIDs = ChatTimelineDataSource.buildItemIDs(for: stepsState)
        XCTAssertTrue(stepsIDs.contains(.line("step-live")))
        XCTAssertFalse(stepsIDs.contains(.workStatus("question")))

        // When both live steps and live thinking exist (between steps), only `.liveThinking` holds the orb.
        let betweenStepsThinking = state(
            rows: [question, liveStep],
            feedback: ChatWorkFeedback(owner: "question", phase: .thinking),
            reasoning: "刚搜到结果，现在整理一下"
        )
        XCTAssertEqual(betweenStepsThinking.orbHost, .liveThinking(ChatWorkFeedback(owner: "question", phase: .thinking)))
        XCTAssertFalse(ChatTimelineDataSource.buildItemIDs(for: betweenStepsThinking).contains(.workStatus("question")))

        // Streaming prose suppresses normal standalone `.workStatus` so no dangling orb sits below flowing text.
        let streamingState = state(
            rows: [question, settledStep],
            feedback: ChatWorkFeedback(owner: "question", phase: .writing),
            streaming: true
        )
        XCTAssertEqual(streamingState.orbHost, .none)
        XCTAssertFalse(ChatTimelineDataSource.buildItemIDs(for: streamingState).contains(.workStatus("question")))

        // Background folding never stacks above an active turn orb; it only appears when idle.
        let compressingWhileWorking = state(
            rows: [question],
            feedback: ChatWorkFeedback(owner: "question", phase: .waiting),
            isCompressing: true
        )
        XCTAssertFalse(ChatTimelineDataSource.buildItemIDs(for: compressingWhileWorking).contains(.liveFolding))
        XCTAssertTrue(ChatTimelineDataSource.buildItemIDs(for: compressingWhileWorking).contains(.workStatus("question")))

        let compressingWhileIdle = state(
            rows: [question],
            feedback: nil,
            working: false,
            isCompressing: true
        )
        XCTAssertEqual(compressingWhileIdle.orbHost, .liveFolding)
        XCTAssertTrue(ChatTimelineDataSource.buildItemIDs(for: compressingWhileIdle).contains(.liveFolding))
    }

    func testWorkStatusIsHiddenInHistoryAndWithoutItsOwner() {
        let feedback = ChatWorkFeedback(owner: "current", phase: .waiting)
        let history = state(rows: [row("current", .user)], feedback: feedback, historyInView: true)
        let differentTurn = state(rows: [row("other", .user)], feedback: feedback)
        XCTAssertFalse(ChatTimelineDataSource.buildItemIDs(for: history).contains(.workStatus("current")))
        XCTAssertFalse(ChatTimelineDataSource.buildItemIDs(for: differentTurn).contains(.workStatus("current")))

        // Long multi-step turns whose triggering user row scrolled past the visible slice keep their orb when owned in chat.
        var slicedTurn = state(rows: [row("partial", .bot)], feedback: feedback)
        slicedTurn.ownerPresentInChat = true
        XCTAssertEqual(slicedTurn.orbHost, .standalone(feedback))
        XCTAssertTrue(ChatTimelineDataSource.buildItemIDs(for: slicedTurn).contains(.workStatus("current")))
    }

    func testUrgentNoticeAndToolWritingYieldSingleLayerWithoutDualOrb() {
        let question = row("q", .user)
        let liveStep = row("step-live", .steps, live: true)

        let reconnectingWhileThinking = state(
            rows: [question],
            feedback: ChatWorkFeedback(owner: "q", phase: .reconnecting),
            reasoning: "正在思考一半网络抖动"
        )
        XCTAssertEqual(reconnectingWhileThinking.orbHost, .standalone(ChatWorkFeedback(owner: "q", phase: .reconnecting)))
        if case .liveThinking = reconnectingWhileThinking.orbHost {
            XCTFail("Urgent notice must take sole orb ownership so liveThinking does not spin a second orb")
        }

        let approvalWithStepsAndThinking = state(
            rows: [question, liveStep],
            feedback: ChatWorkFeedback(owner: "q", phase: .approval),
            reasoning: "第二轮思考后需要批准"
        )
        XCTAssertEqual(approvalWithStepsAndThinking.orbHost, .liveSteps(lineID: "step-live", ChatWorkFeedback(owner: "q", phase: .approval)))

        let toolWritingOverridesStaleThinking = state(
            rows: [question],
            feedback: ChatWorkFeedback(owner: "q", phase: .toolWriting(characters: 1500)),
            reasoning: "之前残留的思考"
        )
        XCTAssertEqual(toolWritingOverridesStaleThinking.orbHost, .standalone(ChatWorkFeedback(owner: "q", phase: .toolWriting(characters: 1500))))
    }

    func testGroupStepsPreserveSpeakerAndParallelRunningToolLabels() {
        var assistantCall = Message.assistant("")
        assistantCall.toolCalls = [
            ToolCall(id: "c1", name: "read_file", arguments: "{}"),
            ToolCall(id: "c2", name: "web_search", arguments: "{}"),
        ]
        let entries: [Entry] = [
            Entry(id: "u1", at: 1, message: .user("帮我查两个资料")),
            Entry(id: "a1", at: 2, message: assistantCall, speaker: "bot-alpha"),
        ]
        let lines = ChatModel.buildRows(
            entries[...],
            working: true,
            running: "搜资料",
            runningLabels: ["读 README.md", "搜资料"]
        )
        let steps = lines.first(where: { $0.kind == .steps })
        XCTAssertEqual(steps?.speaker, "bot-alpha")
        XCTAssertEqual(steps?.live, true)
        XCTAssertEqual(steps?.tools, ["读 README.md", "搜资料"])
    }

    private func state(
        rows: [ChatListRowItem], feedback: ChatWorkFeedback?, historyInView: Bool = false,
        streaming: Bool = false, queued: [TeamModel.Queued] = [],
        reasoning: String = "", working: Bool = true, isCompressing: Bool = false
    ) -> ChatListState {
        ChatListState(
            chatKey: "chat", loaded: true, canLoadEarlier: false, isLoadingEarlier: false, historyInView: historyInView,
            isRoom: false, defaultBot: BotInfo(id: "bot", name: "Clio"), teamBots: [], working: working,
            sendingBlocked: false, faces: false, rows: rows, workFeedback: feedback, isCompressing: isCompressing,
            streamPulse: "", streamPulseSpeaker: nil, streamReasoning: reasoning, streamText: streaming ? "在写" : "",
            streamGeneration: 1, hasStreaming: streaming, fresh: nil, showToolTail: streaming, failureCardError: nil,
            queuedItems: queued, emptyPetState: "", starters: [], reach: "", headerHeight: 0, reduceMotion: false
        )
    }

    private func row(_ id: String, _ kind: ChatLine.Kind, opens: Bool = false, live: Bool = false) -> ChatListRowItem {
        var line = ChatLine(id: id, kind: kind, text: id)
        line.live = live
        return ChatListRowItem(line: line, opens: opens, lit: false,
                               isFirst: false, isFreshWriting: false, freshShown: nil, isLatestBot: false,
                               isLatestNote: false, isLastLine: false, endsTurn: false, timeGap: nil,
                               isEditing: false, faces: false, isRoom: false, historyInView: false,
                               speakerBot: nil, defaultBotName: "", lineMeta: nil, lookbackNote: nil,
                               lookbackRest: "", showThinking: true, showStats: false, hitStepLimit: false,
                               working: false, speakingText: nil)
    }
}
