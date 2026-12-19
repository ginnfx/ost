import Foundation

nonisolated struct MLXChatTurn: Codable, Sendable {
    let role: String
    let content: String
}

nonisolated struct MLXAssistantMetrics: Codable, Sendable {
    var loadSeconds = 0.0
    var firstTokenSeconds = 0.0
    var elapsedSeconds = 0.0
    var promptTokens = 0
    var cachedTokens = 0
    var generatedTokens = 0
    var generationSeconds = 0.0
    var peakBytes = 0
    var activeBytes = 0
    var toolCalls = 0
    var tokensPerSecond: Double { generationSeconds > 0 ? Double(generatedTokens) / generationSeconds : 0 }
}

nonisolated enum MLXAssistantEvent: Sendable {
    case text(String)
    case activity(String)
}


nonisolated struct MLXWorkerRequest: Codable, Sendable {
    var action: String
    var directory: URL? = nil
    var key: String? = nil
    var instructions: String? = nil
    var history: [MLXChatTurn]? = nil
    var question: String? = nil
    var toolSchema: Data? = nil
    var result: String? = nil
    var maxTokens: Int? = nil
}

nonisolated struct MLXWorkerResponse: Codable, Sendable {
    var event: String
    var text: String? = nil
    var name: String? = nil
    var arguments: Data? = nil
    var metrics: MLXAssistantMetrics? = nil
}
