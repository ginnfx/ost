#if os(macOS)
import Foundation

/// A native helper isolates Metal allocations and makes an out-of-memory model exit recoverable.
actor MLXAssistantClient {
    static let shared = MLXAssistantClient()
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var busy = false
    private var retiring: [Process] = []

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func unload() async {
        guard !busy else { return }
        discardWorker()
        await waitForRetiring()
    }

    private func waitForRetiring() async {
        let previous = retiring
        retiring = []
        for process in previous {
            await Task.detached { process.waitUntilExit() }.value
        }
    }

    func resetConversation() {
        guard !busy, process?.isRunning == true else { return }
        try? send(MLXWorkerRequest(action: "reset"))
    }

    private func discardWorker() {
        if let process, process.isRunning { process.terminate(); retiring.append(process) }
        try? input?.close()
        try? output?.close()
        input = nil; output = nil; process = nil
    }

    private func ensureWorker() async throws -> Process {
        if let process, process.isRunning { return process }
        discardWorker()
        await waitForRetiring()
        try Task.checkCancellation()
        let executable = Bundle.main.bundleURL.appending(path: "Contents/MacOS/OSTAssistantWorker")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw Failure(message: "The MLX helper is missing from this build. Rebuild or reinstall OSTTracker.")
        }
        let process = Process()
        let toWorker = Pipe()
        let fromWorker = Pipe()
        process.executableURL = executable
        process.standardInput = toWorker
        process.standardOutput = fromWorker
        process.standardError = FileHandle.standardError
        try process.run()
        self.process = process
        input = toWorker.fileHandleForWriting
        output = fromWorker.fileHandleForReading
        return process
    }

    private func send(_ request: MLXWorkerRequest) throws {
        guard let input else { throw Failure(message: "The MLX helper disconnected.") }
        var data = try JSONEncoder().encode(request)
        data.append(10)
        try input.write(contentsOf: data)
    }

    func respond(directory: URL, key: String, instructions: String, history: [MLXChatTurn], question: String,
                 toolSchema: Data, maxTokens: Int = 1024,
                 dispatch: @escaping @Sendable (String, Data) async throws -> String,
                 event: @escaping @Sendable (MLXAssistantEvent) async -> Void) async throws -> MLXAssistantMetrics {
        guard !busy else { throw Failure(message: "The local model is finishing its previous request. Try again shortly.") }
        busy = true
        defer { busy = false }
        do {
            let process = try await ensureWorker()
            guard let output else { throw Failure(message: "The MLX helper could not connect.") }
            return try await withTaskCancellationHandler {
                try send(MLXWorkerRequest(action: "generate", directory: directory, key: key,
                    instructions: instructions, history: history, question: question, toolSchema: toolSchema, maxTokens: maxTokens))
                // FileHandle.bytes uses a shared Foundation IO actor. Another long-lived
                // sidecar pipe can block that actor, starving this pipe before a tool reply.
                let (stream, continuation) = AsyncStream<Data>.makeStream()
                output.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty { continuation.finish() }
                    else { continuation.yield(data) }
                }
                defer { output.readabilityHandler = nil; continuation.finish() }
                var pending = Data()
                for await chunk in stream {
                    try Task.checkCancellation()
                    pending.append(chunk)
                    while let newline = pending.firstIndex(of: 10) {
                        let line = Data(pending[..<newline])
                        pending.removeSubrange(...newline)
                        if line.isEmpty { continue }
                        let response = try JSONDecoder().decode(MLXWorkerResponse.self, from: line)
                        switch response.event {
                        case "text": await event(.text(response.text ?? ""))
                        case "activity": await event(.activity(response.text ?? "Working"))
                        case "tool":
                            let result: String
                            do { result = try await dispatch(response.name ?? "", response.arguments ?? Data()) }
                            catch is CancellationError { throw CancellationError() }
                            catch { result = "Tool failed: \(error.localizedDescription)" }
                            try send(MLXWorkerRequest(action: "toolResult", result: result))
                        case "done":
                            guard let metrics = response.metrics else { throw Failure(message: "Missing MLX performance information.") }
                            return metrics
                        case "error": throw Failure(message: response.text ?? "Local model failed.")
                        default: throw Failure(message: "Unexpected response from the local model.")
                        }
                    }
                }
                try Task.checkCancellation()
                throw Failure(message: "The Qwen model helper stopped, possibly due to memory pressure. Your OST data is safe. Free some memory and retry, or choose Apple/Ollama in AI settings.")
            } onCancel: {
                // SIGTERM also interrupts a stalled Metal submission; the app never shares its heap.
                if process.isRunning { process.terminate() }
            }
        } catch {
            discardWorker()
            throw error
        }
    }
}
#endif
