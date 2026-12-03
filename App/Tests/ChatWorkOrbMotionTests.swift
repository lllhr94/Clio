import AgentKit
import Foundation
import XCTest
@testable import Clio

final class ChatWorkOrbMotionTests: XCTestCase {
    func testErrorMorphSettlesIntoAClosedRing() {
        var orb = ChatWorkOrbMotion(mode: .connecting)
        XCTAssertFalse(orb.links.isEmpty)
        orb.change(to: .error)
        XCTAssertTrue(orb.needsFrame)
        for _ in 0..<45 { orb.advance(by: 1.0 / 30) }

        XCTAssertFalse(orb.needsFrame)
        XCTAssertTrue(orb.links.isEmpty)
        XCTAssertEqual(orb.particles.count, 120)
        let sectors = Set(orb.particles.compactMap { particle -> Int? in
            let position = particle.position
            guard hypot(position.x, position.y) >= 0.7, particle.opacity > 0 else { return nil }
            let angle = atan2(position.y, position.x) + .pi
            return Int(angle / (2 * .pi) * 24) % 24
        })
        XCTAssertEqual(sectors, Set(0..<24))
    }

    func testCoordinationKeepsNearbyConnectionsAndAtMostFourPulses() {
        var orb = ChatWorkOrbMotion(mode: .connecting)
        for _ in 0..<160 {
            orb.advance(by: 1.0 / 30)
            XCTAssertLessThanOrEqual(orb.links.filter { $0.strength > 0 }.count, 18)
            XCTAssertLessThanOrEqual(orb.links.filter(\.pulses).count, 4)
            XCTAssertEqual(Set(orb.links.map { $0.from * 120 + $0.to }).count, orb.links.count)
        }
        orb.change(to: .waiting)
        for _ in 0..<45 { orb.advance(by: 1.0 / 30) }
        XCTAssertTrue(orb.links.isEmpty)
        XCTAssertTrue(orb.needsFrame)
    }

    @MainActor
    func testTurnOutcomeUsesItsOwnMessageAndClearsOnPageChange() async throws {
        let team = TeamModel()
        team.phase = .demo
        let endpoint = Endpoint(id: "orb-test", name: "Orb", kind: .openai,
                                baseURL: "https://example.invalid/v1", models: ["mock"])
        let reference = "\(endpoint.id)/mock"
        let bot = BotInfo(id: UUID().uuidString, name: "Orb", role: nil, instructions: nil, model: reference)
        let key = TeamModel.key(bot: bot.id)
        team.bots = [bot]
        team.settings.endpoints = [endpoint]
        team.settings.defaultModel = reference
        var options = team.options(key)
        options.title = "Orb test"
        team.setOptions(key, options)

        team.turnProviderOverrideForTesting = { _, _, _ in OrbProvider(fails: false) }
        team.append(Entry(id: "first", at: 1, message: .user("hello")), to: key)
        team.start(key, userInitiated: false)
        let first = try XCTUnwrap(team.runs[key]?.task)
        await first.value
        XCTAssertEqual(team.chatFeedback(for: key, waiting: nil, hasStreaming: false),
                       ChatWorkFeedback(owner: "first", phase: .complete))

        team.turnProviderOverrideForTesting = { _, _, _ in OrbProvider(fails: true) }
        team.append(Entry(id: "second", at: 2, message: .user("again")), to: key)
        team.start(key, userInitiated: false)
        XCTAssertEqual(team.chatFeedback(for: key, waiting: nil, hasStreaming: false),
                       ChatWorkFeedback(owner: "second", phase: .preparing))
        let second = try XCTUnwrap(team.runs[key]?.task)
        await second.value
        XCTAssertEqual(team.chatFeedback(for: key, waiting: nil, hasStreaming: false),
                       ChatWorkFeedback(owner: "second", phase: .error))

        team.append(Entry(id: "third", at: 3, message: .user("stop")), to: key)
        team.start(key, userInitiated: false)
        let third = try XCTUnwrap(team.runs[key]?.task)
        team.stop(key)
        await third.value
        XCTAssertEqual(team.chatFeedback(for: key, waiting: nil, hasStreaming: false),
                       ChatWorkFeedback(owner: "third", phase: .stopped))

        team.epochs[key, default: 0] += 1
        XCTAssertNil(team.chatFeedback(for: key, waiting: nil, hasStreaming: false))
    }

    func testRichToolMappingAndLivelyVariantPools() {
        XCTAssertEqual(ChatWorkFeedback.Phase.tool("web_search"), .search)
        XCTAssertEqual(ChatWorkFeedback.Phase.tool("browser_open"), .browse)
        XCTAssertEqual(ChatWorkFeedback.Phase.tool("read_file"), .read)
        XCTAssertEqual(ChatWorkFeedback.Phase.tool("view_image"), .look)
        XCTAssertEqual(ChatWorkFeedback.Phase.tool("edit_file"), .write)
        XCTAssertEqual(ChatWorkFeedback.Phase.tool("shell"), .shell)
        XCTAssertEqual(ChatWorkFeedback.Phase.tool("run_js"), .code)
        XCTAssertEqual(ChatWorkFeedback.Phase.tool("ssh_run"), .remote)
        XCTAssertEqual(ChatWorkFeedback.Phase.tool("weather"), .weather)
        XCTAssertEqual(ChatWorkFeedback.Phase.tool("calendar_add"), .schedule)
        XCTAssertEqual(ChatWorkFeedback.Phase.tool("remember"), .memory)
        XCTAssertEqual(ChatWorkFeedback.Phase.tool("gmail_search"), .mail)
        XCTAssertEqual(ChatWorkFeedback.Phase.tool("generate_image"), .draw)
        XCTAssertEqual(ChatWorkFeedback.Phase.tool("steps"), .health)
        XCTAssertEqual(ChatWorkFeedback.Phase.tool("update_plan"), .skill)
        XCTAssertEqual(ChatWorkFeedback.Phase.tool("mcp_notion_search"), .connector)
        XCTAssertEqual(ChatWorkFeedback.Phase.tool("ask_companion"), .connecting)

        let sampledPhases: [ChatWorkFeedback.Phase] = [
            .preparing, .waiting, .waitingLong, .waitingRetry, .thinking, .betweenSteps,
            .search, .browse, .read, .look, .write, .shell, .code, .remote,
            .weather, .schedule, .memory, .mail, .draw, .health, .skill,
            .connector, .connecting, .tool, .toolWriting(characters: 0), .toolWriting(characters: 500),
            .writing, .approval, .reconnecting, .interjected, .organizing, .complete, .stopped, .error,
        ]
        for phase in sampledPhases {
            let variants = ChatWorkFeedback.variants(for: phase.toneKey)
            XCTAssertGreaterThanOrEqual(variants.count, 4, "Expected lively pool for \(phase.toneKey)")
            XCTAssertFalse(phase.label.contains("|"), "Label must resolve one variant for \(phase.toneKey)")
        }

        let header0 = ChatWorkFeedback.thinkingHeader(characterCount: 42, owner: "msg-a")
        let header1 = ChatWorkFeedback.thinkingHeader(characterCount: 420, owner: "msg-a")
        XCTAssertTrue(header0.hasSuffix("· 42 字"))
        XCTAssertTrue(header1.hasSuffix("· 420 字"))
        XCTAssertNotEqual(
            header0.replacingOccurrences(of: "· 42 字", with: ""),
            header1.replacingOccurrences(of: "· 420 字", with: "")
        )

        var stepLine = ChatLine(id: "steps-1", kind: .steps, text: "", live: true)
        stepLine.tools = ["搜索：重庆天气"]
        let stepSummary = ChatWorkFeedback.liveStepSummary(
            line: stepLine,
            feedback: ChatWorkFeedback(owner: "u1", phase: .search)
        )
        XCTAssertTrue(stepSummary.contains("重庆天气"))
        XCTAssertFalse(stepSummary.contains("|"))

        var readStep = ChatLine(id: "steps-2", kind: .steps, text: "", live: true)
        readStep.tools = ["搜索：重庆天气", "文件：读 周末行程.md"]
        let readSummary = ChatWorkFeedback.liveStepSummary(
            line: readStep,
            feedback: ChatWorkFeedback(owner: "u1", phase: .read)
        )
        XCTAssertTrue(readSummary.hasPrefix("第 2 步 · "))
        XCTAssertTrue(readSummary.hasSuffix(" · 周末行程.md"))
        XCTAssertFalse(readSummary.contains("· 读 周末行程.md"))
    }

    private struct OrbProvider: ModelProvider {
        let fails: Bool

        func models() async throws -> [String] { [] }

        func stream(_ request: ModelRequest) -> AsyncThrowingStream<StreamEvent, Error> {
            AsyncThrowingStream { continuation in
                if fails {
                    continuation.finish(throwing: ProviderError(status: 404, "Orb test failure"))
                } else {
                    continuation.yield(.text("ready"))
                    continuation.yield(.finish(reason: "stop"))
                    continuation.finish()
                }
            }
        }
    }
}
