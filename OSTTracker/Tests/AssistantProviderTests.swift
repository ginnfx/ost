import Foundation
import Testing
@testable import OSTTracker

@MainActor private final class MockAssistantProvider: AssistantModelProvider {
    let identifier: AssistantModelID
    var unavailableReason: String?
    var releases = 0
    var requests: [AssistantGenerationRequest] = []
    var delay = false
    init(_ identifier: AssistantModelID) { self.identifier = identifier }
    func release() async { releases += 1 }
    func generate(_ request: AssistantGenerationRequest, tools: AssistantToolRegistry,
                  event: @escaping @MainActor @Sendable (MLXAssistantEvent) -> Void) async throws -> String {
        requests.append(request)
        event(.text("Fixture answer"))
        if delay { try await Task.sleep(for: .seconds(10)) }
        return "Mock"
    }
}

@Suite("Assistant providers") @MainActor
struct AssistantProviderTests {
    @Test func threeLocalChoices() {
        #expect(AssistantModelID.selectable.contains(.qwen9b))
        #expect(AssistantModelID.selectable.contains(.qwen4b))
        #expect(AssistantModelID.selectable.contains(.apple))
        #expect(MLXAssistantConfiguration.directory(for: .qwen9b) != MLXAssistantConfiguration.directory(for: .qwen4b))
    }
    @Test func greetingUsesShortModelPathWithoutInterceptingRealQuestions() async {
        let provider = MockAssistantProvider(.qwen4b)
        let assistant = ListeningAssistant(providers: [.qwen4b: provider], initialModel: .qwen4b)
        assistant.ask("Hi!", store: AppStore())
        await assistant.waitForCurrentResponse()
        #expect(provider.requests.first?.casual == true)
        #expect(assistant.messages.last?.text == "Fixture answer")
        #expect(!ListeningAssistant.isCasualGreeting("Hi, what is the highest rated OST?"))
        #expect(!ListeningAssistant.isCasualGreeting("hello there, list the roster"))
    }
    @Test func switchingKeepsChatAndReleasesOldModel() async {
        let big = MockAssistantProvider(.qwen9b), small = MockAssistantProvider(.qwen4b)
        let assistant = ListeningAssistant(providers: [.qwen9b: big, .qwen4b: small], initialModel: .qwen9b)
        let store = AppStore()
        assistant.ask("Read the roster", store: store)
        await assistant.waitForCurrentResponse()
        let before = assistant.messages
        await assistant.selectModel(.qwen4b)
        #expect(assistant.messages == before)
        #expect(big.releases == 1 && assistant.activeModel == .qwen4b)
        assistant.ask("And the missing votes?", store: store)
        await assistant.waitForCurrentResponse()
        #expect(small.requests.first?.history.contains(where: { $0["content"] == "Fixture answer" }) == true)
    }
    @Test func switchingCancelsAndLabelsPartialReply() async {
        let big = MockAssistantProvider(.qwen9b), apple = MockAssistantProvider(.apple)
        big.delay = true
        let assistant = ListeningAssistant(providers: [.qwen9b: big, .apple: apple], initialModel: .qwen9b)
        assistant.ask("A long request", store: AppStore())
        await Task.yield()
        await assistant.selectModel(.apple)
        #expect(assistant.messages.first?.text == "A long request")
        #expect(assistant.activeModel == .apple)
        #expect(big.releases == 1)
    }
    @Test func unavailableDoesNotFallBackOrLoseChat() async {
        let apple = MockAssistantProvider(.apple), small = MockAssistantProvider(.qwen4b)
        small.unavailableReason = "Missing checkpoint"
        let assistant = ListeningAssistant(providers: [.apple: apple, .qwen4b: small], initialModel: .apple)
        assistant.ask("Hello", store: AppStore()); await assistant.waitForCurrentResponse()
        let before = assistant.messages
        await assistant.selectModel(.qwen4b)
        #expect(assistant.state == .unavailable("Missing checkpoint"))
        #expect(assistant.activeModel == .qwen4b && assistant.messages == before)
    }
    @Test func registryRejectsUnknownAndInvalidTools() async throws {
        let store = AppStore()
        let registry = AssistantToolRegistry(library: AssistantLibrary(leaderboard: []), store: store)
        let unknown = try await registry.execute(name: "execute_swift", arguments: Data("{}".utf8))
        #expect(unknown.contains("Unknown tool"))
        let invalid = try await registry.execute(name: "query_library", arguments: Data(#"{"kind":"roster","offset":-1}"#.utf8))
        #expect(invalid.contains("Invalid query"))
        #expect(AssistantToolRegistry.descriptors.map(\.permission) == [.read, .proposeWrite])
        #expect(AssistantToolRegistry.schemas.count == 2)
    }
}
