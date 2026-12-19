import Testing
@testable import OSTTracker

@Suite("Small-sample competition stats")
struct CompetitionStatisticsTests {
    private func person(_ id: Int, _ name: String) -> Person { Person(id: id, name: name) }
    private func ost(_ id: Int, submitter: Int?) -> Ost {
        Ost(id: id, title: "OST \(id)", source: "Fixture", submitterId: submitter, submitterName: nil, coverImagePath: nil, coverAccentHex: nil, externalLink: nil, createdAt: "fixture")
    }
    @Test func emptyRankingHasDefinedZeroStats() {
        let stats = CompetitionStatistics(leaderboard: [], people: [], scores: [:])
        #expect(stats.totalOsts == 0)
        #expect(stats.coverage == 0)
        #expect(stats.avgVotesPerOst == 0)
        #expect(stats.earlyOverallAverage == nil)
        #expect(stats.scoreDistribution == Array(repeating: 0, count: 10))
    }
    @Test func oneOutsideVoteAppearsAsAProvisionalSignal() {
        let people = [person(1, "Submitter"), person(2, "Rater")]
        let ratings = [Rating(ostId: 1, raterId: 1, raterName: "Submitter", score: 10, updatedAt: "fixture"), Rating(ostId: 1, raterId: 2, raterName: "Rater", score: 8.5, updatedAt: "fixture")]
        let board = LeaderboardBuilder.build(osts: [ost(1, submitter: 1)], ratings: ratings)
        let stats = CompetitionStatistics(leaderboard: board, people: people, scores: [1: [1: 10, 2: 8.5]])
        #expect(stats.earlyOverallAverage == 8.5)
        #expect(stats.earlyOSTSignals.first?.count == 1)
        #expect(stats.earlyRaterAverages.first?.person.id == 2)
        #expect(stats.earlyRaterAverages.first?.average == 8.5)
        #expect(stats.earlySubmitterAverages.first?.average == 8.5)
    }
}
