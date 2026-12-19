// The app's central store. Owns the sidecar lifecycle, the networking
// actor, the /ws event pump, and the AVPlayer sink. Views read state and call
// intents; every business decision happens in Python.

import Foundation
import Observation

@Observable
final class AppStore {
    static let shared = AppStore()
    var assistantScreen = "Roster"
    var assistantOSTID: Int?
    var assistantPersonID: Int?
    var assistantBatch: Int?

    enum Phase: Equatable {
        case launching
        case running(port: Int)
        case failed(String)
    }

    private(set) var phase: Phase = .launching
    private var isStarting = false
    #if os(macOS)
    private(set) var lanPairingCode: String?
    private(set) var isReconfiguringLAN = false
    #endif
    private(set) var people: [Person] = []
    private(set) var leaderboard: [RankEntry] = []
    private(set) var notes: [Note] = []
    // Private batch key (host-only). Loaded on launch, replaced on randomize.
    private(set) var batches: [BatchGroup] = []
    private(set) var batchesGeneratedAt: String?
    /// Slice-elimination board (rank slices, per-slice out-tallies, placements).
    /// Derived from the leaderboard server-side, so it is re-fetched alongside it.
    private(set) var elimination: EliminationBoard?
    /// Every OST ever ranked, past or current — the dedup exclusion list.
    /// Read-only display data; the hard block itself is enforced server-side.
    private(set) var history: [HistoryEntry] = []
    private(set) var roundInfo: RoundStatus?
    private(set) var scores: [Int: [Int: Double]] = [:]     // ost -> rater -> score (0–10 decimal)
    private(set) var playback: PlaybackState?
    private(set) var resolutionPhase: [Int: ResolutionPhase] = [:]
    private(set) var lastEventDescription = "none yet"
    // The backend rewrites covers IN PLACE (always cover_<id>.jpg), so the path
    // string never changes when the art does. Per-OST counters are folded into
    // CoverImage's identity; bumping one forces a fresh disk read for THAT cover
    // only — a global counter would re-decode every visible cover on any change.
    private(set) var coverEpochs: [Int: Int] = [:]
    private(set) var hasRevealed = false                    // roster reveal ran once
    /// Rank movement since the previous leaderboard state (ost -> delta,
    /// positive = climbed). Populated on re-sorts, swept clean ~4s later so the
    /// ▲/▼ chips read as news, then leave.
    private(set) var rankDeltas: [Int: Int] = [:]
    private var rankDeltaSweep: Task<Void, Never>?
    /// One-line failure banner (RootView renders it). Every intent that talks
    /// to the backend reports rejected writes here; auto-clears after a beat.
    private(set) var lastError: String?
    private var errorSweep: Task<Void, Never>?

    let player = PlayerSink()

    #if os(macOS)
    private var sidecar = SidecarProcess()
    /// True while a converted file plays locally; backend playback events are
    /// ignored then so they can't swap the player back to a stream.
    private var hasLocalConvertedPlayback = false
    #endif
    private(set) var client: (any OSTBackend)?
    #if os(iOS)
    private var macPlaybackClient: BackendClient?
    private var playbackUsesMacService = false
    private var audioPrewarmTask: Task<Void, Never>?
    private var playbackRecoveryInProgress = false
    #endif
    private var eventPump: Task<Void, Never>?
    private var cloudSyncTask: Task<Void, Never>?
    private var cloudSyncDebounceTask: Task<Void, Never>?
    private var coverSyncTask: Task<Void, Never>?
    private var coverAutoTask: Task<Void, Never>?
    private var cloudSyncInFlight = false
    // Ordering token for leaderboard fetches: without it, two in-flight GETs can
    // land out of issue order and a stale response clobbers a fresher one.
    private var leaderboardFetchSeq = 0
    private var leaderboardRefreshTask: Task<Void, Never>?
    // Last time a leaderboardResorted push landed on /ws. rate() skips the
    // HTTP re-fetch when a push for the same write is likely on its way.
    private var lastBoardEventAt = Date.distantPast
    private var eliminationRefreshTask: Task<Void, Never>?
    // Same last-issued-wins guard for the elimination board, which is fetched
    // right behind every leaderboard change.
    private var eliminationFetchSeq = 0

    var nowPlayingEntry: RankEntry? {
        guard let id = playback?.ostId else { return nil }
        return leaderboard.first { $0.ost.id == id }
    }

    // MARK: - Lifecycle

    func start() async {
        // SwiftUI can re-run a scene task when macOS reopens a window for an
        // external URL (including the Supabase auth callback). The Mac sidecar
        // owns a single Foundation Process instance, so a second launch would
        // raise an Objective-C exception before auth can finish.
        guard !isStarting else { return }
        if case .running = phase { return }
        isStarting = true
        defer { isStarting = false }
        #if os(iOS)
        eventPump?.cancel()
        eventPump = nil
        phase = .launching
        #endif
        // When a track plays to its end, tell Python to leave the .playing state
        // so every audio-reactive animation quiets down instead of compositing on
        // silence forever.
        player.onEnded = { [weak self] in
            Task { await self?.stop() }
        }
        #if os(iOS)
        player.onFailed = { [weak self] in
            Task { await self?.recoverFailedPlayback() }
        }
        player.onRemotePlay = { [weak self] in
            guard let self, let id = self.playback?.ostId else { return }
            Task { await self.play(ostID: id) }
        }
        player.onRemotePause = { [weak self] in
            Task { await self?.pause() }
        }
        player.onRemoteSeek = { [weak self] position in
            Task { await self?.seek(to: position) }
        }
        player.installRemoteCommands()
        #endif
        // Packaged builds refresh the writable yt-dlp layer in the background
        // on every launch; yt-dlp ages poorly and lives outside the
        // signed bundle. Dev builds use the repo venv untouched.
        #if os(macOS)
        if SidecarConfiguration.packaged() != nil {
            Task.detached(priority: .utility) { try? await WritableLayer.update() }
        }
        #endif
        do {
            #if os(iOS)
            let client: any OSTBackend = IOSLocalBackend.shared
            let port = 0
            configurePlaybackBackend()
            #else
            // A Foundation Process launches once; a retry needs a fresh one.
            sidecar.terminate()
            sidecar = SidecarProcess()
            let shake = try await sidecar.launch()
            lanPairingCode = UserDefaults.standard.bool(forKey: "ost.lan.enabled") ? shake.token : nil
            let client: any OSTBackend = BackendClient(port: shake.port, token: shake.token)
            let port = shake.port
            #endif
            self.client = client
            try await client.waitUntilHealthy(timeout: .seconds(10))
            #if os(iOS)
            // Show the durable phone snapshot immediately. Cloud and Mac sync
            // can take much longer and must not hold the roster behind a spinner.
            try await refreshAll(client)
            phase = .running(port: port)
            audioPrewarmTask?.cancel()
            audioPrewarmTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                for entry in self.leaderboard.prefix(2) {
                    guard !Task.isCancelled else { return }
                    Task { _ = await LyricsService.shared.lyrics(for: entry.ost, duration: nil) }
                    try? await client.startResolve(ostID: entry.ost.id)
                }
            }
            scheduleAutoCovers(using: client)
            Task { [weak self] in
                guard let self else { return }
                await self.bootstrapPhoneFromMacIfFresh()
                await self.synchronizeCloud(using: client)
                try? await self.refreshAll(client)
            }
            #else
            // Render the local Mac database as soon as the sidecar is healthy.
            // Cloud sync may be offline or slow; it must not hold the roster in
            // its launch spinner when the local backend is already available.
            try await refreshAll(client)
            phase = .running(port: port)
            scheduleAutoCovers(using: client)
            Task { [weak self] in
                guard let self else { return }
                await self.synchronizeCloud(using: client)
                try? await self.refreshAll(client)
            }
            #endif
            print("GATE health ok")
            print("GATE osts count=\(leaderboard.count)")
            #if os(macOS)
            startEventPump(client)
            #endif
            startCloudSyncLoop(client)
            startCoverSyncLoop(client)
        } catch {
            #if os(macOS)
            sidecar.terminate()
            client = nil
            lanPairingCode = nil
            #endif
            phase = .failed(String(describing: error))
            print("GATE failed error=\(error)")
        }
    }

    func shutdown() {
        eventPump?.cancel()
        cloudSyncTask?.cancel()
        cloudSyncDebounceTask?.cancel()
        coverSyncTask?.cancel()
        #if os(iOS)
        audioPrewarmTask?.cancel()
        #endif
        coverAutoTask?.cancel()
        #if os(macOS)
        sidecar.terminate()
        #endif
    }

    /// A portable backup uses the same snapshot as Supabase, excluding device
    /// sandbox paths. Restoring applies locally first, refreshes the UI, then
    /// schedules the ordinary cloud sync so both devices converge as usual.
    func makeBackupSnapshot() async throws -> Data {
        guard let client else { throw BackupError.notReady }
        return try await client.syncSnapshot()
    }

    func restoreBackupSnapshot(_ snapshot: Data) async throws {
        guard let client else { throw BackupError.notReady }
        try await client.applySyncSnapshot(snapshot)
        try await refreshAll(client)
        scheduleCloudSync()
    }

    func importCompetitionHistory(sourceId: String, name: String, entries: [CompetitionHistoryEntry]) async throws {
        guard let client else { throw BackupError.notReady }
        try await client.importCompetitionHistory(sourceId: sourceId, name: name, entries: entries)
        self.history = try await client.history()
    }

    /// Read-only archive access for the assistant; never restores a round.
    func assistantRoundArchive(id: Int) async throws -> RoundArchiveDetail {
        guard let client else { throw BackupError.notReady }
        return try await client.roundArchive(id: id)
    }

    func legacyRoundArchives() async throws -> [RoundArchiveDetail] {
        guard let client else { throw BackupError.notReady }
        let status = try await client.roundStatus()
        var archives: [RoundArchiveDetail] = []
        for archive in status.archives {
            archives.append(try await client.roundArchive(id: archive.id))
        }
        return archives
    }

    enum BackupError: LocalizedError {
        case notReady
        var errorDescription: String? { "OST Tracker is still connecting. Try again in a moment." }
    }

    #if os(macOS)
    /// The backend chooses its listening interface at launch, so apply a LAN
    /// setting change by replacing the sidecar while keeping this window open.
    func reconfigureLAN() async {
        guard !isReconfiguringLAN else { return }
        isReconfiguringLAN = true
        defer { isReconfiguringLAN = false }
        eventPump?.cancel()
        eventPump = nil
        client = nil
        lanPairingCode = nil
        phase = .launching
        player.reset()
        playback = nil
        sidecar.terminate()
        sidecar = SidecarProcess()
        await start()
    }
    #endif

    #if os(iOS)
    func configurePlaybackBackend() {
        guard let address = UserDefaults.standard.string(forKey: LANConnection.addressKey),
              let url = URL(string: address), let token = LANConnection.token else {
            macPlaybackClient = nil
            return
        }
        macPlaybackClient = BackendClient(baseURL: url, token: token)
    }

    func disconnectFromMac() {
        eventPump?.cancel()
        eventPump = nil
        client = nil
        phase = .launching
        player.reset()
        LANConnection.forget()
        macPlaybackClient = nil
    }

    /// A fresh phone can receive the current Mac database once over the
    /// already-paired LAN connection. This is only a bootstrap: once the phone
    /// has persisted data, Supabase owns cross-device synchronization and this
    /// path never replaces offline phone edits.
    func bootstrapPhoneFromMacIfFresh() async {
        guard let macPlaybackClient else { return }
        let local = IOSLocalBackend.shared
        guard await local.isFreshInstall else { return }
        do {
            let snapshot = try await macPlaybackClient.syncSnapshot()
            guard await local.snapshotHasPortableData(snapshot) else { return }
            // The fetch takes a while; anything added meanwhile must survive.
            guard await local.isFreshInstall else { return }
            try await local.applySyncSnapshot(snapshot)
            if let client { try await refreshAll(client) }
            print("GATE phone_bootstrap_from_mac rows=available")
        } catch {
            // The Mac is optional. Cloud sync and the offline app still work
            // when it is asleep, off-network, or not paired.
            print("GATE phone_bootstrap_from_mac_failed error=\(error.localizedDescription)")
        }
    }
    #endif

    private func startCloudSyncLoop(_ client: any OSTBackend) {
        cloudSyncTask?.cancel()
        cloudSyncTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, let self else { return }
                await self.synchronizeCloud(using: client)
            }
        }
    }

    private func startCoverSyncLoop(_ client: any OSTBackend) {
        coverSyncTask?.cancel()
        coverSyncTask = Task { [weak self] in
            guard let self else { return }
            await self.synchronizeCoverAssets(using: client)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                await self.synchronizeCoverAssets(using: client)
            }
        }
    }

    private func synchronizeCoverAssets(using client: any OSTBackend) async {
        do {
            let snapshot = try await client.syncSnapshot()
            #if os(macOS)
            let isMac = true
            #else
            let isMac = false
            #endif
            let changed = try await CloudAccount.shared.synchronizeCoverAssets(
                using: client,
                localSnapshot: snapshot,
                isMac: isMac
            )
            if !changed.isEmpty {
                for id in changed { bumpCoverEpoch(id) }
                try await refreshAll(client)
            }
        } catch {
            // Artwork is ancillary: a temporary storage/auth error should not
            // interrupt the rest of the app or its row synchronization.
            if CloudAccount.shared.isSignedIn {
                print("GATE cover_sync_failed error=\(error.localizedDescription)")
            }
        }
    }

    private func scheduleCloudSync() {
        guard let client else { return }
        cloudSyncDebounceTask?.cancel()
        cloudSyncDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            await self.synchronizeCloud(using: client)
        }
    }

    private func synchronizeCloud(using client: any OSTBackend) async {
        guard !cloudSyncInFlight else { return }
        cloudSyncInFlight = true
        defer { cloudSyncInFlight = false }
        do {
            #if os(macOS)
            let isMac = true
            #else
            let isMac = false
            #endif
            if try await CloudAccount.shared.synchronize(using: client, isMac: isMac) {
                try await refreshAll(client)
            }
        } catch {
            CloudAccount.shared.reportSyncFailure(error)
            print("GATE cloud_sync_failed error=\(error.localizedDescription)")
        }
    }

    func markRevealed() { hasRevealed = true }

    private func refreshAll(_ client: any OSTBackend) async throws {
        async let people = client.people()
        async let board = client.leaderboard()
        async let ratings = client.ratings(raterID: nil)
        async let notes = client.notes()
        async let batches = client.batches()
        // Never fatal to launch: an elimination board that fails to load just
        // leaves the roster's slice mode empty until the next refresh.
        async let elimination = client.elimination()
        async let history = client.history()
        async let roundInfo = client.roundStatus()
        self.people = try await people
        self.leaderboard = Self.rosterOrder(try await board)
        self.elimination = try? await elimination
        self.history = (try? await history) ?? []
        self.roundInfo = try? await roundInfo
        self.notes = try await notes
        self.scores = Self.index(try await ratings)
        let batchData = try await batches
        self.batches = batchData.batches
        self.batchesGeneratedAt = batchData.generatedAt
    }

    nonisolated static func index(_ ratings: [Rating]) -> [Int: [Int: Double]] {
        ratings.reduce(into: [:]) { acc, r in
            acc[r.ostId, default: [:]][r.raterId] = r.score
        }
    }

    /// Roster display order: by server-computed rank, unranked last (by
    /// title). Pure presentation ordering of Python's numbers.
    nonisolated static func rosterOrder(_ entries: [RankEntry]) -> [RankEntry] {
        entries.sorted {
            ($0.rank ?? .max, $0.ost.title.lowercased())
                < ($1.rank ?? .max, $1.ost.title.lowercased())
        }
    }

    // MARK: - Intents (thin passthroughs to Python)

    @discardableResult
    func rate(ostID: Int, raterID: Int, score: Double?) async -> Bool {
        guard let client else { return false }
        // Optimistic: reflect the tap immediately so the digit highlights without
        // waiting on the /ws round-trip (and works even while the socket is down).
        let previous = scores[ostID]?[raterID]
        setLocalScore(ostID: ostID, raterID: raterID, score: score)
        do {
            try await client.putRating(RatingUpsert(ostId: ostID, raterId: raterID, score: score))
            // The server broadcasts leaderboardResorted for this write; when the
            // socket is up that push re-renders the board. Only fall back to an
            // HTTP re-fetch when the push hasn't landed (socket down) so a burst
            // of entry taps doesn't double-fetch every time.
            if Date().timeIntervalSince(lastBoardEventAt) > 1.5 {
                await refreshLeaderboard()
            }
            scheduleCloudSync()
        } catch {
            // Server rejected the write — roll the optimistic change back and surface it.
            setLocalScore(ostID: ostID, raterID: raterID, score: previous)
            reportError("Couldn't save rating (\(error.localizedDescription)). Reverted.")
            return false
        }
        return true
    }

    private func reportError(_ message: String) {
        lastError = message
        errorSweep?.cancel()
        errorSweep = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.lastError = nil
        }
    }

    private func setLocalScore(ostID: Int, raterID: Int, score: Double?) {
        if let score {
            scores[ostID, default: [:]][raterID] = score
        } else {
            scores[ostID]?[raterID] = nil
        }
    }

    func play(ostID: Int) async {
        #if os(macOS)
        if let entry = leaderboard.first(where: { $0.ost.id == ostID }),
           let localURL = ConvertedMediaLibrary.url(for: ostID,
                                                    title: entry.ost.title,
                                                    source: entry.ost.source) {
            // A paused backend session is still open; stop it too, or its events are ignored while it lingers.
            let wasStreaming = !hasLocalConvertedPlayback && [.playing, .paused, .resolving].contains(playback?.status)
            hasLocalConvertedPlayback = true
            let state = PlaybackState(status: .playing, ostId: ostID,
                                      streamUrl: localURL.absoluteString, watchUrl: nil, position: 0)
            playback = state
            player.apply(state)
            if wasStreaming { _ = try? await client?.stop() }
            return
        }
        #endif
        #if os(iOS)
        // Resolve on the phone first. If its local extractor cannot handle a
        // result, the optional Mac service remains a compatibility fallback.
        if let client {
            do {
                let state = try await client.play(ostID: ostID)
                playbackUsesMacService = false
                playback = state
                updatePhoneNowPlaying(for: state)
                player.apply(state)
                return
            } catch let phoneError {
                if let macPlaybackClient {
                    do {
                        let state = try await macPlaybackClient.play(ostID: ostID)
                        playbackUsesMacService = true
                        playback = state
                        updatePhoneNowPlaying(for: state)
                        player.apply(state)
                        return
                    } catch {
                        print("GATE iPhone lookup failed: \(phoneError); Mac fallback failed: \(error)")
                        reportError("Couldn't play this OST. Search failed and the Mac is unavailable.")
                        return
                    }
                } else {
                    print("GATE iPhone lookup failed: \(phoneError)")
                    reportError("Couldn't play this OST. Try again when connected.")
                    return
                }
            }
        }
        #else
        guard let client else { return }
        hasLocalConvertedPlayback = false
        do {
            let state = try await client.play(ostID: ostID)
            playback = state
            player.apply(state)
        } catch {
            reportError("Couldn't start playback (\(error.localizedDescription)).")
        }
        #endif
    }

    #if os(iOS)
    private func updatePhoneNowPlaying(for state: PlaybackState) {
        guard let id = state.ostId,
              let ost = leaderboard.first(where: { $0.ost.id == id })?.ost else { return }
        player.setNowPlaying(title: ost.title, source: ost.source)
    }

    private func recoverFailedPlayback() async {
        guard let id = playback?.ostId else { return }
        guard !playbackRecoveryInProgress else {
            await stop()
            reportError("Playback failed. Tap Play to retry.")
            return
        }
        playbackRecoveryInProgress = true
        await IOSLocalBackend.shared.invalidatePlaybackCache(ostID: id)
        await play(ostID: id)
        try? await Task.sleep(for: .seconds(8))
        playbackRecoveryInProgress = false
    }
    #endif

    func pause() async {
        #if os(macOS)
        if hasLocalConvertedPlayback, let current = playback {
            let state = PlaybackState(status: .paused, ostId: current.ostId,
                                      streamUrl: current.streamUrl, watchUrl: current.watchUrl,
                                      position: player.position)
            playback = state
            player.apply(state)
            return
        }
        #endif
        #if os(iOS)
        if playbackUsesMacService, let macPlaybackClient, let state = try? await macPlaybackClient.pause() {
            playback = state; player.apply(state); return
        }
        if let state = try? await client?.pause() {
            playback = state; player.apply(state); return
        }
        return
        #else
        do { _ = try await client?.pause() } catch { reportError("Couldn't pause (\(error.localizedDescription)).") }
        #endif
    }

    func stop() async {
        #if os(macOS)
        if hasLocalConvertedPlayback, let current = playback {
            let state = PlaybackState(status: .stopped, ostId: current.ostId,
                                      streamUrl: current.streamUrl, watchUrl: current.watchUrl,
                                      position: player.position)
            playback = state
            player.apply(state)
            hasLocalConvertedPlayback = false
            return
        }
        #endif
        #if os(iOS)
        if playbackUsesMacService, let macPlaybackClient, let state = try? await macPlaybackClient.stop() {
            playbackUsesMacService = false
            playback = state; player.apply(state); return
        }
        if let state = try? await client?.stop() {
            playbackUsesMacService = false
            playback = state; player.apply(state); return
        }
        return
        #else
        do { _ = try await client?.stop() } catch { reportError("Couldn't stop (\(error.localizedDescription)).") }
        #endif
    }

    func seek(to seconds: Double) async {
        player.seek(to: seconds)
        #if os(macOS)
        if hasLocalConvertedPlayback { return }
        #endif
        #if os(iOS)
        if playbackUsesMacService, let macPlaybackClient, let state = try? await macPlaybackClient.seek(position: seconds) { playback = state; return }
        #endif
        do { _ = try await client?.seek(position: seconds) } catch { reportError("Couldn't seek (\(error.localizedDescription)).") }
    }

    /// Returns false when the backend rejected the add, so the sheet can stay
    /// open instead of playing the success ding over a failure.
    @discardableResult
    func addOst(title: String, source: String?, submitterID: Int?, link: String?) async -> Bool {
        guard let client else { return false }
        let added: Ost
        do {
            added = try await client.addOst(NewOst(
                title: title, source: source, submitterId: submitterID, externalLink: link
            ))
        } catch {
            reportError("Couldn't add \"\(title)\" (\(error.localizedDescription)).")
            return false
        }
        // Show the new card (and its seeded self-rating) immediately, /ws or not.
        async let syncDone: Void = resync()
        async let histDone: Void = refreshHistory()
        await syncDone
        await histDone
        Task { await autoCoverIfMissing(ostID: added.id, using: client) }
        return true
    }

    private func scheduleAutoCovers(using client: any OSTBackend) {
        coverAutoTask?.cancel()
        coverAutoTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            for entry in self.leaderboard.prefix(12) where entry.ost.coverImagePath == nil {
                guard !Task.isCancelled else { return }
                await self.autoCoverIfMissing(ostID: entry.ost.id, using: client)
            }
        }
    }

    private func autoCoverIfMissing(ostID: Int, using client: any OSTBackend) async {
        guard let ost = leaderboard.first(where: { $0.ost.id == ostID })?.ost,
              ost.coverImagePath == nil,
              let candidates = try? await client.coverCandidates(ostID: ostID) else { return }
        let titleMatch = candidates.first {
            !$0.label.isEmpty && $0.label.localizedCaseInsensitiveContains(ost.title)
        }
        let sourceMatch = ost.source.flatMap { source in
            candidates.first {
                !$0.label.isEmpty
                    && ($0.label.localizedCaseInsensitiveContains(source)
                        || source.localizedCaseInsensitiveContains($0.label))
            }
        }
        guard let best = candidates.first(where: { $0.sourceName == "Your link" })
                ?? titleMatch ?? sourceMatch else { return }
        guard (try? await client.setCover(ostID: ostID, imageURL: best.imageUrl)) != nil else { return }
        await resync()
        bumpCoverEpoch(ostID)
        Task { await synchronizeCoverAssets(using: client) }
    }

    /// Distinct franchise/source values across all loaded OSTs, for the Add-OST
    /// source autocomplete. Derived from already-loaded leaderboard data — no
    /// extra round-trip. Case-insensitive de-dupe, first spelling wins.
    var distinctSources: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for entry in leaderboard {
            guard let raw = entry.ost.source?.trimmingCharacters(in: .whitespaces),
                  !raw.isEmpty, seen.insert(raw.lowercased()).inserted else { continue }
            out.append(raw)
        }
        return out.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func coverCandidates(ostID: Int) async -> [CoverCandidate] {
        (try? await client?.coverCandidates(ostID: ostID)) ?? []
    }

    /// Epoch for one OST's cover file; part of CoverImage's identity so bumping
    /// it forces that cover (and only that cover) to re-read from disk.
    func coverEpoch(for ostID: Int?) -> Int {
        guard let ostID else { return 0 }
        return coverEpochs[ostID, default: 0]
    }

    private func bumpCoverEpoch(_ ostID: Int) {
        coverEpochs[ostID, default: 0] += 1
    }

    func setCover(ostID: Int, imageURL: String) async {
        guard let client else { return }
        // Only refresh + bump on success: a failed apply must not force cover
        // re-reads, and the user needs to hear about it.
        guard (try? await client.setCover(ostID: ostID, imageURL: imageURL)) != nil else {
            reportError("Couldn't apply that cover (bad URL or the image failed to download).")
            return
        }
        // Pull the refreshed leaderboard so the new cover path + accent land even
        // if the /ws coverArtReady event is missed.
        await resync()
        bumpCoverEpoch(ostID)
        Task { await synchronizeCoverAssets(using: client) }
    }

    func addPerson(name: String) async {
        guard let client else { return }
        do {
            let person = try await client.addPerson(name: name)
            people = (people + [person]).sorted { $0.name.lowercased() < $1.name.lowercased() }
            scheduleCloudSync()
        } catch {
            reportError("Couldn't add \"\(name)\" (\(error.localizedDescription)).")
        }
    }

    func importCollectorBatch(_ request: CollectorBatchRequest) async throws -> CollectorBatchResponse {
        guard let client else { throw BackupError.notReady }
        let result = try await client.importCollectorBatch(request)
        await resync(); scheduleCloudSync()
        return result
    }
    func rollbackCollectorBatch(_ importID: String) async throws {
        guard let client else { throw BackupError.notReady }
        try await client.rollbackCollectorBatch(importID)
        await resync(); scheduleCloudSync()
    }

    func updateInstagramIdentity(personID: Int, username: String?, aliases: [String]) async throws {
        guard let client else { throw BackupError.notReady }
        let updated = try await client.updateInstagramIdentity(personID: personID, username: username, aliases: aliases)
        if let index = people.firstIndex(where: { $0.id == personID }) { people[index] = updated }
        // Private usernames stay local and are deliberately excluded from cloud sync.
    }

    func deletePerson(id: Int) async {
        guard let client else { return }
        // Local state only changes on a confirmed delete: dropping the person
        // optimistically after a failed DELETE leaves their ratings haunting
        // the leaderboard with no row in People until relaunch.
        do {
            try await client.deletePerson(id: id)
        } catch {
            reportError("Couldn't delete that person (\(error.localizedDescription)).")
            return
        }
        people.removeAll { $0.id == id }
        // Their ratings cascade away and their OSTs lose their submitter server-side;
        // resync pulls the recomputed leaderboard + ratings.
        await resync()
    }

    /// Returns false when there's no client or the DELETE is rejected, so the
    /// confirmation dialog can leave the panel open instead of closing over a
    /// failure.
    @discardableResult
    func deleteOst(id: Int) async -> Bool {
        guard let client else { return false }
        // Read before deleting: a /ws push can drop the card mid-request.
        let doomed = leaderboard.first { $0.ost.id == id }?.ost
        // Same confirmed-delete-only rule as deletePerson: dropping the card
        // before the server agrees leaves a ghost row that resurrects on resync.
        do {
            try await client.deleteOst(id: id)
        } catch {
            reportError("Couldn't delete that OST (\(error.localizedDescription)).")
            return false
        }
        if playback?.ostId == id {
            // Ask the server to stop too, but tear down locally unconditionally:
            // if the server stop fails or /ws is down, a deleted OST must not
            // keep making sound regardless of that round-trip's outcome.
            await stop()
            playback = nil
            player.reset()
        }
        #if os(macOS)
        if let doomed, !ConvertedMediaLibrary.remove(ostID: id, title: doomed.title, source: doomed.source) {
            reportError("The OST was deleted, but its converted video could not be moved to the Trash.")
        }
        #endif
        // Don't mutate leaderboard/scores here — DetailView is likely still open
        // and re-renders off `entry` immediately, which would flash
        // ContentUnavailableView during this round-trip. Resync (or the
        // backend's own leaderboardResorted broadcast) lands asynchronously instead.
        Task { await resync() }
        return true
    }

    #if os(macOS)
    func registerConvertedMedia(_ url: URL, for ost: Ost) {
        ConvertedMediaLibrary.register(url, for: ost.id, title: ost.title, source: ost.source)
    }
    #endif

    func searchCatalog(_ query: String) async throws -> [CatalogTrack] {
        let local = localCatalogMatches(query)
        guard let client else { return local }
        return local + (try await client.searchCatalog(query))
    }

    func suggestCatalog(_ query: String) async -> [CatalogTrack] {
        let local = localCatalogMatches(query)
        #if os(iOS)
        let remote = await PhoneCatalogSearch.search(query, includeMusicBrainz: false)
        #else
        let remote = (try? await client?.searchCatalog(query)) ?? []
        #endif
        return Array((local + remote).prefix(6))
    }

    private func localCatalogMatches(_ query: String) -> [CatalogTrack] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.count >= 2 else { return [] }
        let osts = leaderboard.compactMap { entry -> CatalogTrack? in
            guard entry.ost.title.localizedCaseInsensitiveContains(term)
                    || (entry.ost.source?.localizedCaseInsensitiveContains(term) ?? false) else { return nil }
            return CatalogTrack(id: "ost:\(entry.ost.id)", title: entry.ost.title,
                                artist: "", collection: entry.ost.source ?? "",
                                storeUrl: nil, artworkURL: nil, provider: "Your OSTs")
        }
        let saved = notes.compactMap { note -> CatalogTrack? in
            guard note.title.localizedCaseInsensitiveContains(term)
                    || (note.source?.localizedCaseInsensitiveContains(term) ?? false) else { return nil }
            return CatalogTrack(id: "note:\(note.id)", title: note.title,
                                artist: note.artist ?? "", collection: note.source ?? "",
                                storeUrl: note.externalLink, artworkURL: nil, provider: "Saved notes")
        }
        return Array((osts + saved).prefix(12))
    }

    @discardableResult
    func addNote(title: String, body: String, source: String? = nil,
                 artist: String? = nil, externalLink: String? = nil) async -> Bool {
        guard let client else { return false }
        do {
            let note = try await client.addNote(NewNote(
                title: title, note: body, source: source, artist: artist, externalLink: externalLink
            ))
            notes = [note] + notes
            scheduleCloudSync()
            return true
        } catch {
            reportError("Couldn't save that note (\(error.localizedDescription)).")
            return false
        }
    }

    func updateNote(id: Int, title: String, body: String) async {
        guard let client else { return }
        do {
            let updated = try await client.updateNote(id: id, NotePatch(title: title, note: body))
            notes = notes.map { $0.id == id ? updated : $0 }
            scheduleCloudSync()
        } catch {
            reportError("Couldn't update that note (\(error.localizedDescription)).")
        }
    }

    func deleteNote(id: Int) async {
        guard let client else { return }
        do {
            try await client.deleteNote(id: id)
        } catch {
            reportError("Couldn't delete that note (\(error.localizedDescription)).")
            return
        }
        notes.removeAll { $0.id == id }
        scheduleCloudSync()
    }

    /// Re-shuffle the private batch key. Pins stay fixed server-side; every
    /// other OST lands in a fresh random slot. The new arrangement is persisted
    /// by the backend and returned here in one round-trip.
    func randomizeBatches() async {
        guard let client else { return }
        do {
            let result = try await client.randomizeBatches()
            batches = result.batches
            batchesGeneratedAt = result.generatedAt
            scheduleCloudSync()
        } catch {
            reportError("Couldn't randomize batches (\(error.localizedDescription)).")
        }
    }

    /// Change how many batches the OSTs split into (2/3/4…). The server re-flows
    /// the current order into the new sizes and echoes the arrangement back.
    func setBatchCount(_ count: Int) async {
        guard let client else { return }
        do {
            let result = try await client.setBatchCount(count)
            batches = result.batches
            batchesGeneratedAt = result.generatedAt
            scheduleCloudSync()
        } catch {
            reportError("Couldn't change batch count (\(error.localizedDescription)).")
        }
    }

    /// Persist a hand-placed arrangement (drag-and-drop). `arrangement` is the
    /// full nested list of OST ids in host order. Server validates + echoes.
    func arrangeBatches(_ arrangement: [[Int]]) async {
        guard let client else { return }
        do {
            let result = try await client.arrangeBatches(arrangement)
            batches = result.batches
            batchesGeneratedAt = result.generatedAt
            scheduleCloudSync()
        } catch {
            reportError("Couldn't save that arrangement (\(error.localizedDescription)).")
        }
    }

    /// Pin/unpin one OST so it keeps its slot through re-randomize + slide-in.
    func setPin(ostID: Int, pinned: Bool) async {
        guard let client else { return }
        do {
            let result = try await client.setPin(ostID: ostID, pinned: pinned)
            batches = result.batches
            batchesGeneratedAt = result.generatedAt
            scheduleCloudSync()
        } catch {
            reportError("Couldn't \(pinned ? "pin" : "unpin") that OST (\(error.localizedDescription)).")
        }
    }

    // MARK: - /ws pump

    /// Long-lived /ws pump that survives socket drops. On any drop it resyncs
    /// missed state over HTTP and reconnects with capped exponential backoff, so
    /// a sleep/wake or network blip never leaves the UI permanently stale.
    private func startEventPump(_ client: any OSTBackend) {
        eventPump = Task { [weak self] in
            var needsResync = false
            var backoffMs: UInt64 = 400
            while !Task.isCancelled {
                if needsResync {
                    await self?.resync()   // re-fetch anything missed while disconnected
                    needsResync = false
                }
                var sawEvents = false
                do {
                    for try await event in await client.events() {
                        self?.apply(event)
                        sawEvents = true
                        backoffMs = 400    // healthy traffic resets the backoff
                    }
                    self?.lastEventDescription = "ws closed; reconnecting"
                    print("GATE ws closed_by_server, reconnecting")
                } catch {
                    self?.lastEventDescription = "ws dropped: \(error.localizedDescription)"
                    print("GATE ws dropped=\(error.localizedDescription), reconnecting")
                }
                if Task.isCancelled { break }
                // Only pay for a full server resync when this connection actually
                // delivered events (a genuine healthy-then-dropped session). A
                // socket that closes immediately on accept, over and over, must
                // not trigger a leaderboard+ratings+batches+people recompute every
                // few seconds — that pegs the sidecar/SQLite and warms the CPU.
                if sawEvents { needsResync = true }
                try? await Task.sleep(for: .milliseconds(backoffMs))
                backoffMs = min(backoffMs * 2, 8_000)
            }
        }
    }

    private func restartEventPump() {
        eventPump?.cancel()
        if let client { startEventPump(client) }
    }

    /// Re-fetch server-authoritative state over HTTP (used after a /ws reconnect
    /// and on scene re-activation). Never recomputes anything locally.
    /// Fetch the leaderboard guarded by a sequence token: only the most recently
    /// ISSUED fetch may assign, so a slow stale response can never overwrite a
    /// fresher one (last-issued wins, not last-landed).
    private func refreshLeaderboard() async {
        guard let client else { return }
        leaderboardFetchSeq += 1
        let seq = leaderboardFetchSeq
        guard let board = try? await client.leaderboard() else { return }
        guard seq == leaderboardFetchSeq else { return }   // superseded while in flight
        applyLeaderboard(board)
        scheduleEliminationRefresh()
    }

    /// Pull the recomputed slice/elimination board. Same last-issued-wins rule
    /// as the leaderboard so a slow response can't overwrite a fresher one.
    private func refreshElimination() async {
        guard let client else { return }
        eliminationFetchSeq += 1
        let seq = eliminationFetchSeq
        guard let board = try? await client.elimination() else { return }
        guard seq == eliminationFetchSeq else { return }
        elimination = board
    }

    /// Coalesces refreshElimination() calls that land close together — a
    /// local rating triggers one via refreshLeaderboard() while the
    /// leaderboardResorted WS broadcast (echoing that same change, or one
    /// from another client) triggers another; without this both fire a
    /// GET /elimination. Same debounce shape as scheduleLeaderboardRefresh.
    private func scheduleEliminationRefresh() {
        eliminationRefreshTask?.cancel()
        eliminationRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await self?.refreshElimination()
        }
    }

    /// Change how many OSTs a person may lose before elimination. Persisted in
    /// Python; the recomputed board comes back in the same round-trip.
    func setEliminationThreshold(_ threshold: Int) async {
        guard let client else { return }
        eliminationRefreshTask?.cancel()
        do {
            elimination = try await client.setEliminationThreshold(threshold)
            eliminationFetchSeq += 1   // this response is the freshest board
            scheduleCloudSync()
        } catch {
            reportError("Couldn't change the elimination threshold (\(error.localizedDescription)).")
        }
    }

    /// Assign a fresh leaderboard and record rank movement vs. the outgoing one.
    private func applyLeaderboard(_ entries: [RankEntry]) {
        let oldRanks = Dictionary(
            uniqueKeysWithValues: leaderboard.compactMap { e in e.rank.map { (e.ost.id, $0) } }
        )
        leaderboard = Self.rosterOrder(entries)
        guard !oldRanks.isEmpty else { return }   // initial load isn't "movement"
        var moved: [Int: Int] = [:]
        for entry in leaderboard {
            if let old = oldRanks[entry.ost.id], let new = entry.rank, old != new {
                moved[entry.ost.id] = old - new   // positive = climbed
            }
        }
        guard !moved.isEmpty else { return }
        rankDeltas.merge(moved) { _, new in new }
        rankDeltaSweep?.cancel()
        rankDeltaSweep = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.rankDeltas = [:]
        }
    }

    /// Coalesce bursts of refresh triggers (e.g. many coverArtReady events while
    /// covers resolve after a batch add) into a single fetch shortly after the
    /// last trigger, instead of N full round-trips.
    private func scheduleLeaderboardRefresh() {
        leaderboardRefreshTask?.cancel()
        leaderboardRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await self?.refreshLeaderboard()
        }
    }

    // History is append-only and written only by this app's own addOst path
    // (a rename can also touch it, but only via PATCH /osts, which no Swift
    // caller uses today) — unlike the leaderboard/batches/ratings, it can't
    // change out from under a WS reconnect, so resync() doesn't refetch it.
    // It's loaded at launch (refreshAll) and refreshed after each successful
    // add; an out-of-band API rename self-corrects on next launch.
    func resync() async {
        guard let client else { return }
        await refreshLeaderboard()
        await refreshBatches()
        if let ratings = try? await client.ratings(raterID: nil) { scores = Self.index(ratings) }
        if let status = try? await client.roundStatus() { roundInfo = status }
        scheduleCloudSync()
        print("GATE ws resynced osts=\(leaderboard.count)")
    }

    func roundStatus() async -> RoundStatus? {
        guard let client else { return nil }
        do {
            let status = try await client.roundStatus()
            roundInfo = status
            return status
        }
        catch { reportError("Couldn't load retired rounds (\(error.localizedDescription))."); return nil }
    }

    @discardableResult
    func startRound(name: String) async -> Bool {
        guard let client else { return false }
        do { roundInfo = try await client.startRound(name: name) }
        catch { reportError("Couldn't start that ranking (\(error.localizedDescription))."); return false }
        hasRevealed = false
        scheduleCloudSync()
        return true
    }

    func retireChallenge() async -> RetireChallenge? {
        guard let client else { return nil }
        do { return try await client.retireChallenge() }
        catch { reportError("Couldn't start retirement confirmation (\(error.localizedDescription))."); return nil }
    }

    @discardableResult
    func retireRound(challengeId: String, word: String) async -> Bool {
        guard let client else { return false }
        do { try await client.retireRound(challengeId: challengeId, word: word) }
        catch { reportError("Couldn't retire the round (\(error.localizedDescription))."); return false }
        player.reset()
        playback = nil
        hasRevealed = false
        do { try await refreshAll(client) }
        catch { reportError("Round retired; refresh the app to reload its new state.") }
        scheduleCloudSync()
        return true
    }

    @discardableResult
    func restoreRound(id: Int) async -> Bool {
        guard let client else { return false }
        do { try await client.restoreRound(id: id) }
        catch { reportError("Couldn't restore that round (\(error.localizedDescription))."); return false }
        player.reset()
        playback = nil
        do { try await refreshAll(client) }
        catch { reportError("Round restored; refresh the app to reload its state.") }
        scheduleCloudSync()
        return true
    }

    private func refreshHistory() async {
        guard let client, let history = try? await client.history() else { return }
        self.history = history
    }

    @discardableResult
    func setDemoRanking(label: String, demo: Bool) async -> Bool {
        guard let client else { return false }
        do { try await client.setHistoryDemo(label: label, demo: demo) }
        catch { reportError("Couldn't update that ranking (\(error.localizedDescription))."); return false }
        await refreshHistory()
        scheduleCloudSync()
        return true
    }

    @discardableResult
    func renameHistoryLabel(from oldLabel: String, to newLabel: String) async -> Bool {
        guard let client else { return false }
        do { try await client.renameHistoryLabel(from: oldLabel, to: newLabel) }
        catch { reportError("Couldn't rename that ranking (\(error.localizedDescription))."); return false }
        await refreshHistory()
        _ = await roundStatus()
        scheduleCloudSync()
        return true
    }

    /// Reload the batch key (non-throwing). New OSTs are slid into the existing
    /// arrangement server-side, so this reflects adds without a re-randomize.
    private func refreshBatches() async {
        guard let client, let data = try? await client.batches() else { return }
        batches = data.batches
        batchesGeneratedAt = data.generatedAt
    }

    /// Called on scenePhase == .active (e.g. sleep/wake): reconnect the socket
    /// immediately rather than waiting out the backoff, and resync.
    func onBecameActive() {
        guard case .running = phase, let client else { return }
        #if os(iOS)
        Task {
            await synchronizeCloud(using: client)
            await bootstrapPhoneFromMacIfFresh()
            try? await refreshAll(client)
        }
        #else
        restartEventPump()
        Task { await resync() }
        #endif
    }

    private func apply(_ event: WSEvent) {
        switch event {
        case .playbackState(let state):
            #if os(macOS)
            if hasLocalConvertedPlayback { break }
            #endif
            playback = state
            #if os(iOS)
            updatePhoneNowPlaying(for: state)
            #endif
            player.apply(state)
            if let id = state.ostId, state.status == .playing {
                resolutionPhase[id] = nil
            }
            lastEventDescription = "playbackState(\(state.status.rawValue))"
        case .resolutionProgress(let ostID, let phase):
            resolutionPhase[ostID] = phase
            if phase == .ready || phase == .failed {
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    if resolutionPhase[ostID] == phase { resolutionPhase[ostID] = nil }
                }
            }
            lastEventDescription = "resolutionProgress(ost \(ostID): \(phase.rawValue))"
        case .ratingUpdated(let ostID, let raterID, let score):
            scores[ostID, default: [:]][raterID] = score
            lastEventDescription = "ratingUpdated(ost \(ostID), rater \(raterID))"
        case .leaderboardResorted(let entries):
            applyLeaderboard(entries)   // views animate the re-sort + ▲/▼ chips
            lastBoardEventAt = Date()
            // This push is fresher than any GET issued before it landed —
            // advance the token so an in-flight fetch can't overwrite it.
            leaderboardFetchSeq += 1
            // The board is derived from these ranks, so it moved too.
            scheduleEliminationRefresh()
            lastEventDescription = "leaderboardResorted(\(entries.count))"
        case .coverArtReady(let ostID, _, _):
            bumpCoverEpoch(ostID)
            scheduleLeaderboardRefresh()
            lastEventDescription = "coverArtReady(ost \(ostID))"
        case .revealState(let unlocked):
            hasRevealed = unlocked
            lastEventDescription = "revealState(\(unlocked))"
        }
        print("GATE ws event=\(lastEventDescription)")
    }
}
