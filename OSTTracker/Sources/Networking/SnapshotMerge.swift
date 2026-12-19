// Three-way, row-level merge of portable snapshots. The last-synced base tells
// a change apart from a device that merely holds an older copy. Ratings are
// identified by (OST, rater), never by row id: each device numbers its own.

import Foundation

nonisolated enum SnapshotMerge {
    typealias Rows = [[String: Any]]
    typealias Tables = [String: Rows]

    static let tableNames = ["people", "osts", "ratings", "notes", "ost_history", "app_settings", "retired_rounds"]

    static func emptySnapshot() throws -> Data {
        try encode(Dictionary(uniqueKeysWithValues: tableNames.map { ($0, Rows()) }))
    }

    static func containsRows(_ snapshot: Data) -> Bool {
        ((try? tables(snapshot)) ?? [:]).values.contains { !$0.isEmpty }
    }

    static func merge(base: Data, local: Data, remote: Data) throws -> Data {
        let baseTables = try tables(base)
        // A table one side doesn't know about is unchanged there, not emptied.
        let localTables = try baseTables.merging(tables(local)) { _, new in new }
        let remoteTables = try baseTables.merging(tables(remote)) { _, new in new }

        let people = threeWay("people", base: baseTables, local: localTables, remote: remoteTables)
        let aliases = PeopleReconciler.aliases(
            survivors: people,
            sources: [remoteTables, localTables, baseTables].map { $0["people"] ?? [] }
        )
        let b = PeopleReconciler.remap(baseTables, aliases)
        let l = PeopleReconciler.remap(localTables, aliases)
        let r = PeopleReconciler.remap(remoteTables, aliases)

        var merged = Tables()
        for name in tableNames where name != "people" {
            merged[name] = threeWay(name, base: b, local: l, remote: r)
        }
        merged["people"] = people.filter { aliases[intValue($0["id"]) ?? .min] == nil }
        return try encode(removingOrphans(merged))
    }

    /// Makes a single snapshot safe to apply: one rating per (OST, rater), one
    /// person per name and no rows pointing at something that no longer exists.
    static func sanitize(_ snapshot: Data) throws -> Data {
        let source = try tables(snapshot)
        let people = source["people"] ?? []
        let aliases = PeopleReconciler.aliases(survivors: people, sources: [people])
        var cleaned = PeopleReconciler.remap(source, aliases)
        cleaned["people"] = cleaned["people"]?.filter { aliases[intValue($0["id"]) ?? .min] == nil }
        return try encode(removingOrphans(cleaned))
    }

    static func intValue(_ value: Any?) -> Int? {
        (value as? NSNumber)?.intValue ?? (value as? String).flatMap(Int.init)
    }

    private static func tables(_ data: Data) throws -> Tables {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              intValue(object["version"]) == 1,
              let tables = object["tables"] as? Tables else {
            throw NSError(domain: "OSTTrackerCloudSync", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Cloud data has an unsupported format."])
        }
        return tables
    }

    private static func encode(_ tables: Tables) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["version": 1, "tables": tables], options: [.sortedKeys])
    }

    private static func rowKey(_ row: [String: Any], table: String) -> String? {
        switch table {
        case "ratings":
            guard let ost = intValue(row["ost_id"]), let rater = intValue(row["rater_id"]) else { return nil }
            return "\(ost):\(rater)"
        case "app_settings":
            return row["key"] as? String
        default:
            return row["id"].map { String(describing: $0) }
        }
    }

    private static func isNewer(_ row: [String: Any], than other: [String: Any]) -> Bool {
        SnapshotCompare.timestamp(row["updated_at"] as? String ?? "")
            >= SnapshotCompare.timestamp(other["updated_at"] as? String ?? "")
    }

    private static func indexed(_ rows: Rows, table: String) -> [String: [String: Any]] {
        Dictionary(rows.compactMap { row in rowKey(row, table: table).map { ($0, row) } },
                   uniquingKeysWith: { old, new in isNewer(new, than: old) ? new : old })
    }

    private static func threeWay(_ table: String, base: Tables, local: Tables, remote: Tables) -> Rows {
        let b = indexed(base[table] ?? [], table: table)
        let l = indexed(local[table] ?? [], table: table)
        let r = indexed(remote[table] ?? [], table: table)
        let ignoring: Set<String> = table == "ratings" ? ["id"] : []
        return Set(b.keys).union(l.keys).union(r.keys).sorted().compactMap { key in
            let localChanged = !SnapshotCompare.isSameRow(l[key], b[key], ignoring: ignoring)
            let remoteChanged = !SnapshotCompare.isSameRow(r[key], b[key], ignoring: ignoring)
            return localChanged && !remoteChanged ? l[key] : r[key]
        }
    }

    private static func removingOrphans(_ tables: Tables) -> Tables {
        var result = tables
        let people = tables["people"].map { Set($0.compactMap { intValue($0["id"]) }) }
        if let people, let osts = tables["osts"] {
            result["osts"] = osts.map { row in
                guard let submitter = intValue(row["submitter_id"]), !people.contains(submitter) else { return row }
                var copy = row
                copy["submitter_id"] = NSNull()
                return copy
            }
        }
        guard let ratings = tables["ratings"] else { return result }
        let osts = tables["osts"].map { Set($0.compactMap { intValue($0["id"]) }) }
        let valid = ratings.filter { row in
            guard let ost = intValue(row["ost_id"]), let rater = intValue(row["rater_id"]) else { return false }
            return (osts?.contains(ost) ?? true) && (people?.contains(rater) ?? true)
        }
        let unique = indexed(valid, table: "ratings")
        result["ratings"] = withUniqueIDs(unique.keys.sorted().compactMap { unique[$0] })
        return result
    }

    /// Row ids are a primary key on the Mac, so two devices' numbering must not collide.
    private static func withUniqueIDs(_ rows: Rows) -> Rows {
        var used = Set<Int>()
        var spare = min(0, rows.compactMap { intValue($0["id"]) }.min() ?? 0) - 1
        return rows.map { row in
            if let id = intValue(row["id"]), used.insert(id).inserted { return row }
            var copy = row
            copy["id"] = spare
            used.insert(spare)
            spare -= 1
            return copy
        }
    }
}
