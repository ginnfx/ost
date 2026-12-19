// Rules the iPhone's offline store shares with the Python backend, kept free of
// UIKit so they can be tested.

import Foundation

nonisolated enum OfflineRules {
    typealias Rows = [[String: Any]]

    /// ost_repo.add_ost: a retired ranking takes no new OSTs until one is started.
    static func needsNewRanking(roundState: String?, hasActiveOsts: Bool, hasRetiredRounds: Bool) -> Bool {
        roundState == "retired" || (roundState == nil && !hasActiveOsts && hasRetiredRounds)
    }

    /// history_repo.entry_matches: titles match, and sources match unless either is blank.
    static func historyMatch(title: String, source: String?, in history: Rows) -> [String: Any]? {
        func normalized(_ value: Any?) -> String {
            (value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let wantedTitle = normalized(title), wantedSource = normalized(source)
        return history.first { row in
            let rowSource = normalized(row["source"])
            return normalized(row["title"]) == wantedTitle
                && (rowSource.isEmpty || wantedSource.isEmpty || rowSource == wantedSource)
        }
    }

    /// Upsert keyed on (OST, rater), like the Mac. A re-score keeps the row's
    /// id so sync sees one edited row, not a deletion plus an addition.
    static func ratings(
        _ rows: Rows, setting score: Double?, ostID: Int, raterID: Int,
        newID: () -> Int, now: String
    ) -> Rows {
        func isPair(_ row: [String: Any]) -> Bool {
            SnapshotMerge.intValue(row["ost_id"]) == ostID && SnapshotMerge.intValue(row["rater_id"]) == raterID
        }
        guard let score else { return rows.filter { !isPair($0) } }
        let rounded = (score * 100).rounded() / 100
        guard let index = rows.firstIndex(where: isPair) else {
            return rows + [["id": newID(), "ost_id": ostID, "rater_id": raterID, "score": rounded, "updated_at": now]]
        }
        var updated = rows[index]
        updated["score"] = rounded
        updated["updated_at"] = now
        return rows.enumerated().compactMap { offset, row in
            offset == index ? updated : (isPair(row) ? nil : row)
        }
    }
}
