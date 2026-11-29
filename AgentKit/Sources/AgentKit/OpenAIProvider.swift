import Foundation

/// Chat Completions, as DeepSeek, OpenAI and most other services speak it.
public struct OpenAIProvider: ModelProvider {
    public var baseURL: String
    public var apiKey: String
    /// How this service wants to hear about thinking.
    public var style: ThinkingStyle
    public var customHeaders: [String: String]
    public var networkScope: String
    var fixedRoute: Bool

    public init(
        baseURL: String,
        apiKey: String,
        style: ThinkingStyle? = nil,
        fixedRoute: Bool = false,
        customHeaders: [String: String] = [:],
        networkScope: String = "default"
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.style = style ?? ThinkingStyle.guess(baseURL: baseURL)
        self.fixedRoute = fixedRoute
        self.customHeaders = customHeaders
        self.networkScope = networkScope
    }

    func effectiveContractKey(for model: String, endpointURL: URL? = nil) -> EndpointContractKey {
        let resolvedURL = endpointURL ?? (try? HTTP.endpoint(baseURL, "/chat/completions"))
        let route = resolvedURL?.path.isEmpty == false ? resolvedURL!.path : "/chat/completions"
        return EndpointContractKey(origin: baseURL, protocolKind: "openai", route: route, modelID: model)
    }

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<StreamEvent, Error> {
        do {
            let url = try HTTP.endpoint(baseURL, "/chat/completions")
            let derivedContract = effectiveContractKey(for: request.model, endpointURL: url)
            if let supplied = request.contractKey, !supplied.matches(derivedContract) {
                throw ProviderError("请求契约与当前服务地址或协议不匹配，已阻止发送。")
            }
            if case .missingOrIncompatible(let reason) = Self.verifyContinuation(
                request.messages,
                style: style,
                contractKey: derivedContract,
                speakerOrThreadID: request.speakerOrThreadID,
                hasTools: !request.tools.isEmpty
            ) {
                throw ProviderError(reason)
            }
            var boundRequest = request
            boundRequest.contractKey = derivedContract
            var http = URLRequest(url: url)
            http.httpMethod = "POST"
            http.setValue("application/json", forHTTPHeaderField: "Content-Type")
            http.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            var mergedHeaders = customHeaders
            for (k, v) in request.customHeaders { mergedHeaders[k] = v }
            HTTP.applyNonSecretHeaders(mergedHeaders, to: &http)
            http.httpBody = try HTTP.json(Self.body(boundRequest, style: style))
            return Self.splittingThoughts(
                HTTP.stream(
                    http,
                    acceptsJSON: true,
                    session: nil,
                    scope: networkScope,
                    rejectAllRedirects: fixedRoute,
                    timeouts: request.streamTimeouts,
                    decode: Self.decode
                )
            )
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
    }

    public func models() async throws -> [String] { try await catalog().ids }

    /// The models a service lists, and the context window it reports for each where it says (relays such as
    /// OpenRouter or one-api write it under different names). A reported window beats Clio's guess from the name.
    public func catalog() async throws -> (ids: [String], windows: [String: Int]) {
        var http = URLRequest(url: try HTTP.endpoint(baseURL, "/models"))
        http.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        HTTP.applyNonSecretHeaders(customHeaders, to: &http)
        let list = try await HTTP.get(http, session: nil, scope: networkScope, rejectAllRedirects: fixedRoute)
        var windows: [String: Int] = [:]
        var ids: [String] = []
        for entry in list["data"]?.array ?? [] {
            guard let id = entry["id"]?.string else { continue }
            ids.append(id)
            if let window = Self.reportedWindow(entry) { windows[id] = window }
        }
        return (ids.sorted(), windows)
    }

    static func reportedWindow(_ entry: JSONValue) -> Int? {
        let names = ["context_length", "context_window", "max_context_length", "max_model_len", "max_input_tokens",
                     "input_token_limit", "inputTokenLimit", "max_context_tokens"]
        for name in names {
            if let value = entry[name]?.int, value >= 1024 { return value }
        }
        if let value = entry["top_provider"]?["context_length"]?.int, value >= 1024 { return value }
        return nil
    }

    /// Moves thoughts written between <think> tags out of the answer, and merges split tool call headers.
    static func splittingThoughts(_ events: AsyncThrowingStream<StreamEvent, Error>) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var splitter = ThinkSplitter()
                var images = ReplyImageText()
                var toolHeaders: [Int: (id: String, name: String)] = [:]
                var activeSlotByWireIndex: [Int: Int] = [:]
                func allocateSlot(preferred: Int) -> Int {
                    if toolHeaders[preferred] == nil { return preferred }
                    var candidate = max(preferred + 1, (toolHeaders.keys.max() ?? 0) + 1)
                    while toolHeaders[candidate] != nil { candidate += 1 }
                    return candidate
                }
                func send(_ event: StreamEvent) {
                    if case .text(let text) = event {
                        for piece in images.feed(text) { continuation.yield(piece) }
                    } else {
                        continuation.yield(event)
                    }
                }
                do {
                    for try await event in events {
                        switch event {
                        case .text(let piece):
                            for split in splitter.feed(piece) { send(split) }
                        case .toolCallStart(let wireIndex, let id, let name):
                            let slot: Int
                            if let currentSlot = activeSlotByWireIndex[wireIndex], let existing = toolHeaders[currentSlot] {
                                if !id.isEmpty, !existing.id.isEmpty, id != existing.id {
                                    slot = allocateSlot(preferred: wireIndex + 1)
                                    activeSlotByWireIndex[wireIndex] = slot
                                } else {
                                    slot = currentSlot
                                }
                            } else {
                                slot = allocateSlot(preferred: wireIndex)
                                activeSlotByWireIndex[wireIndex] = slot
                            }
                            let existing = toolHeaders[slot]
                            let mergedId = !id.isEmpty ? id : (existing?.id ?? "call_\(slot)")
                            let mergedName = !name.isEmpty ? name : (existing?.name ?? "")
                            toolHeaders[slot] = (mergedId, mergedName)
                            continuation.yield(.toolCallStart(index: slot, id: mergedId, name: mergedName))
                        case .toolCallArguments(let wireIndex, let delta):
                            let slot = activeSlotByWireIndex[wireIndex] ?? wireIndex
                            continuation.yield(.toolCallArguments(index: slot, delta: delta))
                        default:
                            continuation.yield(event)
                        }
                    }
                    for split in splitter.flush() { send(split) }
                    for piece in images.flush() { continuation.yield(piece) }
                    continuation.finish()
                } catch {
                    for split in splitter.flush() { send(split) }
                    for piece in images.flush() { continuation.yield(piece) }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Verifies whether mandatory reasoning continuation for Chat Completions (e.g. DeepSeek/Kimi with tools)
    /// can be safely projected under the target contract without cross-origin/cross-speaker replay.
    public static func verifyContinuation(
        _ messages: [Message],
        style: ThinkingStyle,
        contractKey: EndpointContractKey,
        speakerOrThreadID: String? = nil,
        hasTools: Bool
    ) -> ContinuationProjectionStatus {
        guard style.echoesReasoning, hasTools, style == .deepseek || style == .kimi else {
            return .notRequired
        }
        let turnStart = messages.lastIndex(where: { $0.role == .user }) ?? 0
        for (index, message) in messages.enumerated() where index > turnStart && message.role == .assistant {
            guard let payloads = message.continuationPayloads, !payloads.isEmpty else { continue }
            let compatible = payloads.contains {
                $0.wireKind == "openai_reasoning_content"
                    && $0.isCompatible(with: contractKey, speakerOrThreadID: speakerOrThreadID)
            }
            if !compatible {
                return .missingOrIncompatible(
                    reason: "历史推理载荷来自不同的服务源站、协议或发言者，无法安全续传给当前 \(style.title) 工具轮。"
                )
            }
        }
        return .compatible
    }

    static func body(_ request: ModelRequest, style: ThinkingStyle = .effort) -> [String: Any] {
        var messages: [[String: Any]] = []
        if !request.system.isEmpty { messages.append(["role": "system", "content": request.system]) }
        // Services that echo reasoning want all of them back once tools are in play (DeepSeek refuses a tool call
        // without them); services with `echoesReasoning == false` must NEVER receive `reasoning_content`.
        let turnStart = (style.echoesReasoning && !request.tools.isEmpty) ? -1 : (request.messages.lastIndex { $0.role == .user } ?? 0)
        // Tool messages carry text only here; pictures a tool brought back follow as a user message after them.
        var held: [ImagePart] = []
        func release() {
            guard !held.isEmpty else { return }
            var parts: [[String: Any]] = held.map { image in
                ["type": "image_url", "image_url": ["url": "data:\(image.mediaType);base64,\(image.data.base64EncodedString())"]]
            }
            parts.append(["type": "text", "text": "（上面是工具带回来的图片。）"])
            messages.append(["role": "user", "content": parts])
            held = []
        }
        for (index, message) in request.messages.enumerated() {
            if message.role != .tool { release() }
            switch message.role {
            case .user:
                if message.images.isEmpty {
                    messages.append(["role": "user", "content": message.text])
                } else {
                    var parts: [[String: Any]] = message.images.map { image in
                        ["type": "image_url", "image_url": ["url": "data:\(image.mediaType);base64,\(image.data.base64EncodedString())"]]
                    }
                    if !message.text.isEmpty { parts.append(["type": "text", "text": message.text]) }
                    messages.append(["role": "user", "content": parts])
                }
            case .assistant:
                var item: [String: Any] = ["role": "assistant", "content": message.text]
                if !message.toolCalls.isEmpty {
                    item["tool_calls"] = message.toolCalls.map { call in
                        ["id": call.id, "type": "function", "function": ["name": call.name, "arguments": call.arguments.isEmpty ? "{}" : call.arguments]]
                    }
                }
                if style.echoesReasoning, index > turnStart {
                    if let payloads = message.continuationPayloads, !payloads.isEmpty {
                        // Contract-bound continuation payloads: NEVER replay without an explicit matching target contract.
                        if let target = request.contractKey {
                            let matching = payloads
                                .filter { payload in
                                    payload.wireKind == "openai_reasoning_content"
                                        && payload.isCompatible(with: target, speakerOrThreadID: request.speakerOrThreadID)
                                }
                                .sorted { $0.blockOrder < $1.blockOrder }
                            if !matching.isEmpty {
                                let combined = matching.map(\.opaqueData).joined()
                                if !combined.isEmpty { item["reasoning_content"] = combined }
                            }
                        }
                    } else if let reasoning = message.reasoning, !reasoning.isEmpty {
                        item["reasoning_content"] = reasoning
                    } else if !message.toolCalls.isEmpty, style == .deepseek || style == .kimi {
                        item["reasoning_content"] = ""
                    }
                }
                messages.append(item)
            case .tool:
                messages.append(["role": "tool", "tool_call_id": message.toolCallId ?? "", "content": message.text])
                held += message.images
            }
        }
        release()
        var body: [String: Any] = [
            "model": request.model,
            "messages": messages,
            "stream": true,
            "stream_options": ["include_usage": true],
        ]
        if let temperature = request.temperature { body["temperature"] = temperature }
        if let topP = request.topP { body["top_p"] = max(0, min(1, topP)) }
        if let frequencyPenalty = request.frequencyPenalty { body["frequency_penalty"] = max(-2, min(2, frequencyPenalty)) }
        if let presencePenalty = request.presencePenalty { body["presence_penalty"] = max(-2, min(2, presencePenalty)) }
        if let resolvedFields = request.thinkingBodyFields {
            for (field, value) in resolvedFields { body[field] = value.foundationValue }
        } else {
            for (field, value) in style.fields(request.thinking) { body[field] = value }
        }
        if let limit = request.outputLimit { body["max_tokens"] = limit }
        if !request.tools.isEmpty {
            body["tools"] = request.tools.map { tool in
                ["type": "function", "function": ["name": tool.name, "description": tool.description, "parameters": tool.parameters.any]]
            }
        }
        ExtraBodySanitizer.merge(request.extraBody, into: &body)
        return body
    }

    static func decode(_ payload: String) throws -> [StreamEvent] {
        guard let json = JSONValue.parse(payload) else { return [] }
        if let error = json["error"], error != .null {
            throw ProviderError(error["message"]?.string ?? error.compact)
        }
        var events: [StreamEvent] = []
        if let choice = json["choices"]?.array?.first {
            let delta = choice["delta"] ?? choice["message"] ?? .null
            if let reasoning = (delta["reasoning_content"] ?? delta["reasoning"])?.string, !reasoning.isEmpty {
                events.append(.reasoning(reasoning))
            }
            if let text = delta["content"]?.string, !text.isEmpty { events.append(.text(text)) }
            for part in delta["content"]?.array ?? [] {
                if let text = part["text"]?.string, !text.isEmpty { events.append(.text(text)) }
                if let image = replyImage(part) { events.append(.image(image)) }
            }
            let images = (delta["images"]?.array ?? []) + (choice["images"]?.array ?? [])
            events += images.compactMap(replyImage).map(StreamEvent.image)
            for (position, call) in (delta["tool_calls"]?.array ?? []).enumerated() {
                let index = call["index"]?.int ?? position
                let function = call["function"] ?? .null
                let id = call["id"]?.string ?? ""
                let name = function["name"]?.string ?? ""
                if !id.isEmpty || !name.isEmpty {
                    events.append(.toolCallStart(index: index, id: id, name: name))
                }
                if let arguments = function["arguments"]?.string, !arguments.isEmpty {
                    events.append(.toolCallArguments(index: index, delta: arguments))
                }
            }
            if let reason = choice["finish_reason"]?.string { events.append(.finish(reason: reason)) }
        }
        events += (json["images"]?.array ?? []).compactMap(replyImage).map(StreamEvent.image)
        if let usage = json["usage"], case .object = usage {
            // DeepSeek says prompt_cache_hit_tokens; OpenAI and most others, prompt_tokens_details.cached_tokens.
            let cached = usage["prompt_cache_hit_tokens"]?.number ?? usage["prompt_tokens_details"]?["cached_tokens"]?.number ?? 0
            events.append(.usage(input: (usage["prompt_tokens"]?.int ?? 0), output: (usage["completion_tokens"]?.int ?? 0), cached: JSONValue.number(cached).int ?? 0))
        }
        return events
    }

    private static func replyImage(_ part: JSONValue) -> ReplyImage? {
        let field = part["image_url"]
        let source = part.string ?? field?["url"]?.string ?? field?.string
        if let url = source ?? part["url"]?.string, let image = ReplyImage.source(url) { return image }
        if let base64 = part["b64_json"]?.string {
            return ReplyImage.base64(base64[...], mediaType: part["mime_type"]?.string ?? "image/png")
        }
        return nil
    }
}
