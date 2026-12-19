// State-file loading, offline store rules and other data-keeping logic. Works
// only in temporary directories and throwaway UserDefaults suites.

import Foundation
import Testing
@testable import OSTTracker

private final class ScratchDirectory {
    let url = FileManager.default.temporaryDirectory
        .appending(path: "ost-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    init() { try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    func file(_ name: String, _ contents: String) -> URL {
        let file = url.appending(path: name)
        try! Data(contents.utf8).write(to: file)
        return file
    }
}

@Suite("LocalStateFile")
struct LocalStateFileTests {
    private let scratch = ScratchDirectory()

    @Test("only a file that does not exist is a fresh install")
    func missing() {
        guard case .missing = LocalStateFile.load(scratch.url.appending(path: "offline-state.json")) else {
            Issue.record("expected .missing")
            return
        }
    }

    @Test("a readable library loads")
    func loaded() {
        let file = scratch.file("offline-state.json", #"{"version":1,"tables":{"people":[{"id":1,"name":"Ana"}]}}"#)
        guard case .loaded = LocalStateFile.load(file) else {
            Issue.record("expected .loaded")
            return
        }
    }

    @Test("an existing but unusable file is damaged, never empty", arguments: [
        "", "{\"version\":1,\"tab", #"{"version":2,"tables":{}}"#, #"{"version":1,"tables":{"people":[1]}}"#,
    ])
    func damaged(contents: String) {
        let file = scratch.file("offline-state.json", contents)
        guard case .damaged = LocalStateFile.load(file) else {
            Issue.record("expected .damaged")
            return
        }
    }

    @Test("a path that cannot be read is damaged")
    func unreadable() {
        guard case .damaged = LocalStateFile.load(scratch.url) else {
            Issue.record("expected .damaged")
            return
        }
    }

    @Test("preserving a damaged file leaves the original in place")
    func preserve() throws {
        let file = scratch.file("offline-state.json", "broken")

        let copy = try LocalStateFile.preserve(file)

        #expect(try Data(contentsOf: copy) == Data("broken".utf8))
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}

@Suite("OfflineRules")
struct OfflineRulesTests {
    @Test("a blank source on either side still counts as a duplicate")
    func duplicates() {
        let history: [[String: Any]] = [["title": "Main Theme", "source": "Halo"]]

        #expect(OfflineRules.historyMatch(title: " main theme ", source: nil, in: history) != nil)
        #expect(OfflineRules.historyMatch(title: "Main Theme", source: "halo", in: history) != nil)
        #expect(OfflineRules.historyMatch(title: "Main Theme", source: "Zelda", in: history) == nil)
    }

    @Test("a retired ranking takes no new OSTs")
    func retiredRounds() {
        #expect(OfflineRules.needsNewRanking(roundState: "retired", hasActiveOsts: false, hasRetiredRounds: true))
        #expect(OfflineRules.needsNewRanking(roundState: nil, hasActiveOsts: false, hasRetiredRounds: true))
        #expect(!OfflineRules.needsNewRanking(roundState: "active", hasActiveOsts: false, hasRetiredRounds: true))
        #expect(!OfflineRules.needsNewRanking(roundState: nil, hasActiveOsts: false, hasRetiredRounds: false))
    }

    @Test("re-scoring keeps the row id and clearing removes it")
    func rescore() {
        let rows: [[String: Any]] = [["id": 7, "ost_id": 1, "rater_id": 2, "score": 4.0]]

        let updated = OfflineRules.ratings(rows, setting: 8, ostID: 1, raterID: 2, newID: { -1 }, now: "now")
        let cleared = OfflineRules.ratings(updated, setting: nil, ostID: 1, raterID: 2, newID: { -1 }, now: "now")

        #expect(updated.map { $0["id"] as? Int } == [7])
        #expect(updated.first?["score"] as? Double == 8)
        #expect(cleared.isEmpty)
    }
}

@Suite("RatingDraft")
struct RatingDraftTests {
    @Test("losing focus without typing cannot write back a stale score")
    func staleBlur() {
        var draft = RatingDraft()
        draft.load(6)

        #expect(draft.commit(current: 9) == .unchanged)
        #expect(draft.text == "9")
    }

    @Test("a synced score replaces an untouched box even while focused")
    func syncWhileFocused() {
        var draft = RatingDraft()
        draft.load(6)
        draft.scoreChanged(to: 9, isFocused: true)

        #expect(draft.text == "9")
    }

    @Test("typed text is kept and saved")
    func typed() {
        var draft = RatingDraft()
        draft.load(6)
        draft.text = "7,5"
        draft.scoreChanged(to: 9, isFocused: true)

        #expect(draft.commit(current: 9) == .save(7.5))
    }

    @Test("emptying clears the score and junk reverts")
    func clearingAndJunk() {
        var draft = RatingDraft()
        draft.load(6)
        draft.text = ""
        #expect(draft.commit(current: 6) == .save(nil))

        draft.load(6)
        draft.text = "nan"
        #expect(draft.commit(current: 6) == .unchanged)
        #expect(draft.text == "6")
    }
}

@Suite("PendingQueueStore")
struct PendingQueueStoreTests {
    let scratch = ScratchDefaults()

    @Test("each account keeps its own unsent ratings")
    func perUser() {
        let store = PendingQueueStore(defaults: scratch.defaults)
        store.save(Data("a".utf8), userID: "a")
        store.save(Data("b".utf8), userID: "b")

        #expect(store.load(userID: "a") == Data("a".utf8))
        #expect(store.load(userID: "b") == Data("b".utf8))
    }

    @Test("the old shared queue goes only to its owner")
    func legacy() {
        let legacy = Data(#"{"userId":"a","items":[]}"#.utf8)
        scratch.defaults.set(legacy, forKey: "ost.competition.pending-ratings")
        let store = PendingQueueStore(defaults: scratch.defaults)

        #expect(store.load(userID: "b") == nil)
        #expect(store.load(userID: "a") == legacy)
        #expect(scratch.defaults.data(forKey: "ost.competition.pending-ratings") == nil)
    }
}

@Suite("CompetitionArchiveFiles")
struct CompetitionArchiveFilesTests {
    private let scratch = ScratchDirectory()

    @Test("an original keeps its name when its signed URL changes")
    func stableNames() {
        let first = URL(string: "https://x.test/originals/one/video.mp4?token=1")!
        let again = URL(string: "https://x.test/originals/one/video.mp4?token=2")!
        let other = URL(string: "https://x.test/originals/two/video.mp4?token=1")!

        #expect(CompetitionArchiveFiles.originalFilename(for: first) == CompetitionArchiveFiles.originalFilename(for: again))
        #expect(CompetitionArchiveFiles.originalFilename(for: first) != CompetitionArchiveFiles.originalFilename(for: other))
    }

    @Test("originals from an earlier attempt are still listed")
    func listsOriginals() throws {
        _ = scratch.file("original-001.mp4", "x")
        _ = scratch.file("manifest.json", "{}")

        #expect(try CompetitionArchiveFiles.originals(in: scratch.url) == ["original-001.mp4"])
    }
}

@Suite("NativeSignIn")
struct NativeSignInTests {
    @Test("the challenge is the S256 transform from RFC 7636")
    func challenge() {
        let attempt = NativeSignIn(state: "s", codeVerifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")

        #expect(attempt.codeChallenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test("each attempt gets fresh tokens in the format the server accepts")
    func tokens() {
        let first = NativeSignIn(), second = NativeSignIn()

        #expect(first.state != second.state)
        #expect(first.codeVerifier != second.codeVerifier)
        #expect(first.codeVerifier.wholeMatch(of: /[A-Za-z0-9_-]{43}/) != nil)
        #expect(first.state.wholeMatch(of: /[A-Za-z0-9_-]{43}/) != nil)
    }

    @Test("a callback for another attempt yields no code", arguments: [
        ("osttracker://competition?code=abc&state=mine", "abc"),
        ("osttracker://competition?code=abc&state=theirs", nil),
        ("osttracker://competition?code=abc&state=mine&state=theirs", nil),
        ("osttracker://competition?code=abc&state=", nil),
        ("osttracker://competition?code=abc", "abc"),
        ("osttracker://elsewhere?code=abc&state=mine", nil),
    ] as [(String, String?)])
    func callback(url: String, code: String?) {
        #expect(NativeSignIn(state: "mine", codeVerifier: "v").code(from: URL(string: url)!) == code)
    }

    private struct Refused: Error { let status: Int }

    @Test("a website that refuses codeVerifier gets the code alone", arguments: [400, 404, 422])
    @MainActor
    func retriesWithoutVerifier(status: Int) async throws {
        var bodies: [[String: String]] = []

        let session = try await NativeSignIn(state: "s", codeVerifier: "v").exchange(code: "c") { body in
            bodies.append(body)
            if body["codeVerifier"] != nil { throw Refused(status: status) }
            return "session"
        } status: { ($0 as? Refused)?.status }

        #expect(session == "session")
        #expect(bodies == [["code": "c", "codeVerifier": "v"], ["code": "c"]])
    }

    @Test("other failures are not retried")
    @MainActor
    func keepsOtherFailures() async {
        var attempts = 0

        await #expect(throws: Refused.self) {
            try await NativeSignIn().exchange(code: "c") { _ -> String in
                attempts += 1
                throw Refused(status: 500)
            } status: { ($0 as? Refused)?.status }
        }
        #expect(attempts == 1)
    }
}

#if os(macOS)
@Suite("ConvertedMediaLibrary")
struct ConvertedMediaLibraryTests {
    private let scratch = ScratchDirectory()
    let defaults = ScratchDefaults()

    @Test("an OST that reuses an id cannot remove an older round's video")
    func matchesTitleAndSource() {
        let video = scratch.file("old.mp4", "video")
        ConvertedMediaLibrary.register(video, for: 1, title: "Old", source: "Game", defaults: defaults.defaults)
        var trashed: [URL] = []

        let other = ConvertedMediaLibrary.remove(ostID: 1, title: "New", source: "Game", defaults: defaults.defaults,
                                                 directory: scratch.url, trash: { trashed.append($0) })

        #expect(other)
        #expect(trashed.isEmpty)
        #expect(ConvertedMediaLibrary.url(for: 1, title: "Old", source: "Game", defaults: defaults.defaults) != nil)
    }

    @Test("the matching OST's video goes to the Trash")
    func trashesMatch() {
        let video = scratch.file("track.mp4", "video")
        ConvertedMediaLibrary.register(video, for: 1, title: "Track", source: nil, defaults: defaults.defaults)
        var trashed: [String] = []

        let removed = ConvertedMediaLibrary.remove(ostID: 1, title: "Track", source: nil, defaults: defaults.defaults,
                                                   directory: scratch.url, trash: { trashed.append($0.lastPathComponent) })

        #expect(removed)
        #expect(trashed == ["track.mp4"])
    }
}
#endif
