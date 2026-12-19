// Every OST ever ranked, past or current. Ranking headings can be renamed;
// the backend updates the entire history group and linked retired round.

import SwiftUI

struct HistoryView: View {
    let store: AppStore
    private let focusedEntryID: Int?
    @State private var search: String
    @State private var debouncedSearch = ""
    @State private var renameTarget: HistoryRenameTarget?
    @State private var proposedName = ""
    @State private var isSavingName = false
    @State private var archiveResults: [Int: HistoryArchiveScore] = [:]
    @State private var archiveLoadFailed = false
    @AppStorage("ost.history.hideDemos") private var hideDemos = false
    @FocusState private var searchFocused: Bool

    init(store: AppStore, initialSearch: String = "", focusedEntryID: Int? = nil) {
        self.store = store
        self.focusedEntryID = focusedEntryID
        _search = State(initialValue: initialSearch)
        _debouncedSearch = State(initialValue: initialSearch)
    }

    var body: some View {
        if store.history.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("History")
                    .font(.ostDisplay(22, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("OSTs appear here as you add them to a ranking.")
                    .font(.ostBody(13))
                    .foregroundStyle(Theme.textDim)
                Spacer()
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        Text("History")
                            .font(.ostDisplay(22, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                        Text(countSummary)
                            .font(.ostBody(12))
                            .foregroundStyle(Theme.textDim)
                    }
                    HStack(spacing: 10) {
                        searchField
                        Spacer(minLength: 0)
                        if demoCount > 0 { hideDemosButton }
                    }
                    if archiveLoadFailed {
                        Text("Some archived scores could not be loaded. Reopen History to try again.")
                            .font(.ostBody(11)).foregroundStyle(Theme.textDim)
                    }

                    if groupedHistory.isEmpty {
                        Text(debouncedSearch.isEmpty ? "Demo rankings are hidden." : "No matches for \"\(debouncedSearch)\".")
                            .font(.ostBody(13)).foregroundStyle(Theme.textDim)
                            .padding(.top, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ForEach(groupedHistory, id: \.label) { group in
                            VStack(alignment: .leading, spacing: 10) {
                                HistoryGroupHeader(
                                    label: group.label,
                                    inProgress: group.label == store.roundInfo?.currentName && store.roundInfo?.needsStart == false,
                                    isDemo: group.entries.contains(where: \.isDemo),
                                    canRename: group.label != Self.currentRankingLabel && group.label != "Unlabeled",
                                    canMark: group.entries.first?.batchLabel != nil,
                                    onToggleDemo: { demo in
                                        Task { await store.setDemoRanking(label: group.label, demo: demo) }
                                    },
                                    onRename: {
                                        proposedName = group.label
                                        renameTarget = HistoryRenameTarget(label: group.label)
                                    }
                                )

                                if group.label.hasPrefix("Batch 1: 2022 Original") {
                                    Text("Positions 10 and 35 are unavailable in the source images.")
                                        .font(.ostBody(11)).foregroundStyle(Theme.textDim)
                                } else if group.label.hasPrefix("Batch 2: 2024 Group") {
                                    Text("Position 50 was not included in the supplied list.")
                                        .font(.ostBody(11)).foregroundStyle(Theme.textDim)
                                }
                                LazyVStack(spacing: 0) {
                                    ForEach(group.entries) { entry in
                                        HistoryCard(entry: entry, highlighted: entry.id == focusedEntryID)
                                            .id(entry.id)
                                    }
                                }
                                .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 12))
                            }
                        }
                    }
                }
            .padding(20)
                .padding(.bottom, bottomClearance)
            }
            .task(id: archiveKey) {
                let archives = (store.roundInfo?.archives ?? []).filter { $0.restoredAt == nil }
                // Fetch every archive at once; merge in archive order so earlier rounds still win ties.
                let details = await withTaskGroup(of: (Int, RoundArchiveDetail?).self) { group in
                    for (index, archive) in archives.enumerated() {
                        group.addTask { (index, try? await store.assistantRoundArchive(id: archive.id)) }
                    }
                    var collected: [Int: RoundArchiveDetail] = [:]
                    for await (index, detail) in group { collected[index] = detail }
                    return collected
                }
                var results: [Int: HistoryArchiveScore] = [:]
                var failed = false
                for (index, archive) in archives.enumerated() {
                    guard let detail = details[index],
                          let snapshot = try? AssistantLibrary.archived(detail, people: store.people)
                    else { failed = true; continue }
                    results.merge(HistoryArchiveScore.match(entries: store.history, ranking: archive.name, leaderboard: snapshot.leaderboard)) { old, _ in old }
                }
                guard !Task.isCancelled else { return }
                archiveResults = results
                archiveLoadFailed = failed
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear {
                guard let focusedEntryID else { return }
                Task { @MainActor in
                    await Task.yield()
                    withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(focusedEntryID, anchor: .center) }
                }
            }
            .sheet(item: $renameTarget) { target in
                VStack(alignment: .leading, spacing: 16) {
                    Text("Rename ranking").font(.title2.bold())
                    TextField("Ranking name", text: $proposedName)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Cancel") { renameTarget = nil }
                        Spacer()
                        Button("Save name") {
                            isSavingName = true
                            Task {
                                let saved = await store.renameHistoryLabel(from: target.label, to: proposedName)
                                isSavingName = false
                                if saved { renameTarget = nil }
                            }
                        }
                        .disabled(proposedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  || proposedName.count > 80 || isSavingName)
                    }
                }
                .padding(24)
                .frame(maxWidth: 420)
            }
            }
        }
    }

    private var bottomClearance: CGFloat {
        #if os(macOS)
        12
        #else
        90
        #endif
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.textDim)
            TextField("Search titles, franchises, people or rankings…", text: $search)
                .textFieldStyle(.plain).font(.ostBody(13))
                .focused($searchFocused)
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.textDim)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .findShortcut($searchFocused)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 7))
        .frame(maxWidth: searchFocused || !search.isEmpty ? 320 : 240)
        // Debounced so a full filter+group+sort of the history array doesn't
        // run on the main thread every keystroke — same pattern as
        // AddOstView's title debounce, shorter since this is local work.
        .task(id: search) {
            guard !search.isEmpty else { debouncedSearch = ""; return }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            debouncedSearch = search
        }
    }

    /// Filtered entries grouped by batch label, with the live ranking first.
    /// Purely a display ordering —
    /// no business rule lives here.
    private var groupedHistory: [(label: String, entries: [HistoryEntry])] {
        let query = debouncedSearch.trimmingCharacters(in: .whitespaces)
        let entries = store.history.map { entry in
            var result = entry
            if let archived = archiveResults[entry.id] {
                if result.score == nil { result.score = archived.score }
                if result.rank == nil { result.rank = archived.rank }
            }
            return result
        }
        let visible = hideDemos ? entries.filter { !$0.isDemo } : entries
        let filtered = query.isEmpty ? visible : visible.filter { entry in
            [entry.title, entry.source ?? "", entry.sender ?? "", entry.batchLabel ?? ""].contains { $0.localizedCaseInsensitiveContains(query) }
        }
        var byLabel: [String: [HistoryEntry]] = [:]
        for entry in filtered {
            byLabel[entry.batchLabel ?? "Unlabeled", default: []].append(entry)
        }
        return byLabel
            .map { (label: $0.key, entries: $0.value.sorted { lhs, rhs in
                if let a = lhs.rank, let b = rhs.rank { return a < b }
                if lhs.rank != nil { return true }
                if rhs.rank != nil { return false }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }) }
            .sorted { recencyKey(for: $0) > recencyKey(for: $1) }
    }

    private var demoCount: Int { store.history.count(where: \.isDemo) }

    /// Demo rankings are not counted as history.
    private var countSummary: String {
        let counted = "\(store.history.count - demoCount) entries"
        return demoCount == 0 ? counted : "\(counted) · \(demoCount) demo"
    }

    private var hideDemosButton: some View {
        Button {
            hideDemos.toggle()
        } label: {
            Label(hideDemos ? "Show demos" : "Hide demos", systemImage: hideDemos ? "eye" : "eye.slash")
                .font(.ostBody(12, weight: .medium))
                .padding(.horizontal, 10)
                .frame(minHeight: 32)
                .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.textDim)
        .fixedSize()
    }

    /// Mirrors ost_repo.CURRENT_RANKING_LABEL on the Python side — the batch
    /// label every OST in the live, in-progress ranking is recorded under.
    private var archiveKey: String {
        (store.roundInfo?.archives ?? []).map { "\($0.id):\($0.name):\($0.restoredAt ?? "")" }.joined(separator: "|")
            + ":\(store.history.count)"
    }

    private static let currentRankingLabel = "Current Ranking"

    /// Entry IDs keep the ranking order stable even after its label changes.
    private func recencyKey(for group: (label: String, entries: [HistoryEntry])) -> Int {
        if group.label == store.roundInfo?.currentName && store.roundInfo?.needsStart == false { return .max }
        return group.entries.map(\.id).max() ?? 0
    }
}

private struct HistoryRenameTarget: Identifiable {
    let label: String
    var id: String { label }
}

/// One ranking's title with its demo switch and rename button.
private struct HistoryGroupHeader: View {
    let label: String
    let inProgress: Bool
    let isDemo: Bool
    let canRename: Bool
    let canMark: Bool
    let onToggleDemo: (Bool) -> Void
    let onRename: () -> Void

    #if os(iOS)
    private static let controlHeight: CGFloat = 40
    #else
    private static let controlHeight: CGFloat = 26
    #endif

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                    .font(.ostDisplay(13, weight: .semibold))
                    .foregroundStyle(isDemo ? Theme.textDim : Theme.accent)
                    .fixedSize(horizontal: false, vertical: true)
                if inProgress || isDemo {
                    HStack(spacing: 8) {
                        if isDemo { badge }
                        if inProgress {
                            Text("In progress")
                                .font(.ostBody(11, weight: .medium))
                                .foregroundStyle(Theme.accent)
                        }
                    }
                }
            }
            Spacer(minLength: 8)
            if canMark {
                Button { onToggleDemo(!isDemo) } label: {
                    Text(isDemo ? "Unmark demo" : "Mark demo")
                        .font(.ostBody(11, weight: .medium))
                        .padding(.horizontal, 10)
                        .frame(minHeight: Self.controlHeight)
                        .overlay(Capsule().stroke(Theme.separator, lineWidth: 1))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textDim)
                .fixedSize()
                .help(isDemo ? "Count this ranking again" : "Keep it visible but never count it")
                .accessibilityLabel("\(isDemo ? "Unmark" : "Mark") \(label) as a demo ranking")
            }
            if canRename {
                Button(action: onRename) {
                    Image(systemName: "pencil")
                        .font(.system(size: 12))
                        .frame(width: Self.controlHeight, height: Self.controlHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textDim)
                .help("Rename ranking")
                .accessibilityLabel("Rename \(label)")
            }
        }
    }

    private var badge: some View {
        Text("DEMO")
            .font(.ostBody(10, weight: .bold))
            .tracking(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.orange.opacity(0.2), in: Capsule())
            .foregroundStyle(Color.orange)
            .accessibilityLabel("Demo ranking")
    }
}

private struct HistoryCard: View {
    let entry: HistoryEntry
    var highlighted = false
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 14) {
            if let rank = entry.rank {
                Text(String(format: "%02d", rank))
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(rank <= 3 && !entry.isDemo ? Theme.accent : Theme.textDim)
                    .frame(width: 30)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title)
                    .font(.ostBody(13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                HStack(spacing: 8) {
                    if let source = entry.source, !source.isEmpty { Text(source) }
                    if let sender = entry.sender, !sender.isEmpty { Text(sender) }
                }
                .font(.ostBody(11))
                .foregroundStyle(Theme.textDim)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let score = entry.score {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(score.formatted(.number.precision(.fractionLength(2))))
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(entry.isDemo ? Theme.textDim : Theme.accent)
                    Text("SCORE").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.textDim)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(highlighted ? Theme.accent.opacity(0.14) : (isHovered ? Theme.cardSurface : Theme.bgRaised))
        .overlay(alignment: .leading) {
            if highlighted { RoundedRectangle(cornerRadius: 2).fill(Theme.accent).frame(width: 3) }
        }
        .overlay(alignment: .bottom) { Theme.separator.frame(height: 1) }
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Copy title and source", systemImage: "doc.on.doc") {
                Clipboard.copy(TrackText.line(title: entry.title, source: entry.source))
            }
        }
    }
}


/// Project saved archive results onto matching History rows without changing stored data.
struct HistoryArchiveScore {
    let rank: Int?
    let score: Double?

    static func match(entries: [HistoryEntry], ranking: String, leaderboard: [RankEntry]) -> [Int: HistoryArchiveScore] {
        func key(_ title: String, _ source: String?) -> String {
            [title, source ?? ""].map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.joined(separator: "\u{1f}")
        }
        var byTrack: [String: RankEntry] = [:]
        for entry in leaderboard { byTrack[key(entry.ost.title, entry.ost.source)] = entry }
        var results: [Int: HistoryArchiveScore] = [:]
        for entry in entries where entry.batchLabel == ranking {
            if let archived = byTrack[key(entry.title, entry.source)] {
                results[entry.id] = HistoryArchiveScore(rank: archived.rank, score: archived.average)
            }
        }
        return results
    }
}
