import Foundation

/// Shared definitions for the Stats screen and assistant tools.
struct CompetitionStatistics {
    let leaderboard: [RankEntry]
    let people: [Person]
    let scores: [Int: [Int: Double]]
    /// ost id -> submitter id, excluding auto self-10s from rater stats. Built once; most stats read it.
    let submitterByOst: [Int: Int]

    init(leaderboard: [RankEntry], people: [Person], scores: [Int: [Int: Double]]) {
        self.leaderboard = leaderboard
        self.people = people
        self.scores = scores
        submitterByOst = Dictionary(uniqueKeysWithValues: leaderboard.compactMap { entry in
            entry.ost.submitterId.map { (entry.ost.id, $0) }
        })
    }

    var totalOsts: Int { leaderboard.count }

    /// Mean of per-OST averages (each OST weighted equally regardless of vote count).
    var overallAverage: Double? {
        let averages = leaderboard.compactMap(\.average)
        guard !averages.isEmpty else { return nil }
        return averages.reduce(0, +) / Double(averages.count)
    }

    var avgVotesPerOst: Double {
        guard !leaderboard.isEmpty else { return 0 }
        let total = leaderboard.reduce(0) { $0 + $1.ratingCount }
        return Double(total) / Double(leaderboard.count)
    }

    // MARK: Derived superlatives

    /// Highest average, needs a real verdict (≥2 votes) so a lone self-10
    /// doesn't crown a track.
    var topRated: RankEntry? {
        leaderboard
            .filter { $0.average != nil && $0.ratingCount >= 2 }
            .max { ($0.average ?? 0) < ($1.average ?? 0) }
    }

    var lowestRated: RankEntry? {
        leaderboard
            .filter { $0.average != nil && $0.ratingCount >= 2 }
            .min { ($0.average ?? 0) < ($1.average ?? 0) }
    }

    var mostRated: RankEntry? {
        leaderboard.filter { $0.ratingCount > 0 }.max { $0.ratingCount < $1.ratingCount }
    }

    /// Every submitter with ≥2 rated picks, ranked by average of their OST averages.
    var submitterAverages: [(person: Person, average: Double, count: Int)] {
        var byPerson: [Int: [Double]] = [:]
        for entry in leaderboard {
            guard let sub = entry.ost.submitterId, let avg = entry.average,
                  entry.ratingCount >= 2 else { continue }
            byPerson[sub, default: []].append(avg)
        }
        return byPerson.compactMap { id, avgs -> (Person, Double, Int)? in
            guard avgs.count >= 2, let person = people.first(where: { $0.id == id }) else { return nil }
            return (person, avgs.reduce(0, +) / Double(avgs.count), avgs.count)
        }
        .sorted { $0.1 > $1.1 }
    }

    var topCurator: (person: Person, average: Double, count: Int)? {
        submitterAverages.first
    }

    var mostProlificSubmitter: (person: Person, count: Int)? {
        var counts: [Int: Int] = [:]
        for entry in leaderboard {
            if let sub = entry.ost.submitterId { counts[sub, default: 0] += 1 }
        }
        guard let best = counts.max(by: { $0.value < $1.value }),
              let person = people.first(where: { $0.id == best.key }) else { return nil }
        return (person, best.value)
    }

    /// Early views for a new ranking: unlike verdict-grade stats, these expose
    /// a single outside vote and label its sample size instead of hiding it.
    var earlyRaterAverages: [(person: Person, average: Double, count: Int)] {
        let submitters = submitterByOst
        return people.compactMap { person in
            let values = scores.compactMap { ostID, raters -> Double? in
                guard submitters[ostID] != person.id else { return nil }
                return raters[person.id]
            }
            guard !values.isEmpty else { return nil }
            return (person, values.reduce(0, +) / Double(values.count), values.count)
        }.sorted { $0.average > $1.average }
    }

    var earlySubmitterAverages: [(person: Person, average: Double, count: Int)] {
        var perPerson: [Int: [(Double, Int)]] = [:]
        for entry in leaderboard {
            guard let submitter = entry.ost.submitterId else { continue }
            let votes = (scores[entry.id] ?? [:]).filter { $0.key != submitter }.map(\.value)
            guard !votes.isEmpty else { continue }
            perPerson[submitter, default: []].append((votes.reduce(0, +) / Double(votes.count), votes.count))
        }
        return perPerson.compactMap { id, picks in
            guard let person = people.first(where: { $0.id == id }) else { return nil }
            return (person, picks.map(\.0).reduce(0, +) / Double(picks.count), picks.count)
        }.sorted { $0.average > $1.average }
    }

    var earlyOSTSignals: [(entry: RankEntry, average: Double, count: Int)] {
        leaderboard.compactMap { entry in
            let submitter = entry.ost.submitterId
            let votes = (scores[entry.id] ?? [:]).filter { $0.key != submitter }.map(\.value)
            guard !votes.isEmpty else { return nil }
            return (entry, votes.reduce(0, +) / Double(votes.count), votes.count)
        }.sorted { $0.average == $1.average ? $0.entry.ost.title < $1.entry.ost.title : $0.average > $1.average }
    }

    var earlyOverallAverage: Double? {
        let values = earlyOSTSignals.map(\.average)
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    /// Count each score 1…10 across all non-self ratings (index 0 == score 1).
    var scoreDistribution: [Int] {
        let submitters = submitterByOst
        var counts = [Int](repeating: 0, count: 10)
        for (ostID, raters) in scores {
            for (raterID, score) in raters where submitters[ostID] != raterID {
                // Fractional scores count toward nearest whole bucket.
                let bucket = Int(score.rounded())
                if (1...10).contains(bucket) { counts[bucket - 1] += 1 }
            }
        }
        return counts
    }

    var mostDivisive: RankEntry? {
        leaderboard
            .filter { ($0.stddev ?? 0) > 0 && $0.ratingCount >= 2 }
            .max { ($0.stddev ?? 0) < ($1.stddev ?? 0) }
    }

    var consensusPick: RankEntry? {
        leaderboard
            .filter { $0.stddev != nil && $0.ratingCount >= 2 }
            .min { ($0.stddev ?? 0) < ($1.stddev ?? 0) }
    }

    /// Per-person average scores GIVEN, excluding own submissions.
    var raterAverages: [(person: Person, average: Double, count: Int)] {
        let submitters = submitterByOst
        return people.compactMap { person in
            var given: [Double] = []
            for (ostID, raters) in scores {
                guard submitters[ostID] != person.id, let score = raters[person.id] else { continue }
                given.append(score)
            }
            guard given.count >= 3 else { return nil }   // too few to be a verdict
            let average = given.reduce(0, +) / Double(given.count)
            return (person, average, given.count)
        }
    }

    var harshestRater: (person: Person, average: Double, count: Int)? {
        raterAverages.min { $0.average < $1.average }
    }

    var mostGenerousRater: (person: Person, average: Double, count: Int)? {
        raterAverages.max { $0.average < $1.average }
    }

    var perfectTenCount: Int {
        let submitters = submitterByOst
        return scores.reduce(0) { total, item in
            let (ostID, raters) = item
            return total + raters.filter { $0.value == 10 && submitters[ostID] != $0.key }.count
        }
    }

    var totalCells: Int { people.count * leaderboard.count }
    var filledCells: Int { scores.values.reduce(0) { $0 + $1.count } }
    var coverage: Double {
        totalCells > 0 ? Double(filledCells) / Double(totalCells) : 0
    }

}
