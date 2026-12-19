// Sync ordering and the per-user base, against an in-memory cloud and library.
// Uses a throwaway UserDefaults suite, never the app's own.

import Foundation
import Testing
@testable import OSTTracker

/// A private defaults domain, removed when the test finishes.
final class ScratchDefaults {
    let name = "ost-tests-\(UUID().uuidString)"
    let defaults: UserDefaults
    init() { defaults = UserDefaults(suiteName: name)! }
    deinit { UserDefaults.standard.removePersistentDomain(forName: name) }
}

private struct ApplyFailed: Error {}

private final class FakeSync {
    var local: Data
    var cloud: CloudDocument?
    var uploads = 0
    var applyFails = false
    var afterUpload: (() -> Void)?
    var beforeSnapshot: (() -> Void)?

    init(local: Data, cloud: CloudDocument?) {
        self.local = local
        self.cloud = cloud
    }

    func engine(_ bases: CloudSyncBaseStore, isMac: Bool = true, userID: String = "user-a") -> CloudSyncEngine {
        CloudSyncEngine(
            userID: userID, isMac: isMac, bases: bases,
            fetch: { self.cloud },
            upload: { payload, expected in
                #expect(expected == self.cloud?.revision)
                self.uploads += 1
                let revision = (self.cloud?.revision ?? 0) + 1
                self.cloud = CloudDocument(revision: revision, payload: payload)
                self.afterUpload?()
                return revision
            },
            snapshot: {
                self.beforeSnapshot?()
                return self.local
            },
            apply: {
                if self.applyFails { throw ApplyFailed() }
                self.local = $0
            }
        )
    }
}

private func library(_ ratings: [Row]) -> Data {
    makeSnapshot(people: [person(1, "Ana")], osts: [ost(1), ost(2), ost(3)], ratings: ratings)
}

private func scored(_ snapshot: Data) -> Set<String> {
    Set(table("ratings", in: snapshot).map { "\($0["ost_id"] as! Int)=\($0["score"] as! Int)" })
}

private let first = rating(1, ost: 1, rater: 1, 5)
private let second = rating(2, ost: 2, rater: 1, 6)
private let third = rating(3, ost: 3, rater: 1, 7)

@Suite("CloudSyncEngine")
struct CloudSyncEngineTests {
    let scratch = ScratchDefaults()
    var bases: CloudSyncBaseStore { CloudSyncBaseStore(defaults: scratch.defaults) }

    @Test("an edit made while the merge uploads is kept on both sides")
    func editDuringMerge() async throws {
        bases.save(library([]), revision: 1, userID: "user-a")
        let fake = FakeSync(local: library([first]), cloud: CloudDocument(revision: 2, payload: library([second])))
        fake.afterUpload = {
            fake.afterUpload = nil
            // Re-scores the very row just uploaded.
            fake.local = library([rating(1, ost: 1, rater: 1, 9)])
        }

        let outcome = try await fake.engine(bases).run()

        #expect(outcome == .merged)
        #expect(scored(fake.local) == ["1=9", "2=6"])
        #expect(scored(fake.cloud!.payload) == ["1=9", "2=6"])
    }

    @Test("an edit made while downloading is not overwritten")
    func editDuringDownload() async throws {
        bases.save(library([first]), revision: 1, userID: "user-a")
        let fake = FakeSync(local: library([first]), cloud: CloudDocument(revision: 2, payload: library([first, second])))
        var snapshots = 0
        // The second read is the check made just before applying.
        fake.beforeSnapshot = {
            snapshots += 1
            if snapshots == 2 { fake.local = library([first, third]) }
        }

        _ = try await fake.engine(bases).run()

        #expect(scored(fake.local) == ["1=5", "2=6", "3=7"])
        #expect(scored(fake.cloud!.payload) == ["1=5", "2=6", "3=7"])
    }

    @Test("a library that never stops changing is left alone")
    func keepsChanging() async throws {
        bases.save(library([first]), revision: 1, userID: "user-a")
        let fake = FakeSync(local: library([first]), cloud: CloudDocument(revision: 2, payload: library([second])))
        var count = 0
        let template = fake.engine(bases)
        let engine = CloudSyncEngine(
            userID: "user-a", isMac: true, bases: bases, fetch: template.fetch, upload: template.upload,
            snapshot: {
                count += 1
                return library([rating(1, ost: 1, rater: 1, Double(count % 10))])
            },
            apply: { _ in Issue.record("must not apply over a changing library") }
        )

        #expect(try await engine.run() == .localKeptChanging)
    }

    @Test("a failed download leaves the cloud copy alone on the next run")
    func failedDownload() async throws {
        bases.save(library([first]), revision: 1, userID: "user-a")
        let fake = FakeSync(local: library([first]), cloud: CloudDocument(revision: 2, payload: library([first, second])))
        fake.applyFails = true
        await #expect(throws: ApplyFailed.self) { try await fake.engine(bases).run() }

        fake.applyFails = false
        let outcome = try await fake.engine(bases).run()

        #expect(outcome == .downloaded)
        #expect(fake.uploads == 0)
        #expect(scored(fake.local) == ["1=5", "2=6"])
    }

    @Test("a failed apply after a merge does not push the old library over it")
    func failedMergeApply() async throws {
        bases.save(library([]), revision: 1, userID: "user-a")
        let fake = FakeSync(local: library([first]), cloud: CloudDocument(revision: 2, payload: library([second])))
        fake.applyFails = true
        await #expect(throws: ApplyFailed.self) { try await fake.engine(bases).run() }

        fake.applyFails = false
        let outcome = try await fake.engine(bases).run()

        #expect(outcome == .downloaded)
        #expect(fake.uploads == 1)
        #expect(scored(fake.local) == ["1=5", "2=6"])
    }

    @Test("the pre-upgrade base is used, so nothing is deleted or re-added")
    func legacyBaseMigration() async throws {
        scratch.defaults.set(library([first]), forKey: "ost.cloud.lastSnapshot")
        scratch.defaults.set(Int64(154), forKey: "ost.cloud.revision")
        let fake = FakeSync(local: library([first]), cloud: CloudDocument(revision: 155, payload: library([second])))

        let outcome = try await fake.engine(bases).run()

        #expect(outcome == .downloaded)
        #expect(scored(fake.local) == ["2=6"])
        #expect(scratch.defaults.data(forKey: "ost.cloud.lastSnapshot") == nil)
        #expect(scratch.defaults.object(forKey: CloudSyncBaseStore.revisionKey("user-a")) != nil)
    }

    @Test("a legacy base ahead of this account's row is not used")
    func foreignLegacyBase() async throws {
        scratch.defaults.set(library([first, third]), forKey: "ost.cloud.lastSnapshot")
        scratch.defaults.set(Int64(154), forKey: "ost.cloud.revision")
        let fake = FakeSync(local: library([first]), cloud: CloudDocument(revision: 3, payload: library([second, third])))

        let outcome = try await fake.engine(bases, userID: "user-b").run()

        #expect(outcome == .merged)
        #expect(scored(fake.local) == ["1=5", "2=6", "3=7"])
    }

    @Test("a base is not reused after another account has synced this library")
    func accountSwitch() {
        bases.save(library([first]), revision: 4, userID: "user-a")
        #expect(bases.base(userID: "user-b", remoteRevision: 1) == nil)
        bases.save(library([second]), revision: 1, userID: "user-b")

        #expect(bases.base(userID: "user-a", remoteRevision: 4) == nil)
        #expect(bases.base(userID: "user-b", remoteRevision: 1) != nil)
    }

    @Test("only the Mac seeds an empty cloud")
    func seeding() async throws {
        let fake = FakeSync(local: library([first]), cloud: nil)

        #expect(try await fake.engine(bases, isMac: false).run() == .needsMacSeed)
        #expect(fake.uploads == 0)
        #expect(try await fake.engine(bases).run() == .createdCloudCopy)
        #expect(try await fake.engine(bases).run() == .upToDate)
    }
}
