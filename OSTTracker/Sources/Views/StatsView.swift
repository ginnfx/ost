// Competition-wide stats computed from loaded leaderboard, scores, and people.
// Self-ratings (submitter auto-10s) excluded from rater/curator stats so
// numbers say something true about taste, not bookkeeping.

import SwiftUI

struct StatsView: View {
    let store: AppStore

    var body: some View {
        content(statistics)
    }

    /// Takes the statistics once per render; every stat rescans scores, so rebuilding them per access was costly.
    private func content(_ statistics: CompetitionStatistics) -> some View {
        ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    Text("Stats")
                        .font(.ostDisplay(22, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)

                    if store.leaderboard.isEmpty {
                        Label(store.roundInfo?.needsStart == true ? "Start a ranking in Roster, then add OSTs and ratings to populate these live stats." : "Add an OST to begin. Coverage, charts, and early signals will fill in as votes arrive.", systemImage: "chart.bar.xaxis")
                            .font(.ostBody(12)).foregroundStyle(Theme.textDim).padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading).background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: 7))
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        sectionLabel("OVERVIEW")
                        OverviewStripCard(metrics: overviewMetrics(statistics))
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        sectionLabel("SCORE SPREAD")
                        DistributionCard(counts: statistics.scoreDistribution, caption: "Outside ratings · rounded to the nearest whole score")
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        sectionLabel("SUPERLATIVES")
                        VStack(spacing: 0) {
                            if let divisive = statistics.mostDivisive {
                                StatTile(
                                    superlative: "MOST DIVISIVE",
                                    value: String(format: "σ %.2f", divisive.stddev ?? 0),
                                    subject: divisive.ost.title
                                )
                            }
                            if let consensus = statistics.consensusPick {
                                StatTile(
                                    superlative: "CONSENSUS PICK",
                                    value: String(format: "σ %.2f", consensus.stddev ?? 0),
                                    subject: consensus.ost.title
                                )
                            }
                            if let top = statistics.topRated {
                                StatTile(
                                    superlative: "HIGHEST RATED",
                                    value: String(format: "%.2f", top.average ?? 0),
                                    subject: top.ost.title
                                )
                            }
                            if let low = statistics.lowestRated {
                                StatTile(
                                    superlative: "LOWEST RATED",
                                    value: String(format: "%.2f", low.average ?? 0),
                                    subject: low.ost.title
                                )
                            }
                            if let harsh = statistics.harshestRater {
                                StatTile(
                                    superlative: "TOUGHEST RATER",
                                    value: String(format: "%.2f", harsh.average),
                                    subject: harsh.person.name
                                )
                            }
                            if let generous = statistics.mostGenerousRater {
                                StatTile(
                                    superlative: "MOST GENEROUS RATER",
                                    value: String(format: "%.2f", generous.average),
                                    subject: generous.person.name
                                )
                            }
                            if let most = statistics.mostRated {
                                StatTile(
                                    superlative: "MOST RATED",
                                    value: "\(most.ratingCount)",
                                    subject: most.ost.title
                                )
                            }
                            if let curator = statistics.topCurator {
                                StatTile(
                                    superlative: "BEST SUBMITTER",
                                    value: String(format: "%.2f", curator.average),
                                    subject: "\(curator.person.name), \(curator.count) \(curator.count == 1 ? "pick" : "picks")"
                                )
                            }
                            if let prolific = statistics.mostProlificSubmitter {
                                StatTile(
                                    superlative: "MOST PROLIFIC SUBMITTER",
                                    value: "\(prolific.count)",
                                    subject: prolific.person.name
                                )
                            }
                            if superlativeCount(statistics) == 0 {
                                Text("More votes are needed for final superlatives. Early score signals below use every available outside rating.")
                                    .font(.ostBody(12)).foregroundStyle(Theme.textDim).frame(maxWidth: .infinity, alignment: .leading).padding(14)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        sectionLabel("EARLY RATER AVERAGES")
                        RankedBarChartCard(
                            caption: "Provisional · any outside votes shown; sample count is listed",
                            rows: gradingCurveRows(statistics)
                        )
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        sectionLabel("EARLY SUBMITTER AVERAGES")
                        RankedBarChartCard(
                            caption: "Provisional · one rated pick is enough to appear",
                            rows: submitterLeaderboardRows(statistics)
                        )
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        sectionLabel("EARLY OST SIGNALS")
                        RankedBarChartCard(caption: "Outside-rating average per OST · each bar shows its vote count", rows: ostSignalRows(statistics))
                    }

                }
            .padding(20)
                .padding(.bottom, bottomClearance)
        }
    }

    private var bottomClearance: CGFloat {
        #if os(macOS)
        12
        #else
        90
        #endif
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.ostDisplay(12, weight: .semibold))
            .foregroundStyle(Theme.textDim)
            .kerning(1.4)
    }

    private var statistics: CompetitionStatistics {
        CompetitionStatistics(leaderboard: store.leaderboard, people: store.people, scores: store.scores)
    }

    // MARK: Overview

    private func overviewMetrics(_ statistics: CompetitionStatistics) -> [OverviewMetric] {
        [
            OverviewMetric(label: "OSTS TRACKED", value: "\(statistics.totalOsts)"),
            OverviewMetric(label: "ALL SCORES AVG", value: statistics.overallAverage.map { String(format: "%.2f", $0) } ?? "n/a"),
            OverviewMetric(label: "OUTSIDE AVG / OST", value: statistics.earlyOverallAverage.map { String(format: "%.2f", $0) } ?? "n/a"),
            OverviewMetric(label: "VOTE COVERAGE", value: "\(Int((statistics.coverage * 100).rounded()))%"),
            OverviewMetric(label: "PERFECT 10s", value: "\(statistics.perfectTenCount)"),
            OverviewMetric(label: "AVG VOTES / OST", value: String(format: "%.1f", statistics.avgVotesPerOst)),
        ]
    }

    // MARK: Graph rows

    private func gradingCurveRows(_ statistics: CompetitionStatistics) -> [BarRowData] {
        statistics.earlyRaterAverages.map { BarRowData(id: $0.person.id, label: $0.person.name, value: $0.average, detail: $0.count == 1 ? "1 vote" : "\($0.count) votes") }
    }

    private func submitterLeaderboardRows(_ statistics: CompetitionStatistics) -> [BarRowData] {
        statistics.earlySubmitterAverages.map {
            BarRowData(id: $0.0.id, label: $0.0.name, value: $0.1, detail: $0.2 == 1 ? "1 pick" : "\($0.2) picks")
        }
    }

    private func ostSignalRows(_ statistics: CompetitionStatistics) -> [BarRowData] {
        statistics.earlyOSTSignals.map { BarRowData(id: $0.entry.id, label: $0.entry.ost.title, value: $0.average, detail: $0.count == 1 ? "1 vote" : "\($0.count) votes") }
    }

    private func superlativeCount(_ statistics: CompetitionStatistics) -> Int {
        [statistics.mostDivisive != nil, statistics.consensusPick != nil, statistics.topRated != nil, statistics.lowestRated != nil,
         statistics.harshestRater != nil, statistics.mostGenerousRater != nil, statistics.mostRated != nil,
         statistics.topCurator != nil, statistics.mostProlificSubmitter != nil].filter { $0 }.count
    }
}

/// One superlative in a compact, readable row.
private struct StatTile: View {
    let superlative: String
    let value: String
    let subject: String

    var body: some View {
        Group {
        #if os(iOS)
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(superlative)
                    .font(.ostBody(11, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                Spacer(minLength: 8)
                Text(value)
                    .font(.ostMono(14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
            }
            Text(subject)
                .font(.ostBody(12))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        #else
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(superlative)
                .font(.ostBody(11, weight: .medium))
                .foregroundStyle(Theme.textDim)
                .frame(width: 170, alignment: .leading)
            Text(subject)
                .font(.ostBody(12))
                .foregroundStyle(Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(value)
                .font(.ostMono(14, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
        }
        #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.cardSurface)
        .overlay(alignment: .bottom) { Theme.separator.frame(height: 1) }
    }
}

/// One overview figure: big number, small dim label underneath.
private struct OverviewMetric: Identifiable {
    var id: String { label }
    let label: String
    let value: String
}

/// Compact row of top-line totals in a single card, hairline-divided —
/// distinct from the superlative tiles below, which each point at a
/// specific track or person rather than a competition-wide total. Each
/// figure counts up on appear and re-counts on live data changes.
private struct OverviewStripCard: View {
    let metrics: [OverviewMetric]

    var body: some View {
        #if os(iOS)
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            ForEach(Array(metrics.enumerated()), id: \.element.id) { index, metric in
                OverviewMetricColumn(metric: metric, index: index)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: 7))
        #else
        HStack(spacing: 0) {
            ForEach(Array(metrics.enumerated()), id: \.element.id) { index, metric in
                OverviewMetricColumn(metric: metric, index: index)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if index < metrics.count - 1 {
                    Rectangle()
                        .fill(Theme.textDim.opacity(0.15))
                        .frame(width: 1)
                        .padding(.vertical, 2)
                }
            }
        }
        .padding(16)
        .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: 7))
        #endif
    }
}

private struct OverviewMetricColumn: View {
    let metric: OverviewMetric
    let index: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(metric.value)
                .font(.ostMono(22, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
            Text(metric.label)
                .font(.ostMono(10, weight: .medium))
                .foregroundStyle(Theme.textDim)
                .kerning(1.0)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.vertical, 2)
    }
}

private struct BarRowData: Identifiable {
    let id: Int
    let label: String
    let value: Double
    let detail: String
}

/// One ranked horizontal bar: name, 0–10 fill, exact value, count context.
/// Tint reads as a grade band (rust below 6, chrome accent mid, gold 8+) —
/// same three-color language the superlative tiles already use. The fill
/// grows in from zero, staggered by rank, and glides to a new width live
/// as ratings stream in; hover brightens the row and grows the bar slightly.
private struct BarRow: View {
    let data: BarRowData
    let index: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        Group {
        #if os(iOS)
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text(data.label)
                    .font(.ostBody(12, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(String(format: "%.2f", data.value))
                    .font(.ostMono(12, weight: .semibold))
                Text(data.detail)
                    .font(.ostMono(10))
                    .foregroundStyle(Theme.textDim)
            }
            bar
        }
        #else
        HStack(spacing: 12) {
            Text(data.label)
                .font(.ostBody(12, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .frame(width: 110, alignment: .leading)

            bar

            Text(String(format: "%.2f", data.value))
                .font(.ostMono(12, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .frame(width: 44, alignment: .trailing)

            Text(data.detail)
                .font(.ostMono(10))
                .foregroundStyle(Theme.textDim)
                .frame(width: 66, alignment: .trailing)
        }
        #endif
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .onAppear { appeared = true }
    }

    private var bar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.bg)
                Rectangle()
                    .fill(Theme.accent)
                    .frame(width: geo.size.width * CGFloat(appeared ? min(max(data.value, 0), 10) / 10 : 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.65).delay(Double(min(index, 10)) * 0.04), value: appeared)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.55), value: data.value)
            }
        }
        .frame(height: 8)
    }
}

/// Ranked bar chart card: mono caption, then one BarRow per entry (already
/// sorted by the caller). Shared by the rater grading curve and the
/// submitter leaderboard so both graphs read as one visual language.
private struct RankedBarChartCard: View {
    let caption: String
    let rows: [BarRowData]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(caption)
                .font(.ostMono(10, weight: .medium))
                .foregroundStyle(Theme.textDim)
                .kerning(0.6)

            if rows.isEmpty {
                Text("No outside ratings yet · this chart fills in after the first vote.")
                    .font(.ostBody(12))
                    .foregroundStyle(Theme.textDim)
            } else {
                VStack(spacing: 10) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        BarRow(data: row, index: index)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: 7))
    }
}

/// One 1…10 histogram bucket. Grows in from zero, staggered left to right;
/// hover lifts and brightens that single bar and bolds its count.
private struct HistogramBar: View {
    let score: Int
    let count: Int
    let maxCount: Int
    let isMode: Bool
    let index: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 6) {
            Text("\(count)")
                .font(.ostMono(10))
                .foregroundStyle(Theme.textDim)
                .opacity(count > 0 ? 1 : 0.4)
            ZStack(alignment: .bottom) {
                Rectangle().fill(Theme.textDim.opacity(0.08))
                Rectangle()
                    .fill(isMode ? Theme.accent : Theme.textDim.opacity(0.45))
                    .frame(height: appeared ? max(2, CGFloat(count) / CGFloat(maxCount) * 120) : 2)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.7).delay(Double(index) * 0.035), value: appeared)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.55), value: count)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.55), value: maxCount)
            }
            .frame(height: 120)
            Text("\(score)")
                .font(.ostMono(10, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
        }
        .frame(maxWidth: .infinity)
        .onAppear { appeared = true }
    }
}

/// Full-width score histogram (1…10), self-ratings excluded. Bars scale to
/// the tallest bucket; the mode is tinted chrome accent.
private struct DistributionCard: View {
    let counts: [Int]
    let caption: String

    private var maxCount: Int { max(counts.max() ?? 1, 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(caption)
                .font(.ostMono(10, weight: .medium))
                .foregroundStyle(Theme.textDim)
                .kerning(0.6)
            if counts.allSatisfy({ $0 == 0 }) {
                Text("No outside ratings yet · the graph will grow as votes are added.")
                    .font(.ostBody(12))
                    .foregroundStyle(Theme.textDim)
            }
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(Array(counts.enumerated()), id: \.offset) { i, count in
                    HistogramBar(
                        score: i + 1, count: count, maxCount: maxCount,
                        isMode: count == maxCount, index: i
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: 7))
    }
}
