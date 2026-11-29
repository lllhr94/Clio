import XCTest
@testable import AgentKit

final class ProviderDocumentAndParamsTests: XCTestCase {
    func testExtraBodySanitizerBlocksProtectedKeysAndKeepsCustomFields() {
        let report = ExtraBodySanitizer.parseJSONObject("""
        {
          "model": "hijacked-model",
          "messages": [],
          "tools": [],
          "stream": false,
          "thinking": {"type": "disabled"},
          "seed": 42,
          "user": "clio-test",
          "repetition_penalty": 1.05
        }
        """)

        XCTAssertTrue(report.isValid)
        XCTAssertNil(report.accepted["model"])
        XCTAssertNil(report.accepted["messages"])
        XCTAssertNil(report.accepted["tools"])
        XCTAssertNil(report.accepted["stream"])
        XCTAssertNil(report.accepted["thinking"])
        XCTAssertEqual(report.accepted["seed"]?.int, 42)
        XCTAssertEqual(report.accepted["user"], .string("clio-test"))
        XCTAssertEqual(report.accepted["repetition_penalty"]?.double, 1.05)
        XCTAssertTrue(report.strippedKeys.contains("model"))
        XCTAssertTrue(report.strippedKeys.contains("thinking"))
    }

    func testExtraBodySanitizerRejectsMalformedAndNonObjectJSON() {
        let malformed = ExtraBodySanitizer.parseJSONObject("{bad json")
        XCTAssertFalse(malformed.isValid)
        XCTAssertNotNil(malformed.errorMessage)

        let arrayJSON = ExtraBodySanitizer.parseJSONObject("[1, 2, 3]")
        XCTAssertFalse(arrayJSON.isValid)
        XCTAssertNotNil(arrayJSON.errorMessage)
    }

    func testOpenAIProviderSerializesSamplingParamsAndSafeExtraBody() {
        let provider = OpenAIProvider(baseURL: URL(string: "https://api.openai.com/v1")!, apiKey: "test-key")
        let req = ModelRequest(
            model: "gpt-4o",
            system: "sys",
            messages: [.user("hi")],
            temperature: 0.7,
            topP: 0.9,
            frequencyPenalty: 0.3,
            presencePenalty: 0.5,
            extraBody: [
                "model": .string("evil"),
                "seed": .number(7),
            ]
        )

        let body = provider.requestBody(req)
        XCTAssertEqual(body["model"] as? String, "gpt-4o")
        XCTAssertEqual(body["temperature"] as? Double, 0.7)
        XCTAssertEqual(body["top_p"] as? Double, 0.9)
        XCTAssertEqual(body["frequency_penalty"] as? Double, 0.3)
        XCTAssertEqual(body["presence_penalty"] as? Double, 0.5)
        XCTAssertEqual((body["seed"] as? NSNumber)?.intValue, 7)
    }

    func testAnthropicProviderSerializesNativePDFAndRespectsTemperatureTopPMutualExclusion() {
        let provider = AnthropicProvider(baseURL: URL(string: "https://api.anthropic.com")!, apiKey: "test-key")
        let pdfBytes = Data("%PDF-1.4\n1 0 obj<<>>endobj\n%%EOF".utf8)
        let msg = Message.user(
            "Summarize this PDF",
            documents: [DocumentPart(filename: "report.pdf", mediaType: "application/pdf", data: pdfBytes)]
        )

        let reqWithTopPOnly = ModelRequest(
            model: "claude-sonnet-4-6",
            system: "sys",
            messages: [msg],
            temperature: nil,
            topP: 0.85,
            extraBody: ["metadata": .object(["user_id": .string("u1")]), "system": .string("override")]
        )
        let body = provider.requestBody(reqWithTopPOnly)
        XCTAssertEqual(body["top_p"] as? Double, 0.85)
        XCTAssertNil(body["temperature"])
        XCTAssertNotNil(body["metadata"])
        // Protected key "system" must not be overwritten by extraBody
        XCTAssertNotEqual(body["system"] as? String, "override")

        // Verify native PDF document block was serialized
        let turns = body["messages"] as? [[String: Any]] ?? []
        let content = turns.first?["content"] as? [[String: Any]] ?? []
        let docBlock = content.first { ($0["type"] as? String) == "document" }
        XCTAssertNotNil(docBlock)
        let source = docBlock?["source"] as? [String: Any]
        XCTAssertEqual(source?["media_type"] as? String, "application/pdf")
        XCTAssertEqual(source?["data"] as? String, pdfBytes.base64EncodedString())

        // When temperature is also set, Anthropic omits top_p to prevent 400 conflict
        let reqBoth = ModelRequest(
            model: "claude-sonnet-4-6",
            system: "sys",
            messages: [.user("hi")],
            temperature: 0.5,
            topP: 0.9
        )
        let bodyBoth = provider.requestBody(reqBoth)
        XCTAssertEqual(bodyBoth["temperature"] as? Double, 0.5)
        XCTAssertNil(bodyBoth["top_p"])
    }

    func testOpenAIResponsesProviderSerializesNativePDFInputFile() {
        let provider = OpenAIResponsesProvider(baseURL: URL(string: "https://api.openai.com/v1")!, apiKey: "test-key")
        let pdfBytes = Data("%PDF-1.4\n%%EOF".utf8)
        let msg = Message.user(
            "Read PDF",
            documents: [DocumentPart(filename: "paper.pdf", data: pdfBytes)]
        )
        let req = ModelRequest(
            model: "gpt-4.1",
            system: "sys",
            messages: [msg],
            topP: 0.8,
            extraBody: ["service_tier": .string("default"), "input": .string("bad")]
        )

        let body = provider.requestBody(req)
        XCTAssertEqual(body["top_p"] as? Double, 0.8)
        XCTAssertEqual(body["service_tier"] as? String, "default")

        let inputItems = body["input"] as? [[String: Any]] ?? []
        let userTurn = inputItems.first { ($0["role"] as? String) == "user" }
        let parts = userTurn?["content"] as? [[String: Any]] ?? []
        let filePart = parts.first { ($0["type"] as? String) == "input_file" }
        XCTAssertEqual(filePart?["filename"] as? String, "paper.pdf")
        XCTAssertEqual(filePart?["file_data"] as? String, "data:application/pdf;base64,\(pdfBytes.base64EncodedString())")
    }
}
