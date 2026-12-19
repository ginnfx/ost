import Foundation
import Testing
@testable import OSTTracker

@Suite("Assistant library tools")
@MainActor
struct AssistantLibraryTests {
    private func ost(_ id: Int, _ title: String) -> Ost {
        Ost(id: id, title: title, source: "Game", submitterId: 1, submitterName: "Ada",
            coverImagePath: nil, coverAccentHex: nil, externalLink: nil, createdAt: "2026-01-01")
    }
    private func parsed(_ text: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }
    private func rows(_ text: String) throws -> [[String: Any]] {
        try #require(parsed(text)["rows"] as? [[String: Any]])
    }

    @Test("All-time fully rated answer excludes incomplete current scores and includes archives")
    func fullyRatedAllTime() async throws {
        let people = [Person(id: 1, name: "Ada"), Person(id: 2, name: "Ben")]
        let ratings = [Rating(ostId: 1, raterId: 1, raterName: "Ada", score: 10, updatedAt: ""),
                       Rating(ostId: 2, raterId: 1, raterName: "Ada", score: 9, updatedAt: ""),
                       Rating(ostId: 2, raterId: 2, raterName: "Ben", score: 8, updatedAt: "")]
        let library = AssistantLibrary(leaderboard: LeaderboardBuilder.build(osts: [ost(1, "Incomplete"), ost(2, "Complete")], ratings: ratings),
            people: people, scores: [1: [1: 10], 2: [1: 9, 2: 8]],
            rounds: [RoundArchive(id: 7, retiredAt: "today", ostCount: 1, restoredAt: nil, name: "Old")],
            loadArchive: { _ in RoundArchiveDetail(id: 7, name: "Old", payloadJson: AssistantLibrary.json([
                "osts": [["id": 3, "title": "Archived Winner", "submitter_id": 1]],
                "ratings": [["ost_id": 3, "rater_id": 1, "score": 9.5]]
            ])) })
        let result = try parsed(await library.execute(AssistantQuery(kind: .rankingSummary, query: "all fully", sort: "score")))
        let winners = try #require(result["rows"] as? [[String: Any]])
        #expect(winners.count == 2)
        #expect(winners.first?["title"] as? String == "Archived Winner")
        #expect(winners.first?["mean"] as? Double == 9.5)
        #expect(library.ostIDs == [2])
        let current = try parsed(await library.execute(AssistantQuery(kind: .rankingSummary, query: "current fully", sort: "score")))
        let currentWinners = try #require(current["rows"] as? [[String: Any]])
        #expect(currentWinners.first?["title"] as? String == "Complete")

    }

    @Test("All-time comparison includes published history scores")
    func publishedHistoryWinner() async throws {
        let history = [HistoryEntry(id: 42, title: "Hero-Flow", source: "Dragon Ball Z: Battle of Gods",
            batchLabel: "Passed Torch", sender: "@fwxerx", createdAt: "", rank: 1, score: 9.03)]
        let library = AssistantLibrary(leaderboard: [], history: history,
            rounds: [RoundArchive(id: 7, retiredAt: "today", ostCount: 1, restoredAt: nil, name: "Old")],
            loadArchive: { _ in RoundArchiveDetail(id: 7, name: "Old", payloadJson: AssistantLibrary.json([
                "osts": [["id": 3, "title": "Living failures", "submitter_id": 1]],
                "ratings": [["ost_id": 3, "rater_id": 1, "score": 8.75]]
            ])) })
        let result = try parsed(await library.execute(AssistantQuery(kind: .rankingSummary, query: "all fully", sort: "score")))
        let winner = try #require((result["rows"] as? [[String: Any]])?.first)
        #expect(winner["title"] as? String == "Hero-Flow")
        #expect(winner["mean"] as? Double == 9.03)
        #expect(winner["fullyRated"] as? Bool == true)
        #expect(library.historyIDs.contains(42))
        #expect((result["rule"] as? String)?.contains("count as fully rated") == true)
    }

    @Test("Top five includes published final rankings and sorts across rounds")
    func topFiveAcrossHistory() async throws {
        let history = [
            HistoryEntry(id: 1, title: "Hero-Flow", source: "Game", batchLabel: "Old", sender: nil, createdAt: "", rank: 1, score: 9.03),
            HistoryEntry(id: 2, title: "Howl", source: "Film", batchLabel: "Old", sender: nil, createdAt: "", rank: 2, score: 8.73),
            HistoryEntry(id: 3, title: "Dark Soul", source: "Game", batchLabel: "Old", sender: nil, createdAt: "", rank: 3, score: 8.67),
            HistoryEntry(id: 4, title: "Alive", source: "Game", batchLabel: "Other", sender: nil, createdAt: "", rank: 1, score: 8.67)]
        let library = AssistantLibrary(leaderboard: [], history: history,
            rounds: [RoundArchive(id: 7, retiredAt: "today", ostCount: 1, restoredAt: nil, name: "Archive")],
            loadArchive: { _ in RoundArchiveDetail(id: 7, name: "Archive", payloadJson: AssistantLibrary.json([
                "osts": [["id": 3, "title": "Living failures", "submitter_id": 1]],
                "ratings": [["ost_id": 3, "rater_id": 1, "score": 8.75]]])) })
        let request = try #require(ListeningAssistant.explicitRankingSummary("hey there, what're the top 5 highest rated ost of all time? only count fully rated ones."))
        let result = try rows(await library.execute(request))
        #expect(result.compactMap { $0["title"] as? String } == ["Hero-Flow", "Living failures", "Howl", "Alive", "Dark Soul"])
        #expect(result.allSatisfy { $0["fullyRated"] as? Bool == true })
    }

    @Test("Ranking pages include boundary ties and label archived and published results")
    func boundaryTiesAndLabels() async throws {
        let history = [
            HistoryEntry(id: 1, title: "Hero-Flow", source: "Game", batchLabel: "2025", sender: nil, createdAt: "", rank: 1, score: 9.03),
            HistoryEntry(id: 2, title: "Howl", source: "Film", batchLabel: "2025", sender: nil, createdAt: "", rank: 2, score: 8.73),
            HistoryEntry(id: 3, title: "Alive", source: "Game", batchLabel: "2025", sender: nil, createdAt: "", rank: 1, score: 8.67),
            HistoryEntry(id: 4, title: "For the Dark Soul", source: "Game", batchLabel: "2025", sender: nil, createdAt: "", rank: 3, score: 8.67)]
        let library = AssistantLibrary(leaderboard: [], history: history,
            rounds: [RoundArchive(id: 7, retiredAt: "today", ostCount: 2, restoredAt: nil, name: "2026")],
            loadArchive: { _ in RoundArchiveDetail(id: 7, name: "2026", payloadJson: AssistantLibrary.json([
                "osts": [["id": 3, "title": "Living failures", "submitter_id": 1], ["id": 4, "title": "Great Fairy Fountain", "submitter_id": 1]],
                "ratings": [["ost_id": 3, "rater_id": 1, "score": 8.75], ["ost_id": 4, "rater_id": 1, "score": 8.71]]])) })
        let question = "hey there, what're the top 5 highest rated ost of all time? only count fully rated ones."
        let count = try #require(ListeningAssistant.simpleRankingCount(question))
        let request = try #require(ListeningAssistant.explicitRankingSummary(question))
        let raw = try await library.execute(request)
        let entries = try rows(raw)
        #expect(entries.count == 6)
        let answer = try #require(ListeningAssistant.formattedRanking(raw, count: count))
        #expect(answer.contains("Living failures** · **8.75** · archived: 2026"))
        #expect(answer.contains("5. **Alive**"))
        #expect(answer.contains("5. **For the Dark Soul**"))
        #expect(answer.contains("tied at the cutoff"))
        #expect(!answer.contains("current ranking"))
        let floatingPointResult = AssistantLibrary.json(["rows": [["title": "Rounded", "mean": 8.710000000000001, "origin": "archived"]], "total": 1, "nextOffset": NSNull()])
        #expect(ListeningAssistant.formattedRanking(floatingPointResult, count: 1)?.contains("**8.71**") == true)
        #expect(ListeningAssistant.simpleRankingCount("top 5 highest rated OSTs from 2025") == nil)
        #expect(ListeningAssistant.simpleRankingCount("top 5 highest rated Bleach OSTs") == nil)
    }

    @Test("Past franchise search combines archives and every page of published history")
    func historicalFranchiseResults() async throws {
        let history = (1...5).map { index in
            HistoryEntry(id: index, title: "Published \(index)", source: "NieR: Automata", batchLabel: "Old", sender: nil, createdAt: "", rank: index, score: 8.0 - Double(index) / 10)
        } + [HistoryEntry(id: 20, title: "Emil", source: "Nier Replicant", batchLabel: "Archive", sender: nil, createdAt: ""),
             HistoryEntry(id: 21, title: "Shadow Lord", source: "Nier replicnt", batchLabel: "Archive", sender: nil, createdAt: ""),
             HistoryEntry(id: 22, title: "Current scored", source: "Nier Replicant", batchLabel: "Live 2027", sender: nil, createdAt: "", rank: 1, score: 9.5)]
        let library = AssistantLibrary(leaderboard: [], history: history,
            rounds: [RoundArchive(id: 7, retiredAt: "today", ostCount: 2, restoredAt: nil, name: "Archive")],
            currentRoundName: "Live 2027", loadArchive: { _ in RoundArchiveDetail(id: 7, name: "Archive", payloadJson: AssistantLibrary.json([
                "osts": [["id": 1, "title": "Emil", "source": "Nier Replicant"], ["id": 2, "title": "Shadow Lord", "source": "Nier replicnt"]],
                "ratings": [["ost_id": 1, "rater_id": 1, "score": 8.4], ["ost_id": 2, "rater_id": 1, "score": 8.08]]])) })
        let question = "samir can you please tell me which fully rated OST in the past are from the Nier Franchise?"
        let source = try #require(ListeningAssistant.simplePastFranchise(question))
        #expect(source == "Nier")
        let first = try parsed(await library.execute(AssistantQuery(kind: .historicalSearch, query: source)))
        #expect(first["total"] as? Int == 7)
        let firstRows = try #require(first["rows"] as? [[String: Any]])
        let offset = try #require(first["nextOffset"] as? Int)
        let second = try parsed(await library.execute(AssistantQuery(kind: .historicalSearch, query: source, offset: offset)))
        let all = firstRows + (try #require(second["rows"] as? [[String: Any]]))
        #expect(all.count == 7)
        #expect(all.filter { $0["origin"] as? String == "archived" }.count == 2)
        #expect(library.historyIDs == Set([1, 2, 3, 4, 5, 20, 21]))
        #expect(library.ostIDs.isEmpty)
        let answer = ListeningAssistant.formattedHistoricalResults(all, source: source)
        #expect(answer.contains("Found 7 scored historical results"))
        #expect(answer.contains("Emil") && answer.contains("Published 5"))
        #expect(ListeningAssistant.simplePastFranchise("show past OSTs from the Nier franchise rated above 8") == nil)
        #expect(ListeningAssistant.simplePastFranchise("show past OSTs in 2024 from the Nier franchise") == nil)
        let denied = AssistantLibrary(leaderboard: [], history: history, includeHistory: false)
        let blocked = try parsed(await denied.execute(AssistantQuery(kind: .historicalSearch, query: source)))
        #expect(blocked["error"] != nil)
    }

    @Test("History displays saved archive rank and average on the matching row only")
    func archiveHistoryScores() throws {
        let history = [HistoryEntry(id: 1, title: "Emil", source: "NieR Replicant", batchLabel: "2026", sender: "Aman", createdAt: ""),
                       HistoryEntry(id: 2, title: "Emil", source: "Another game", batchLabel: "2026", sender: nil, createdAt: ""),
                       HistoryEntry(id: 3, title: "Emil", source: "NieR Replicant", batchLabel: "2025", sender: nil, createdAt: "")]
        let archive = RoundArchiveDetail(id: 7, name: "2026", payloadJson: AssistantLibrary.json([
            "osts": [["id": 1, "title": "Emil", "source": "NieR Replicant"]],
            "ratings": [["ost_id": 1, "rater_id": 1, "score": 8.4], ["ost_id": 1, "rater_id": 2, "score": 8.0]]]))
        let results = HistoryArchiveScore.match(entries: history, ranking: "2026", leaderboard: try AssistantLibrary.archived(archive, people: []).leaderboard)
        #expect(results.count == 1)
        #expect(results[1]?.rank == 1)
        #expect(abs((results[1]?.score ?? 0) - 8.2) < 0.000001)
    }

    @Test("Username suggestions are editable suggestions and avoid ambiguity and assignments")
    func usernameSuggestions() {
        let people = [Person(id: 1, name: "Josias"), Person(id: 2, name: "Aman"), Person(id: 3, name: "Samir")]
        let history = [HistoryEntry(id: 1, title: "A", source: nil, batchLabel: nil, sender: "@birb.josias", createdAt: ""),
                       HistoryEntry(id: 2, title: "B", source: nil, batchLabel: nil, sender: "@aman_zdn", createdAt: ""),
                       HistoryEntry(id: 3, title: "C", source: nil, batchLabel: nil, sender: "Samir", createdAt: "")]
        #expect(HistoryUsernameSuggestions.available(history: history) == ["aman_zdn", "birb.josias"])
        #expect(HistoryUsernameSuggestions.suggest(for: people[0], people: people, history: history) == "birb.josias")
        #expect(HistoryUsernameSuggestions.suggest(for: people[2], people: people, history: history) == nil)
        let reserved = [people[0], Person(id: 4, name: "Other", instagramUsername: "birb.josias")]
        #expect(HistoryUsernameSuggestions.suggest(for: people[0], people: reserved, history: history) == nil)
        let ambiguous = history + [HistoryEntry(id: 4, title: "D", source: nil, batchLabel: nil, sender: "@josias2", createdAt: "")]
        #expect(HistoryUsernameSuggestions.suggest(for: people[0], people: people, history: ambiguous) == nil)
    }

    @Test("Markdown blocks preserve paragraphs, lists, inline emphasis and code")
    func markdownFormatting() {
        let blocks = ListeningAssistantMarkdown.blocks("## Results\n\nFirst line\nsecond line\n\n- **Track**\n- *Another*\n\n```\na  b\n```")
        #expect(blocks.count == 5)
        #expect(blocks[0].kind == .heading(2))
        #expect(blocks[1].text == "First line\nsecond line")
        #expect(blocks[2].kind == .list("-"))
        #expect(blocks[2].text == "**Track**")
        #expect(blocks[3].text == "*Another*")
        #expect(blocks[4].kind == .code)
        #expect(blocks[4].text == "a  b")
    }

    @Test("History search matches franchise names case and punctuation insensitively")
    func historyFranchiseSearch() async throws {
        let history = [HistoryEntry(id: 1, title: "A Beautiful Song", source: "NieR: Automata", batchLabel: "Old", sender: nil, createdAt: ""),
                       HistoryEntry(id: 2, title: "Kaine", source: "NieR Replicant", batchLabel: "Old", sender: nil, createdAt: "")]
        let library = AssistantLibrary(leaderboard: [], history: history)
        let found = try rows(await library.execute(AssistantQuery(kind: .history, query: "nier")))
        #expect(found.count == 2)
        #expect(AssistantLibrary.matches("nier automata", ["NieR: Automata"]))
        for query in ["nier series", "Nier Franchise", "nier-related ost"] {
            let result = try parsed(await library.execute(AssistantQuery(kind: .history, query: query)))
            #expect(result["total"] as? Int == 2)
            #expect((result["note"] as? String)?.contains("broadened") == true)
        }
        #expect(ListeningAssistant.explicitHistorySearch("search history for osts from nier series") == "nier")
        #expect(ListeningAssistant.explicitHistorySearch("can you search for osts in history related to the Nier Franchise") == "Nier")
        #expect(ListeningAssistant.explicitHistorySearch("can you check history for any nier-related ost") == "nier")
        #expect(ListeningAssistant.explicitHistorySearch("history for any NieR: Automata OSTs?") == "NieR Automata")
        #expect(ListeningAssistant.explicitHistorySearch("show history") == nil)
    }

    @Test("All roster entries remain reachable through pagination, including unrated entries")
    func paginatesEntireRoster() async throws {
        let entries = LeaderboardBuilder.build(osts: (1...17).map { ost($0, "OST \($0)") }, ratings: [])
        let library = AssistantLibrary(leaderboard: entries)
        var ids: [Int] = []
        var offset = 0
        repeat {
            let result = try parsed(await library.execute(AssistantQuery(kind: .roster, offset: offset)))
            #expect(result["total"] as? Int == 17)
            ids += (result["rows"] as? [[String: Any]] ?? []).compactMap { $0["ostID"] as? Int }
            guard let next = result["nextOffset"] as? Int else { break }
            #expect(next > offset)
            offset = next
        } while offset < 17
        #expect(ids == Array(1...17))
        let last = try rows(await library.execute(AssistantQuery(kind: .ost, query: "ost 17")))
        #expect(last.count == 1)
        #expect(last.first?["mean"] is NSNull)
    }

    @Test("Individual ratings include self votes, zeroes, names, and omit missing votes")
    func returnsExactRatings() async throws {
        let people = [Person(id: 1, name: "Ada"), Person(id: 2, name: "Ben"), Person(id: 3, name: "Cara")]
        let library = AssistantLibrary(leaderboard: LeaderboardBuilder.build(osts: [ost(41, "Moon Harbor")], ratings: []),
                                       people: people, scores: [41: [1: 10, 2: 0]])
        let votes = try rows(await library.execute(AssistantQuery(kind: .ratings, id: 41)))
        #expect(votes.count == 2)
        #expect(votes[0]["rater"] as? String == "Ada")
        #expect(votes[0]["selfRating"] as? Bool == true)
        #expect(votes[1]["score"] as? Double == 0)
        #expect(!votes.contains { $0["rater"] as? String == "Cara" })
        #expect(library.ostIDs == [41])
        let numericSearch = try rows(await library.execute(AssistantQuery(kind: .ratings, query: "41")))
        #expect(numericSearch.count == 2)
        #expect(numericSearch.first?["ostID"] as? Int == 41)
    }

    @Test("History and note preferences are enforced in the executor, including archived ratings")
    func accessGates() async throws {
        var archiveLoaded = false
        let library = AssistantLibrary(leaderboard: [], rounds: [RoundArchive(id: 7, retiredAt: "today", ostCount: 1, restoredAt: nil, name: "Old")],
            includeHistory: false, includeNotes: false, loadArchive: { _ in
                archiveLoaded = true
                return RoundArchiveDetail(id: 7, name: "Old", payloadJson: "{}")
            })
        for request in [AssistantQuery(kind: .history), AssistantQuery(kind: .rounds), AssistantQuery(kind: .notes), AssistantQuery(kind: .ratings, roundID: 7)] {
            #expect(try parsed(await library.execute(request))["error"] != nil)
        }
        #expect(!archiveLoaded)
    }

    @Test("Archived votes use round-scoped OST IDs and link to History rather than a reused current ID")
    func archivedRatingsAreScopedAndCached() async throws {
        let payload: [String: Any] = [
            "osts": [["id": 41, "title": "Old Moon", "source": "Game", "submitter_id": 1]],
            "ratings": [["ost_id": 41, "rater_id": 1, "score": 10.0], ["ost_id": 41, "rater_id": 2, "score": 7.5]],
            "settings": [["key": "batch_assignment", "value": "{\"batches\":[[41]]}"], ["key": "batch_pins", "value": "[41]"]]
        ]
        let archive = RoundArchiveDetail(id: 7, name: "Old", payloadJson: AssistantLibrary.json(payload))
        var loads = 0
        let library = AssistantLibrary(leaderboard: LeaderboardBuilder.build(osts: [ost(41, "New Moon")], ratings: []),
            people: [Person(id: 1, name: "Ada"), Person(id: 2, name: "Ben")], scores: [41: [2: 2]],
            history: [HistoryEntry(id: 99, title: "Old Moon", source: "Game", batchLabel: "Old", sender: "Ada", createdAt: "yesterday")],
            rounds: [RoundArchive(id: 7, retiredAt: "yesterday", ostCount: 1, restoredAt: nil, name: "Old")],
            loadArchive: { _ in loads += 1; return archive })
        let votes = try rows(await library.execute(AssistantQuery(kind: .ratings, id: 41, roundID: 7)))
        #expect(votes[1]["score"] as? Double == 7.5)
        #expect(votes[1]["title"] as? String == "Old Moon")
        #expect(library.ostIDs.isEmpty)
        #expect(library.historyIDs == [99])
        let batch = try rows(await library.execute(AssistantQuery(kind: .batches, roundID: 7)))
        #expect(batch.first?["pinned"] as? Bool == true)
        #expect(loads == 1)
        let current = try rows(await library.execute(AssistantQuery(kind: .ratings, id: 41)))
        #expect(current.first?["score"] as? Double == 2)
    }

    @Test("Full saved notes are searchable by body and readable through character pagination")
    func readsLongNotes() async throws {
        let body = String(repeating: "♫ cue ", count: 800) + "hidden ending"
        let library = AssistantLibrary(leaderboard: [], notes: [Note(id: 3, title: "Idea", note: body,
            createdAt: "today", source: nil, artist: nil, externalLink: nil)])
        #expect(try rows(await library.execute(AssistantQuery(kind: .notes, query: "hidden ending"))).count == 1)
        var recovered = ""
        var offset = 0
        repeat {
            let result = try parsed(await library.execute(AssistantQuery(kind: .notes, id: 3, offset: offset)))
            recovered += result["body"] as? String ?? ""
            guard let next = result["nextOffset"] as? Int else { break }
            offset = next
        } while offset < body.count
        #expect(recovered == body)
    }

    @Test("Stats tools use the same rules as the Stats screen")
    func sharedStats() async throws {
        let people = [Person(id: 1, name: "Ada"), Person(id: 2, name: "Ben")]
        let ratings = (1...3).flatMap { id in [Rating(ostId: id, raterId: 1, raterName: "Ada", score: 10, updatedAt: ""),
                                                  Rating(ostId: id, raterId: 2, raterName: "Ben", score: Double(id), updatedAt: "")] }
        let board = LeaderboardBuilder.build(osts: (1...3).map { ost($0, "OST \($0)") }, ratings: ratings)
        let scores = AppStore.index(ratings)
        let stats = CompetitionStatistics(leaderboard: board, people: people, scores: scores)
        let library = AssistantLibrary(leaderboard: board, people: people, scores: scores)
        let overview = try #require(rows(await library.execute(AssistantQuery(kind: .stats, query: "overview"))).first)
        #expect(overview["overallAverage"] as? Double == stats.overallAverage)
        #expect(overview["coverage"] as? Double == stats.coverage)
        #expect(overview["perfectTensExcludingSelf"] as? Int == 0)
        let raters = try rows(await library.execute(AssistantQuery(kind: .stats, query: "raters")))
        #expect(raters.count == 1)
        #expect(raters.first?["person"] as? String == "Ben")
        #expect(raters.first?["averageGiven"] as? Double == 2)
    }

    @Test("Batch comparisons are computed from the full batch, not a page")
    func batchStatistics() async throws {
        let first = ost(1, "First")
        let second = ost(2, "Second")
        let board = LeaderboardBuilder.build(osts: [first, second], ratings: [Rating(ostId: 1, raterId: 2, raterName: "Ben", score: 8, updatedAt: "")])
        let library = AssistantLibrary(leaderboard: board, batches: [BatchGroup(index: 1, day: 1, slots: [
            BatchSlot(slot: 1, ost: first, pinned: true), BatchSlot(slot: 2, ost: second, pinned: false)
        ])])
        let stats = try #require(rows(await library.execute(AssistantQuery(kind: .stats, query: "batches"))).first)
        #expect(stats["ostCount"] as? Int == 2)
        #expect(stats["ratedOSTs"] as? Int == 1)
        #expect(stats["meanOfOSTAverages"] as? Double == 8)
    }

    #if os(macOS)
    @Test("Bundled native helper reports a missing checkpoint without taking down the app")
    func missingNativeModelIsRecoverable() async {
        do {
            _ = try await MLXAssistantClient.shared.respond(
                directory: URL(fileURLWithPath: "/private/tmp/ost-missing-model-\(UUID().uuidString)", isDirectory: true),
                key: "missing-model-test", instructions: "Test", history: [], question: "Hi", toolSchema: Data("[]".utf8),
                dispatch: { _, _ in "No tools should be requested." }, event: { _ in })
            Issue.record("Expected a missing-model error")
        } catch {
            #expect(error.localizedDescription.contains("not fully installed"))
        }
    }
    #endif

    @Test("Tool argument decoding supplies optional defaults and rejects invalid categories")
    func argumentDefaults() throws {
        let args = try JSONDecoder().decode(AssistantQuery.self, from: Data(#"{"kind":"ratings","id":41}"#.utf8))
        #expect(args.kind == .ratings && args.id == 41 && args.offset == 0 && args.roundID == 0)
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(AssistantQuery.self, from: Data(#"{"kind":"run_shell"}"#.utf8))
        }
    }
}
