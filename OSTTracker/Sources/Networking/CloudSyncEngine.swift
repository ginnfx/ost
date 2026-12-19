// The sync decision, independent of Supabase and of which backend holds the
// local library.

import Foundation

struct CloudDocument {
    let revision: Int64
    let payload: Data
}

struct CloudSyncEngine {
    enum Outcome: Equatable {
        case upToDate, createdCloudCopy, needsMacSeed, uploaded, downloaded, merged, localKeptChanging

        var changedLocal: Bool { self == .downloaded || self == .merged }

        var status: String {
            switch self {
            case .upToDate: "Synced • just now"
            case .createdCloudCopy: "Cloud copy created from this Mac."
            case .needsMacSeed: "Open OSTTracker on your Mac while signed in to seed your existing data first."
            case .uploaded: "Uploaded changes to the cloud."
            case .downloaded: "Downloaded changes from your other device."
            case .merged: "Merged changes from both devices."
            case .localKeptChanging: "Still saving your edits. Sync will retry."
            }
        }
    }

    let userID: String
    let isMac: Bool
    let bases: CloudSyncBaseStore
    let fetch: () async throws -> CloudDocument?
    let upload: (Data, Int64?) async throws -> Int64
    let snapshot: () async throws -> Data
    let apply: (Data) async throws -> Void

    private static let maxAttempts = 3

    func run() async throws -> Outcome {
        for _ in 0..<Self.maxAttempts {
            if let outcome = try await attempt() { return outcome }
        }
        return .localKeptChanging
    }

    /// Nil means the library was edited while its replacement was being prepared.
    private func attempt() async throws -> Outcome? {
        let remote = try await fetch()
        let local = try await snapshot()
        guard let remote else {
            guard isMac else { return .needsMacSeed }
            remember(local, revision: try await upload(local, nil))
            return .createdCloudCopy
        }
        let base = bases.base(userID: userID, remoteRevision: remote.revision)
        if SnapshotCompare.isSame(local, remote.payload) {
            remember(remote.payload, revision: remote.revision)
            return .upToDate
        }
        if let base {
            if SnapshotCompare.isSame(local, base) { return try await download(remote, replacing: local) }
            if SnapshotCompare.isSame(remote.payload, base) {
                remember(local, revision: try await upload(local, remote.revision))
                return .uploaded
            }
        } else if !SnapshotMerge.containsRows(local) {
            return try await download(remote, replacing: local)
        }
        return try await merge(base: base ?? SnapshotMerge.emptySnapshot(), local: local, remote: remote)
    }

    private func download(_ remote: CloudDocument, replacing local: Data) async throws -> Outcome? {
        let replacement = try SnapshotMerge.sanitize(remote.payload)
        guard try await applyIfUnchanged(replacement, expecting: local) else { return nil }
        remember(remote.payload, revision: remote.revision)
        return .downloaded
    }

    private func merge(base: Data, local: Data, remote: CloudDocument) async throws -> Outcome? {
        let merged = try SnapshotMerge.merge(base: base, local: local, remote: remote.payload)
        let revision = try await upload(merged, remote.revision)
        // The cloud now contains everything in `local`. Recording this device's
        // own snapshot (never the cloud payload) as the ancestor means a failed
        // apply reads as "cloud is newer", and an edit made meanwhile does not
        // read as a conflict with our own upload.
        remember(local, revision: revision)
        guard try await applyIfUnchanged(merged, expecting: local) else { return nil }
        remember(merged, revision: revision)
        return .merged
    }

    private func applyIfUnchanged(_ replacement: Data, expecting local: Data) async throws -> Bool {
        guard SnapshotCompare.isSame(try await snapshot(), local) else { return false }
        try await apply(replacement)
        return true
    }

    private func remember(_ snapshot: Data, revision: Int64) {
        bases.save(snapshot, revision: revision, userID: userID)
    }
}
