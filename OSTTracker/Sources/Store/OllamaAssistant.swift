import Foundation

/// Ollama's native chat protocol. Requests go only to the server explicitly configured in Settings.
struct OllamaAssistant {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func endpoint(_ address: String, path: String) throws -> URL {
        guard var components = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              components.host != nil, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/" else {
            throw Failure(message: "Enter an Ollama server URL such as http://localhost:11434, without a path or credentials.")
        }
        components.path = path
        guard let url = components.url else { throw Failure(message: "Invalid Ollama server URL.") }
        return url
    }

    static func models(at address: String) async throws -> [String] {
        var request = URLRequest(url: try endpoint(address, path: "/api/tags"))
        request.timeoutInterval = 10
        let (data, response) = try await URLSession.shared.data(for: request)
        try validate(response, data: data)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (object?["models"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.sorted()
    }

    static func validate(_ response: URLResponse, data: Data? = nil) throws {
        guard let http = response as? HTTPURLResponse else { throw Failure(message: "Invalid Ollama response.") }
        guard (200..<300).contains(http.statusCode) else {
            let object = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let detail = object?["error"] as? String
            throw Failure(message: detail ?? "Ollama returned HTTP \(http.statusCode). Check that the selected model is downloaded and supports tools.")
        }
    }

    static var toolSchema: [String: Any] { AssistantToolRegistry.schemas[0] }

    static func decodeQuery(_ arguments: [String: Any]) throws -> AssistantQuery {
        guard let name = arguments["kind"] as? String, let kind = AssistantQueryKind(rawValue: name) else {
            throw Failure(message: "Unknown library query kind.")
        }
        return AssistantQuery(kind: kind, query: arguments["query"] as? String ?? "", id: arguments["id"] as? Int ?? 0,
                              roundID: arguments["roundID"] as? Int ?? 0, sort: arguments["sort"] as? String ?? "rank",
                              offset: arguments["offset"] as? Int ?? 0)
    }

    static func respond(address: String, model: String, instructions: String,
                        history: [[String: String]], question: String, registry: AssistantToolRegistry,
                        onText: (String) -> Void, onActivity: (String) -> Void) async throws {
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure(message: "Choose a downloaded Ollama model in Settings → AI assistant.")
        }
        var messages: [[String: Any]] = [["role": "system", "content": instructions]]
        messages += history.map { $0 as [String: Any] }
        messages.append(["role": "user", "content": question])
        // Tool loops are bounded, and each result is paginated so an accidental broad query stays small.
        for _ in 0..<16 {
            try Task.checkCancellation()
            var request = URLRequest(url: try endpoint(address, path: "/api/chat"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 180
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": model, "messages": messages, "tools": AssistantToolRegistry.schemas, "stream": true,
                "options": ["temperature": 0.2, "num_ctx": 8192, "num_predict": 1536]
            ])
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            try validate(response)
            var content = ""
            var thinking = ""
            var toolCalls: [[String: Any]] = []
            var done = false
            for try await line in bytes.lines {
                try Task.checkCancellation()
                guard !line.isEmpty, let data = line.data(using: .utf8),
                      let chunk = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                if let error = chunk["error"] as? String { throw Failure(message: error) }
                if let message = chunk["message"] as? [String: Any] {
                    content += message["content"] as? String ?? ""
                    thinking += message["thinking"] as? String ?? ""
                    if let calls = message["tool_calls"] as? [[String: Any]] { toolCalls += calls }
                    if toolCalls.isEmpty { onText(content) }
                }
                if chunk["done"] as? Bool == true { done = true }
            }
            guard done else { throw Failure(message: "Ollama disconnected before completing its response. Retry the question.") }
            var message: [String: Any] = ["role": "assistant", "content": content]
            if !thinking.isEmpty { message["thinking"] = thinking }
            if !toolCalls.isEmpty { message["tool_calls"] = toolCalls }
            messages.append(message)
            if toolCalls.isEmpty {
                guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw Failure(message: "The model returned no answer. Try a tool-capable instruct model.")
                }
                onText(content)
                return
            }
            // A planning preamble is not the final answer.
            onText("")
            for call in toolCalls {
                try Task.checkCancellation()
                let function = call["function"] as? [String: Any] ?? [:]
                let name = function["name"] as? String ?? ""
                var result: String
                do {
                    guard let arguments = function["arguments"] as? [String: Any] else { throw Failure(message: "Tool arguments must be an object.") }
                    result = try await registry.execute(name: name, arguments: JSONSerialization.data(withJSONObject: arguments))
                } catch is CancellationError { throw CancellationError() }
                catch { result = AssistantLibrary.json(["error": error.localizedDescription]) }
                messages.append(["role": "tool", "tool_name": name, "content": result])
            }
            onActivity("Writing an answer from your records")
        }
        throw Failure(message: "This question needed too many lookups. Try narrowing it to one ranking, batch, or OST.")
    }
}
