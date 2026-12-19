import Foundation

@main
struct AssistantWorker {
    static func main() async {
        let writer = WorkerWriter()
        while let line = readLine() {
            do {
                let request = try JSONDecoder().decode(MLXWorkerRequest.self, from: Data(line.utf8))
                if request.action == "reset" {
                    await MLXAssistantEngine.shared.resetConversation()
                    continue
                }
                guard request.action == "generate", let directory = request.directory,
                      let key = request.key, let instructions = request.instructions,
                      let question = request.question, let schema = request.toolSchema else {
                    throw MLXAssistantEngine.Failure(message: "Invalid native model request.")
                }
                let metrics = try await MLXAssistantEngine.shared.respond(directory: directory, key: key,
                    instructions: instructions, history: request.history ?? [], question: question, toolSchema: schema,
                    maxTokens: request.maxTokens ?? 1024, dispatch: { name, arguments in
                        try await writer.send(MLXWorkerResponse(event: "tool", name: name, arguments: arguments))
                        guard let line = readLine() else { throw CancellationError() }
                        let reply = try JSONDecoder().decode(MLXWorkerRequest.self, from: Data(line.utf8))
                        guard reply.action == "toolResult", let result = reply.result else {
                            throw MLXAssistantEngine.Failure(message: "Invalid tool reply.")
                        }
                        return result
                    }, event: { event in
                        switch event {
                        case .text(let text): try? await writer.send(MLXWorkerResponse(event: "text", text: text))
                        case .activity(let text): try? await writer.send(MLXWorkerResponse(event: "activity", text: text))
                        }
                    })
                try await writer.send(MLXWorkerResponse(event: "done", metrics: metrics))
            } catch {
                try? await writer.send(MLXWorkerResponse(event: "error", text: error.localizedDescription))
            }
        }
        await MLXAssistantEngine.shared.unload()
    }
}

private actor WorkerWriter {
    func send(_ response: MLXWorkerResponse) throws {
        var data = try JSONEncoder().encode(response)
        data.append(10)
        try FileHandle.standardOutput.write(contentsOf: data)
    }
}
