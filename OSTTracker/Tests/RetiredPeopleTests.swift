// Restoring a retired round after people were deleted, renamed or merged.

import Foundation
import Testing
@testable import OSTTracker

private let archivedPeople: [Row] = [person(1, "Ana"), person(2, "Ben")]

private func payload(named: Bool = true) -> [String: Any] {
    var result: [String: Any] = [
        "osts": [["id": 10, "title": "Track", "source": "Game", "submitter_id": 2]],
        "ratings": [rating(1, ost: 10, rater: 1, 8), rating(2, ost: 10, rater: 2, 10)],
        "changed_history": [Int](), "created_history": [100],
    ]
    if named { result["people"] = archivedPeople }
    return result
}

private let history: [Row] = [["id": 100, "title": "Track", "source": "Game", "sender": "Ben"]]

private func roster(_ people: [Row], removed: [Row] = []) -> RetiredPeople.Roster {
    RetiredPeople.Roster(people: people, removed: removed)
}

private func restored(
    _ archive: [String: Any], _ roster: RetiredPeople.Roster, history: [Row] = history
) -> (names: [String], submitter: String?, scores: [String: Double]) {
    let result = RetiredPeople.restore(archive, roster: roster, history: history)
    let rows = RetiredPeople.repointed(
        osts: archive["osts"] as! [Row], ratings: archive["ratings"] as! [Row], mapping: result.mapping
    )
    let nameByID = Dictionary(uniqueKeysWithValues: result.roster.people.map {
        (SnapshotMerge.intValue($0["id"])!, $0["name"] as! String)
    })
    let scores = rows.ratings.map {
        (nameByID[SnapshotMerge.intValue($0["rater_id"])!]!, ($0["score"] as! NSNumber).doubleValue)
    }
    return (
        nameByID.values.sorted(),
        SnapshotMerge.intValue(rows.osts[0]["submitter_id"]).flatMap { nameByID[$0] },
        Dictionary(uniqueKeysWithValues: scores)
    )
}

@Suite("Retired round people")
struct RetiredPeopleTests {
    @Test("a deleted person comes back with their scores")
    func deletedPersonReturns() {
        let result = restored(payload(), roster([person(1, "Ana")]))

        #expect(result.names == ["Ana", "Ben"])
        #expect(result.submitter == "Ben")
        #expect(result.scores == ["Ana": 8, "Ben": 10])
    }

    @Test("a renamed person keeps their data and is not duplicated")
    func renamedPersonStays() {
        let result = restored(payload(), roster([person(1, "Ana"), person(2, "Benjamin")]))

        #expect(result.names == ["Ana", "Benjamin"])
        #expect(result.submitter == "Benjamin")
        #expect(result.scores == ["Ana": 8, "Benjamin": 10])
    }

    @Test("a person added again under the same name gets the old scores")
    func readdedPerson() {
        let result = restored(payload(), roster([person(1, "Ana"), person(7, "ben")]))

        #expect(result.names == ["Ana", "ben"])
        #expect(result.scores == ["Ana": 8, "ben": 10])
    }

    @Test("a reused id does not hand scores to the newcomer")
    func reusedID() {
        let result = restored(payload(), roster([person(1, "Ana"), person(2, "Cara"), person(7, "Ben")]))

        #expect(result.submitter == "Ben")
        #expect(result.scores == ["Ana": 8, "Ben": 10])
    }

    @Test("two archived ids that are now one person keep the first score")
    func mergedPeople() {
        let result = restored(payload(), roster([person(5, "Ana")]), history: [])
        let merged = RetiredPeople.repointed(
            osts: [], ratings: payload()["ratings"] as! [Row], mapping: [1: 5, 2: 5]
        )

        #expect(result.names == ["Ana", "Ben"])
        #expect(merged.ratings.count == 1)
        #expect((merged.ratings[0]["score"] as? NSNumber)?.doubleValue == 8)
    }

    @Test("an old snapshot takes names from history, reading handles")
    func namesFromHistory() {
        let people = [person(1, "Ana"), ["id": 2, "name": "Ben", "instagram_username": "benny"] as Row]
        let posted: [Row] = [["id": 100, "title": "Track", "source": "Game", "sender": "@benny"]]

        let named = RetiredPeople.withNames(payload(named: false), roster: roster(people), history: posted)

        #expect(RetiredPeople.names(in: named) == [1: "Ana", 2: "Ben"])
    }

    @Test("names are recorded before a delete, only for rounds that can be restored")
    func remembersBeforeDelete() throws {
        let text = String(decoding: try JSONSerialization.data(withJSONObject: payload(named: false)), as: UTF8.self)
        let archives: [Row] = [
            ["id": 1, "payload": text, "restored_at": NSNull()],
            ["id": 2, "payload": text, "restored_at": "2026-01-01"],
        ]

        let result = RetiredPeople.remembering(archives, roster: roster(archivedPeople), history: history)

        #expect(RetiredPeople.names(in: RetiredPeople.decode(result[0]["payload"]) ?? [:]) == [1: "Ana", 2: "Ben"])
        #expect(result[1]["payload"] as? String == text)
    }

    @Test("a recreated person gets their handles back, unless since taken")
    func handlesReturn() {
        let deleted: Row = ["id": 2, "name": "Ben", "instagram_username": "benny", "instagram_aliases": ["bb"]]
        let removed = RetiredPeople.keepingIdentity(of: deleted, in: [])
        let holder: Row = ["id": 1, "name": "Ana", "instagram_aliases": ["bb"]]

        let result = RetiredPeople.restore(payload(), roster: roster([holder], removed: removed), history: history)
        let ben = result.roster.people.first { $0["name"] as? String == "Ben" }

        #expect(ben?["instagram_username"] as? String == "benny")
        #expect(ben?["instagram_aliases"] as? [String] == [])
        #expect(result.roster.removed.isEmpty)
    }

    @Test("an incoming copy of a round does not lose names this device knew")
    func syncKeepsNames() {
        let merged = RetiredPeople.keepingNames(payload(named: false), from: payload())

        #expect(RetiredPeople.names(in: merged) == [1: "Ana", 2: "Ben"])
    }
}
