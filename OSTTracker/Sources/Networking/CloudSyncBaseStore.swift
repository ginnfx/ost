// The last-synced snapshot, kept per signed-in user. A base is only meaningful
// for the account it was synced with.

import Foundation

nonisolated struct CloudSyncBaseStore {
    let defaults: UserDefaults

    private static let legacySnapshotKey = "ost.cloud.lastSnapshot"
    private static let legacyRevisionKey = "ost.cloud.revision"
    private static let lastUserKey = "ost.cloud.lastUser"

    static func snapshotKey(_ userID: String) -> String { "\(legacySnapshotKey).\(userID)" }
    static func revisionKey(_ userID: String) -> String { "\(legacyRevisionKey).\(userID)" }

    /// Nil means "no common ancestor": the caller then merges without deleting.
    func base(userID: String, remoteRevision: Int64) -> Data? {
        migrateLegacyBase(userID: userID, remoteRevision: remoteRevision)
        // Another account has synced this library since, so this user's old
        // base no longer describes it.
        if let previous = defaults.string(forKey: Self.lastUserKey), previous != userID { return nil }
        return defaults.data(forKey: Self.snapshotKey(userID))
    }

    func save(_ snapshot: Data, revision: Int64, userID: String) {
        defaults.set(snapshot, forKey: Self.snapshotKey(userID))
        defaults.set(revision, forKey: Self.revisionKey(userID))
        defaults.set(userID, forKey: Self.lastUserKey)
    }

    /// Builds before per-user keys stored one unlabelled base. A cloud row's
    /// revision only grows, so a base ahead of this user's row is someone else's.
    private func migrateLegacyBase(userID: String, remoteRevision: Int64) {
        guard let legacy = defaults.data(forKey: Self.legacySnapshotKey) else { return }
        let revision = (defaults.object(forKey: Self.legacyRevisionKey) as? NSNumber)?.int64Value ?? 0
        if defaults.data(forKey: Self.snapshotKey(userID)) == nil, remoteRevision >= revision {
            save(legacy, revision: revision, userID: userID)
        }
        defaults.removeObject(forKey: Self.legacySnapshotKey)
        defaults.removeObject(forKey: Self.legacyRevisionKey)
    }
}
