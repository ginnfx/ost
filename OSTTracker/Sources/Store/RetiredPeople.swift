// The people referred to by retired rounds; mirrors round_people.py and
// person_identity.py in the Python backend. A snapshot stores
// `people: [{id, name}]` so deleting someone later neither loses their scores
// on restore nor lets them land on somebody else.

import Foundation

nonisolated enum RetiredPeople {
    typealias Rows = [[String: Any]]

    /// Everyone on this device, plus the handles of people who were deleted.
    /// Identities are private and never synced.
    struct Roster {
        var people: Rows
        var removed: Rows
    }

    static func ids(in payload: [String: Any]) -> Set<Int> {
        let osts = payload["osts"] as? Rows ?? []
        let ratings = payload["ratings"] as? Rows ?? []
        return Set((osts.map { $0["submitter_id"] } + ratings.map { $0["rater_id"] })
            .compactMap(SnapshotMerge.intValue))
    }

    /// Names recorded in the snapshot, by the id they had at the time.
    static func names(in payload: [String: Any]) -> [Int: String] {
        (payload["people"] as? Rows ?? []).reduce(into: [:]) { result, person in
            guard let id = SnapshotMerge.intValue(person["id"]),
                  let name = person["name"] as? String, !name.isEmpty else { return }
            result[id] = name
        }
    }

    static func current(ids: Set<Int>, in people: Rows) -> Rows {
        ids.sorted().compactMap { id in name(of: id, in: people).map { ["id": id, "name": $0] } }
    }

    /// The snapshot with any missing names filled in.
    static func withNames(_ payload: [String: Any], roster: Roster, history: Rows) -> [String: Any] {
        let missing = ids(in: payload).subtracting(names(in: payload).keys)
        guard !missing.isEmpty else { return payload }
        let senders = historySenders(payload, roster: roster, history: history)
        let added: Rows = missing.sorted().compactMap { id in
            recordedName(id, sender: senders[id], roster: roster).map { ["id": id, "name": $0] }
        }
        guard !added.isEmpty else { return payload }
        var result = payload
        result["people"] = (payload["people"] as? Rows ?? []) + added
        return result
    }

    /// Fills in names for every round that can still be restored. Must run
    /// before a person is deleted.
    static func remembering(_ archives: Rows, roster: Roster, history: Rows) -> Rows {
        archives.map { row in
            guard row["restored_at"] == nil || row["restored_at"] is NSNull,
                  let payload = decode(row["payload"]) else { return row }
            let named = withNames(payload, roster: roster, history: history)
            guard names(in: named).count > names(in: payload).count else { return row }
            return replacingPayload(of: row, with: named)
        }
    }

    /// Keeps names a local copy of the same round knew and the incoming one lacks.
    static func keepingNames(_ payload: [String: Any], from earlier: [String: Any]) -> [String: Any] {
        guard ostIDs(payload) == ostIDs(earlier) else { return payload }
        let known = names(in: payload)
        let added = (earlier["people"] as? Rows ?? []).filter { person in
            SnapshotMerge.intValue(person["id"]).map { known[$0] == nil } ?? false
        }
        guard !added.isEmpty else { return payload }
        var result = payload
        result["people"] = (payload["people"] as? Rows ?? []) + added
        return result
    }

    /// Remembers a deleted person's handles so a restore can give them back.
    static func keepingIdentity(of person: [String: Any], in removed: Rows) -> Rows {
        guard let name = person["name"] as? String, !handles(person).isEmpty else { return removed }
        return removed.filter { $0["name"] as? String != name } + [[
            "name": name,
            "instagram_username": person["instagram_username"] ?? NSNull(),
            "instagram_aliases": person["instagram_aliases"] ?? [String](),
        ]]
    }

    /// Makes sure everyone in a snapshot exists and returns old id -> live id.
    /// A live id keeps its data unless somebody else answers to the recorded
    /// name. A missing person is found by name or handle, else recreated.
    static func restore(
        _ payload: [String: Any], roster: Roster, history: Rows
    ) -> (roster: Roster, mapping: [Int: Int]) {
        let recorded = names(in: withNames(payload, roster: roster, history: history))
        let referenced = ids(in: payload).sorted()
        var mapping = liveTargets(referenced, recorded: recorded, roster: roster)
        var next = roster
        for id in referenced where mapping[id] == nil {
            let label = displayName(for: recorded[id] ?? "Removed participant \(id)", roster: next)
            if let known = holder(of: label, in: next.people) {
                mapping[id] = known
            } else {
                next = recreating(id: id, name: label, in: next)
                mapping[id] = id
            }
        }
        return (next, mapping)
    }

    /// The snapshot's OSTs and ratings, repointed at live people. Two old ids
    /// can become one person; the first score for an OST wins.
    static func repointed(osts: Rows, ratings: Rows, mapping: [Int: Int]) -> (osts: Rows, ratings: Rows) {
        let newOsts = osts.map { row in
            var copy = row
            copy["submitter_id"] = SnapshotMerge.intValue(row["submitter_id"]).flatMap { mapping[$0] } ?? NSNull() as Any
            return copy
        }
        var seen = Set<String>()
        let newRatings = ratings.compactMap { row -> [String: Any]? in
            guard let rater = SnapshotMerge.intValue(row["rater_id"]), let target = mapping[rater],
                  seen.insert("\(SnapshotMerge.intValue(row["ost_id"]) ?? 0):\(target)").inserted else { return nil }
            var copy = row
            copy["rater_id"] = target
            return copy
        }
        return (newOsts, newRatings)
    }

    static func decode(_ payload: Any?) -> [String: Any]? {
        guard let text = payload as? String else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    }

    static func replacingPayload(of row: [String: Any], with payload: [String: Any]) -> [String: Any] {
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else { return row }
        var copy = row
        copy["payload"] = String(decoding: data, as: UTF8.self)
        return copy
    }

    // MARK: Matching

    private static func ostIDs(_ payload: [String: Any]) -> Set<Int> {
        let osts = payload["osts"] as? Rows ?? []
        let ratings = payload["ratings"] as? Rows ?? []
        return Set((osts.map { $0["id"] } + ratings.map { $0["ost_id"] }).compactMap(SnapshotMerge.intValue))
    }

    private static func name(of id: Int, in people: Rows) -> String? {
        people.first { SnapshotMerge.intValue($0["id"]) == id }?["name"] as? String
    }

    private static func isSameName(_ lhs: String, _ rhs: String) -> Bool {
        lhs.caseInsensitiveCompare(rhs) == .orderedSame
    }

    /// The person with this name: exact, else the only one ignoring case.
    private static func named(_ name: String, in people: Rows) -> Int? {
        let exact = people.filter { $0["name"] as? String == name }
        let matches = exact.isEmpty ? people.filter { isSameName($0["name"] as? String ?? "", name) } : exact
        return matches.count == 1 ? SnapshotMerge.intValue(matches[0]["id"]) : nil
    }

    private static func handle(_ value: String) -> String {
        String(value.trimmingCharacters(in: .whitespacesAndNewlines).drop { $0 == "@" }).lowercased()
    }

    private static func handles(_ row: [String: Any]) -> Set<String> {
        let username = [row["instagram_username"] as? String].compactMap { $0 }
        return Set((username + (row["instagram_aliases"] as? [String] ?? [])).map(handle).filter { !$0.isEmpty })
    }

    private static func onlyOwner(of sender: String, in rows: Rows) -> [String: Any]? {
        let owners = rows.filter { handles($0).contains(handle(sender)) }
        return owners.count == 1 ? owners[0] : nil
    }

    /// Who a name or history sender means. "@..." is read as a handle first.
    private static func holder(of sender: String, in people: Rows) -> Int? {
        let byHandle = { onlyOwner(of: sender, in: people).flatMap { SnapshotMerge.intValue($0["id"]) } }
        return sender.hasPrefix("@")
            ? byHandle() ?? named(sender, in: people)
            : named(sender, in: people) ?? byHandle()
    }

    /// The person's name behind `sender`, or `sender` if nobody has it.
    private static func displayName(for sender: String, roster: Roster) -> String {
        if let id = holder(of: sender, in: roster.people), let found = name(of: id, in: roster.people) { return found }
        return onlyOwner(of: sender, in: roster.removed)?["name"] as? String ?? sender
    }

    /// Submitter names as history recorded them for this round.
    private static func historySenders(
        _ payload: [String: Any], roster: Roster, history: Rows
    ) -> [Int: String] {
        func key(_ row: [String: Any]) -> String {
            [row["title"], row["source"]]
                .map { ($0 as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .joined(separator: "\u{1f}")
        }
        let listed = ["changed_history", "created_history"].flatMap { key -> [Any] in payload[key] as? [Any] ?? [] }
        let historyIDs = Set(listed.compactMap(SnapshotMerge.intValue))
        var senders: [String: String] = [:]
        for row in history {
            guard let id = SnapshotMerge.intValue(row["id"]), historyIDs.contains(id),
                  let sender = row["sender"] as? String, !sender.isEmpty else { continue }
            senders[key(row)] = sender
        }
        var votes: [Int: [String: Int]] = [:]
        for ost in payload["osts"] as? Rows ?? [] {
            guard let sender = senders[key(ost)],
                  let submitter = SnapshotMerge.intValue(ost["submitter_id"]) else { continue }
            votes[submitter, default: [:]][displayName(for: sender, roster: roster), default: 0] += 1
        }
        return votes.compactMapValues { counts in
            counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        }
    }

    /// A live person keeps their name unless somebody else answers to the
    /// history sender, which proves the id was reused.
    private static func recordedName(_ id: Int, sender: String?, roster: Roster) -> String? {
        guard let live = name(of: id, in: roster.people) else { return sender }
        if let sender, let other = holder(of: sender, in: roster.people), other != id { return sender }
        return live
    }

    /// Where each snapshot id that is still in use goes. It moves only when
    /// somebody else answers to the recorded name; otherwise it was renamed.
    private static func liveTargets(_ ids: [Int], recorded: [Int: String], roster: Roster) -> [Int: Int] {
        var targets: [Int: Int] = [:]
        for id in ids {
            guard let live = name(of: id, in: roster.people) else { continue }
            let other = recorded[id].flatMap { isSameName(live, $0) ? nil : holder(of: $0, in: roster.people) }
            targets[id] = other ?? id
        }
        // Two people cannot be one.
        if Set(targets.values).count < targets.count {
            return Dictionary(uniqueKeysWithValues: targets.keys.map { ($0, $0) })
        }
        return targets
    }

    /// Adds a missing person back, with any handle nobody has taken since.
    private static func recreating(id: Int, name: String, in roster: Roster) -> Roster {
        var person: [String: Any] = ["id": id, "name": name]
        var next = roster
        if let identity = roster.removed.first(where: { $0["name"] as? String == name }) {
            let taken = roster.people.reduce(into: Set<String>()) { $0.formUnion(handles($1)) }
            if let username = identity["instagram_username"] as? String, !taken.contains(handle(username)) {
                person["instagram_username"] = username
            }
            person["instagram_aliases"] = (identity["instagram_aliases"] as? [String] ?? [])
                .filter { !taken.contains(handle($0)) }
            next.removed = roster.removed.filter { $0["name"] as? String != name }
        }
        next.people = roster.people + [person]
        return next
    }
}
