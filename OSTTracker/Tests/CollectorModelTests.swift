import Foundation
import Testing
@testable import OSTTracker

@Suite("Collector parsing")
struct CollectorModelTests {
    @Test func ratingParserAcceptsExplicitRatingsAndRejectsIncidentalNumbers() {
        #expect(CollectorRatingParser.parse("rating it 7").score == 7)
        #expect(CollectorRatingParser.parse("sora: 10/10 masterpiece").score == 10)
        #expect(CollectorRatingParser.parse("listened 10 times, rating it 7").score == 7)
        #expect(!CollectorRatingParser.parse("I listened 10 times").clear)
        #expect(CollectorRatingParser.parse("7").score == 7)
    }

    @Test func storyLabelsUseTheExistingBatchSlotOrder() {
        let lines = [CollectorOCRLine(text: "Batch 2 · OST 3", x: 0.1, y: 0.2, width: 0.4, height: 0.03, confidence: 0.95)]
        let label = CollectorOCRParser.story(lines)
        #expect(label?.batch == 2); #expect(label?.slot == 3)
        #expect(CollectorOCRParser.story([CollectorOCRLine(text: "Batch 2 · OST 0", x: 0, y: 0, width: 1, height: 1, confidence: 1)]) == nil)
    }

    @Test func scrollRequiresVerifiedInputAndNeverCompletesAtTenRows() {
        var tracker = CollectorScrollTracker()
        #expect(tracker.observe("same", loading: false, inputVerified: false) == "continue")
        for _ in 0..<12 { #expect(tracker.observe("same", loading: false, inputVerified: false) == "continue") }
        #expect(tracker.observe("same", loading: false, inputVerified: true) == "continue")
        #expect(tracker.observe("same", loading: false, inputVerified: true) == "continue")
        #expect(tracker.observe("same", loading: false, inputVerified: true) == "end_candidate")
    }
}

@Suite("Collector import")
struct CollectorImportTests {
    @Test func batchResponseDecodesTheBackendsSnakeCaseImportID() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = Data(#"{"import_id":"5f1c","applied":2,"status":"already_applied"}"#.utf8)
        let response = try decoder.decode(CollectorBatchResponse.self, from: json)
        #expect(response.importID == "5f1c")
        #expect(response.applied == 2)
    }

    @Test func onlyClientErrorsDiscardThePendingImport() {
        #expect(CollectorStore.isPermanentRejection(BackendError.badStatus(400, path: "/collector/import")))
        #expect(CollectorStore.isPermanentRejection(BackendError.badStatus(409, path: "/collector/import")))
        #expect(!CollectorStore.isPermanentRejection(BackendError.badStatus(408, path: "/collector/import")))
        #expect(!CollectorStore.isPermanentRejection(BackendError.badStatus(429, path: "/collector/import")))
        #expect(!CollectorStore.isPermanentRejection(BackendError.badStatus(500, path: "/collector/import")))
        #expect(!CollectorStore.isPermanentRejection(URLError(.notConnectedToInternet)))
    }
}

@Suite("Collector OCR rows")
struct CollectorOCRRowTests {
    private func line(_ text: String, y: Double) -> CollectorOCRLine {
        CollectorOCRLine(text: text, x: 0.1, y: y, width: 0.5, height: 0.03, confidence: 0.9)
    }

    @Test func aOneWordReplyBelowAUsernameIsItsResponse() {
        let rows = CollectorOCRParser.rows([line("kevnsitooo", y: 0.30), line("banger", y: 0.34)], people: [])
        #expect(rows.count == 1)
        #expect(rows.first?.username == "kevnsitooo")
        #expect(rows.first?.response == "banger")
    }

    @Test func aOneWordLineAfterAnAnsweredUsernameStartsTheNextRow() {
        let rows = CollectorOCRParser.rows([
            line("kevnsitooo", y: 0.30), line("rating it 7", y: 0.34),
            line("sora.fan", y: 0.42), line("mid", y: 0.46),
        ], people: [])
        #expect(rows.map(\.username) == ["kevnsitooo", "sora.fan"])
        #expect(rows.map(\.response) == ["rating it 7", "mid"])
    }
}
