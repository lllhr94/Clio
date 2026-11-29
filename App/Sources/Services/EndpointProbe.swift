import AgentKit
import Craft
import Foundation

/// Shared connectivity and speed probe measuring TTFT (time-to-first-token), total duration,
/// and classified provider errors. Reused by both `ServicePage` ("试连 / 测速") and `CarePage` diagnostics.
enum EndpointProbe {
    struct Outcome: Equatable, Sendable {
        var ok: Bool
        var ttftSeconds: TimeInterval?
        var totalSeconds: TimeInterval
        var preview: String
        var note: String
    }

    static func run(
        endpoint: Endpoint,
        model: String,
        apiKey: String,
        timeoutSeconds: TimeInterval = 25
    ) async -> Outcome {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            return Outcome(ok: false, ttftSeconds: nil, totalSeconds: 0, preview: "", note: "不通：没有密钥。")
        }
        guard endpoint.isActiveProtocol else {
            return Outcome(
                ok: false,
                ttftSeconds: nil,
                totalSeconds: 0,
                preview: "",
                note: endpoint.disabledProtocolReason ?? "不通：协议未启用。"
            )
        }

        let started = ContinuousClock.now
        let provider = endpoint.provider(key: trimmedKey)
        let request = ModelRequest(
            model: model,
            system: "只回答一个字。",
            messages: [.user("回一个字：好")],
            extraBody: ServiceExtras.extraBody(endpoint.id),
            outputLimit: 32,
            thinking: .auto,
            customHeaders: endpoint.customNonSecretHeaders
        )

        do {
            let collected = try await withThrowingTaskGroup(of: StreamProbeStats.self) { group in
                group.addTask {
                    try await collectStream(provider: provider, request: request, started: started)
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(timeoutSeconds))
                    throw TeamError(message: "\(Int(timeoutSeconds)) 秒没回音")
                }
                let first = try await group.next()!
                group.cancelAll()
                return first
            }
            let total = durationSeconds(since: started)
            return formatOutcome(model: model, stats: collected, totalSeconds: total)
        } catch {
            let total = durationSeconds(since: started)
            let advice = Explain.model(error, service: endpoint.name)
            let detailLine = advice.detail.isEmpty ? "" : "\n\(advice.detail)"
            return Outcome(
                ok: false,
                ttftSeconds: nil,
                totalSeconds: total,
                preview: "",
                note: "不通（\(String(format: "%.2f", total))s）：\(advice.displayTitle)\(detailLine)"
            )
        }
    }

    private struct StreamProbeStats: Sendable {
        var text: String = ""
        var reasoningChars: Int = 0
        var ttftSeconds: TimeInterval? = nil
    }

    private static func collectStream(
        provider: ModelProvider,
        request: ModelRequest,
        started: ContinuousClock.Instant
    ) async throws -> StreamProbeStats {
        var stats = StreamProbeStats()
        for try await event in provider.stream(request) {
            try Task.checkCancellation()
            switch event {
            case .text(let piece):
                if !piece.isEmpty {
                    if stats.ttftSeconds == nil {
                        stats.ttftSeconds = durationSeconds(since: started)
                    }
                    stats.text += piece
                }
            case .reasoning(let piece):
                if !piece.isEmpty {
                    if stats.ttftSeconds == nil {
                        stats.ttftSeconds = durationSeconds(since: started)
                    }
                    stats.reasoningChars += piece.count
                }
            default:
                break
            }
        }
        return stats
    }

    static func formatOutcome(
        model: String,
        stats: (text: String, reasoningChars: Int, ttftSeconds: TimeInterval?),
        totalSeconds: TimeInterval
    ) -> Outcome {
        formatOutcome(
            model: model,
            stats: StreamProbeStats(text: stats.text, reasoningChars: stats.reasoningChars, ttftSeconds: stats.ttftSeconds),
            totalSeconds: totalSeconds
        )
    }

    private static func formatOutcome(model: String, stats: StreamProbeStats, totalSeconds: TimeInterval) -> Outcome {
        let trimmed = stats.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ttftPart = stats.ttftSeconds.map { String(format: "首字 %.2fs · ", $0) } ?? ""
        let totalPart = String(format: "总计 %.2fs", totalSeconds)
        if !trimmed.isEmpty {
            let preview = String(trimmed.prefix(12))
            return Outcome(
                ok: true,
                ttftSeconds: stats.ttftSeconds,
                totalSeconds: totalSeconds,
                preview: preview,
                note: "通了（\(model)）· \(ttftPart)\(totalPart) · 「\(preview)」"
            )
        }
        if stats.reasoningChars > 0 {
            return Outcome(
                ok: false,
                ttftSeconds: stats.ttftSeconds,
                totalSeconds: totalSeconds,
                preview: "",
                note: "有思考内容但未返回正文（\(model) · \(ttftPart)\(totalPart)），可调高最大输出或检查模型。"
            )
        }
        return Outcome(
            ok: false,
            ttftSeconds: stats.ttftSeconds,
            totalSeconds: totalSeconds,
            preview: "",
            note: "连通但返回空内容（\(model) · \(totalPart)）。"
        )
    }

    private static func durationSeconds(since start: ContinuousClock.Instant) -> TimeInterval {
        let elapsed = start.duration(to: ContinuousClock.now)
        return max(0, TimeInterval(elapsed.components.seconds) + TimeInterval(elapsed.components.attoseconds) / 1e18)
    }
}
