import Foundation
import Observation
#if os(macOS)
import AppKit
import ImageIO
import UniformTypeIdentifiers
#endif

@MainActor @Observable
final class CollectorStore {
    static let shared = CollectorStore()
    struct Document: Codable {
        var snapshots: [PostedBatchSnapshot] = []
        var observations: [CollectorObservation] = []
        var incompleteOSTs: Set<Int> = []
        var completeOSTs: Set<Int> = []
        var pendingImport: CollectorBatchRequest?
        var imports: [String] = []
        var importedObservationIDs: [String: [String]] = [:]
    }
    private(set) var document = Document()
    private(set) var state = "Stopped"
    private(set) var message = "Manual navigation until capture and input are independently verified."
    private(set) var discovery = "Not tested"
    private(set) var captureStatus = "Not tested"
    private(set) var inputStatus = "Not tested · manual navigation"
    private(set) var scannedFrames = 0
    private(set) var isRunning = false
    private(set) var isCapturing = false
    private var scanTask: Task<Void, Never>?
    private var loadFailed = false
    var selectedSnapshot: UUID?
    var selectedSlot = 1
    var autoScroll = false
    #if os(macOS)
    private let captureService = MirroringCaptureService()
    private(set) var preview: CGImage?
    private(set) var lastFrameID: UUID?
    #endif
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "OSTTracker/Collector", directoryHint: .isDirectory)
    }
    private var file: URL { Self.directory.appending(path: "session.json") }
    init() {
        if let data = try? Data(contentsOf: file) {
            do { document = try JSONDecoder().decode(Document.self, from: data) }
            catch { loadFailed = true; message = "Saved Collector session could not be decoded. Original file retained; saving is disabled until the session is recovered: \(error.localizedDescription)" }
        }
        selectedSnapshot = document.snapshots.last?.id
    }
    func save() throws {
        guard !loadFailed else { throw AssistantToolError.message("Collector session could not be read. Its original file is protected from overwrite.") }
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(document).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    func recordPostedOrder(_ batch: BatchGroup, store: AppStore) throws {
        let ordered = batch.slots.sorted { $0.slot < $1.slot }
        if let old = document.snapshots.last, old.batch == batch.index, old.ranking == store.roundInfo?.currentName, old.matches(batch) { selectedSnapshot = old.id; return }
        let snapshot = PostedBatchSnapshot(ranking: store.roundInfo?.currentName ?? "Current Ranking", batch: batch.index,
            ostIDs: ordered.map(\.ost.id), titles: ordered.map(\.ost.title))
        document.snapshots.append(snapshot); selectedSnapshot = snapshot.id
        try save()
    }
    var snapshot: PostedBatchSnapshot? { document.snapshots.first { $0.id == selectedSnapshot } }
    func stop() { scanTask?.cancel(); scanTask = nil; isRunning = false; state = "Stopped" }
    func pause() { stop(); state = "Paused · scan incomplete" }
    func resolve(_ id: UUID, personID: Int?, ostID: Int?, score: Double?, approve: Bool, allowReplacement: Bool, store: AppStore) throws {
        guard let index = document.observations.firstIndex(where: { $0.id == id && !$0.imported }) else { return }
        guard score == nil || (score!.isFinite && (0...10).contains(score!)) else { throw AssistantToolError.message("Score must be between 0 and 10.") }
        if let personID { guard store.people.contains(where: { $0.id == personID }) else { throw AssistantToolError.message("Participant is no longer available.") } }
        if let ostID { guard store.leaderboard.contains(where: { $0.id == ostID }) else { throw AssistantToolError.message("OST is not in the current ranking. Historical captures cannot be imported into a different ranking.") } }
        let current = ostID.flatMap { store.scores[$0]?[personID ?? Int.min] }
        guard !approve || current == nil || current == score || allowReplacement else { throw AssistantToolError.message("An existing rating differs. Explicitly allow its replacement before approving.") }
        let others = document.observations.filter { $0.id != id && !$0.dismissed && $0.approved && $0.personID == personID && $0.ostID == ostID }
        guard !approve || others.isEmpty else { throw AssistantToolError.message("Another approved response already exists for this participant and OST. Resolve the duplicate first.") }
        document.observations[index].personID = personID; document.observations[index].ostID = ostID; document.observations[index].score = score
        document.observations[index].approved = approve && personID != nil && ostID != nil && score != nil
        document.observations[index].expectedScore = current
        try save()
    }
    func dismiss(_ id: UUID) throws {
        guard let index = document.observations.firstIndex(where: { $0.id == id && !$0.imported }) else { return }
        document.observations[index].dismissed = true; document.observations[index].approved = false; try save()
    }
    func approveClear(store: AppStore) throws {
        let candidates = document.observations.filter { $0.confident && $0.audioVerified == true && !$0.imported && !$0.dismissed && $0.personID != nil && $0.ostID != nil && $0.score != nil }
        for row in candidates {
            let duplicates = candidates.filter { $0.personID == row.personID && $0.ostID == row.ostID }
            if duplicates.count == 1, store.scores[row.ostID!]?[row.personID!] == nil {
                try resolve(row.id, personID: row.personID, ostID: row.ostID, score: row.score, approve: true, allowReplacement: false, store: store)
            }
        }
    }
    func assignLastFrame(store: AppStore) throws {
        #if os(macOS)
        guard let frameID = lastFrameID, let snapshot, let ostID = snapshot.ostID(slot: selectedSlot) else { return }
        guard snapshot.ranking == (store.roundInfo?.currentName ?? "Current Ranking") else { throw AssistantToolError.message("Selected posted snapshot belongs to a different ranking.") }
        for index in document.observations.indices where document.observations[index].frameID == frameID {
            document.observations[index].ostID = ostID
            document.observations[index].reason += " · Story manually verified by host"
            document.observations[index].confident = false // identity assignment is a review step, never auto-approval
        }
        deduplicate(); try save()
        #endif
    }
    private func deduplicate() {
        var seen = Set<String>()
        document.observations = document.observations.enumerated().sorted { lhs, rhs in
            func priority(_ row: CollectorObservation) -> Int { (row.imported ? 4 : 0) + (row.approved ? 2 : 0) + (row.dismissed ? 1 : 0) }
            let (left, right) = (priority(lhs.element), priority(rhs.element))
            return left != right ? left > right : lhs.offset < rhs.offset  // stable: earlier rows win ties
        }.map(\.element).compactMap { row in
            if row.imported || row.dismissed { return row }
            return seen.insert(row.dedupKey).inserted ? row : nil
        }
    }
    func markComplete() throws {
        guard let id = snapshot?.ostID(slot: selectedSlot) else { return }
        document.completeOSTs.insert(id); document.incompleteOSTs.remove(id); try save()
        message = "Marked complete by host after reviewing the full response list."
    }
    func importApproved(store: AppStore) async throws {
        stop()
        let rows = document.observations.filter { $0.approved && !$0.imported && !$0.dismissed }
        guard !rows.isEmpty || document.pendingImport != nil else { throw AssistantToolError.message("No approved responses to import.") }
        let request: CollectorBatchRequest
        if let pending = document.pendingImport { request = pending }
        else {
            request = CollectorBatchRequest(importID: UUID().uuidString, ranking: store.roundInfo?.currentName ?? "Current Ranking", updates: try rows.map { row in
                guard let ostID = row.ostID, let personID = row.personID, let score = row.score,
                      let entry = store.leaderboard.first(where: { $0.id == ostID }) else { throw AssistantToolError.message("Approved row is incomplete or no longer in this ranking.") }
                return CollectorRatingUpdate(ostID: ostID, personID: personID, score: score, expected: row.expectedScore, title: entry.ost.title)
            })
            document.pendingImport = request
            try save() // write-ahead: a retry reuses this exact id and payload after interruptions
        }
        do {
            _ = try await store.importCollectorBatch(request)
        } catch where Self.isPermanentRejection(error) {
            // The server refused this payload for good (e.g. a rating conflict); resending it would
            // block every later import. Rows stay approved so the host can fix them and retry.
            document.pendingImport = nil
            try save()
            throw error
        }
        var committed: [String] = []
        for index in document.observations.indices {
            let row = document.observations[index]
            if request.updates.contains(where: { $0.ostID == row.ostID && $0.personID == row.personID && $0.score == row.score }) && row.approved {
                document.observations[index].imported = true; document.observations[index].importedScore = row.score
                committed.append(row.id.uuidString)
            }
        }
        document.importedObservationIDs[request.importID] = committed
        if !document.imports.contains(request.importID) { document.imports.append(request.importID) }
        document.pendingImport = nil; try save()
        message = "Approved ratings imported. Existing ratings were protected by conflict checks."
    }
    /// Client errors mean the request itself is wrong; timeouts, rate limits, server and network
    /// errors may succeed on retry with the same import id.
    static func isPermanentRejection(_ error: Error) -> Bool {
        guard case BackendError.badStatus(let status, _) = error else { return false }
        return (400..<500).contains(status) && status != 408 && status != 429
    }

    func rollback(_ importID: String, store: AppStore) async throws {
        try await store.rollbackCollectorBatch(importID)
        document.imports.removeAll { $0 == importID }
        for rawID in document.importedObservationIDs.removeValue(forKey: importID) ?? [] {
            guard let id = UUID(uuidString: rawID), let index = document.observations.firstIndex(where: { $0.id == id }) else { continue }
            document.observations[index].imported = false; document.observations[index].approved = false
            document.observations[index].importedScore = nil
        }
        message = "Imported batch rolled back. Changes made after import were not overwritten."
        try save()
    }
    #if os(macOS)
    func requestCapturePermission() { captureService.requestCapturePermission() }
    func requestInputPermission() { captureService.requestInputPermission() }
    func testConnection(store: AppStore) async {
        do { let frame = try await captureService.capture(people: store.people); preview = frame.image; message = "Window discovery and readable capture verified. Input is still unverified." }
        catch { message = error.localizedDescription }
        refreshStatus()
    }
    func testScroll(store: AppStore) async {
        do { message = try await captureService.testScroll(people: store.people) }
        catch { message = error.localizedDescription }
        refreshStatus()
    }
    private func refreshStatus() { discovery = captureService.discovery; captureStatus = captureService.captureStatus; inputStatus = captureService.inputStatus }
    func start(store: AppStore) {
        guard !isRunning && !isCapturing else { return }
        guard snapshot != nil else { message = "Save or select the posted batch order first."; return }
        isRunning = true; state = "Collecting · manual Story navigation"; scannedFrames = 0
        scanTask = Task { [weak self] in
            guard let self else { return }
            var tracker = CollectorScrollTracker()
            var previous = ""
            defer { self.isRunning = false }
            do {
                for _ in 0..<40 {
                    try Task.checkCancellation()
                    let frame = try await self.captureService.capture(people: store.people)
                    self.preview = frame.image
                    if frame.fingerprint != previous { var audio = await CollectorAudioVerifier().recognize(window: frame.window); try Task.checkCancellation(); let after = try await self.captureService.capture(people: store.people); if after.fingerprint != frame.fingerprint { audio = (nil, "Story changed during audio recognition") }; try self.stage(frame, store: store, audio: audio); previous = frame.fingerprint }
                    self.scannedFrames += 1
                    let loading = frame.lines.contains { $0.text.localizedCaseInsensitiveContains("loading") }
                    let result = tracker.observe(frame.fingerprint, loading: loading, inputVerified: self.autoScroll && self.captureService.scrollVerified)
                    if result != "continue" { self.state = "Paused · \(result == "end_candidate" ? "possible end; verify and mark complete" : "scan limit reached, incomplete")"; return }
                    if self.autoScroll { try self.captureService.scroll(frame) }
                    try await Task.sleep(for: .seconds(2))
                }
            } catch is CancellationError { }
            catch { self.message = error.localizedDescription; self.state = "Paused · incomplete" }
            self.refreshStatus()
        }
    }
    func captureOne(store: AppStore) async {
        guard !isRunning && !isCapturing else { return }
        guard snapshot != nil else { message = "Save or select the posted batch order first."; return }
        isCapturing = true
        state = "Capturing · listening for track"
        message = "Keep the current Story and response list open while capture finishes."
        defer { isCapturing = false; state = "Stopped" }
        do { let frame = try await captureService.capture(people: store.people); preview = frame.image; var audio = await CollectorAudioVerifier().recognize(window: frame.window); let after = try await captureService.capture(people: store.people); if after.fingerprint != frame.fingerprint { audio = (nil, "Story changed during audio recognition") }; try stage(frame, store: store, audio: audio) }
        catch { message = error.localizedDescription }
        refreshStatus()
    }
    private func stage(_ frame: MirroringCaptureService.Frame, store: AppStore, audio: (String?, String)) throws {
        guard let snapshot else { throw AssistantToolError.message("Select the posted-order snapshot first.") }
        let recognized = CollectorOCRParser.story(frame.lines)
        let ostID = recognized.flatMap { $0.batch == snapshot.batch ? snapshot.ostID(slot: $0.slot) : nil }
        let expectedTitle = recognized.flatMap { snapshot.titles.indices.contains($0.slot - 1) ? snapshot.titles[$0.slot - 1] : nil }
        func normalized(_ title: String) -> String {
            title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
        }
        let audioConfirmed = ostID != nil && expectedTitle != nil && audio.0 != nil && !normalized(expectedTitle!).isEmpty && normalized(expectedTitle!) == normalized(audio.0!)
        let audioLog = "Batch \(snapshot.batch) · Story OST \(recognized.map { String($0.slot) } ?? "unidentified") · Expected: \(expectedTitle ?? "unknown") · \(audio.1) · \(audioConfirmed ? "title matched" : "manual review required")"
        let rows = CollectorOCRParser.rows(frame.lines, people: store.people)
        guard !rows.isEmpty else { message = "No response rows identified. Open the Question Sticker response list; no numbers were imported."; return }
        let path = Self.directory.appending(path: "\(frame.id.uuidString).png")
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let destination = CGImageDestinationCreateWithURL(path as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw AssistantToolError.message("Could not save source frame.") }
        CGImageDestinationAddImage(destination, frame.image, nil)
        guard CGImageDestinationFinalize(destination) else { throw AssistantToolError.message("Could not finish source frame.") }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        for row in rows {
            let identity = CollectorIdentityMatcher.match(row.username, people: store.people)
            let parsed = CollectorRatingParser.parse(row.response)
            let old = ostID.flatMap { store.scores[$0]?[identity.personID ?? Int.min] }
            let conflict = old != nil && old != parsed.score
            document.observations.append(CollectorObservation(frameID: frame.id, username: row.username, response: row.response,
                personID: identity.personID, ostID: ostID, score: parsed.score,
                confident: identity.certain && parsed.clear && row.confidence >= 0.8 && ostID != nil && !conflict && audioConfirmed,
                reason: [identity.certain ? "Exact username" : "Username needs review", parsed.reason, ostID == nil ? "Story identity must be verified" : "Verified Batch/OST label", conflict ? "Existing rating conflict" : "", audioLog].filter { !$0.isEmpty }.joined(separator: " · "),
                audioVerified: audioConfirmed, crop: row.bounds, screenshot: path.lastPathComponent, expectedScore: old, snapshotID: snapshot.id))
        }
        if let ostID { document.incompleteOSTs.insert(ostID) }
        lastFrameID = frame.id
        deduplicate(); try save()
        message = ostID == nil ? "Rows staged without OST assignment. Verify the source frame and confirm its Story identity." : "Rows staged against the saved posted-order snapshot. Review before importing."
    }
    #endif
}

nonisolated struct CollectorRatingUpdate: Codable, Sendable {
    let ostID: Int
    let personID: Int
    let score: Double
    let expected: Double?
    let title: String
}
nonisolated struct CollectorBatchRequest: Codable, Sendable {
    let importID: String
    let ranking: String
    let updates: [CollectorRatingUpdate]
}
nonisolated struct CollectorBatchResponse: Codable, Sendable {
    let importID: String
    let applied: Int
    let status: String

    // The backend decoder converts snake_case, which turns `import_id` into `importId`, not `importID`.
    private enum CodingKeys: String, CodingKey {
        case importID = "importId"
        case applied, status
    }
}
