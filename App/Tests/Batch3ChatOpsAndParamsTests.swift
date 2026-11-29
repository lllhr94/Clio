import AgentKit
import XCTest
@testable import Clio

@MainActor
final class Batch3ChatOpsAndParamsTests: XCTestCase {
    func testEffectiveDeletedEntryIDsCascadesDependentToolResults() {
        let call = ToolCall(id: "call_1", name: "read_file", arguments: "{}")
        var assistantWithTool = Message.assistant("Let me check")
        assistantWithTool.toolCalls = [call]
        let toolResult = Message.toolResult("ok", for: call)

        let entries: [Entry] = [
            Entry(id: "u1", at: 1000, message: .user("Check file")),
            Entry(id: "a1", at: 2000, message: assistantWithTool),
            Entry(id: "t1", at: 3000, message: toolResult),
            Entry(id: "a2", at: 4000, message: .assistant("All done")),
        ]

        let plan = TeamModel.effectiveDeletedEntryIDs(in: entries, requestedIDs: ["a1"])
        XCTAssertEqual(plan.matchedRequestedCount, 1)
        XCTAssertEqual(plan.effectiveIDs, Set(["a1", "t1"]))

        let plainPlan = TeamModel.effectiveDeletedEntryIDs(in: entries, requestedIDs: ["u1", "a2"])
        XCTAssertEqual(plainPlan.matchedRequestedCount, 2)
        XCTAssertEqual(plainPlan.effectiveIDs, Set(["u1", "a2"]))
    }

    func testEndpointProbeFormatsTTFTAndTotalLatency() {
        let okOutcome = EndpointProbe.formatOutcome(
            model: "deepseek-chat",
            stats: (text: "好", reasoningChars: 0, ttftSeconds: 0.42),
            totalSeconds: 0.85
        )
        XCTAssertTrue(okOutcome.ok)
        XCTAssertTrue(okOutcome.note.contains("首字 0.42s"))
        XCTAssertTrue(okOutcome.note.contains("总计 0.85s"))
        XCTAssertTrue(okOutcome.note.contains("好"))

        let reasoningOnly = EndpointProbe.formatOutcome(
            model: "deepseek-reasoner",
            stats: (text: "", reasoningChars: 120, ttftSeconds: 0.50),
            totalSeconds: 1.20
        )
        XCTAssertFalse(reasoningOnly.ok)
        XCTAssertTrue(reasoningOnly.note.contains("有思考内容但未返回正文"))
    }

    func testStarredModelsStoreAndExtraBodyIsolation() {
        let suiteName = "clio.test.batch3.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let ref = "ep1/gpt-4o"
        XCTAssertFalse(StarredModelsStore.isStarred(ref, defaults: defaults))
        XCTAssertTrue(StarredModelsStore.toggle(ref, defaults: defaults))
        XCTAssertTrue(StarredModelsStore.isStarred(ref, defaults: defaults))
        XCTAssertFalse(StarredModelsStore.toggle(ref, defaults: defaults))
        XCTAssertFalse(StarredModelsStore.isStarred(ref, defaults: defaults))

        ServiceExtras.setExtraBodyJSON(#"{"model":"hack","seed":99}"#, for: "ep1", defaults: defaults)
        let extra = ServiceExtras.extraBody("ep1", defaults: defaults)
        XCTAssertNil(extra["model"])
        XCTAssertEqual(extra["seed"]?.int, 99)
    }

    func testSpeechPlayerEndpointURLAndOriginIsolatedVaultKeys() {
        let baseV1 = URL(string: "https://api.openai.com/v1")!
        XCTAssertEqual(
            SpeechPlayer.speechEndpointURL(from: baseV1).absoluteString,
            "https://api.openai.com/v1/audio/speech"
        )
        let alreadyFull = URL(string: "https://api.openai.com/v1/audio/speech")!
        XCTAssertEqual(
            SpeechPlayer.speechEndpointURL(from: alreadyFull).absoluteString,
            "https://api.openai.com/v1/audio/speech"
        )

        let originA = SpeechPlayer.vaultKey(for: URL(string: "https://api.openai.com/v1")!)
        let originB = SpeechPlayer.vaultKey(for: URL(string: "https://tts.example.com/v1")!)
        XCTAssertNotNil(originA)
        XCTAssertNotEqual(originA, originB)
        XCTAssertTrue(originA?.hasPrefix("voice-tts-key-") == true)
    }

    func testChatExportMarkdownSanitizesTitleAndFormatsMessages() throws {
        let items = [
            ChatExportEngine.MessageItem(isUser: true, speaker: "我", time: "2026-11-29 14:00", text: "你好", tools: [], photoRefs: []),
            ChatExportEngine.MessageItem(isUser: false, speaker: "小克", time: "2026-11-29 14:01", text: "你好呀！", tools: ["读文件"], photoRefs: []),
        ]
        let url = try XCTUnwrap(ChatExportEngine.exportMarkdown(title: "测试/导出:记录", items: items))
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertEqual(url.pathExtension, "md")
        XCTAssertFalse(url.lastPathComponent.contains("/"))
        let content = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(content.contains("# 测试/导出:记录"))
        XCTAssertTrue(content.contains("## 我 · 2026-11-29 14:00"))
        XCTAssertTrue(content.contains("## 小克 · 2026-11-29 14:01"))
        XCTAssertTrue(content.contains("> 做了：读文件"))
    }
}
