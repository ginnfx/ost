// The same person added on two devices has two ids. Names are unique per
// library, so a shared name means one person: pick one id and repoint
// everything that referred to the other.

import Foundation

nonisolated enum PeopleReconciler {
    typealias Rows = SnapshotMerge.Rows
    typealias Tables = SnapshotMerge.Tables

    /// `survivors` are the people that will exist afterwards. `sources` are the
    /// people tables they came from, the cloud's first. Returns old id -> kept id.
    static func aliases(survivors: Rows, sources: [Rows]) -> [Int: Int] {
        let strict = caseSensitiveNames(sources)
        func key(_ row: [String: Any]) -> String? {
            guard let name = (row["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { return nil }
            let folded = name.precomposedStringWithCanonicalMapping.lowercased()
            return strict.contains(folded) ? name : folded
        }
        let cloudIDs = Set((sources.first ?? []).compactMap { SnapshotMerge.intValue($0["id"]) })
        // Positive ids were issued by the Mac database, whose private
        // per-person data is matched by id, so those win.
        func preference(_ id: Int) -> (Int, Int, Int) { (id > 0 ? 0 : 1, cloudIDs.contains(id) ? 0 : 1, id) }

        var groups: [String: [Int]] = [:]
        for row in survivors {
            guard let id = SnapshotMerge.intValue(row["id"]), let name = key(row) else { continue }
            groups[name, default: []].append(id)
        }
        let kept = groups.compactMapValues { ids in ids.min { preference($0) < preference($1) } }

        var aliases: [Int: Int] = [:]
        for (name, ids) in groups {
            for id in ids where id != kept[name] { aliases[id] = kept[name] }
        }
        let survivorIDs = Set(survivors.compactMap { SnapshotMerge.intValue($0["id"]) })
        for row in sources.joined() {
            guard let id = SnapshotMerge.intValue(row["id"]), !survivorIDs.contains(id),
                  aliases[id] == nil, let name = key(row), let target = kept[name] else { continue }
            aliases[id] = target
        }
        return aliases
    }

    static func remap(_ tables: Tables, _ aliases: [Int: Int]) -> Tables {
        guard !aliases.isEmpty else { return tables }
        var result = tables
        result["osts"] = tables["osts"].map { repoint($0, column: "submitter_id", aliases) }
        result["ratings"] = tables["ratings"].map { repoint($0, column: "rater_id", aliases) }
        result["retired_rounds"] = tables["retired_rounds"].map { rows in rows.map { remapArchive($0, aliases) } }
        return result
    }

    /// Two people differing only in letter case within one library are two people.
    private static func caseSensitiveNames(_ sources: [Rows]) -> Set<String> {
        sources.reduce(into: Set<String>()) { strict, rows in
            let names = rows.compactMap { ($0["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            let spellings = Dictionary(grouping: Set(names)) { $0.precomposedStringWithCanonicalMapping.lowercased() }
            strict.formUnion(spellings.filter { $0.value.count > 1 }.keys)
        }
    }

    private static func repoint(_ rows: Rows, column: String, _ aliases: [Int: Int]) -> Rows {
        rows.map { row in
            guard let id = SnapshotMerge.intValue(row[column]), let target = aliases[id] else { return row }
            var copy = row
            copy[column] = target
            return copy
        }
    }

    /// Retired rounds keep their own copy of OSTs and ratings as a JSON string.
    private static func remapArchive(_ row: [String: Any], _ aliases: [Int: Int]) -> [String: Any] {
        guard let text = row["payload"] as? String,
              var payload = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let osts = payload["osts"] as? Rows,
              let ratings = payload["ratings"] as? Rows else { return row }
        let people = payload["people"] as? Rows ?? []
        let referenced = osts.map { $0["submitter_id"] } + ratings.map { $0["rater_id"] } + people.map { $0["id"] }
        guard referenced.contains(where: { SnapshotMerge.intValue($0).map { aliases[$0] != nil } ?? false }) else { return row }
        var seen = Set<String>()
        var named = Set<Int>()
        if payload["people"] != nil {
            payload["people"] = repoint(people, column: "id", aliases).filter {
                SnapshotMerge.intValue($0["id"]).map { named.insert($0).inserted } ?? false
            }
        }
        payload["osts"] = repoint(osts, column: "submitter_id", aliases)
        payload["ratings"] = repoint(ratings, column: "rater_id", aliases).filter {
            seen.insert("\(String(describing: $0["ost_id"])):\(String(describing: $0["rater_id"]))").inserted
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else { return row }
        var copy = row
        copy["payload"] = String(decoding: data, as: UTF8.self)
        return copy
    }
}
