#if os(macOS)
import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import Tokenizers

/// One model and one generation at a time, off the UI actor. The official Qwen implementation
/// supplies fused/compiled decode kernels and excludes unused vision/MTP weights during loading.
actor MLXAssistantEngine {
    static let shared = MLXAssistantEngine()
    private var model: ModelContainer?
    private var session: ChatSession?
    private var loadedDirectory: URL?
    private var sessionKey = ""
    private var sessionInstructions = ""
    private var contextTokens = 0
    private var busy = false
    private var idleRelease: Task<Void, Never>?

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private nonisolated static func schemaValue(_ value: JSONValue) -> any Sendable {
        switch value {
        case .null: NSNull()
        case .bool(let value): value
        case .int(let value): value
        case .double(let value): value
        case .string(let value): value
        case .array(let value): value.map { schemaValue($0) }
        case .object(let value): value.mapValues { schemaValue($0) }
        }
    }

    func unload() {
        guard !busy else { return }
        idleRelease?.cancel()
        idleRelease = nil
        session = nil
        model = nil
        loadedDirectory = nil
        contextTokens = 0
        Memory.clearCache()
    }

    func resetConversation() {
        guard !busy else { return }
        session = nil
        contextTokens = 0
        Memory.clearCache()
    }

    func respond(directory: URL, key: String, instructions: String, history: [MLXChatTurn], question: String,
                 toolSchema: Data, optimized: Bool = true, maxTokens: Int = 1024,
                 dispatch: @escaping @Sendable (String, Data) async throws -> String,
                 event: @escaping @Sendable (MLXAssistantEvent) async -> Void) async throws -> MLXAssistantMetrics {
        guard !busy else { throw Failure(message: "The local model is finishing its previous request. Try again in a moment.") }
        busy = true
        idleRelease?.cancel()
        let start = Date()
        var metrics = MLXAssistantMetrics()
        defer {
            busy = false
            // Retain warm weights for follow-ups, then return memory to the rest of the app.
            idleRelease = Task { [weak self] in
                try? await Task.sleep(for: .seconds(120))
                guard !Task.isCancelled else { return }
                await self?.unload()
            }
        }
        do {
            if model == nil || loadedDirectory != directory {
                session = nil
                model = nil
                Memory.clearCache()
                guard MLXAssistantConfiguration.isInstalled(at: directory) else {
                    throw Failure(message: "The Qwen checkpoint is not fully installed. Check the model folder in Settings → AI assistant.")
                }
                await event(.activity("Loading \(directory.lastPathComponent)"))
                // Small recycled-buffer pool prevents prefill intermediates from remaining resident.
                Memory.cacheLimit = optimized ? 32 * 1024 * 1024 : 256 * 1024 * 1024
                let loadStart = Date()
                model = try await LLMModelFactory.shared.loadContainer(from: directory, using: OSTTokenizerLoader())
                loadedDirectory = directory
                metrics.loadSeconds = Date().timeIntervalSince(loadStart)
                Memory.clearCache()
            }
            guard let model else { throw Failure(message: "The MLX model could not be loaded.") }
            Memory.cacheLimit = optimized ? 32 * 1024 * 1024 : 256 * 1024 * 1024
            Memory.peakMemory = 0
            let schemas = try JSONDecoder().decode([[String: JSONValue]].self, from: toolSchema)
            let tools: [ToolSpec] = schemas.map { $0.mapValues { Self.schemaValue($0) } }
            let prefill = PrefillParameters(stepSize: optimized ? 128 : 512, progress: { processed, total in
                let percent = total > 0 ? min(100, processed * 100 / total) : 100
                Task { await event(.activity("Reading library context · \(percent)%")) }
            })
            let parameters = GenerateParameters(maxTokens: maxTokens,
                kvBits: optimized ? 4 : nil, kvGroupSize: 64, quantizedKVStart: 0,
                temperature: 0.2, topP: 0.9, prefill: prefill)
            // Compact by rebuilding from actual recent exchanges before the attention cache grows large.
            // Hybrid GDN recurrent state cannot be trimmed like a normal Transformer cache.
            if session == nil || sessionKey != key || sessionInstructions != instructions || contextTokens > 4000 || !optimized {
                session = nil
                Memory.clearCache()
                let restored = history.map { turn in
                    turn.role == "assistant" ? Chat.Message.assistant(turn.content) : Chat.Message.user(turn.content)
                }
                session = ChatSession(model, instructions: instructions, history: restored,
                    generateParameters: parameters, additionalContext: ["enable_thinking": false], tools: tools)
                sessionKey = key
                sessionInstructions = instructions
                contextTokens = 0
            }
            guard let session else { throw Failure(message: "Could not create an MLX chat session.") }
            session.generateParameters = parameters
            let budget = MLXToolBudget()
            session.toolDispatch = { call in
                try Task.checkCancellation()
                try await budget.admit()
                await event(.text(""))
                await event(.activity("Looking up library records"))
                let data = try JSONEncoder().encode(call.function.arguments)
                let result = try await dispatch(call.function.name, data)
                await budget.record(bytes: result.utf8.count)
                return result
            }
            await event(.activity("Reading your question"))
            FileHandle.standardError.write(Data("MLX active bytes: \(Memory.activeMemory); recommended GPU working set: \(GPU.maxRecommendedWorkingSetBytes() ?? 0)\n".utf8))
            var text = ""
            var lastUpdate = Date.distantPast
            var firstToken: Date?
            var nextChunkStartsAnswer = false
            var reachedLimit = false
            let recommended = GPU.maxRecommendedWorkingSetBytes() ?? Int(ProcessInfo.processInfo.physicalMemory / 2)
            let residencyBytes = min(recommended, Memory.activeMemory + 128 * 1024 * 1024)
            let ticket = WiredFixedPolicy(limit: residencyBytes).ticket(size: residencyBytes)
            if optimized { _ = await ticket.start() }
            do {
                for try await item in session.streamDetails(to: question) {
                    try Task.checkCancellation()
                    switch item {
                    case .chunk(let chunk):
                        if nextChunkStartsAnswer { text = ""; nextChunkStartsAnswer = false }
                        if firstToken == nil { firstToken = Date() }
                        text += chunk
                        if Date().timeIntervalSince(lastUpdate) >= 0.05 {
                            await event(.text(text))
                            lastUpdate = Date()
                        }
                    case .info(let info):
                        nextChunkStartsAnswer = true
                        reachedLimit = info.stopReason == .length
                        metrics.promptTokens += info.promptTokenCount
                        metrics.cachedTokens += info.cachedPromptTokenCount
                        metrics.generatedTokens += info.generationTokenCount
                        metrics.generationSeconds += info.generateTime
                        contextTokens = info.totalPromptTokenCount + info.generationTokenCount
                        if info.stopReason == .cancelled { throw CancellationError() }
                    case .toolCall:
                        text = ""
                        await event(.text(""))
                    case .rejectedToolCall:
                        throw Failure(message: "The model produced an invalid tool request. Try a more specific question.")
                    }
                }
            } catch {
                if optimized { _ = await ticket.end() }
                throw error
            }
            if optimized { _ = await ticket.end() }
            try Task.checkCancellation()
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure(message: "The local model returned no answer. Try a more specific question.")
            }
            if reachedLimit { text += "\n\n_Response reached the local output limit. Ask to continue for more._" }
            await event(.text(text))
            metrics.firstTokenSeconds = firstToken?.timeIntervalSince(start) ?? 0
            metrics.elapsedSeconds = Date().timeIntervalSince(start)
            metrics.peakBytes = Memory.peakMemory
            metrics.activeBytes = Memory.activeMemory
            metrics.toolCalls = await budget.calls
            // Do not retain the previous app snapshot or callbacks after completing a request.
            session.toolDispatch = nil
            Memory.clearCache()
            return metrics
        } catch {
            // A stopped or failed generation must not carry partial tool calls into the next one.
            session = nil
            contextTokens = 0
            Memory.clearCache()
            throw error
        }
    }
}

private actor MLXToolBudget {
    private(set) var calls = 0
    private var bytes = 0
    func admit() throws {
        guard calls < 16, bytes < 14000 else {
            throw MLXAssistantEngine.Failure(message: "This question needs more lookups than fit in one local response. Narrow it to an OST, batch, or ranking.")
        }
        calls += 1
    }
    func record(bytes: Int) { self.bytes += bytes }
}
#endif
