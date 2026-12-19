// Equality for portable sync snapshots. Devices re-serialize the same row
// differently (timestamp spelling, explicit nulls, row order, JSON escaping
// inside payload strings), and none of that is an edit.

import Foundation

nonisolated enum SnapshotCompare {
    static func isSame(_ lhs: Data, _ rhs: Data) -> Bool {
        guard let left = fingerprint(lhs), let right = fingerprint(rhs) else { return lhs == rhs }
        return left == right
    }

    static func isSameRow(_ lhs: [String: Any]?, _ rhs: [String: Any]?, ignoring: Set<String> = []) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (left?, right?): canonical(left, ignoring: ignoring) == canonical(right, ignoring: ignoring)
        default: false
        }
    }

    /// "2026-01-01T10:00:00Z", "...+00:00" and "2026-01-01 10:00:00" are one instant.
    static func timestamp(_ value: String) -> String {
        var text = value.replacingOccurrences(of: "T", with: " ")
        for suffix in ["Z", "+00:00"] where text.hasSuffix(suffix) {
            text.removeLast(suffix.count)
        }
        return text
    }

    private static func fingerprint(_ data: Data) -> [String: [String]]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tables = object["tables"] as? [String: [[String: Any]]] else { return nil }
        return tables.filter { !$0.value.isEmpty }.mapValues { rows in rows.map { canonical($0) }.sorted() }
    }

    private static func canonical(_ row: [String: Any], ignoring: Set<String> = []) -> String {
        let kept = row.filter { !ignoring.contains($0.key) }
        guard let data = try? JSONSerialization.data(withJSONObject: scrub(kept, key: ""), options: [.sortedKeys]) else {
            return String(describing: kept)
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func scrub(_ value: Any, key: String) -> Any {
        if let object = value as? [String: Any] {
            return object.reduce(into: [String: Any]()) { result, pair in
                guard !(pair.value is NSNull) else { return }
                result[pair.key] = scrub(pair.value, key: pair.key)
            }
        }
        if let array = value as? [Any] { return array.map { scrub($0, key: key) } }
        guard let text = value as? String else { return value }
        if key.hasSuffix("_at") { return timestamp(text) }
        if key == "payload",
           let nested = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
            return scrub(nested, key: "")
        }
        return text
    }
}
