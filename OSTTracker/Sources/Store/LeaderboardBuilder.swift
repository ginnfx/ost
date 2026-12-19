import Foundation

/// Shared on-device and archived-round score/rank calculation.
nonisolated enum LeaderboardBuilder {
    static func build(osts: [Ost], ratings: [Rating]) -> [RankEntry] {
        let grouped = Dictionary(grouping: ratings, by: \.ostId)
        var entries = osts.map { ost in
            let values = (grouped[ost.id] ?? []).map(\.score)
            let average = values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
            let variance = average.map { mean in values.map { pow($0 - mean, 2) }.reduce(0, +) / Double(values.count) }
            return RankEntry(ost: ost, ratingCount: values.count, average: average, minimum: values.min(),
                             maximum: values.max(), stddev: variance.map { $0.squareRoot() }, rank: nil)
        }
        let bySubmitter = Dictionary(grouping: entries.filter { $0.ost.submitterId != nil && $0.average != nil }, by: { $0.ost.submitterId! })
        let submitterMeans = bySubmitter.mapValues { picks in
            picks.compactMap(\.average).reduce(0, +) / Double(picks.count)
        }
        let ranked = entries.filter { $0.average != nil }.sorted { lhs, rhs in
            if lhs.average != rhs.average { return (lhs.average ?? 0) > (rhs.average ?? 0) }
            let leftMean = lhs.ost.submitterId.flatMap { submitterMeans[$0] } ?? -.infinity
            let rightMean = rhs.ost.submitterId.flatMap { submitterMeans[$0] } ?? -.infinity
            if leftMean != rightMean { return leftMean > rightMean }
            return lhs.ost.title.localizedCaseInsensitiveCompare(rhs.ost.title) == .orderedAscending
        }
        let ranks = Dictionary(uniqueKeysWithValues: ranked.enumerated().map { ($0.element.ost.id, $0.offset + 1) })
        entries = entries.map { entry in RankEntry(ost: entry.ost, ratingCount: entry.ratingCount, average: entry.average, minimum: entry.minimum, maximum: entry.maximum, stddev: entry.stddev, rank: ranks[entry.ost.id]) }
        return entries
    }
}
