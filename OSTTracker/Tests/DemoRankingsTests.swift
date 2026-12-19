// Demo rankings: the stored mark, and everything that must ignore marked history.

import Foundation
import Testing
@testable import OSTTracker

private func entry(_ id: Int, batch: String, sender: String? = nil, demo: Bool? = nil) -> HistoryEntry {
    HistoryEntry(id: id, title: "Track", source: "Game", batchLabel: batch, sender: sender, createdAt: "", demo: demo)
}

private func snapshot(settings: [Row]) -> Data {
    let tables: [String: [Row]] = [
        "people": [], "osts": [], "ratings": [], "notes": [],
        "ost_history": [], "app_settings": settings, "retired_rounds": [],
    ]
    return try! JSONSerialization.data(withJSONObject: ["version": 1, "tables": tables])
}

private func labels(_ settings: [Row]) -> Set<String> { DemoRankings.labels(in: settings) }

@Suite("Demo rankings")
struct DemoRankingTests {
    let marked = DemoRankings.setting(true, label: " Practice ", in: [])

    @Test("the mark is stored under the trimmed label and removed when off")
    func storedMark() {
        #expect(marked.map { $0["key"] as? String } == ["demo_batch:Practice"])
        #expect(marked.first?["value"] as? String == "1")
        #expect(DemoRankings.setting(false, label: "Practice", in: marked).isEmpty)
    }

    @Test("renaming moves the mark, and clears a stale one on the new name")
    func rename() {
        #expect(labels(DemoRankings.relabeling(marked, from: ["Practice"], to: "Spring")) == ["Spring"])
        #expect(labels(DemoRankings.relabeling(marked, from: ["Real"], to: "Practice")).isEmpty)
        #expect(labels(DemoRankings.relabeling(marked, from: [], to: "Spring")) == ["Practice"])
    }

    @Test("history rows carry the flag and demos are not counted")
    func flags() {
        let history: [Row] = [["id": 1, "batch_label": "Practice"], ["id": 2, "batch_label": "Spring"]]

        #expect(DemoRankings.annotated(history, settings: marked).map { $0["demo"] as? Bool } == [true, false])
        #expect(DemoRankings.counted(history, settings: marked).map { $0["id"] as? Int } == [2])
    }

    @Test("a backend that sends no demo flag decodes as a real ranking")
    func optionalFlag() throws {
        let json = #"{"id":1,"title":"Track","source":null,"batchLabel":"A","sender":null,"createdAt":""}"#

        let decoded = try JSONDecoder().decode(HistoryEntry.self, from: Data(json.utf8))

        #expect(!decoded.isDemo)
    }

    @Test("a track only in a demo ranking can be added again")
    func duplicateCheck() {
        #expect(AddOstRules.historyConflict(title: "track", source: "game", history: [entry(1, batch: "P", demo: true)]) == nil)
        #expect(AddOstRules.historyConflict(title: "track", source: "game", history: [entry(1, batch: "S")])?.id == 1)
    }

    @Test("cloud sync keeps a mark added on either side and honours a removal")
    func syncMerge() throws {
        let spring = DemoRankings.setting(true, label: "Spring", in: [])
        let added = try SnapshotMerge.merge(
            base: snapshot(settings: []), local: snapshot(settings: marked), remote: snapshot(settings: spring)
        )
        let removed = try SnapshotMerge.merge(
            base: snapshot(settings: marked), local: snapshot(settings: []), remote: snapshot(settings: marked)
        )

        #expect(labels(table("app_settings", in: added)) == ["Practice", "Spring"])
        #expect(labels(table("app_settings", in: removed)).isEmpty)
    }
}
