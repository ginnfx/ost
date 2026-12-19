import Foundation
import FoundationModels

nonisolated enum AssistantModelID: String, Codable, CaseIterable, Identifiable, Sendable {
    case qwen9b = "mlx", qwen4b = "mlx4b", apple, ollama
    var id: String { rawValue }
    var title: String {
        switch self {
        case .qwen9b: "Qwen3.5 9B — Powerful"
        case .qwen4b: "Qwen3.5 4B — Balanced"
        case .apple: "Apple Foundation Models — Efficient"
        case .ollama: "Ollama — Legacy"
        }
    }
    var shortTitle: String {
        switch self { case .qwen9b: "Qwen 9B · Local"; case .qwen4b: "Qwen 4B · Local"; case .apple: "Apple · System"; case .ollama: "Ollama" }
    }
    var isQwen: Bool { self == .qwen9b || self == .qwen4b }
    static var selectable: [Self] {
        #if os(macOS)
        [.qwen9b, .qwen4b, .apple]
        #else
        [.apple, .ollama]
        #endif
    }
}

struct AssistantGenerationRequest {
    let question: String
    let instructions: String
    let history: [[String: String]]
    let conversationKey: String
    var casual: Bool = false
}

@MainActor
protocol AssistantModelProvider {
    var identifier: AssistantModelID { get }
    var unavailableReason: String? { get }
    func generate(_ request: AssistantGenerationRequest, tools: AssistantToolRegistry,
                  event: @escaping @MainActor @Sendable (MLXAssistantEvent) -> Void) async throws -> String
    func release() async
}

@MainActor
final class AppleAssistantProvider: AssistantModelProvider {
    let identifier = AssistantModelID.apple
    private var session: LanguageModelSession?
    var unavailableReason: String? {
        switch SystemLanguageModel.default.availability {
        case .available: SystemLanguageModel.default.supportsLocale() ? nil : "Apple Intelligence doesn’t support this language."
        case .unavailable(.appleIntelligenceNotEnabled): "Enable Apple Intelligence in System Settings to use this model."
        case .unavailable(.deviceNotEligible): "Apple Intelligence is not supported on this device."
        case .unavailable(.modelNotReady): "Apple’s model is still preparing. Try again later."
        case .unavailable: "Apple’s model is currently unavailable."
        @unknown default: "Apple’s model is unavailable on this system."
        }
    }
    func release() async { session = nil }
    func generate(_ request: AssistantGenerationRequest, tools: AssistantToolRegistry,
                  event: @escaping @MainActor @Sendable (MLXAssistantEvent) -> Void) async throws -> String {
        let query = OSTLibraryTool { args in try await tools.executeQuery(args) }
        let change = AssistantChangeTool { args in try await tools.propose(args) }
        let recent = request.history.map { "\($0["role"] ?? "user"): \($0["content"] ?? "")" }.joined(separator: "\n")
        let prompt = "Recent chat:\n\(recent)\nQuestion: \(request.question)"
        do { try await stream(request.instructions, prompt, tools: request.casual ? [] : [query, change], event: event) }
        catch where Self.isContextError(error) {
            try Task.checkCancellation()
            event(.activity("Rebuilding Apple’s context; the visible chat is retained"))
            let evidence = String(tools.library.evidence.suffix(1).joined().prefix(1500))
            try await stream(request.instructions, "Recent chat: \(String(recent.suffix(500)))\nQuestion: \(request.question)\nRetrieved data: \(evidence)", tools: [query, change], event: event)
        }
        return "Apple · on-device"
    }
    private func stream(_ instructions: String, _ prompt: String, tools: [any Tool],
                        event: @escaping @MainActor @Sendable (MLXAssistantEvent) -> Void) async throws {
        let current = LanguageModelSession(tools: tools, instructions: instructions)
        session = current
        defer { session = nil }
        for try await snapshot in current.streamResponse(to: prompt, options: GenerationOptions(maximumResponseTokens: 600)) {
            try Task.checkCancellation()
            event(.text(snapshot.content))
        }
    }
    static func isContextError(_ error: Error) -> Bool {
        #if compiler(>=6.4)  // the type is new in the 27 SDKs
        if #available(macOS 27, iOS 27, *), let value = error as? LanguageModelError, case .contextSizeExceeded = value { return true }
        #endif
        if let value = error as? LanguageModelSession.GenerationError, case .exceededContextWindowSize = value { return true }
        return false
    }
}

@MainActor
final class QwenAssistantProvider: AssistantModelProvider {
    let identifier: AssistantModelID
    init(_ identifier: AssistantModelID) { self.identifier = identifier }
    var unavailableReason: String? {
        #if os(macOS)
        MLXAssistantConfiguration.isInstalled(at: MLXAssistantConfiguration.directory(for: identifier)) ? nil : "\(identifier.shortTitle) is not installed or its model folder is incomplete. Check AI settings."
        #else
        "Native Qwen inference runs on the Mac."
        #endif
    }
    func release() async {
        #if os(macOS)
        await MLXAssistantClient.shared.unload()
        #endif
    }
    func generate(_ request: AssistantGenerationRequest, tools: AssistantToolRegistry,
                  event: @escaping @MainActor @Sendable (MLXAssistantEvent) -> Void) async throws -> String {
        #if os(macOS)
        let metrics = try await MLXAssistantClient.shared.respond(directory: MLXAssistantConfiguration.directory(for: identifier),
            key: request.conversationKey, instructions: request.instructions,
            history: request.history.map { MLXChatTurn(role: $0["role"] ?? "user", content: $0["content"] ?? "") },
            question: request.question, toolSchema: request.casual ? Data("[]".utf8) : tools.schemaData,
            maxTokens: request.casual ? 96 : 1024,
            dispatch: { name, data in try await tools.execute(name: name, arguments: data) }, event: { update in await event(update) })
        return String(format: "MLX · %.1f tokens/s · %.1f GB peak · %d cached tokens", metrics.tokensPerSecond, Double(metrics.peakBytes) / 1e9, metrics.cachedTokens)
        #else
        throw AssistantToolError.message("Native Qwen inference is available on Mac.")
        #endif
    }
}

@MainActor
final class LegacyOllamaProvider: AssistantModelProvider {
    let identifier = AssistantModelID.ollama
    var unavailableReason: String? { nil }
    func release() async {}
    func generate(_ request: AssistantGenerationRequest, tools: AssistantToolRegistry,
                  event: @escaping @MainActor @Sendable (MLXAssistantEvent) -> Void) async throws -> String {
        try await OllamaAssistant.respond(address: UserDefaults.standard.string(forKey: ListeningAssistantPreferences.ollamaURLKey) ?? ListeningAssistantPreferences.defaultOllamaURL,
            model: UserDefaults.standard.string(forKey: ListeningAssistantPreferences.ollamaModelKey) ?? ListeningAssistantPreferences.defaultOllamaModel,
            instructions: request.instructions, history: request.history, question: request.question, registry: tools,
            onText: { event(.text($0)) }, onActivity: { event(.activity($0)) })
        return "Ollama"
    }
}

nonisolated extension MLXAssistantConfiguration {
    static func directory(for model: AssistantModelID) -> URL {
        if model == .qwen9b { return directory }
        let saved = UserDefaults.standard.string(forKey: smallDirectoryKey) ?? ""
        return saved.isEmpty ? defaultDirectory.deletingLastPathComponent().appending(path: "Qwen3.5-4B-4bit", directoryHint: .isDirectory)
            : URL(fileURLWithPath: (saved as NSString).expandingTildeInPath, isDirectory: true)
    }
}
