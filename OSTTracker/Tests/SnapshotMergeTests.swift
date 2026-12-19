// Pure tests for the cloud-sync merge: no backend, network or UserDefaults.

import Foundation
import Testing
@testable import OSTTracker

typealias Row = [String: Any]

func makeSnapshot(
    people: [Row] = [], osts: [Row] = [], ratings: [Row] = [], notes: [Row] = []
) -> Data {
    let tables: [String: [Row]] = [
        "people": people, "osts": osts, "ratings": ratings, "notes": notes,
        "ost_history": [], "app_settings": [], "retired_rounds": [],
    ]
    return try! JSONSerialization.data(withJSONObject: ["version": 1, "tables": tables])
}

func table(_ name: String, in snapshot: Data) -> [Row] {
    let object = try! JSONSerialization.jsonObject(with: snapshot) as! [String: Any]
    return (object["tables"] as! [String: [Row]])[name] ?? []
}

func person(_ id: Int, _ name: String) -> Row { ["id": id, "name": name] }
func ost(_ id: Int) -> Row { ["id": id, "title": "Track \(id)", "submitter_id": NSNull()] }
func rating(_ id: Int, ost: Int, rater: Int, _ score: Double, at: String = "2026-01-01T10:00:00") -> Row {
    ["id": id, "ost_id": ost, "rater_id": rater, "score": score, "updated_at": at]
}

private func scores(_ snapshot: Data) -> [String: Double] {
    Dictionary(uniqueKeysWithValues: table("ratings", in: snapshot).map {
        ("\($0["ost_id"] as! Int):\($0["rater_id"] as! Int)", ($0["score"] as! NSNumber).doubleValue)
    })
}

@Suite("SnapshotMerge")
struct SnapshotMergeTests {
    let people = [person(1, "Ana")]
    let osts = [ost(1), ost(2)]

    @Test("a re-score that changed the row id is still one rating")
    func rescoreWithNewID() throws {
        let base = makeSnapshot(people: people, osts: osts, ratings: [rating(5, ost: 1, rater: 1, 6)])
        let local = makeSnapshot(people: people, osts: osts, ratings: [rating(-9, ost: 1, rater: 1, 8)])

        let merged = try SnapshotMerge.merge(base: base, local: local, remote: base)

        #expect(scores(merged) == ["1:1": 8])
    }

    @Test("the same pair rated on two devices yields one row")
    func samePairBothSides() throws {
        let base = makeSnapshot(people: people, osts: osts)
        let local = makeSnapshot(people: people, osts: osts, ratings: [rating(-9, ost: 1, rater: 1, 8)])
        let remote = makeSnapshot(people: people, osts: osts, ratings: [rating(3, ost: 1, rater: 1, 4)])

        let merged = try SnapshotMerge.merge(base: base, local: local, remote: remote)

        #expect(scores(merged) == ["1:1": 4])
    }

    @Test("different pairs that share a row id both survive with unique ids")
    func collidingRowIDs() throws {
        let base = makeSnapshot(people: people, osts: osts)
        let local = makeSnapshot(people: people, osts: osts, ratings: [rating(3, ost: 1, rater: 1, 8)])
        let remote = makeSnapshot(people: people, osts: osts, ratings: [rating(3, ost: 2, rater: 1, 4)])

        let merged = try SnapshotMerge.merge(base: base, local: local, remote: remote)

        #expect(scores(merged) == ["1:1": 8, "2:1": 4])
        #expect(Set(table("ratings", in: merged).map { $0["id"] as! Int }).count == 2)
    }

    @Test("the same person added on two devices becomes one")
    func sameName() throws {
        let base = makeSnapshot(osts: osts)
        let local = makeSnapshot(people: [person(-5, "bob")], osts: osts, ratings: [rating(-1, ost: 1, rater: -5, 8)])
        let remote = makeSnapshot(people: [person(9, "Bob")], osts: osts, ratings: [rating(2, ost: 2, rater: 9, 4)])

        let merged = try SnapshotMerge.merge(base: base, local: local, remote: remote)

        #expect(table("people", in: merged).map { $0["id"] as! Int } == [9])
        #expect(scores(merged) == ["1:9": 8, "2:9": 4])
    }

    @Test("a score entered under a person's old id follows the person")
    func editUnderOldID() throws {
        let base = makeSnapshot(people: [person(-5, "Bob")], osts: osts)
        let local = makeSnapshot(people: [person(-5, "Bob")], osts: osts, ratings: [rating(-1, ost: 1, rater: -5, 7)])
        let remote = makeSnapshot(people: [person(9, "Bob")], osts: osts)

        let merged = try SnapshotMerge.merge(base: base, local: local, remote: remote)

        #expect(scores(merged) == ["1:9": 7])
    }

    @Test("a rename plus a new person reusing the old name stay two people")
    func renameIsNotReconciled() throws {
        let base = makeSnapshot(people: [person(1, "Al")])
        let remote = makeSnapshot(people: [person(1, "Albert"), person(9, "Al")])

        let merged = try SnapshotMerge.merge(base: base, local: base, remote: remote)

        #expect(Set(table("people", in: merged).map { $0["id"] as! Int }) == [1, 9])
    }

    @Test("names differing only in case within one library are two people")
    func caseSensitivePeople() throws {
        let both = makeSnapshot(people: [person(1, "bob"), person(2, "Bob")])

        let merged = try SnapshotMerge.merge(base: both, local: both, remote: both)

        #expect(table("people", in: merged).count == 2)
    }

    @Test("ratings for an OST deleted on the other device are dropped")
    func orphans() throws {
        let base = makeSnapshot(people: people, osts: osts)
        let local = makeSnapshot(people: people, osts: [ost(2)])
        let remote = makeSnapshot(people: people, osts: osts, ratings: [rating(3, ost: 1, rater: 1, 4)])

        let merged = try SnapshotMerge.merge(base: base, local: local, remote: remote)

        #expect(table("osts", in: merged).count == 1)
        #expect(table("ratings", in: merged).isEmpty)
    }

    @Test("a respelled timestamp or explicit null on the cloud side is not an edit")
    func formattingIsNotAChange() throws {
        let base = makeSnapshot(people: people, osts: osts, ratings: [rating(5, ost: 1, rater: 1, 6, at: "2026-01-01T10:00:00Z")])
        var respelled = rating(5, ost: 1, rater: 1, 6)
        respelled["extra"] = NSNull()
        let remote = makeSnapshot(people: people, osts: osts, ratings: [respelled])
        let local = makeSnapshot(people: people, osts: osts, ratings: [rating(5, ost: 1, rater: 1, 9, at: "2026-01-02T10:00:00Z")])

        let merged = try SnapshotMerge.merge(base: base, local: local, remote: remote)

        #expect(scores(merged) == ["1:1": 9])
    }

    @Test("a table the other side does not send is not treated as emptied")
    func missingTable() throws {
        let base = makeSnapshot(people: people, notes: [["id": 1, "title": "keep"]])
        let partial = try JSONSerialization.data(withJSONObject: ["version": 1, "tables": ["people": people]])

        let merged = try SnapshotMerge.merge(base: base, local: base, remote: partial)

        #expect(table("notes", in: merged).count == 1)
    }

    @Test("an unreadable cloud payload throws instead of reading as empty")
    func unsupportedFormat() {
        let base = makeSnapshot(people: people)
        #expect(throws: (any Error).self) {
            try SnapshotMerge.merge(base: base, local: base, remote: Data("{}".utf8))
        }
    }

    @Test("sanitize keeps the newest rating of a duplicated pair")
    func sanitize() throws {
        let dirty = makeSnapshot(people: people, osts: osts, ratings: [
            rating(1, ost: 1, rater: 1, 3, at: "2026-01-02T10:00:00Z"),
            rating(2, ost: 1, rater: 1, 9, at: "2026-01-01T10:00:00Z"),
            rating(3, ost: 77, rater: 1, 5),
        ])

        #expect(scores(try SnapshotMerge.sanitize(dirty)) == ["1:1": 3])
    }

    @Test("row order does not make two snapshots differ")
    func orderInsensitive() {
        let forward = makeSnapshot(osts: [ost(1), ost(2)])
        let backward = makeSnapshot(osts: [ost(2), ost(1)])

        #expect(SnapshotCompare.isSame(forward, backward))
    }
}
