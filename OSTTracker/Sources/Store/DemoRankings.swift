// Rankings marked as demos: shown in History, never counted. Mirrors
// demo_batches.py: `app_settings` "demo_batch:<trimmed batch label>" = "1".

import Foundation

nonisolated enum DemoRankings {
    typealias Rows = [[String: Any]]

    static let prefix = "demo_batch:"

    private static func trimmed(_ label: String) -> String {
        label.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func key(_ label: String) -> String { prefix + trimmed(label) }

    static func labels(in settings: Rows) -> Set<String> {
        Set(settings.compactMap { row in
            guard let key = row["key"] as? String, key.hasPrefix(prefix),
                  row["value"] as? String == "1" else { return nil }
            return String(key.dropFirst(prefix.count))
        })
    }

    static func isDemo(_ label: String?, labels: Set<String>) -> Bool {
        label.map { labels.contains(trimmed($0)) } ?? false
    }

    static func setting(_ demo: Bool, label: String, in settings: Rows) -> Rows {
        let key = key(label)
        let others = settings.filter { $0["key"] as? String != key }
        return demo ? others + [["key": key, "value": "1"]] : others
    }

    /// After entries move to `newLabel`, it is a demo exactly when one of the
    /// labels they came from was.
    static func relabeling(_ settings: Rows, from oldLabels: [String], to newLabel: String) -> Rows {
        guard !oldLabels.isEmpty else { return settings }
        let marked = labels(in: settings)
        let wasDemo = oldLabels.contains { isDemo($0, labels: marked) }
        let cleared = (oldLabels + [newLabel]).reduce(settings) { setting(false, label: $1, in: $0) }
        return wasDemo ? setting(true, label: newLabel, in: cleared) : cleared
    }

    /// History rows as the app receives them, each carrying its demo flag.
    static func annotated(_ history: Rows, settings: Rows) -> Rows {
        let marked = labels(in: settings)
        return history.map { row in
            var copy = row
            copy["demo"] = isDemo(row["batch_label"] as? String, labels: marked)
            return copy
        }
    }

    /// History that counts as already used.
    static func counted(_ history: Rows, settings: Rows) -> Rows {
        let marked = labels(in: settings)
        return history.filter { !isDemo($0["batch_label"] as? String, labels: marked) }
    }
}
